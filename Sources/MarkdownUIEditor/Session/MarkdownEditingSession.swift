import Foundation
internal import MarkdownUICore

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if canImport(UIKit) || canImport(AppKit)
    private struct PendingNativeEdit {
        var path: EditorNodePath
        var unitRange: NSRange
        var projectionDelta: Int
    }

    /// A published document that a binding may still echo back.
    private struct LocalEcho {
        var document: MarkdownDocument
        /// The document as a Markdown source binding reads it back, parsed on first use.
        var sourceDocument: MarkdownDocument?
    }

    /// The projected rich text of one table cell's content.
    private struct ProjectedTableCell {
        var content: [MarkdownInline]
        var text: NSAttributedString
    }

    private struct ActiveTableSelection: Equatable, Sendable {
        var path: EditorNodePath
        var cell: MarkdownTableCellSelection
    }

    /// An input method composition that started a paragraph where typed text would,
    /// next to a table, horizontal rule or HTML block.
    private struct CompositionParagraph {
        /// The state before the composition, which cancelling it or one Undo restores.
        var origin: MarkdownEditingSession.Snapshot
        /// The document with the composition's paragraph still empty.
        var started: MarkdownDocument
        /// The undo manager that records nothing until the composition ends.
        var undoManager: UndoManager?
    }

    /// The undo step of the latest edit to one table cell, which further edits to
    /// that cell join, so one undo reverts a run of typing as in ordinary text.
    @MainActor private final class TableCellUndoStep {
        let path: EditorNodePath
        let position: MarkdownTableCellPosition
        /// The state after the latest edit, which redo restores.
        var current: MarkdownEditingSession.Snapshot

        init(path: EditorNodePath, position: MarkdownTableCellPosition, current: MarkdownEditingSession.Snapshot) {
            self.path = path
            self.position = position
            self.current = current
        }
    }

    /// Coordinates the typed Markdown model with one platform-native TextKit view.
    ///
    /// The session owns semantic reconciliation, projection mappings, and undo
    /// snapshots. Platform views only forward storage and selection notifications.
    @MainActor final class MarkdownEditingSession {
        /// Last committed structured Markdown document.
        private(set) var document: MarkdownDocument
        /// Native projection and source mappings. Built lazily when a bridge attaches.
        private(set) lazy var projection: DocumentProjection = makeProjection(document: document)
        /// Theme set by the owner, before any scaling for the content size category.
        private(set) var configuredTheme: MarkdownEditorTheme
        /// Attributes used when building or refreshing the projection: the configured
        /// theme at the current content size category.
        private(set) var theme: MarkdownEditorTheme {
            didSet { configurationDidChange() }
        }

        #if os(iOS) || targetEnvironment(macCatalyst)
            /// Text size of the native view, which scales themes that adjust for it.
            private(set) var contentSizeCategory = UIContentSizeCategory.large
        #endif

        /// Base URL used by URL-backed image attachments.
        private(set) var baseURL: URL? {
            didSet { configurationDidChange() }
        }

        /// Provider used by URL-backed image attachments.
        private(set) var imageProvider: (any MarkdownEditorImageProvider)? {
            didSet { configurationDidChange() }
        }

        /// Decides which resolved image URLs attachments may request. Policies can't be compared,
        /// so a change applies to attachments projected afterwards without a full rebuild.
        var imageLoadingPolicy: MarkdownEditorImageLoadingPolicy

        /// Platform adapter that owns TextKit storage and native selection.
        private weak var bridge: (any TextViewBridge)?
        /// Delivers committed document changes to the owning text view.
        private let onDocumentChange: (MarkdownDocument) -> Void
        /// Suppresses delayed binding echoes of documents the session recently published.
        private var pendingLocalEchoes: [LocalEcho] = []
        /// Prevents bridge callbacks from treating projection installation as user input.
        private var isUpdatingBridge = false
        /// Defers parsing until an IME composition completes.
        private var needsCompositionFlush = false
        /// The paragraph the current composition started next to an atomic block.
        private var compositionParagraph: CompositionParagraph?
        /// Native text was rendered with a previous configuration, so no block of it can be kept.
        private var needsFullProjection = false
        /// Native edit captured before TextKit mutates the attributed storage.
        private var pendingNativeEdits: [PendingNativeEdit] = []
        /// Nested table selection that currently owns keyboard focus.
        private var activeTableSelection: ActiveTableSelection?
        /// The last table cell projected to read its inline styles, reused while its content is unchanged.
        private var projectedTableCell: ProjectedTableCell?
        private var restoredSnapshotSinceUndoNotification = false
        /// Where a native undo or redo the platform didn't report as a pending edit first changed
        /// the text, which is the same offset in the projection it is reconciled against.
        private var nativeUndoEditLocation: Int?
        /// The open undo step of typing in a table cell, ended by any other undo step.
        private var tableCellUndoStep: TableCellUndoStep?

        var onCommandStateChange: (() -> Void)?
        /// Whether typing a Markdown block marker at the start of a paragraph converts it.
        var convertsMarkdownShortcuts = false
        /// Whether the current edit comes from a paste, which never converts a Markdown block marker.
        var isPasting = false

        private static let nonWhitespaceCharacters = CharacterSet.whitespacesAndNewlines.inverted

        var hasActiveTableSelection: Bool {
            activeTableSelection != nil
        }

        /// Whether the text view accepts edits. A read-only session keeps its document.
        var isEditable: Bool {
            bridge?.markdownIsEditable ?? true
        }

        private static func editableDocument(_ document: MarkdownDocument) -> MarkdownDocument {
            document.blocks.isEmpty ? MarkdownDocument(blocks: [.paragraph([])]) : document
        }

        /// Creates a session with document state and projection configuration.
        init(
            document: MarkdownDocument,
            theme: MarkdownEditorTheme = .basic,
            baseURL: URL? = nil,
            imageProvider: (any MarkdownEditorImageProvider)? = nil,
            imageLoadingPolicy: MarkdownEditorImageLoadingPolicy = .allowAll,
            onDocumentChange: @escaping (MarkdownDocument) -> Void = { _ in }
        ) {
            self.document = Self.editableDocument(document)
            self.configuredTheme = theme
            #if os(iOS) || targetEnvironment(macCatalyst)
                self.theme = theme.scaled(to: contentSizeCategory)
            #else
                self.theme = theme
            #endif
            self.baseURL = baseURL
            self.imageProvider = imageProvider
            self.imageLoadingPolicy = imageLoadingPolicy
            self.onDocumentChange = onDocumentChange
        }

        /// Attaches the session to a native text view and installs its first projection.
        func attach(to bridge: any TextViewBridge) {
            self.bridge = bridge
            installProjection(projection, selectedRanges: bridge.markdownSelectedRanges)
        }

        /// Records a native edit before TextKit mutates storage.
        ///
        /// Structural edits are intercepted here. Ordinary text edits proceed and
        /// are reconciled from the attributed leaf in `storageDidChange()`.
        func shouldReplaceCharacters(in range: NSRange, with replacement: String) -> Bool {
            guard !isUpdatingBridge else {
                return true
            }
            guard isEditable else {
                return false
            }
            // AppKit reports each marked-text step here, but the index is not updated
            // until the composition ends, so its units cannot locate structural edits.
            if needsCompositionFlush || bridge?.markdownHasMarkedText == true {
                compositionWillChangeCharacters(in: range)
                return true
            }
            guard let downstreamUnit = projection.index.unit(
                atProjectionUTF16Offset: min(range.location, projection.index.projectionUTF16Length)
            ) else {
                return true
            }
            if convertsMarkdownShortcuts, !isPasting, range.length == 0,
               convertMarkdownShortcut(typing: replacement, at: range.location) {
                return false
            }
            let unit: ProjectionUnit = if replacement == "\n",
                                          range.length == 0,
                                          range.location == downstreamUnit.projectionRange.location,
                                          let precedingUnit = projection.index.unit(
                                              atProjectionUTF16Offset: range.location,
                                              affinity: .upstream
                                          ),
                                          precedingUnit.path.components.count == 3,
                                          downstreamUnit.path.components.count == 3,
                                          case .listItem = precedingUnit.path.components[1],
                                          case .listItem = downstreamUnit.path.components[1],
                                          precedingUnit.path.components.first != downstreamUnit.path.components.first {
                precedingUnit
            } else {
                downstreamUnit
            }
            guard NSMaxRange(range) <= unit.projectionRange.upperBound else {
                return !replaceProjectedRange(range, with: attributedInsertion(replacement))
            }
            if handleAtomicBlockEdit(in: range, with: replacement, startingIn: unit) {
                return false
            }
            if handleCodeBlockEdgeEdit(in: range, with: replacement, startingIn: unit) {
                return false
            }
            if replacement == "\n", unit.kind != .codeBlock, handleReturn(in: unit, replacing: range) {
                return false
            }
            if replacement.isEmpty,
               range.length == 1,
               range.location == unit.projectionRange.upperBound - 1,
               handleBackwardBoundaryDeletion(after: unit) {
                return false
            }
            if range.location == projection.index.projectionUTF16Length, range.length == 0 {
                let end = NSRange(location: max(0, range.location - 1), length: 0)
                return !replaceProjectedRange(end, with: attributedInsertion(replacement))
            }
            if range.length > 0, NSMaxRange(range) == unit.projectionRange.upperBound {
                return !replaceProjectedRange(range, with: attributedInsertion(replacement))
            }
            pendingNativeEdits = [PendingNativeEdit(
                path: unit.path,
                unitRange: unit.projectionRange.nsRange,
                projectionDelta: replacement.utf16.count - range.length
            )]
            return true
        }

        /// Records the leaf a marked-text composition edits before its first step changes storage.
        ///
        /// Platforms report each composition step's own length change, or none at
        /// all, so the edit is reconciled from the storage length when it ends.
        func compositionWillChangeCharacters(in range: NSRange) {
            guard !isUpdatingBridge, !needsCompositionFlush else {
                return
            }
            let location = startCompositionParagraph(at: range)?.location ?? range.location
            needsCompositionFlush = true
            pendingNativeEdits = projection.index.unit(
                atProjectionUTF16Offset: min(location, projection.index.projectionUTF16Length)
            ).map { [PendingNativeEdit(path: $0.path, unitRange: $0.projectionRange.nsRange, projectionDelta: 0)] } ?? []
        }

        /// Starts a composition where typed text starts a paragraph next to an atomic block, by
        /// adding an empty paragraph there and moving the caret into it, so the platform shows the
        /// marked text in it. Returns the caret, or nil when the composition goes where it is.
        ///
        /// Undo records nothing until the composition ends, so it is then one undo step, or nothing
        /// at all if it was cancelled. The platform records the marked text's native undo steps,
        /// which would edit the text at offsets that removing the paragraph made wrong.
        private func startCompositionParagraph(at range: NSRange) -> NSRange? {
            guard compositionParagraph == nil, isEditable, let bridge,
                  let unit = projection.index.unit(atProjectionUTF16Offset: min(range.location, projection.index.projectionUTF16Length)),
                  let block = leafBlock(at: unit.path), let logical = logicalPath(for: unit.path) else {
                return nil
            }
            let blocks: [MarkdownBlock]
            let offset: Int
            if startsParagraphAfter(range, unit) {
                (blocks, offset) = ([block, .paragraph([])], 1)
            } else if isAtStartOfTableOrRule(range, unit) {
                (blocks, offset) = ([.paragraph([]), block], 0)
            } else {
                return nil
            }
            let origin = Snapshot(
                document: document,
                selectedRanges: bridge.markdownSelectedRanges,
                typingAttributes: bridge.markdownTypingAttributes,
                tableSelection: activeTableSelection
            )
            document = rewritingDocument([unit.path: blocks])
            pendingNativeEdits = []
            refreshProjection(selectedRanges: [
                projectionRange(for: MarkdownLogicalSelection(path: siblingPath(logical, offset: offset))) ?? range
            ])
            let undoManager = bridge.undoManager
            undoManager?.disableUndoRegistration()
            compositionParagraph = CompositionParagraph(origin: origin, started: document, undoManager: undoManager)
            return bridge.markdownSelectedRanges.first
        }

        /// Ends a composition that started a paragraph. Committed text stays in the paragraph as
        /// one undo step. A cancelled composition leaves the document as it was before.
        private func finishCompositionParagraph() {
            guard let paragraph = compositionParagraph, let bridge, !bridge.markdownHasMarkedText else {
                return
            }
            discardCompositionParagraph()
            guard document != paragraph.started else {
                document = paragraph.origin.document
                pendingNativeEdits = []
                refreshProjection(selectedRanges: paragraph.origin.selectedRanges)
                bridge.markdownTypingAttributes = paragraph.origin.typingAttributes
                return
            }
            let current = Snapshot(
                document: document,
                selectedRanges: bridge.markdownSelectedRanges,
                typingAttributes: bridge.markdownTypingAttributes,
                tableSelection: activeTableSelection
            )
            registerUndo(from: current, to: paragraph.origin)
        }

        /// Forgets the paragraph a composition started, recording undo steps again.
        private func discardCompositionParagraph() {
            compositionParagraph?.undoManager?.enableUndoRegistration()
            compositionParagraph = nil
        }

        /// Records an AppKit multi-selection edit without collapsing its ranges.
        func shouldReplaceCharacters(in ranges: [NSRange], with replacements: [String]) -> Bool {
            guard isEditable else {
                return false
            }
            guard ranges.count == replacements.count, ranges.count > 1 else {
                return true
            }
            var edits: [EditorNodePath: PendingNativeEdit] = [:]
            for (range, replacement) in zip(ranges, replacements) {
                // A group applies natively only when every edit stays inside the text of one
                // leaf. Otherwise the whole group is rejected, so no edit is applied to a
                // rebuilt text with stale offsets.
                guard replacement != "\n",
                      let unit = projection.index.unit(atProjectionUTF16Offset: range.location),
                      NSMaxRange(range) <= unit.projectionRange.upperBound - 1,
                      !unit.kind.isAtomic || (unit.kind == .htmlBlock && !covers(range, unit)) else {
                    return false
                }
                let delta = replacement.utf16.count - range.length
                if var edit = edits[unit.path] {
                    edit.projectionDelta += delta
                    edits[unit.path] = edit
                } else {
                    edits[unit.path] = PendingNativeEdit(
                        path: unit.path,
                        unitRange: unit.projectionRange.nsRange,
                        projectionDelta: delta
                    )
                }
            }
            // TextKit has applied every range before storageDidChange arrives.
            // Reconcile each leaf using its total length change.
            pendingNativeEdits = edits.values.sorted { $0.unitRange.location < $1.unitRange.location }
            return true
        }

        /// Acknowledges a value read back from a binding after publication.
        /// Once acknowledged, the same value can later be restored intentionally.
        @discardableResult func acknowledgeBindingDocument(_ value: MarkdownDocument) -> Bool {
            // A binding that stores the published value returns it unchanged, which
            // compares by storage identity. Only a normalized read-back needs the
            // echo's source round trip, and each echo computes it at most once.
            for index in pendingLocalEchoes.indices.reversed() {
                if value == pendingLocalEchoes[index].document {
                    pendingLocalEchoes.removeFirst(index + 1)
                    return true
                }
                let sourceDocument = pendingLocalEchoes[index].sourceDocument ??
                    MarkdownDocument(markdown: pendingLocalEchoes[index].document.markdown)
                pendingLocalEchoes[index].sourceDocument = sourceDocument
                if value == sourceDocument {
                    pendingLocalEchoes.removeFirst(index + 1)
                    return true
                }
            }
            return false
        }

        /// Synchronizes a binding without letting delayed echoes overwrite newer edits.
        @discardableResult func replaceDocumentFromBinding(_ replacement: MarkdownDocument) -> Bool {
            guard !acknowledgeBindingDocument(replacement) else {
                return false
            }
            return replaceDocument(replacement)
        }

        /// Replaces the document from an external owner, preserving selection where possible.
        @discardableResult func replaceDocument(_ replacement: MarkdownDocument) -> Bool {
            pendingLocalEchoes.removeAll()

            guard Self.editableDocument(replacement) != document else {
                return false
            }
            pendingNativeEdits = []
            document = Self.editableDocument(replacement)
            activeTableSelection = validated(activeTableSelection, in: replacement)
            refreshProjection(selectedRanges: restoredRanges(bridge?.markdownSelectedRanges ?? [], in: projection))
            needsCompositionFlush = false
            discardCompositionParagraph()
            return true
        }

        /// Applies one representable update using at most one projection rebuild.
        /// A nil document preserves the native draft when its binding is unchanged.
        func synchronizeFromBinding(
            document replacement: MarkdownDocument?,
            theme replacementTheme: MarkdownEditorTheme,
            baseURL: URL?,
            imageProvider: (any MarkdownEditorImageProvider)?
        ) {
            let themeChanged = configuredTheme !== replacementTheme && !themesAreEqual(configuredTheme, replacementTheme)
            let objectsChanged = self.baseURL != baseURL || !sameImageProvider(self.imageProvider, imageProvider)
            if themeChanged {
                configure(replacementTheme)
            }
            if objectsChanged {
                self.baseURL = baseURL
                self.imageProvider = imageProvider
            }
            if let replacement, replaceDocumentFromBinding(replacement) {
                return
            }
            guard themeChanged || objectsChanged else {
                return
            }
            installFullProjection(selectedRanges: bridge?.markdownSelectedRanges ?? [])
        }

        /// Applies the text view's editability to table cells and command state.
        func editabilityDidChange() {
            updateTableEditability()
            onCommandStateChange?()
        }

        /// Rebuilds the projection with a new attribute theme.
        func replaceTheme(_ replacement: MarkdownEditorTheme) {
            guard configuredTheme !== replacement,
                  !themesAreEqual(configuredTheme, replacement) else {
                return
            }
            configure(replacement)
            installFullProjection(selectedRanges: bridge?.markdownSelectedRanges ?? [])
        }

        #if os(iOS) || targetEnvironment(macCatalyst)
            /// Renders again at a new text size when the theme adjusts for it.
            func replaceContentSizeCategory(_ category: UIContentSizeCategory) {
                guard category != contentSizeCategory else {
                    return
                }
                contentSizeCategory = category
                guard configuredTheme.adjustsFontForContentSizeCategory else {
                    return
                }
                theme = configuredTheme.scaled(to: category)
                installFullProjection(selectedRanges: bridge?.markdownSelectedRanges ?? [])
            }
        #endif

        /// Stores an owner's theme and the projection theme it produces.
        private func configure(_ replacement: MarkdownEditorTheme) {
            configuredTheme = replacement
            #if os(iOS) || targetEnvironment(macCatalyst)
                theme = replacement.scaled(to: contentSizeCategory)
            #else
                theme = replacement
            #endif
        }

        func replaceObjectConfiguration(
            baseURL: URL?,
            imageProvider: (any MarkdownEditorImageProvider)?
        ) {
            guard self.baseURL != baseURL || !sameImageProvider(self.imageProvider, imageProvider) else {
                return
            }
            self.baseURL = baseURL
            self.imageProvider = imageProvider
            installFullProjection(selectedRanges: bridge?.markdownSelectedRanges ?? [])
        }

        /// Replaces the image loading policy and redraws the document with it. Policies can't be
        /// compared, so this always redraws.
        func replaceImageLoadingPolicy(_ policy: MarkdownEditorImageLoadingPolicy) {
            imageLoadingPolicy = policy
            installFullProjection(selectedRanges: bridge?.markdownSelectedRanges ?? [])
        }

        /// Updates native typing attributes for the semantic run at the caret.
        func selectionDidChange() {
            defer {
                if !isUpdatingBridge {
                    onCommandStateChange?()
                }
            }
            guard !isUpdatingBridge, let bridge, !bridge.markdownHasMarkedText,
                  let selection = bridge.markdownSelectedRanges.first else {
                return
            }
            if bridge.markdownIsFirstResponder {
                activeTableSelection = nil
            }
            guard selection.length == 0 else {
                return
            }
            bridge.markdownTypingAttributes = typingAttributes(at: selection.location, in: bridge.markdownTextStorage)
        }

        /// Reconciles a user edit unless the platform is composing marked text.
        func storageDidChange() {
            guard !isUpdatingBridge, let bridge else {
                return
            }
            if bridge.markdownHasMarkedText {
                needsCompositionFlush = true
                return
            }
            reconcileRichStorageChange()
        }

        /// Snapshot restoration has already updated both model and storage. Native text
        /// undo still needs reconciliation, but rebuilding a restored attachment again
        /// would disturb its focus and the platform redo stack.
        func undoManagerDidChange() {
            if restoredSnapshotSinceUndoNotification {
                restoredSnapshotSinceUndoNotification = false
                nativeUndoEditLocation = nil
                return
            }
            storageDidChange()
        }

        /// Records where a native undo or redo changed the text, for platforms whose text view
        /// changes the storage without asking `shouldReplaceCharacters` first. Without it the edit
        /// would be located from the caret after the change, which a redo that inserts text at a
        /// paragraph's end leaves in the next paragraph.
        func nativeUndoDidEditCharacters(at location: Int) {
            guard !isUpdatingBridge else {
                return
            }
            nativeUndoEditLocation = min(nativeUndoEditLocation ?? location, location)
        }

        /// Flushes a deferred IME edit with the structural fallback enabled.
        func compositionDidEnd() {
            if needsCompositionFlush {
                reconcileRichStorageChange()
            }
            finishCompositionParagraph()
        }

        /// Applies a structural command and registers the result as one undo operation.
        func perform(_ command: MarkdownEditorCommand) {
            defer { onCommandStateChange?() }
            guard isEditable, let bridge, let nativeSelection = bridge.markdownSelectedRanges.first else {
                return
            }
            if let active = activeTableSelection, active.cell.range.length == 0,
               updateTableTypingAttributes(for: command) {
                return
            }
            if activeTableSelection == nil, nativeSelection.length > 0,
               performAcrossBlocks(command, selection: nativeSelection) {
                return
            }
            if activeTableSelection == nil,
               nativeSelection.length == 0,
               !editsLinkAtCaret(command, caret: nativeSelection),
               updateTypingAttributes(for: command, bridge: bridge) {
                return
            }
            guard let logicalSelection = activeTableSelection.flatMap({ logicalSelection(for: $0) })
                ?? logicalSelection(for: nativeSelection) else {
                return
            }

            let before = Snapshot(
                document: document,
                selectedRanges: bridge.markdownSelectedRanges,
                typingAttributes: bridge.markdownTypingAttributes,
                tableSelection: activeTableSelection
            )
            let result = MarkdownEditingEngine.apply(command, to: document, selection: logicalSelection)
            guard result.document != document else {
                return
            }

            document = result.document
            activeTableSelection = tableSelection(for: result.selection)
            pendingNativeEdits = []
            refreshProjection(selectedRanges: [projectionRange(for: result.selection) ?? nativeSelection])
            publishDocumentChange()

            let after = Snapshot(
                document: document,
                selectedRanges: bridge.markdownSelectedRanges,
                typingAttributes: bridge.markdownTypingAttributes,
                tableSelection: activeTableSelection
            )
            registerUndo(from: after, to: before)
        }

        /// Whether a link command at a collapsed caret changes the link around it,
        /// rather than only the attributes of subsequent typing.
        private func editsLinkAtCaret(_ command: MarkdownEditorCommand, caret: NSRange) -> Bool {
            switch command {
                case .setLink,
                     .removeLink:
                    guard let selection = logicalSelection(for: caret) else {
                        return false
                    }
                    return MarkdownEditingEngine.apply(command, to: document, selection: selection).document != document
                default:
                    return false
            }
        }

        /// Whether the outer text view's keyboard shortcuts apply: it accepts edits and owns
        /// keyboard focus, no table cell is active and no IME composition is in progress.
        var acceptsEditorShortcuts: Bool {
            guard isEditable, let bridge else {
                return false
            }
            return bridge.markdownIsFirstResponder && activeTableSelection == nil
                && !needsCompositionFlush && !bridge.markdownHasMarkedText
        }

        /// Whether the selection starts in a list item, where Tab and Shift-Tab indent and outdent.
        var selectionIsInListItem: Bool {
            guard let range = bridge?.markdownSelectedRanges.first,
                  let unit = projection.index.unit(atProjectionUTF16Offset: range.location) else {
                return false
            }
            return unit.path.components.contains {
                if case .listItem = $0 {
                    return true
                }
                return false
            }
        }

        /// Replaces the selection in a paragraph with a hard line break as one undo step.
        ///
        /// Returns false outside paragraphs, where a hard break has no Markdown form.
        @discardableResult func insertHardLineBreak() -> Bool {
            guard isEditable, let bridge, activeTableSelection == nil,
                  !needsCompositionFlush, !bridge.markdownHasMarkedText,
                  let range = bridge.markdownSelectedRanges.first,
                  let unit = projection.index.unit(atProjectionUTF16Offset: range.location),
                  NSMaxRange(range) < unit.projectionRange.upperBound,
                  case .paragraph? = leafBlock(at: unit.path),
                  let logical = logicalPath(for: unit.path) else {
                return false
            }
            let contentRange = NSRange(location: unit.projectionRange.location, length: unit.projectionRange.length - 1)
            let content = NSMutableAttributedString(attributedString: bridge.markdownTextStorage.attributedSubstring(from: contentRange))
            var attributes = bridge.markdownTypingAttributes
            attributes[.markdownEditorHardBreak] = true
            let localLocation = range.location - unit.projectionRange.location
            content.replaceCharacters(
                in: NSRange(location: localLocation, length: range.length),
                with: NSAttributedString(string: "\n", attributes: attributes)
            )
            guard let replacement = replacingBlock(
                at: unit.path,
                with: .paragraph(MarkdownAttributedInlineDecoder.decode(content))
            ) else {
                return false
            }
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: logical, utf16Offset: localLocation + 1))
            return true
        }

        /// Converts a paragraph when the user completes a Markdown block marker at its start.
        ///
        /// The conversion is one undo step whose undo restores the typed characters as
        /// text, so the user can keep a literal `# ` by undoing right away.
        func convertMarkdownShortcut(typing typed: String, at location: Int) -> Bool {
            guard let bridge, activeTableSelection == nil, !needsCompositionFlush, !bridge.markdownHasMarkedText,
                  let unit = projection.index.unit(atProjectionUTF16Offset: location),
                  location > unit.projectionRange.location,
                  location < unit.projectionRange.upperBound,
                  case .paragraph? = leafBlock(at: unit.path),
                  let logical = logicalPath(for: unit.path) else {
                return false
            }
            let storage = bridge.markdownTextStorage
            let start = unit.projectionRange.location
            let contentRange = NSRange(location: start, length: unit.projectionRange.length - 1)
            let marker = storage.attributedSubstring(from: NSRange(location: start, length: location - start))
            // Only an unstyled marker converts, so `**#**` or `` `-` `` stay text.
            guard let shortcut = MarkdownTypingShortcut(marker: marker.string, typed: typed),
                  MarkdownAttributedInlineDecoder.decode(marker) == [.text(marker.string)] else {
                return false
            }
            let rest = storage.attributedSubstring(from: NSRange(location: location, length: NSMaxRange(contentRange) - location))
            guard let stripped = replacingBlock(at: unit.path, with: .paragraph(MarkdownAttributedInlineDecoder.decode(rest))),
                  let result = MarkdownEditingEngine.apply(shortcut, toParagraphAt: logical, in: stripped) else {
                return false
            }
            // A code fence converts on Return, which is not part of the literal text.
            let literal = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: contentRange))
            var literalCaret = location
            if typed != "\n" {
                literal.insert(NSAttributedString(string: typed, attributes: bridge.markdownTypingAttributes), at: location - start)
                literalCaret += typed.utf16.count
            }
            guard let literalDocument = replacingBlock(
                at: unit.path,
                with: .paragraph(MarkdownAttributedInlineDecoder.decode(literal))
            ) else {
                return false
            }
            let before = Snapshot(
                document: literalDocument,
                selectedRanges: [NSRange(location: literalCaret, length: 0)],
                typingAttributes: bridge.markdownTypingAttributes,
                tableSelection: nil
            )
            document = result.document
            pendingNativeEdits = []
            refreshProjection(selectedRanges: [projectionRange(for: result.selection) ?? NSRange(location: start, length: 0)])
            publishDocumentChange()
            let after = Snapshot(
                document: document,
                selectedRanges: bridge.markdownSelectedRanges,
                typingAttributes: bridge.markdownTypingAttributes,
                tableSelection: activeTableSelection
            )
            registerUndo(from: after, to: before)
            return true
        }

        /// Toggles the task item containing a projected text position.
        ///
        /// Marker hit testing is platform-specific, but the semantic lookup and
        /// document mutation belong here so taps and clicks use normal undo and
        /// change publication.
        @discardableResult func toggleTask(atProjectionUTF16Offset offset: Int) -> Bool {
            guard isEditable, let bridge,
                  offset >= 0,
                  offset <= projection.index.projectionUTF16Length,
                  let selection = logicalSelection(for: NSRange(location: offset, length: 0)) else {
                return false
            }
            let result = MarkdownEditingEngine.apply(.toggleTask, to: document, selection: selection)
            guard result.document != document else {
                return false
            }

            let before = Snapshot(
                document: document,
                selectedRanges: bridge.markdownSelectedRanges,
                typingAttributes: bridge.markdownTypingAttributes,
                tableSelection: activeTableSelection
            )
            document = result.document
            pendingNativeEdits = []
            refreshProjection(selectedRanges: before.selectedRanges)
            publishDocumentChange()
            let after = Snapshot(
                document: document,
                selectedRanges: bridge.markdownSelectedRanges,
                typingAttributes: bridge.markdownTypingAttributes,
                tableSelection: activeTableSelection
            )
            registerUndo(from: after, to: before)
            return true
        }

        /// Returns the projected leaf range when the position belongs to a task item.
        func taskItemProjectionRange(containing offset: Int) -> NSRange? {
            guard offset >= 0,
                  offset <= projection.index.projectionUTF16Length,
                  let unit = projection.index.unit(atProjectionUTF16Offset: offset),
                  let selection = logicalSelection(for: NSRange(location: offset, length: 0)),
                  MarkdownEditingEngine.apply(.toggleTask, to: document, selection: selection).document != document else {
                return nil
            }
            return unit.projectionRange.nsRange
        }

        /// The visible text of the task item whose leaf starts at `offset`, which labels its checkbox.
        func taskCheckboxLabel(atProjectionUTF16Offset offset: Int) -> String {
            guard let bridge,
                  let range = projection.index.unit(atProjectionUTF16Offset: offset)?.projectionRange.nsRange,
                  NSMaxRange(range) <= bridge.markdownTextStorage.length else {
                return "Task"
            }
            let text = (bridge.markdownTextStorage.string as NSString).substring(with: range)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "Task" : text
        }

        /// Returns the projected range of the heading that a same-document link, such as
        /// `#hello-world`, points to, or `nil` for other links and unmatched fragments.
        func headingProjectionRange(forLinkDestination destination: String) -> NSRange? {
            guard destination.hasPrefix("#") else {
                return nil
            }
            let fragment = String(destination.dropFirst())
            let identifier = fragment.removingPercentEncoding ?? fragment
            var slugger = HeadingSlugger()
            for unit in projection.index.units {
                guard case .heading = unit.kind, case let .heading(_, content)? = leafBlock(at: unit.path) else {
                    continue
                }
                if slugger.identifier(for: HeadingSlugger.plainText(content)) == identifier {
                    return unit.projectionRange.nsRange
                }
            }
            return nil
        }

        /// Builds Markdown and plain-text clipboard representations for the selection.
        func clipboardPayload() -> MarkdownClipboardPayload? {
            guard let bridge, let range = bridge.markdownSelectedRanges.first,
                  range.length > 0,
                  NSMaxRange(range) <= bridge.markdownTextStorage.length else {
                return nil
            }
            let fragment = selectedDocument(in: range)
            let serialized = fragment.markdown
            let markdown = serialized.hasSuffix("\n") ? String(serialized.dropLast()) : serialized
            return MarkdownClipboardPayload(
                markdown: markdown,
                plainText: (bridge.markdownTextStorage.string as NSString).substring(with: range)
            )
        }

        /// Inserts a parsed Markdown inline fragment or literal plain text.
        ///
        /// A read-only session handles the paste by leaving its document unchanged.
        @discardableResult func paste(_ payload: MarkdownClipboardPayload) -> Bool {
            let wasPasting = isPasting
            isPasting = true
            defer { isPasting = wasPasting }
            guard isEditable else {
                return true
            }
            guard let bridge, let range = bridge.markdownSelectedRanges.first else {
                return false
            }
            // A paste at the start of a table or rule line goes before it, like typed text.
            if let unit = projection.index.unit(atProjectionUTF16Offset: range.location), isAtStartOfTableOrRule(range, unit) {
                let blocks = payload.markdown.map { MarkdownDocument(markdown: $0).blocks }
                    ?? payload.plainText.map { Self.plainTextBlocks(Self.normalizingLineEndings($0)) }
                    ?? []
                return blocks.isEmpty || insertBlocks(blocks, before: unit)
            }
            let insertion: NSAttributedString
            if let unit = projection.index.unit(atProjectionUTF16Offset: range.location), unit.kind == .codeBlock,
               NSMaxRange(range) < unit.projectionRange.upperBound,
               let text = payload.plainText ?? payload.markdown {
                // Code block content is plain text, so a paste inside one stays in it.
                insertion = attributedInsertion(Self.normalizingLineEndings(text))
            } else if let markdown = payload.markdown {
                let parsed = MarkdownDocument(markdown: markdown)
                if parsed.blocks.count != 1 || !isParagraph(parsed.blocks[0]) {
                    return pasteBlockFragment(parsed, replacing: range)
                }
                let projected = makeProjection(document: parsed).attributedString
                let length = max(0, projected.length - 1)
                insertion = projected.attributedSubstring(from: NSRange(location: 0, length: length))
            } else if let plainText = payload.plainText {
                let text = Self.normalizingLineEndings(plainText)
                if let paragraphs = plainTextParagraphs(text, at: range.location) {
                    return pasteBlockFragment(paragraphs, replacing: range)
                }
                insertion = NSAttributedString(
                    string: text,
                    attributes: bridge.markdownTypingAttributes.isEmpty
                        ? theme.bodyAttributes
                        : bridge.markdownTypingAttributes
                )
            } else {
                return false
            }
            let before = Snapshot(
                document: document,
                selectedRanges: bridge.markdownSelectedRanges,
                typingAttributes: bridge.markdownTypingAttributes,
                tableSelection: activeTableSelection
            )
            if let unit = projection.index.unit(atProjectionUTF16Offset: range.location),
               NSMaxRange(range) > unit.projectionRange.upperBound || range.location == projection.index.projectionUTF16Length {
                let effective = range.location == projection.index.projectionUTF16Length
                    ? NSRange(location: max(0, range.location - 1), length: range.length) : range
                return replaceProjectedRange(effective, with: insertion)
            }
            guard shouldReplaceCharacters(in: range, with: insertion.string) else {
                return true
            }
            bridge.replaceAttributedCharacters(
                in: range,
                with: insertion
            )
            bridge.markdownSelectedRanges = [
                NSRange(location: range.location + insertion.length, length: 0)
            ]
            storageDidChange()
            let after = Snapshot(
                document: document,
                selectedRanges: bridge.markdownSelectedRanges,
                typingAttributes: bridge.markdownTypingAttributes,
                tableSelection: activeTableSelection
            )
            if after.document != before.document {
                registerUndo(from: after, to: before)
            }
            return true
        }
    }

    private extension MarkdownEditingSession {
        /// Document and native selections captured for an undo operation.
        struct Snapshot {
            /// Structured state to restore.
            var document: MarkdownDocument
            /// Projection ranges to restore after rebuilding.
            var selectedRanges: [NSRange]
            /// Collapsed-caret semantic and visual typing state.
            var typingAttributes: [NSAttributedString.Key: Any]
            /// Nested cell focus to restore with the document projection.
            var tableSelection: ActiveTableSelection?

            init(
                document: MarkdownDocument,
                selectedRanges: [NSRange],
                typingAttributes: [NSAttributedString.Key: Any],
                tableSelection: ActiveTableSelection? = nil
            ) {
                self.document = document
                self.selectedRanges = selectedRanges
                self.typingAttributes = typingAttributes
                self.tableSelection = tableSelection
            }
        }

        /// Builds a full projection and wires object attachment changes back to this session.
        func makeProjection(document: MarkdownDocument) -> DocumentProjection {
            MarkdownProjectionBuilder().build(
                document: document,
                theme: theme,
                baseURL: baseURL,
                imageProvider: imageProvider,
                imageLoadingPolicy: imageLoadingPolicy,
                callbacks: projectionCallbacks
            )
        }

        /// Replaces all native text with a full projection, keeping unchanged tables' and images' attachments.
        func installFullProjection(selectedRanges: @autoclosure () -> [NSRange]) {
            let attachments = bridge.map { bridge in
                let text = bridge.markdownTextStorage
                return MarkdownProjectionBuilder.ReusableAttachments(in: text, range: NSRange(location: 0, length: text.length))
            }
            projection = MarkdownProjectionBuilder().build(
                document: document,
                theme: theme,
                baseURL: baseURL,
                imageProvider: imageProvider,
                imageLoadingPolicy: imageLoadingPolicy,
                callbacks: projectionCallbacks,
                reusing: attachments
            )
            installProjection(projection, selectedRanges: selectedRanges())
        }

        var projectionCallbacks: MarkdownProjectionBuilder.Callbacks {
            MarkdownProjectionBuilder.Callbacks(
                onTableChange: { [weak self] path, table in
                    self?.replaceTable(at: path, with: table)
                },
                tableSelection: { [weak self] path in
                    guard self?.activeTableSelection?.path == path else {
                        return nil
                    }
                    return self?.activeTableSelection?.cell
                },
                onTableSelectionChange: { [weak self] path, selection in
                    self?.tableSelectionDidChange(at: path, selection: selection)
                },
                onImageChange: { [weak self] path, metadata in
                    self?.replaceImage(at: path, with: metadata)
                }
            )
        }

        func configurationDidChange() {
            projectedTableCell = nil
            needsFullProjection = true
        }

        /// Brings native text and the index up to date after `document` changed.
        ///
        /// Only top-level blocks that changed, or whose text was typed natively, are
        /// rendered and replaced, leaving the remaining text and its layout in place.
        /// Configuration changes, compositions, and storage the index does not
        /// describe fall back to a full projection. Both produce identical text.
        func refreshProjection(
            selectedRanges: @autoclosure () -> [NSRange],
            rejecting edit: PendingNativeEdit? = nil
        ) {
            guard let bridge, !needsFullProjection, !needsCompositionFlush, !bridge.markdownHasMarkedText,
                  bridge.markdownTextStorage.length == projection.index.projectionUTF16Length + (edit?.projectionDelta ?? 0),
                  edit.map({ projection.index.unit(at: $0.path) != nil && $0.path.rootBlockIndex != nil }) ?? true else {
                installFullProjection(selectedRanges: selectedRanges())
                return
            }
            struct Replacement {
                var range: NSRange
                var text: NSAttributedString
                var blockDelta: Int
            }
            let editedBlock = edit?.path.rootBlockIndex
            // Index offsets after each replacement match the text after the previous one,
            // so replacements are recorded first and applied in the same order.
            var replacements: [Replacement] = []
            var blockDelta = 0
            var lengthDelta = 0
            let textStorage = bridge.markdownTextStorage
            for change in projection.changedBlocks(in: document, forcing: editedBlock) {
                let span = projection.index.blockSpan(
                    change.old.lowerBound + blockDelta ..< change.old.upperBound + blockDelta
                )
                var range = span.projection.nsRange
                if let edit, let editedBlock, change.old.contains(editedBlock) {
                    range.length += edit.projectionDelta
                }
                // Tables and images in the replaced text keep their attachments, grids and image requests.
                let attachments = MarkdownProjectionBuilder.ReusableAttachments(
                    in: textStorage,
                    range: NSRange(location: range.location - lengthDelta, length: range.length),
                    blockDelta: blockDelta
                )
                let fragment = MarkdownProjectionBuilder().build(
                    blocks: change.new,
                    of: document,
                    projectionOrigin: span.projection.location,
                    sourceOrigin: span.source.location,
                    theme: theme,
                    baseURL: baseURL,
                    imageProvider: imageProvider,
                    imageLoadingPolicy: imageLoadingPolicy,
                    callbacks: projectionCallbacks,
                    reusing: attachments
                )
                lengthDelta += fragment.attributedString.length - range.length
                let changeDelta = change.new.count - change.old.count
                replacements.append(Replacement(range: range, text: fragment.attributedString, blockDelta: changeDelta))
                projection.index.replaceBlocks(
                    span,
                    with: fragment.units,
                    projectionLength: fragment.projectionLength,
                    sourceLength: fragment.sourceLength,
                    blockDelta: changeDelta
                )
                blockDelta += changeDelta
            }
            let ranges = restoredRanges(selectedRanges(), in: projection)
            isUpdatingBridge = true
            blockDelta = 0
            for (offset, replacement) in replacements.enumerated() {
                bridge.replaceAttributedCharacters(in: replacement.range, with: replacement.text)
                // Rendered attachments already have their paths, so only kept text moves.
                blockDelta += replacement.blockDelta
                let keptStart = replacement.range.location + replacement.text.length
                let keptEnd = offset + 1 < replacements.count ? replacements[offset + 1].range.location : textStorage.length
                if blockDelta != 0 {
                    shiftAttachmentPaths(in: NSRange(location: keptStart, length: keptEnd - keptStart), by: blockDelta, in: textStorage)
                }
            }
            projection.didRenderChangedBlocks(of: document, in: textStorage)
            restoreTableSelections(in: textStorage)
            if !isEditable {
                updateTableEditability()
            }
            bridge.markdownSelectedRanges = ranges
            isUpdatingBridge = false
            if activeTableSelection == nil {
                selectionDidChange()
            }
        }

        /// Keeps callbacks of attachments after inserted or removed blocks pointing at their blocks.
        func shiftAttachmentPaths(in range: NSRange, by blockDelta: Int, in textStorage: NSTextStorage) {
            textStorage.enumerateAttribute(.attachment, in: range) { value, _, _ in
                let reference = (value as? MarkdownTableAttachment)?.pathReference
                    ?? (value as? MarkdownImageAttachment)?.pathReference
                if let reference {
                    reference.path = reference.path.shiftingRootBlock(by: blockDelta)
                }
            }
        }

        /// Gives kept tables the cell focus a full projection would give their new attachments.
        func restoreTableSelections(in textStorage: NSTextStorage) {
            let range = NSRange(location: 0, length: textStorage.length)
            textStorage.enumerateAttribute(.attachment, in: range) { value, _, _ in
                guard let attachment = value as? MarkdownTableAttachment,
                      let path = attachment.pathReference?.path else {
                    return
                }
                attachment.controller.restoreSelection(activeTableSelection?.path == path ? activeTableSelection?.cell : nil)
            }
        }

        /// Gives table cells the text view's editability. New table attachments start editable.
        func updateTableEditability() {
            guard let textStorage = bridge?.markdownTextStorage else {
                return
            }
            let isEditable = isEditable
            textStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: textStorage.length)) { value, _, _ in
                (value as? MarkdownTableAttachment)?.controller.isEditable = isEditable
            }
        }

        func tableSelectionDidChange(
            at path: EditorNodePath,
            selection: MarkdownTableCellSelection?
        ) {
            // Only the table holding the active selection can end it. Another one, such as a grid
            // that a projection dropped, can still report its cell losing focus.
            guard !isUpdatingBridge, selection != nil || activeTableSelection?.path == path else {
                return
            }
            activeTableSelection = selection.map { ActiveTableSelection(path: path, cell: $0) }
            if let step = tableCellUndoStep, step.path != path || step.position != selection?.position {
                tableCellUndoStep = nil
            }
            onCommandStateChange?()
            guard selection != nil, let bridge,
                  let unit = projection.index.unit(at: path) else {
                return
            }
            isUpdatingBridge = true
            bridge.markdownSelectedRanges = [
                NSRange(location: unit.projectionRange.location, length: 0)
            ]
            isUpdatingBridge = false
        }

        func logicalSelection(for active: ActiveTableSelection) -> MarkdownLogicalSelection? {
            guard let tablePath = logicalPath(for: active.path) else {
                return nil
            }
            let row = switch active.cell.position.section {
                case .header: 0
                case let .body(row): row + 1
            }
            return MarkdownLogicalSelection(
                path: .tableCell(table: tablePath, row: row, column: active.cell.position.column),
                utf16Offset: active.cell.range.location,
                utf16Length: active.cell.range.length
            )
        }

        func tableSelection(for logical: MarkdownLogicalSelection) -> ActiveTableSelection? {
            guard case let .tableCell(tablePath, row, column) = logical.path else {
                return nil
            }
            let section: MarkdownTableCellPosition.Section = row == 0 ? .header : .body(row: row - 1)
            return ActiveTableSelection(
                path: editorPath(for: tablePath),
                cell: MarkdownTableCellSelection(
                    position: MarkdownTableCellPosition(section: section, column: column),
                    range: NSRange(location: logical.utf16Offset, length: logical.utf16Length)
                )
            )
        }

        func validated(
            _ active: ActiveTableSelection?,
            in document: MarkdownDocument
        ) -> ActiveTableSelection? {
            guard let active,
                  case let .table(table)? = leafBlock(at: active.path, in: document) else {
                return nil
            }
            let hasCell = switch active.cell.position.section {
                case .header:
                    table.header.cells.indices.contains(active.cell.position.column)
                case let .body(row):
                    table.rows.indices.contains(row)
                        && table.rows[row].cells.indices.contains(active.cell.position.column)
            }
            return hasCell ? active : nil
        }

        func sameImageProvider(
            _ first: (any MarkdownEditorImageProvider)?,
            _ second: (any MarkdownEditorImageProvider)?
        ) -> Bool {
            switch (first, second) {
                case (nil, nil):
                    true
                case let (first?, second?):
                    first === second
                default:
                    false
            }
        }

        func replaceTable(at path: EditorNodePath, with table: MarkdownTable) {
            guard isEditable, let replacement = replacingBlock(at: path, with: .table(table)) else {
                return
            }
            var editedCell: MarkdownTableCellPosition?
            if case let .table(previous)? = blockAtPath(path),
               case let .cell(position) = MarkdownTablePresentationChange.difference(from: previous, to: table) {
                editedCell = position
            }
            applyTableReplacement(replacement, at: path, editedCell: editedCell)
        }

        func replaceImage(at path: EditorNodePath, with metadata: MarkdownImageMetadata) {
            guard case let .block(rootIndex)? = path.components.first,
                  document.blocks.indices.contains(rootIndex),
                  let block = replacingImage(
                      in: document.blocks[rootIndex],
                      components: Array(path.components.dropFirst()),
                      metadata: metadata
                  ) else {
                return
            }
            var replacement = document
            replacement.blocks[rootIndex] = block
            applyObjectReplacement(replacement)
        }

        func replacingBlock(at path: EditorNodePath, with replacement: MarkdownBlock) -> MarkdownDocument? {
            guard case let .block(rootIndex)? = path.components.first,
                  document.blocks.indices.contains(rootIndex) else {
                return nil
            }
            var updated = document
            let remaining = Array(path.components.dropFirst())
            if remaining.isEmpty {
                updated.blocks[rootIndex] = replacement
            } else {
                guard let root = replacingNestedLeaf(
                    in: updated.blocks[rootIndex],
                    components: remaining,
                    with: replacement
                ) else {
                    return nil
                }
                updated.blocks[rootIndex] = root
            }
            return updated
        }

        func applyObjectReplacement(_ replacement: MarkdownDocument) {
            guard replacement != document else {
                return
            }
            let ranges = bridge?.markdownSelectedRanges ?? []
            let before = Snapshot(
                document: document,
                selectedRanges: ranges,
                typingAttributes: bridge?.markdownTypingAttributes ?? [:],
                tableSelection: activeTableSelection
            )
            document = replacement
            pendingNativeEdits = []
            refreshProjection(selectedRanges: ranges)
            publishDocumentChange()
            let after = Snapshot(
                document: document,
                selectedRanges: bridge?.markdownSelectedRanges ?? ranges,
                typingAttributes: bridge?.markdownTypingAttributes ?? [:],
                tableSelection: activeTableSelection
            )
            registerUndo(from: after, to: before)
        }

        /// Applies a table change reported by its controller. Consecutive edits of
        /// one cell share an undo step.
        func applyTableReplacement(_ replacement: MarkdownDocument, at path: EditorNodePath, editedCell: MarkdownTableCellPosition?) {
            guard replacement != document else {
                return
            }
            let ranges = bridge?.markdownSelectedRanges ?? []
            let before = Snapshot(
                document: document,
                selectedRanges: ranges,
                typingAttributes: bridge?.markdownTypingAttributes ?? [:],
                tableSelection: activeTableSelection
            )
            document = replacement
            pendingNativeEdits = []
            if !projection.reconcileTable(at: path, document: replacement) {
                refreshProjection(selectedRanges: ranges)
            }
            publishDocumentChange()
            let after = Snapshot(
                document: document,
                selectedRanges: bridge?.markdownSelectedRanges ?? ranges,
                typingAttributes: bridge?.markdownTypingAttributes ?? [:],
                tableSelection: activeTableSelection
            )
            if let editedCell, let step = tableCellUndoStep, step.path == path, step.position == editedCell {
                step.current = after
                return
            }
            guard let editedCell else {
                registerUndo(from: after, to: before)
                return
            }
            let step = TableCellUndoStep(path: path, position: editedCell, current: after)
            registerUndo(to: before) { step.current }
            tableCellUndoStep = step
        }

        func reconcileRichStorageChange() {
            guard let bridge else {
                return
            }

            var edits = pendingNativeEdits
            pendingNativeEdits = []
            let undoEditLocation = nativeUndoEditLocation
            nativeUndoEditLocation = nil
            if needsCompositionFlush {
                needsCompositionFlush = false
                // The index is unchanged since the composition began, so the storage
                // length holds the committed text's total length change.
                if edits.count == 1 {
                    edits[0].projectionDelta = bridge.markdownTextStorage.length - projection.index.projectionUTF16Length
                }
            }
            if !edits.isEmpty {
                let groupStart = document
                for edit in edits {
                    guard reconcileRichEdit(edit, bridge: bridge, isOnlyEdit: edits.count == 1) else {
                        // The rejected edit rebuilt the text, so the rest of its group has no valid
                        // offsets left. Reject the whole group instead of applying it partially.
                        if document != groupStart {
                            document = groupStart
                            installFullProjection(selectedRanges: bridge.markdownSelectedRanges)
                            publishDocumentChange()
                        }
                        break
                    }
                }
                selectionDidChange()
                return
            }
            let selectedOffset = undoEditLocation ?? bridge.markdownSelectedRanges.first?.location ?? 0
            let lookupOffset = min(
                max(0, selectedOffset),
                projection.index.projectionUTF16Length
            )
            guard let path = projection.index.unit(atProjectionUTF16Offset: lookupOffset)?.path,
                  let oldUnit = projection.index.unit(at: path) else {
                rebuildAfterUnsafeNativeEdit(selectedRanges: bridge.markdownSelectedRanges)
                return
            }

            let totalDelta = bridge.markdownTextStorage.length - projection.index.projectionUTF16Length
            let unitLength = oldUnit.projectionRange.length + totalDelta
            guard unitLength > 0 else {
                rebuildAfterUnsafeNativeEdit(selectedRanges: bridge.markdownSelectedRanges)
                return
            }
            let contentRange = NSRange(
                location: oldUnit.projectionRange.location,
                length: unitLength - 1
            )
            guard NSMaxRange(contentRange) <= bridge.markdownTextStorage.length else {
                rebuildAfterUnsafeNativeEdit(selectedRanges: bridge.markdownSelectedRanges)
                return
            }

            let attributedContent = bridge.markdownTextStorage.attributedSubstring(from: contentRange)
            guard let currentBlock = leafBlock(at: path),
                  let replacementBlock = replacingRichContent(in: currentBlock, with: attributedContent),
                  let replacement = replacingBlock(at: path, with: replacementBlock) else {
                rebuildAfterUnsafeNativeEdit(selectedRanges: bridge.markdownSelectedRanges)
                return
            }

            guard projection.reconcileRichLeaf(
                at: path,
                textStorage: bridge.markdownTextStorage,
                projectionLength: unitLength,
                kind: projectionKind(at: path, in: replacement)
            ) else {
                document = replacement
                rebuildAfterUnsafeNativeEdit(selectedRanges: bridge.markdownSelectedRanges)
                publishDocumentChange()
                return
            }

            if replacement != document {
                document = replacement
                publishDocumentChange()
            }
            selectionDidChange()
        }

        /// Reconciles one native edit, returning false when it was rejected and the text rebuilt.
        @discardableResult func reconcileRichEdit(_ edit: PendingNativeEdit, bridge: any TextViewBridge, isOnlyEdit: Bool) -> Bool {
            guard let oldUnit = projection.index.unit(at: edit.path) else {
                rebuildAfterUnsafeNativeEdit(selectedRanges: bridge.markdownSelectedRanges)
                return false
            }
            let unitLength = oldUnit.projectionRange.length + edit.projectionDelta
            let contentRange = NSRange(
                location: oldUnit.projectionRange.location,
                length: max(0, unitLength - 1)
            )
            guard unitLength > 0,
                  NSMaxRange(contentRange) <= bridge.markdownTextStorage.length,
                  let currentBlock = leafBlock(at: edit.path) else {
                rebuildAfterUnsafeNativeEdit(selectedRanges: bridge.markdownSelectedRanges, rejecting: isOnlyEdit ? edit : nil)
                return false
            }
            let attributedContent = bridge.markdownTextStorage.attributedSubstring(from: contentRange)
            guard let replacementBlock = replacingRichContent(in: currentBlock, with: attributedContent),
                  let replacement = replacingBlock(at: edit.path, with: replacementBlock),
                  projection.reconcileRichLeaf(
                      at: edit.path,
                      textStorage: bridge.markdownTextStorage,
                      projectionLength: unitLength,
                      kind: projectionKind(at: edit.path, in: replacement)
                  ) else {
                rebuildAfterUnsafeNativeEdit(selectedRanges: bridge.markdownSelectedRanges, rejecting: isOnlyEdit ? edit : nil)
                return false
            }
            if replacement != document {
                document = replacement
                publishDocumentChange()
            }
            return true
        }

        func replacingRichContent(
            in block: MarkdownBlock,
            with attributedContent: NSAttributedString
        ) -> MarkdownBlock? {
            switch block {
                case .paragraph:
                    .paragraph(MarkdownAttributedInlineDecoder.decode(attributedContent))
                case let .heading(level, _):
                    .heading(level: level, content: MarkdownAttributedInlineDecoder.decode(attributedContent))
                case let .codeBlock(info, _):
                    .codeBlock(info: info, content: attributedContent.string)
                case .html:
                    .html(attributedContent.string)
                case .blockquote,
                     .list,
                     .table,
                     .thematicBreak:
                    nil
            }
        }

        /// Replaces native text that the session could not map back to the document.
        ///
        /// A rejected edit that TextKit applied inside one known leaf only needs that
        /// leaf's block rendered again. Edits located by guessing rebuild everything.
        func rebuildAfterUnsafeNativeEdit(selectedRanges: [NSRange], rejecting edit: PendingNativeEdit? = nil) {
            guard let edit else {
                installFullProjection(selectedRanges: selectedRanges)
                return
            }
            refreshProjection(selectedRanges: selectedRanges, rejecting: edit)
        }

        func typingAttributes(
            at offset: Int,
            in textStorage: NSTextStorage
        ) -> [NSAttributedString.Key: Any] {
            guard textStorage.length > 0 else {
                return theme.bodyAttributes
            }
            let clampedOffset = min(max(0, offset), textStorage.length)
            let unitStart = projection.index.unit(atProjectionUTF16Offset: clampedOffset)?.projectionRange.location
            let index = if clampedOffset > 0, clampedOffset != unitStart {
                clampedOffset - 1
            } else {
                min(clampedOffset, textStorage.length - 1)
            }
            var attributes = textStorage.attributes(at: index, effectiveRange: nil)
            attributes.removeValue(forKey: .attachment)
            attributes.removeValue(forKey: .markdownEditorNodeID)
            attributes.removeValue(forKey: .markdownEditorObjectKind)
            if index < clampedOffset {
                removeSemanticsEnding(at: clampedOffset, from: &attributes, in: textStorage)
            }
            return attributes
        }

        /// Text typed right after a link or inline HTML is plain text, while other
        /// inline styles carry over. Typing strictly inside the run still extends it.
        func removeSemanticsEnding(
            at offset: Int,
            from attributes: inout [NSAttributedString.Key: Any],
            in textStorage: NSTextStorage
        ) {
            let next = offset < textStorage.length ? textStorage.attributes(at: offset, effectiveRange: nil) : [:]
            if let destination = attributes[.markdownEditorLinkDestination] as? String,
               next[.markdownEditorLinkDestination] as? String != destination {
                attributes.removeValue(forKey: .markdownEditorLinkDestination)
                attributes.removeValue(forKey: .markdownEditorLinkTitle)
                attributes.removeValue(forKey: .link)
                let base = if (attributes[.markdownEditorCode] as? NSNumber)?.boolValue == true {
                    theme.codeAttributes
                } else if case let .heading(level)? = projection.index.unit(atProjectionUTF16Offset: offset - 1)?.kind {
                    theme.headingAttributes[level] ?? theme.bodyAttributes
                } else {
                    theme.bodyAttributes
                }
                attributes[.foregroundColor] = base[.foregroundColor]
            }
            if (attributes[.markdownEditorInlineHTML] as? NSNumber)?.boolValue == true,
               (next[.markdownEditorInlineHTML] as? NSNumber)?.boolValue != true {
                attributes.removeValue(forKey: .markdownEditorInlineHTML)
            }
        }

        func updateTypingAttributes(
            for command: MarkdownEditorCommand,
            bridge: any TextViewBridge
        ) -> Bool {
            var attributes = bridge.markdownTypingAttributes
            switch command {
                case let .toggleInline(style):
                    let key: NSAttributedString.Key = switch style {
                        case .strong: .markdownEditorStrong
                        case .emphasis: .markdownEditorEmphasis
                        case .strikethrough: .markdownEditorStrikethrough
                        case .code: .markdownEditorCode
                    }
                    let wasEnabled = (attributes[key] as? NSNumber)?.boolValue == true
                        || (attributes[key] as? Bool) == true
                    if wasEnabled {
                        attributes.removeValue(forKey: key)
                    } else {
                        if style == .code {
                            removeNonCodeInlineSemantics(from: &attributes)
                            attributes.merge(theme.codeAttributes) { _, replacement in replacement }
                        }
                        attributes[key] = true
                    }
                    applyVisualTypingStyle(
                        style,
                        enabled: !wasEnabled,
                        to: &attributes,
                        bridge: bridge
                    )
                case let .setLink(destination, title):
                    attributes[.markdownEditorLinkDestination] = destination
                    attributes[.link] = destination
                    if let title {
                        attributes[.markdownEditorLinkTitle] = title
                    } else {
                        attributes.removeValue(forKey: .markdownEditorLinkTitle)
                    }
                    attributes.merge(theme.linkAttributes) { _, replacement in replacement }
                case .removeLink:
                    attributes.removeValue(forKey: .markdownEditorLinkDestination)
                    attributes.removeValue(forKey: .markdownEditorLinkTitle)
                    attributes.removeValue(forKey: .link)
                default:
                    return false
            }
            bridge.markdownTypingAttributes = attributes
            return true
        }

        func removeNonCodeInlineSemantics(
            from attributes: inout [NSAttributedString.Key: Any]
        ) {
            attributes.removeValue(forKey: .markdownEditorStrong)
            attributes.removeValue(forKey: .markdownEditorEmphasis)
            attributes.removeValue(forKey: .markdownEditorStrikethrough)
            attributes.removeValue(forKey: .markdownEditorLinkDestination)
            attributes.removeValue(forKey: .markdownEditorLinkTitle)
            attributes.removeValue(forKey: .link)
        }

        func applyVisualTypingStyle(
            _ style: MarkdownInlineStyle,
            enabled: Bool,
            to attributes: inout [NSAttributedString.Key: Any],
            bridge: any TextViewBridge
        ) {
            switch style {
                case .strikethrough:
                    if enabled || (attributes[.markdownEditorTaskChecked] as? NSNumber)?.boolValue == true {
                        attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    } else {
                        attributes.removeValue(forKey: .strikethroughStyle)
                    }
                case .code:
                    if enabled {
                        attributes.merge(theme.codeAttributes) { _, replacement in replacement }
                    } else {
                        let offset = bridge.markdownSelectedRanges.first?.location ?? 0
                        let base = projection.index.unit(atProjectionUTF16Offset: offset).flatMap { unit in
                            if case let .heading(level) = unit.kind {
                                return theme.headingAttributes[level]
                            }
                            return theme.bodyAttributes
                        } ?? theme.bodyAttributes
                        attributes.merge(base) { _, replacement in replacement }
                    }
                case .strong,
                     .emphasis:
                    #if canImport(UIKit)
                        guard let font = attributes[.font] as? UIFont else {
                            return
                        }
                        var traits = font.fontDescriptor.symbolicTraits
                        let trait: UIFontDescriptor.SymbolicTraits = style == .strong ? .traitBold : .traitItalic
                        if enabled {
                            traits.insert(trait)
                        } else {
                            traits.remove(trait)
                        }
                        if let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
                            attributes[.font] = UIFont(descriptor: descriptor, size: font.pointSize)
                        }
                    #elseif canImport(AppKit)
                        guard let font = attributes[.font] as? NSFont else {
                            return
                        }
                        let trait: NSFontTraitMask = style == .strong ? .boldFontMask : .italicFontMask
                        attributes[.font] = enabled
                            ? NSFontManager.shared.convert(font, toHaveTrait: trait)
                            : NSFontManager.shared.convert(font, toNotHaveTrait: trait)
                    #endif
            }
        }

        func handleReturn(in unit: ProjectionUnit, replacing range: NSRange) -> Bool {
            let effectiveRange: NSRange = if range.length == 0,
                                             range.location == unit.projectionRange.upperBound {
                NSRange(location: range.location - 1, length: 0)
            } else {
                range
            }
            guard let bridge,
                  effectiveRange.location >= unit.projectionRange.location,
                  NSMaxRange(effectiveRange) <= unit.projectionRange.upperBound - 1 else {
                return false
            }
            let localRange = NSRange(
                location: effectiveRange.location - unit.projectionRange.location,
                length: effectiveRange.length
            )
            let contentLength = unit.projectionRange.length - 1
            let beforeRange = NSRange(location: unit.projectionRange.location, length: localRange.location)
            let afterRange = NSRange(
                location: NSMaxRange(effectiveRange),
                length: contentLength - NSMaxRange(localRange)
            )
            let before = MarkdownEditingEngine.trimmingTrailingBreaks(MarkdownAttributedInlineDecoder.decode(
                bridge.markdownTextStorage.attributedSubstring(from: beforeRange)
            ))
            let after = MarkdownAttributedInlineDecoder.decode(
                bridge.markdownTextStorage.attributedSubstring(from: afterRange)
            )

            if handleListReturn(path: unit.path, before: before, after: after) {
                return true
            }
            if handleBlockquoteReturn(path: unit.path, before: before, after: after) {
                return true
            }
            guard let current = leafBlock(at: unit.path), let logical = logicalPath(for: unit.path) else {
                return false
            }
            let first: MarkdownBlock
            switch current {
                case .paragraph: first = .paragraph(before)
                case let .heading(level, _): first = .heading(level: level, content: before)
                default: return false
            }
            let replacement = rewritingDocument([unit.path: [first, .paragraph(after)]])
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: siblingPath(logical, offset: 1)))
            return true
        }

        func handleListReturn(
            path: EditorNodePath,
            before: [MarkdownInline],
            after: [MarkdownInline]
        ) -> Bool {
            guard path.components.count >= 3,
                  case let .listItem(itemIndex) = path.components[path.components.count - 2],
                  case let .itemBlock(itemBlockIndex) = path.components.last,
                  itemBlockIndex == 0 else {
                return false
            }
            let listPath = EditorNodePath(Array(path.components.dropLast(2)))
            guard case var .list(list)? = blockAtPath(listPath), list.items.indices.contains(itemIndex),
                  let logicalList = logicalPath(for: listPath) else {
                return false
            }
            if before.isEmpty, after.isEmpty, list.items[itemIndex].blocks.count == 1 {
                if case .listItemBlock = logicalList {
                    let result = MarkdownEditingEngine.apply(.outdent, to: document, selection: MarkdownLogicalSelection(path: .listItemBlock(list: logicalList, item: itemIndex, block: 0)))
                    if result.document != document {
                        applyStructuralReplacement(result.document, selection: result.selection); return true
                    }
                }
                let precedingItems = Array(list.items[..<itemIndex])
                let followingItems = Array(list.items[(itemIndex + 1)...])
                var blocks: [MarkdownBlock] = []
                if !precedingItems.isEmpty {
                    var precedingList = list
                    precedingList.items = precedingItems
                    blocks.append(.list(precedingList))
                }
                let paragraphOffset = blocks.count
                blocks.append(.paragraph([]))
                if !followingItems.isEmpty {
                    var followingList = list
                    followingList.items = followingItems
                    if case let .ordered(start) = list.kind {
                        followingList.kind = .ordered(start: start + itemIndex + 1)
                    }
                    blocks.append(.list(followingList))
                }
                let replacement = rewritingDocument([listPath: blocks])
                applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: siblingPath(logicalList, offset: paragraphOffset)))
                return true
            }
            let remaining = Array(list.items[itemIndex].blocks.dropFirst())
            list.items[itemIndex].blocks = [.paragraph(before)]
            var taskState: MarkdownTaskState? = list.items[itemIndex].taskState == nil ? nil : .unchecked
            if before.isEmpty {
                // Return at the start adds an empty item above; the check stays with the text.
                swap(&taskState, &list.items[itemIndex].taskState)
            }
            list.items.insert(MarkdownListItem(taskState: taskState, blocks: [.paragraph(after)] + remaining), at: itemIndex + 1)
            guard let replacement = replacingBlock(at: listPath, with: .list(list)) else {
                return false
            }
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: .listItemBlock(list: logicalList, item: itemIndex + 1, block: 0)))
            return true
        }

        func siblingPath(_ path: MarkdownLogicalPath, offset: Int) -> MarkdownLogicalPath {
            switch path {
                case let .block(index): .block(index + offset)
                case let .blockquote(parent, child): .blockquote(parent: parent, child: child + offset)
                case let .listItemBlock(list, item, block): .listItemBlock(list: list, item: item, block: block + offset)
                case .tableCell: path
            }
        }

        func handleBlockquoteReturn(path: EditorNodePath, before: [MarkdownInline], after: [MarkdownInline]) -> Bool {
            guard case let .blockquoteBlock(childIndex)? = path.components.last else {
                return false
            }
            let quotePath = EditorNodePath(Array(path.components.dropLast()))
            guard case var .blockquote(children)? = blockAtPath(quotePath), children.indices.contains(childIndex),
                  let logicalQuote = logicalPath(for: quotePath) else {
                return false
            }
            let first: MarkdownBlock
            switch children[childIndex] {
                case .paragraph: first = .paragraph(before)
                case let .heading(level, _): first = .heading(level: level, content: before)
                default: return false
            }
            children.replaceSubrange(childIndex ... childIndex, with: [first, .paragraph(after)])
            guard let replacement = replacingBlock(at: quotePath, with: .blockquote(children)) else {
                return false
            }
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: .blockquote(parent: logicalQuote, child: childIndex + 1)))
            return true
        }

        func handleBackwardBoundaryDeletion(after unit: ProjectionUnit) -> Bool {
            guard let next = projection.index.unit(after: unit.path) else {
                return false
            }
            if handleTopLevelJoin(first: unit.path, second: next.path) {
                return true
            }
            if handleListToTopLevelJoin(first: unit.path, second: next.path) {
                return true
            }
            return handleListItemJoin(first: unit.path, second: next.path)
        }

        func handleTopLevelJoin(first: EditorNodePath, second: EditorNodePath) -> Bool {
            guard first.components.count == 1,
                  second.components.count == 1,
                  case let .block(firstIndex) = first.components[0],
                  case let .block(secondIndex) = second.components[0],
                  secondIndex == firstIndex + 1,
                  document.blocks.indices.contains(secondIndex),
                  let firstContent = inlineContent(of: document.blocks[firstIndex]),
                  let secondContent = inlineContent(of: document.blocks[secondIndex]) else {
                return false
            }
            let joined: MarkdownBlock = switch document.blocks[firstIndex] {
                case let .heading(level, _): .heading(level: level, content: firstContent + secondContent)
                default: .paragraph(firstContent + secondContent)
            }
            var replacement = document
            replacement.blocks.replaceSubrange(firstIndex ... secondIndex, with: [joined])
            applyStructuralReplacement(
                replacement,
                selection: MarkdownLogicalSelection(
                    path: .block(firstIndex),
                    utf16Offset: plainTextLength(firstContent)
                )
            )
            return true
        }

        func handleListToTopLevelJoin(first: EditorNodePath, second: EditorNodePath) -> Bool {
            guard first.components.count == 3,
                  second.components.count == 1,
                  case let .block(firstBlockIndex) = first.components[0],
                  case let .block(secondBlockIndex) = second.components[0],
                  secondBlockIndex == firstBlockIndex + 1,
                  case let .listItem(itemIndex) = first.components[1],
                  case let .itemBlock(itemBlockIndex) = first.components[2],
                  document.blocks.indices.contains(secondBlockIndex),
                  case var .list(list) = document.blocks[firstBlockIndex],
                  itemIndex == list.items.indices.last,
                  itemBlockIndex == list.items[itemIndex].blocks.indices.last,
                  let firstContent = inlineContent(of: list.items[itemIndex].blocks[itemBlockIndex]),
                  let secondContent = inlineContent(of: document.blocks[secondBlockIndex]) else {
                return false
            }
            let caretOffset = plainTextLength(firstContent)
            let joined: MarkdownBlock = switch list.items[itemIndex].blocks[itemBlockIndex] {
                case let .heading(level, _): .heading(level: level, content: firstContent + secondContent)
                default: .paragraph(firstContent + secondContent)
            }
            list.items[itemIndex].blocks[itemBlockIndex] = joined
            var replacement = document
            replacement.blocks[firstBlockIndex] = .list(list)
            replacement.blocks.remove(at: secondBlockIndex)
            applyStructuralReplacement(
                replacement,
                selection: MarkdownLogicalSelection(
                    path: .listItemBlock(
                        list: .block(firstBlockIndex),
                        item: itemIndex,
                        block: itemBlockIndex
                    ),
                    utf16Offset: caretOffset
                )
            )
            return true
        }

        func handleListItemJoin(first: EditorNodePath, second: EditorNodePath) -> Bool {
            guard first.components.count >= 3, second.components.count == first.components.count,
                  Array(first.components.dropLast(2)) == Array(second.components.dropLast(2)),
                  case let .listItem(firstItem) = first.components[first.components.count - 2],
                  case let .listItem(secondItem) = second.components[second.components.count - 2],
                  secondItem == firstItem + 1,
                  case .itemBlock(0) = first.components.last, case .itemBlock(0) = second.components.last else {
                return false
            }
            let listPath = EditorNodePath(Array(first.components.dropLast(2)))
            guard case var .list(list)? = blockAtPath(listPath), list.items.indices.contains(secondItem),
                  case let .paragraph(firstContent) = list.items[firstItem].blocks.first,
                  case let .paragraph(secondContent) = list.items[secondItem].blocks.first,
                  let logicalList = logicalPath(for: listPath) else {
                return false
            }
            list.items[firstItem].blocks[0] = .paragraph(firstContent + secondContent)
            list.items[firstItem].blocks.append(contentsOf: list.items[secondItem].blocks.dropFirst())
            list.items.remove(at: secondItem)
            guard let replacement = replacingBlock(at: listPath, with: .list(list)) else {
                return false
            }
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: .listItemBlock(list: logicalList, item: firstItem, block: 0), utf16Offset: plainTextLength(firstContent)))
            return true
        }

        func inlineContent(of block: MarkdownBlock) -> [MarkdownInline]? {
            switch block {
                case let .paragraph(content),
                     let .heading(_, content): content
                default: nil
            }
        }

        func plainTextLength(_ inlines: [MarkdownInline]) -> Int {
            inlines.reduce(into: 0) { length, inline in
                switch inline {
                    case let .text(value),
                         let .code(value),
                         let .html(value):
                        length += value.utf16.count
                    case .softBreak,
                         .lineBreak,
                         .image:
                        length += 1
                    case let .emphasis(children),
                         let .strong(children),
                         let .strikethrough(children),
                         let .link(_, _, children):
                        length += plainTextLength(children)
                }
            }
        }

        func applyStructuralReplacement(
            _ replacement: MarkdownDocument,
            selection: MarkdownLogicalSelection
        ) {
            applyStructuralReplacement(replacement) { [self] in
                projectionRange(for: selection) ?? NSRange(location: 0, length: 0)
            }
        }

        /// Applies a structural edit, resolving the selection against the refreshed projection.
        func applyStructuralReplacement(
            _ replacement: MarkdownDocument,
            selectedRange: () -> NSRange
        ) {
            guard let bridge else {
                return
            }
            let before = Snapshot(
                document: document,
                selectedRanges: bridge.markdownSelectedRanges,
                typingAttributes: bridge.markdownTypingAttributes,
                tableSelection: activeTableSelection
            )
            document = replacement
            pendingNativeEdits = []
            refreshProjection(selectedRanges: [selectedRange()])
            publishDocumentChange()
            let after = Snapshot(
                document: document,
                selectedRanges: bridge.markdownSelectedRanges,
                typingAttributes: bridge.markdownTypingAttributes,
                tableSelection: activeTableSelection
            )
            registerUndo(from: after, to: before)
        }

        /// Applies the atomic-block rule to an edit that starts in `unit` and ends within it.
        ///
        /// Tables, horizontal rules and HTML blocks are atomic: an edit removes the whole
        /// block or leaves it unchanged, and their text is never decoded as inline content.
        /// Only an edit strictly inside an HTML block's text changes it, as HTML text.
        /// Returns whether the edit was handled, so the platform must not apply it.
        func handleAtomicBlockEdit(in range: NSRange, with replacement: String, startingIn unit: ProjectionUnit) -> Bool {
            let contentEnd = unit.projectionRange.upperBound - 1
            // Text typed after an atomic block, or at the end of a document ending with one, starts a paragraph.
            if !replacement.isEmpty, startsParagraphAfter(range, unit) {
                return insertParagraph(replacement, after: unit)
            }
            // Text typed, or Return pressed, at the start of a table or rule line starts a paragraph before it.
            if !replacement.isEmpty, isAtStartOfTableOrRule(range, unit) {
                return insertBlocks([.paragraph(replacement == "\n" ? [] : [.text(replacement)])], before: unit)
            }
            // Deleting the line break next to an atomic block selects the block, so a second press removes it.
            if replacement.isEmpty, range.length == 1, range.location == contentEnd,
               let next = projection.index.unit(after: unit.path),
               unit.kind.isAtomic || next.kind.isAtomic, let bridge {
                let deletesForward = bridge.markdownSelectedRanges == [NSRange(location: range.location, length: 0)]
                let (toward, away) = deletesForward ? (next, unit) : (unit, next)
                let block = toward.kind.isAtomic ? toward : away
                bridge.markdownSelectedRanges = [
                    NSRange(location: block.projectionRange.location, length: block.projectionRange.length - 1)
                ]
                return true
            }
            guard unit.kind.isAtomic else {
                return false
            }
            if covers(range, unit) {
                replaceProjectedRange(range, with: attributedInsertion(replacement))
                return true
            }
            return unit.kind != .htmlBlock
        }

        /// Applies the code-block rule to an edit at a code block's edge.
        ///
        /// A code block is a text container: its content is plain text, and edits at its
        /// edges never change its kind. Deleting the line break between a code block and
        /// an empty paragraph or heading removes that block; with any other neighbour the
        /// caret moves across the edge. Return on an empty last line leaves the block and
        /// starts a paragraph after it. Returns whether the edit was handled.
        func handleCodeBlockEdgeEdit(in range: NSRange, with replacement: String, startingIn unit: ProjectionUnit) -> Bool {
            guard let bridge else {
                return false
            }
            let contentEnd = unit.projectionRange.upperBound - 1
            if replacement == "\n", range.length == 0, unit.kind == .codeBlock,
               range.location >= unit.projectionRange.location, range.location <= contentEnd,
               case let .codeBlock(info, content)? = leafBlock(at: unit.path) {
                let text = bridge.markdownTextStorage.string as NSString
                let before = text.substring(with: NSRange(
                    location: unit.projectionRange.location,
                    length: range.location - unit.projectionRange.location
                ))
                let after = text.substring(with: NSRange(location: range.location, length: contentEnd - range.location))
                guard before.hasSuffix("\n"), after.isEmpty || after == "\n" else {
                    return false
                }
                let kept = MarkdownBlock.codeBlock(info: info, content: content.isEmpty ? content : before)
                guard let logical = logicalPath(for: unit.path) else {
                    return false
                }
                applyStructuralReplacement(
                    rewritingDocument([unit.path: [kept, .paragraph([])]]),
                    selection: MarkdownLogicalSelection(path: siblingPath(logical, offset: 1))
                )
                return true
            }
            guard replacement.isEmpty, range.length == 1, range.location == contentEnd,
                  let next = projection.index.unit(after: unit.path),
                  unit.kind == .codeBlock || next.kind == .codeBlock else {
                return false
            }
            if let empty = [unit, next].first(where: { $0.kind != .codeBlock && $0.projectionRange.length == 1 }) {
                let caret = empty.path == unit.path ? unit.projectionRange.location : range.location
                applyStructuralReplacement(rewritingDocument([empty.path: []])) {
                    NSRange(location: caret, length: 0)
                }
                return true
            }
            let deletesForward = bridge.markdownSelectedRanges == [NSRange(location: range.location, length: 0)]
            bridge.markdownSelectedRanges = [NSRange(location: deletesForward ? NSMaxRange(range) : range.location, length: 0)]
            return true
        }

        /// Whether a range includes all of a leaf's content, so an edit replaces the leaf as a whole.
        func covers(_ range: NSRange, _ unit: ProjectionUnit) -> Bool {
            range.location <= unit.projectionRange.location
                && NSMaxRange(range) >= unit.projectionRange.upperBound - 1
        }

        /// Inserts a paragraph holding typed text, or an empty one for Return, after a leaf.
        func insertParagraph(_ insertion: String, after unit: ProjectionUnit) -> Bool {
            guard let block = leafBlock(at: unit.path), let logical = logicalPath(for: unit.path) else {
                return false
            }
            let content: [MarkdownInline] = insertion == "\n" ? [] : [.text(insertion)]
            applyStructuralReplacement(
                rewritingDocument([unit.path: [block, .paragraph(content)]]),
                selection: MarkdownLogicalSelection(
                    path: siblingPath(logical, offset: 1),
                    utf16Offset: plainTextLength(content)
                )
            )
            return true
        }

        /// Whether a range is a caret where typed text starts a paragraph after an atomic block: right
        /// after a table or rule, or at the end of a document ending with an atomic block.
        func startsParagraphAfter(_ range: NSRange, _ unit: ProjectionUnit) -> Bool {
            unit.kind.isAtomic && range.length == 0
                && (range.location == projection.index.projectionUTF16Length
                    || (unit.kind != .htmlBlock && range.location == unit.projectionRange.upperBound - 1))
        }

        /// Whether a range is a caret at the start of a table or rule line, where edits go before the block.
        func isAtStartOfTableOrRule(_ range: NSRange, _ unit: ProjectionUnit) -> Bool {
            unit.kind.isAtomic && unit.kind != .htmlBlock && range.length == 0
                && range.location == unit.projectionRange.location
        }

        /// Inserts blocks before a table or rule, with the caret at the end of the last block's text,
        /// or at the start of the table or rule when the last block has no inline text.
        func insertBlocks(_ blocks: [MarkdownBlock], before unit: ProjectionUnit) -> Bool {
            guard let last = blocks.last, let block = leafBlock(at: unit.path), let logical = logicalPath(for: unit.path) else {
                return false
            }
            let selection = if let content = inlineContent(of: last) {
                MarkdownLogicalSelection(path: siblingPath(logical, offset: blocks.count - 1), utf16Offset: plainTextLength(content))
            } else {
                MarkdownLogicalSelection(path: siblingPath(logical, offset: blocks.count))
            }
            applyStructuralReplacement(rewritingDocument([unit.path: blocks + [block]]), selection: selection)
            return true
        }

        /// Treats every platform line and paragraph separator as a newline, so none reaches the document.
        static func normalizingLineEndings(_ text: String) -> String {
            text.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{2029}", with: "\n")
        }

        /// Paragraphs of plain text separated by blank lines, or nil when the text is
        /// one paragraph or is pasted into a code or HTML block, which keep raw text.
        ///
        /// Soft breaks would keep a blank line only until the document is saved and
        /// parsed again, where it separates two paragraphs. A blank line at the start or
        /// end of the text is a boundary too, so it adds an empty paragraph there that the
        /// text before or after the paste fills.
        func plainTextParagraphs(_ text: String, at location: Int) -> MarkdownDocument? {
            switch projection.index.unit(atProjectionUTF16Offset: location)?.kind {
                case .codeBlock,
                     .htmlBlock:
                    return nil
                default:
                    break
            }
            var paragraphs = Self.plainTextBlocks(text)
            let lines = text.components(separatedBy: "\n")
            let isBlank = { (line: String) in line.trimmingCharacters(in: .whitespaces).isEmpty }
            // The text before the first newline and after the last joins the text around
            // the caret, so a blank line needs a newline on each side: `foo\n` has none.
            let leadingLines = lines.firstIndex { !isBlank($0) } ?? lines.count - 1
            let trailingLines = lines.count - 1 - (lines.lastIndex { !isBlank($0) } ?? 0)
            if leadingLines >= 2 {
                paragraphs.insert(.paragraph([]), at: 0)
            }
            if trailingLines >= 2 {
                paragraphs.append(.paragraph([]))
            }
            guard paragraphs.count > 1 else {
                return nil
            }
            return MarkdownDocument(blocks: paragraphs)
        }

        /// Paragraphs of plain text separated by blank lines, with soft breaks between the lines of each.
        static func plainTextBlocks(_ text: String) -> [MarkdownBlock] {
            var paragraphs: [[String]] = [[]]
            for line in text.components(separatedBy: "\n") {
                if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    paragraphs[paragraphs.count - 1].append(line)
                } else if !paragraphs[paragraphs.count - 1].isEmpty {
                    paragraphs.append([])
                }
            }
            paragraphs.removeAll { $0.isEmpty }
            return paragraphs.map { lines in
                .paragraph(Array(lines.map { [MarkdownInline.text($0)] }.joined(separator: [.softBreak])))
            }
        }

        func pasteBlockFragment(_ fragment: MarkdownDocument, replacing range: NSRange) -> Bool {
            let units = replacementUnits(in: range)
            guard let bridge, !fragment.blocks.isEmpty, let first = units.first, let last = units.last,
                  let logical = logicalPath(for: first.path) else {
                return false
            }
            let firstStart = first.projectionRange.location
            let firstEnd = max(firstStart, first.projectionRange.upperBound - 1)
            let lastEnd = max(last.projectionRange.location, last.projectionRange.upperBound - 1)
            let beforeEnd = min(max(range.location, firstStart), firstEnd)
            let afterStart = min(max(NSMaxRange(range), last.projectionRange.location), lastEnd)
            let before = MarkdownAttributedInlineDecoder.decode(bridge.markdownTextStorage.attributedSubstring(from: NSRange(location: firstStart, length: beforeEnd - firstStart)))
            let after = MarkdownAttributedInlineDecoder.decode(bridge.markdownTextStorage.attributedSubstring(from: NSRange(location: afterStart, length: lastEnd - afterStart)))
            var blocks = fragment.blocks
            if !before.isEmpty {
                if let content = inlineContent(of: blocks[0]) {
                    blocks[0] = replacingInlineContent(of: blocks[0], with: before + content)
                } else {
                    blocks.insert(.paragraph(before), at: 0)
                }
            }
            let insertedCaretOffset: Int
            if let content = inlineContent(of: blocks[blocks.count - 1]) {
                insertedCaretOffset = plainTextLength(content)
                blocks[blocks.count - 1] = replacingInlineContent(of: blocks[blocks.count - 1], with: content + after)
            } else {
                insertedCaretOffset = 0
                blocks.append(.paragraph(after))
            }
            var replacements = Dictionary(uniqueKeysWithValues: units.map { ($0.path, [MarkdownBlock]()) })
            replacements[first.path] = blocks
            applyStructuralReplacement(rewritingDocument(replacements), selection: MarkdownLogicalSelection(path: siblingPath(logical, offset: blocks.count - 1), utf16Offset: insertedCaretOffset))
            return true
        }

        func replacingInlineContent(
            of block: MarkdownBlock,
            with content: [MarkdownInline]
        ) -> MarkdownBlock {
            switch block {
                case .paragraph:
                    .paragraph(content)
                case let .heading(level, _):
                    .heading(level: level, content: content)
                default:
                    block
            }
        }

        func replacingNestedLeaf(
            in block: MarkdownBlock,
            components: [EditorNodePath.Component],
            with replacement: MarkdownBlock
        ) -> MarkdownBlock? {
            guard let first = components.first else {
                return replacement
            }
            switch first {
                case let .blockquoteBlock(child):
                    guard case var .blockquote(children) = block, children.indices.contains(child),
                          let nested = replacingNestedLeaf(
                              in: children[child],
                              components: Array(components.dropFirst()),
                              with: replacement
                          ) else {
                        return nil
                    }
                    children[child] = nested
                    return .blockquote(children)
                case let .listItem(item):
                    guard components.count >= 2, case let .itemBlock(blockIndex) = components[1],
                          case var .list(list) = block, list.items.indices.contains(item),
                          list.items[item].blocks.indices.contains(blockIndex),
                          let nested = replacingNestedLeaf(
                              in: list.items[item].blocks[blockIndex],
                              components: Array(components.dropFirst(2)),
                              with: replacement
                          ) else {
                        return nil
                    }
                    list.items[item].blocks[blockIndex] = nested
                    return .list(list)
                default:
                    return nil
            }
        }

        func replacingImage(
            in block: MarkdownBlock,
            components: [EditorNodePath.Component],
            metadata: MarkdownImageMetadata
        ) -> MarkdownBlock? {
            guard let first = components.first else {
                return nil
            }
            switch first {
                case let .blockquoteBlock(child):
                    guard case var .blockquote(children) = block,
                          children.indices.contains(child),
                          let updated = replacingImage(
                              in: children[child],
                              components: Array(components.dropFirst()),
                              metadata: metadata
                          ) else {
                        return nil
                    }
                    children[child] = updated
                    return .blockquote(children)
                case let .listItem(item):
                    guard components.count >= 2,
                          case let .itemBlock(blockIndex) = components[1],
                          case var .list(list) = block,
                          list.items.indices.contains(item),
                          list.items[item].blocks.indices.contains(blockIndex),
                          let updated = replacingImage(
                              in: list.items[item].blocks[blockIndex],
                              components: Array(components.dropFirst(2)),
                              metadata: metadata
                          ) else {
                        return nil
                    }
                    list.items[item].blocks[blockIndex] = updated
                    return .list(list)
                case let .inline(index):
                    switch block {
                        case let .paragraph(existingContent):
                            var content = existingContent
                            guard let updated = replacingImage(
                                in: content,
                                index: index,
                                components: Array(components.dropFirst()),
                                metadata: metadata
                            ) else {
                                return nil
                            }
                            content = updated
                            return .paragraph(content)
                        case let .heading(level, content):
                            guard let updated = replacingImage(
                                in: content,
                                index: index,
                                components: Array(components.dropFirst()),
                                metadata: metadata
                            ) else {
                                return nil
                            }
                            return .heading(level: level, content: updated)
                        default:
                            return nil
                    }
                default:
                    return nil
            }
        }

        func replacingImage(
            in inlines: [MarkdownInline],
            index: Int,
            components: [EditorNodePath.Component],
            metadata: MarkdownImageMetadata
        ) -> [MarkdownInline]? {
            guard inlines.indices.contains(index) else {
                return nil
            }
            var updated = inlines
            if components.isEmpty {
                guard case let .image(_, _, children) = updated[index] else {
                    return nil
                }
                updated[index] = .image(
                    source: metadata.source,
                    title: metadata.title,
                    children: MarkdownImageMetadata.altText(for: children) == metadata.altText ? children : [.text(metadata.altText)]
                )
                return updated
            }
            guard case let .inlineChild(childIndex) = components[0],
                  let replacement = replacingImage(
                      in: updated[index],
                      childIndex: childIndex,
                      components: Array(components.dropFirst()),
                      metadata: metadata
                  ) else {
                return nil
            }
            updated[index] = replacement
            return updated
        }

        func replacingImage(
            in inline: MarkdownInline,
            childIndex: Int,
            components: [EditorNodePath.Component],
            metadata: MarkdownImageMetadata
        ) -> MarkdownInline? {
            func replace(in children: [MarkdownInline]) -> [MarkdownInline]? {
                replacingImage(in: children, index: childIndex, components: components, metadata: metadata)
            }
            switch inline {
                case let .emphasis(children):
                    return replace(in: children).map(MarkdownInline.emphasis)
                case let .strong(children):
                    return replace(in: children).map(MarkdownInline.strong)
                case let .strikethrough(children):
                    return replace(in: children).map(MarkdownInline.strikethrough)
                case let .link(destination, title, children):
                    return replace(in: children).map {
                        .link(destination: destination, title: title, children: $0)
                    }
                default:
                    return nil
            }
        }

        func projectionKind(at path: EditorNodePath, in document: MarkdownDocument) -> ProjectionUnit.Kind? {
            guard let block = leafBlock(at: path, in: document) else {
                return nil
            }
            return switch block {
                case .paragraph: .paragraph
                case let .heading(level, _): .heading(level)
                case .codeBlock: .codeBlock
                case .html: .htmlBlock
                case .table: .table
                case .thematicBreak: .thematicBreak
                case .blockquote,
                     .list: nil
            }
        }

        func publishDocumentChange() {
            onCommandStateChange?()
            pendingLocalEchoes.append(LocalEcho(document: document))
            if pendingLocalEchoes.count > 32 {
                pendingLocalEchoes.removeFirst(pendingLocalEchoes.count - 32)
            }
            onDocumentChange(document)
        }

        func installProjection(_ projection: DocumentProjection, selectedRanges: [NSRange]) {
            guard let bridge else {
                return
            }
            needsFullProjection = false
            isUpdatingBridge = true
            bridge.replaceAttributedCharacters(
                in: NSRange(location: 0, length: bridge.markdownTextStorage.length),
                with: projection.attributedString
            )
            if !isEditable {
                updateTableEditability()
            }
            bridge.markdownSelectedRanges = restoredRanges(selectedRanges, in: projection)
            isUpdatingBridge = false
            if activeTableSelection == nil {
                selectionDidChange()
            }
        }

        func restoredRanges(_ ranges: [NSRange], in projection: DocumentProjection) -> [NSRange] {
            guard !ranges.isEmpty else {
                return [NSRange(location: 0, length: 0)]
            }
            return ranges.map { range in
                let location = min(max(0, range.location), projection.index.projectionUTF16Length)
                let length = min(max(0, range.length), projection.index.projectionUTF16Length - location)
                return NSRange(location: location, length: length)
            }
        }

        func leafBlock(at path: EditorNodePath) -> MarkdownBlock? {
            leafBlock(at: path, in: document)
        }

        func leafBlock(at path: EditorNodePath, in document: MarkdownDocument) -> MarkdownBlock? {
            guard case let .block(rootIndex)? = path.components.first,
                  document.blocks.indices.contains(rootIndex) else {
                return nil
            }
            var block = document.blocks[rootIndex]
            var index = 1
            while index < path.components.count {
                switch path.components[index] {
                    case let .blockquoteBlock(child):
                        guard case let .blockquote(children) = block, children.indices.contains(child) else {
                            return nil
                        }
                        block = children[child]
                        index += 1
                    case let .listItem(item):
                        guard case let .list(list) = block, list.items.indices.contains(item),
                              index + 1 < path.components.count,
                              case let .itemBlock(blockIndex) = path.components[index + 1],
                              list.items[item].blocks.indices.contains(blockIndex) else {
                            return nil
                        }
                        block = list.items[item].blocks[blockIndex]
                        index += 2
                    default:
                        return nil
                }
            }
            switch block {
                case .paragraph,
                     .heading,
                     .codeBlock,
                     .html,
                     .table,
                     .thematicBreak:
                    return block
                case .blockquote,
                     .list:
                    return nil
            }
        }

        func logicalSelection(for range: NSRange) -> MarkdownLogicalSelection? {
            guard let unit = projection.index.unit(atProjectionUTF16Offset: range.location),
                  let path = logicalPath(for: unit.path) else {
                return nil
            }
            let contentEnd = max(unit.projectionRange.location, unit.projectionRange.upperBound - 1)
            let relativeLocation = max(0, min(range.location, contentEnd) - unit.projectionRange.location)
            let relativeEnd = max(relativeLocation, min(NSMaxRange(range), contentEnd) - unit.projectionRange.location)
            return MarkdownLogicalSelection(
                path: path,
                utf16Offset: relativeLocation,
                utf16Length: relativeEnd - relativeLocation
            )
        }

        func logicalPath(for path: EditorNodePath) -> MarkdownLogicalPath? {
            guard case let .block(index)? = path.components.first else {
                return nil
            }
            var result = MarkdownLogicalPath.block(index)
            var componentIndex = 1
            while componentIndex < path.components.count {
                switch path.components[componentIndex] {
                    case let .blockquoteBlock(child):
                        result = .blockquote(parent: result, child: child)
                        componentIndex += 1
                    case let .listItem(item):
                        guard componentIndex + 1 < path.components.count,
                              case let .itemBlock(block) = path.components[componentIndex + 1] else {
                            return nil
                        }
                        result = .listItemBlock(list: result, item: item, block: block)
                        componentIndex += 2
                    default:
                        return nil
                }
            }
            return result
        }

        func projectionRange(for selection: MarkdownLogicalSelection) -> NSRange? {
            let projectedPath = switch selection.path {
                case let .tableCell(table, _, _): table
                default: selection.path
            }
            // Logical and editor paths convert one-to-one, so a direct lookup finds the same leaf.
            guard let unit = projection.index.unit(at: editorPath(for: projectedPath)) else {
                return nil
            }
            if case .tableCell = selection.path {
                return NSRange(location: unit.projectionRange.location, length: 0)
            }
            let location = min(unit.projectionRange.location + selection.utf16Offset, unit.projectionRange.upperBound)
            let length = min(selection.utf16Length, unit.projectionRange.upperBound - location)
            return NSRange(location: location, length: length)
        }

        func registerUndo(from current: Snapshot, to previous: Snapshot, using undoManager: UndoManager? = nil) {
            registerUndo(to: previous, using: undoManager) { current }
        }

        /// Registers an undo step that restores `previous`, with a redo step back to
        /// the state `current` returns when the undo runs. Ends an open table cell step.
        func registerUndo(to previous: Snapshot, using undoManager: UndoManager? = nil, from current: @escaping @MainActor () -> Snapshot) {
            tableCellUndoStep = nil
            guard let manager = undoManager ?? bridge?.undoManager else {
                return
            }
            manager.registerUndo(withTarget: self) { [weak manager] session in
                MainActor.assumeIsolated {
                    session.restore(previous, inverse: current(), undoManager: manager)
                }
            }
        }

        func restore(_ snapshot: Snapshot, inverse: Snapshot, undoManager: UndoManager?) {
            restoredSnapshotSinceUndoNotification = true
            document = snapshot.document
            activeTableSelection = validated(snapshot.tableSelection, in: snapshot.document)
            pendingNativeEdits = []
            refreshProjection(selectedRanges: snapshot.selectedRanges)
            needsCompositionFlush = false
            discardCompositionParagraph()
            bridge?.markdownTypingAttributes = snapshot.typingAttributes
            publishDocumentChange()
            registerUndo(from: snapshot, to: inverse, using: undoManager)
        }
    }
#endif
// Rebuilds attachment configuration after changing image resolution settings.

#if canImport(UIKit) || canImport(AppKit)
    @MainActor extension MarkdownEditingSession {
        func canPerform(_ command: MarkdownEditorCommand) -> Bool {
            guard isEditable, let bridge, let range = bridge.markdownSelectedRanges.first else {
                return false
            }
            if case .toggleInline = command {
                return activeTableSelection != nil || selectedUnits(in: range).contains { $0.kind != .table && $0.kind != .thematicBreak && $0.kind != .codeBlock && $0.kind != .htmlBlock }
            }
            if case .setLink = command {
                return canPerform(.toggleInline(.strong))
            }
            if case .removeLink = command, range.length == 0 {
                return isActive(command)
            }
            guard let selection = activeTableSelection.flatMap({ logicalSelection(for: $0) }) ?? logicalSelection(for: range) else {
                return false
            }
            switch command {
                case .convertBlock,
                     .convertList,
                     .insertImage,
                     .insertTable,
                     .insertThematicBreak:
                    return activeTableSelection == nil
                default:
                    return MarkdownEditingEngine.mayChange(command, selection: selection)
                        && MarkdownEditingEngine.apply(command, to: document, selection: selection).document != document
            }
        }

        /// The link at the selection, which the link dialog edits. A caret at a link's edge is outside it,
        /// and a selected range is in the link its first character is in.
        var linkAtSelection: MarkdownEditorLink? {
            guard let bridge else {
                return nil
            }
            let attributes = if let controller = activeTableController {
                controller.activeTypingAttributes
            } else if let range = bridge.markdownSelectedRanges.first, range.length > 0,
                      range.location < bridge.markdownTextStorage.length {
                bridge.markdownTextStorage.attributes(at: range.location, effectiveRange: nil)
            } else {
                bridge.markdownTypingAttributes
            }
            guard let destination = attributes[.markdownEditorLinkDestination] as? String else {
                return nil
            }
            return MarkdownEditorLink(destination: destination, title: attributes[.markdownEditorLinkTitle] as? String)
        }

        func isActive(_ command: MarkdownEditorCommand) -> Bool {
            guard let bridge, let range = bridge.markdownSelectedRanges.first else {
                return false
            }
            switch command {
                case let .toggleInline(style):
                    return inlineStyleIsActive(style, range: range)
                case .setLink,
                     .removeLink:
                    return (activeTableController?.activeTypingAttributes ?? bridge.markdownTypingAttributes)[.markdownEditorLinkDestination] != nil
                case .convertBlock(.heading),
                     .convertBlock(.blockquote),
                     .convertList:
                    let selections = logicalSelections(in: range)
                    return !selections.isEmpty && selections.allSatisfy {
                        MarkdownEditingEngine.styleIsActive(command, in: document, selection: $0)
                    }
                case let .convertBlock(style):
                    return blockStyleIsActive(style, range: range)
                case let .setTableColumnAlignment(alignment):
                    guard let active = activeTableSelection, let controller = activeTableController,
                          controller.table.alignments.indices.contains(active.cell.position.column) else {
                        return false
                    }
                    return controller.table.alignments[active.cell.position.column] == alignment
                default: return false
            }
        }
    }

    private extension MarkdownEditingSession {
        func blockStyleIsActive(_ style: MarkdownBlockStyle, range: NSRange) -> Bool {
            guard let unit = projection.index.unit(atProjectionUTF16Offset: range.location),
                  let block = leafBlock(at: unit.path) else {
                return false
            }
            switch (style, block) {
                case (.paragraph, .paragraph): return true
                case (.code, .codeBlock): return true
                default: return false
            }
        }

        /// The logical selection in each block a range touches, or at the caret.
        func logicalSelections(in range: NSRange) -> [MarkdownLogicalSelection] {
            guard range.length > 0 else {
                return logicalSelection(for: range).map { [$0] } ?? []
            }
            return selectedUnits(in: range).compactMap { unit in
                let start = max(range.location, unit.projectionRange.location)
                let end = min(NSMaxRange(range), unit.projectionRange.upperBound - 1)
                guard end >= start, let path = logicalPath(for: unit.path) else {
                    return nil
                }
                return MarkdownLogicalSelection(path: path, utf16Offset: start - unit.projectionRange.location, utf16Length: end - start)
            }
        }

        var activeTableController: MarkdownTableController? {
            guard let active = activeTableSelection,
                  let unit = projection.index.unit(at: active.path), let storage = bridge?.markdownTextStorage,
                  unit.projectionRange.location < storage.length else {
                return nil
            }
            return (storage.attribute(.attachment, at: unit.projectionRange.location, effectiveRange: nil) as? MarkdownTableAttachment)?.controller
        }

        func updateTableTypingAttributes(for command: MarkdownEditorCommand) -> Bool {
            guard let controller = activeTableController, let bridge else {
                return false
            }
            let saved = bridge.markdownTypingAttributes
            bridge.markdownTypingAttributes = controller.activeTypingAttributes
            let handled = updateTypingAttributes(for: command, bridge: bridge)
            if handled {
                controller.setTypingAttributes(bridge.markdownTypingAttributes)
            }
            bridge.markdownTypingAttributes = saved
            return handled
        }

        func inlineStyleIsActive(_ style: MarkdownInlineStyle, range: NSRange) -> Bool {
            let key: NSAttributedString.Key = switch style {
                case .strong: .markdownEditorStrong
                case .emphasis: .markdownEditorEmphasis
                case .strikethrough: .markdownEditorStrikethrough
                case .code: .markdownEditorCode
            }
            if let active = activeTableSelection, let controller = activeTableController {
                if active.cell.range.length == 0 {
                    return (controller.activeTypingAttributes[key] as? NSNumber)?.boolValue == true
                }
                let row: MarkdownTableRow
                switch active.cell.position.section {
                    case .header: row = controller.table.header
                    case let .body(index):
                        guard controller.table.rows.indices.contains(index) else {
                            return false
                        }
                        row = controller.table.rows[index]
                }
                guard row.cells.indices.contains(active.cell.position.column) else {
                    return false
                }
                return hasAttribute(key, in: projectedText(of: row.cells[active.cell.position.column].content), range: active.cell.range)
            }
            guard let bridge else {
                return false
            }
            if range.length == 0 {
                return (bridge.markdownTypingAttributes[key] as? NSNumber)?.boolValue == true
            }
            let units = selectedUnits(in: range)
            return !units.isEmpty && units.allSatisfy { unit in
                let content = NSRange(location: unit.projectionRange.location, length: max(0, unit.projectionRange.length - 1))
                let intersection = NSIntersectionRange(content, range)
                return intersection.length == 0 || hasAttribute(key, in: bridge.markdownTextStorage, range: intersection)
            }
        }

        /// Projects a table cell's content once for every style query against it.
        func projectedText(of content: [MarkdownInline]) -> NSAttributedString {
            if let projectedTableCell, projectedTableCell.content == content {
                return projectedTableCell.text
            }
            let text = makeProjection(document: MarkdownDocument(blocks: [.paragraph(content)])).attributedString
            projectedTableCell = ProjectedTableCell(content: content, text: text)
            return text
        }

        func hasAttribute(_ key: NSAttributedString.Key, in text: NSAttributedString, range: NSRange) -> Bool {
            guard range.length > 0, NSMaxRange(range) <= text.length else {
                return false
            }
            let string = text.string as NSString
            var enabled = true
            text.enumerateAttribute(key, in: range) { value, run, stop in
                // Whitespace-only runs do not count. Scan in place instead of copying each run.
                if (value as? NSNumber)?.boolValue != true,
                   string.rangeOfCharacter(from: Self.nonWhitespaceCharacters, range: run).location != NSNotFound {
                    enabled = false
                    stop.pointee = true
                }
            }
            return enabled
        }

        func selectedUnits(in range: NSRange) -> [ProjectionUnit] {
            if range.length == 0 {
                return projection.index.unit(atProjectionUTF16Offset: range.location).map { [$0] } ?? []
            }
            return projection.index.units(intersecting: ProjectionUTF16Range(range))
        }

        func replacementUnits(in range: NSRange) -> [ProjectionUnit] {
            var units = selectedUnits(in: range)
            if range.length > 0, let last = units.last, NSMaxRange(range) == last.projectionRange.upperBound,
               let next = projection.index.unit(atProjectionUTF16Offset: NSMaxRange(range)), next.path != last.path {
                units.append(next)
            }
            return units
        }

        func editorPath(for path: MarkdownLogicalPath) -> EditorNodePath {
            switch path {
                case let .block(index): EditorNodePath([.block(index)])
                case let .blockquote(parent, child): editorPath(for: parent).appending(.blockquoteBlock(child))
                case let .listItemBlock(list, item, block): editorPath(for: list).appending(.listItem(item)).appending(.itemBlock(block))
                case let .tableCell(table, _, _): editorPath(for: table)
            }
        }

        func blockAtPath(_ path: EditorNodePath) -> MarkdownBlock? {
            guard case let .block(index)? = path.components.first, document.blocks.indices.contains(index) else {
                return nil
            }
            var block = document.blocks[index]
            var offset = 1
            while offset < path.components.count {
                switch path.components[offset] {
                    case let .blockquoteBlock(child):
                        guard case let .blockquote(children) = block, children.indices.contains(child) else {
                            return nil
                        }
                        block = children[child]; offset += 1
                    case let .listItem(item):
                        guard case let .list(list) = block, list.items.indices.contains(item), offset + 1 < path.components.count,
                              case let .itemBlock(child) = path.components[offset + 1], list.items[item].blocks.indices.contains(child) else {
                            return nil
                        }
                        block = list.items[item].blocks[child]; offset += 2
                    default: return nil
                }
            }
            return block
        }

        func themesAreEqual(_ lhs: MarkdownEditorTheme, _ rhs: MarkdownEditorTheme) -> Bool {
            func same(_ a: [NSAttributedString.Key: Any], _ b: [NSAttributedString.Key: Any]) -> Bool {
                NSDictionary(dictionary: a).isEqual(to: b)
            }
            return lhs.adjustsFontForContentSizeCategory == rhs.adjustsFontForContentSizeCategory
                && same(lhs.bodyAttributes, rhs.bodyAttributes)
                && same(lhs.codeAttributes, rhs.codeAttributes)
                && same(lhs.sourceAttributes, rhs.sourceAttributes)
                && same(lhs.linkAttributes, rhs.linkAttributes)
                && same(lhs.objectPlaceholderAttributes, rhs.objectPlaceholderAttributes)
                && lhs.headingAttributes.count == rhs.headingAttributes.count
                && lhs.headingAttributes.allSatisfy { key, value in rhs.headingAttributes[key].map { same(value, $0) } ?? false }
        }

        func isParagraph(_ block: MarkdownBlock) -> Bool {
            if case .paragraph = block {
                return true
            }; return false
        }

        func attributedInsertion(_ string: String) -> NSAttributedString {
            NSAttributedString(string: string, attributes: bridge?.markdownTypingAttributes ?? theme.bodyAttributes)
        }

        /// Applies replacements to original structural paths, pruning only removed containers.
        func rewritingDocument(_ replacements: [EditorNodePath: [MarkdownBlock]]) -> MarkdownDocument {
            func visit(_ block: MarkdownBlock, at path: EditorNodePath) -> [MarkdownBlock] {
                if let replacement = replacements[path] {
                    return replacement
                }
                switch block {
                    case let .blockquote(children):
                        let updated = children.enumerated().flatMap { visit($0.element, at: path.appending(.blockquoteBlock($0.offset))) }
                        return updated.isEmpty ? [] : [.blockquote(updated)]
                    case var .list(list):
                        list.items = list.items.enumerated().compactMap { index, item in
                            var item = item
                            item.blocks = item.blocks.enumerated().flatMap { visit($0.element, at: path.appending(.listItem(index)).appending(.itemBlock($0.offset))) }
                            return item.blocks.isEmpty ? nil : item
                        }
                        return list.items.isEmpty ? [] : [.list(list)]
                    default: return [block]
                }
            }
            return Self.editableDocument(MarkdownDocument(blocks: document.blocks.enumerated().flatMap { visit($0.element, at: EditorNodePath([.block($0.offset)])) }))
        }

        func selectedDocument(in range: NSRange) -> MarkdownDocument {
            guard let bridge else {
                return MarkdownDocument()
            }
            func visit(_ block: MarkdownBlock, at path: EditorNodePath) -> MarkdownBlock? {
                switch block {
                    case let .blockquote(children):
                        let selected = children.enumerated().compactMap { visit($0.element, at: path.appending(.blockquoteBlock($0.offset))) }
                        return selected.isEmpty ? nil : .blockquote(selected)
                    case var .list(list):
                        var firstItem: Int?
                        list.items = list.items.enumerated().compactMap { index, item in
                            let selected = item.blocks.enumerated().compactMap { visit($0.element, at: path.appending(.listItem(index)).appending(.itemBlock($0.offset))) }
                            guard !selected.isEmpty else {
                                return nil
                            }
                            if firstItem == nil {
                                firstItem = index
                            }
                            return MarkdownListItem(taskState: item.taskState, blocks: selected)
                        }
                        if case let .ordered(start) = list.kind {
                            list.kind = .ordered(start: start + (firstItem ?? 0))
                        }
                        return list.items.isEmpty ? nil : .list(list)
                    default:
                        guard let unit = projection.index.unit(at: path), NSIntersectionRange(unit.projectionRange.nsRange, range).length > 0 else {
                            return nil
                        }
                        let contentRange = NSRange(location: unit.projectionRange.location, length: max(0, unit.projectionRange.length - 1))
                        let selected = NSIntersectionRange(contentRange, range)
                        if selected.length == contentRange.length {
                            return block
                        }
                        return replacingRichContent(in: block, with: bridge.markdownTextStorage.attributedSubstring(from: selected))
                }
            }
            return MarkdownDocument(blocks: document.blocks.enumerated().compactMap { visit($0.element, at: EditorNodePath([.block($0.offset)])) })
        }

        /// Replaces a projected selection without guessing a single leaf from the resulting caret.
        @discardableResult func replaceProjectedRange(_ range: NSRange, with insertion: NSAttributedString) -> Bool {
            // Atomic blocks the range covers are replaced; the others stay unchanged.
            let touchedUnits = replacementUnits(in: range)
            let units = touchedUnits.filter { !$0.kind.isAtomic || covers(range, $0) }
            if units.isEmpty, !touchedUnits.isEmpty {
                return true
            }
            guard let bridge, let first = units.first,
                  let last = units.last, let firstBlock = leafBlock(at: first.path) else {
                return false
            }
            let firstStart = first.projectionRange.location
            let firstEnd = max(firstStart, first.projectionRange.upperBound - 1)
            let lastStart = last.projectionRange.location
            let lastEnd = max(lastStart, last.projectionRange.upperBound - 1)
            let beforeEnd = min(max(range.location, firstStart), firstEnd)
            let afterStart = min(max(NSMaxRange(range), lastStart), lastEnd)
            let before = bridge.markdownTextStorage.attributedSubstring(from: NSRange(location: firstStart, length: beforeEnd - firstStart))
            let after = bridge.markdownTextStorage.attributedSubstring(from: NSRange(location: afterStart, length: lastEnd - afterStart))
            let joined = NSMutableAttributedString(attributedString: before)
            joined.append(insertion)
            joined.append(after)
            if first.path != last.path, first.kind == .codeBlock || last.kind == .codeBlock,
               let lastBlock = leafBlock(at: last.path), let logical = logicalPath(for: first.path) {
                // A code block's text never merges with a neighbouring block's text.
                let leading = NSMutableAttributedString(attributedString: before)
                leading.append(insertion)
                var blocks: [MarkdownBlock] = []
                if first.kind.isAtomic {
                    if leading.length > 0 {
                        blocks.append(.paragraph(MarkdownAttributedInlineDecoder.decode(leading)))
                    }
                } else if let block = replacingRichContent(in: firstBlock, with: leading) {
                    blocks.append(block)
                }
                if !last.kind.isAtomic, let block = replacingRichContent(in: lastBlock, with: after) {
                    blocks.append(block)
                }
                var replacements = Dictionary(uniqueKeysWithValues: units.map { ($0.path, [MarkdownBlock]()) })
                replacements[first.path] = blocks
                applyStructuralReplacement(
                    rewritingDocument(replacements),
                    selection: MarkdownLogicalSelection(path: logical, utf16Offset: leading.length)
                )
                return true
            }
            if insertion.string == "\n", first.kind != .codeBlock {
                let leading = MarkdownAttributedInlineDecoder.decode(before)
                let trailing = MarkdownAttributedInlineDecoder.decode(after)
                let firstReplacement = replacingInlineContent(of: firstBlock, with: leading)
                let leadingBlock = inlineContent(of: firstReplacement) == nil ? MarkdownBlock.paragraph(leading) : firstReplacement
                var replacements = Dictionary(uniqueKeysWithValues: units.map { ($0.path, [MarkdownBlock]()) })
                replacements[first.path] = [leadingBlock, .paragraph(trailing)]
                guard let logical = logicalPath(for: first.path) else {
                    return false
                }
                applyStructuralReplacement(rewritingDocument(replacements), selection: MarkdownLogicalSelection(path: siblingPath(logical, offset: 1)))
                return true
            }
            if joined.length == 0, first.kind.isAtomic, last.kind.isAtomic {
                // Deleting only atomic blocks removes them without leaving an empty paragraph.
                let caret = projection.index.unit(after: last.path) == nil
                    ? max(0, first.projectionRange.location - 1)
                    : first.projectionRange.location
                applyStructuralReplacement(rewritingDocument(Dictionary(uniqueKeysWithValues: units.map { ($0.path, []) }))) {
                    NSRange(location: caret, length: 0)
                }
                return true
            }
            let content = MarkdownAttributedInlineDecoder.decode(joined)
            let block: MarkdownBlock = switch firstBlock {
                case let .heading(level, _): .heading(level: level, content: content)
                case let .codeBlock(info, _) where first.path == last.path: .codeBlock(info: info, content: joined.string)
                default: .paragraph(content)
            }
            var replacements = Dictionary(uniqueKeysWithValues: units.map { ($0.path, [MarkdownBlock]()) })
            replacements[first.path] = [block]
            let replacement = rewritingDocument(replacements)
            guard let logical = logicalPath(for: first.path) else {
                return false
            }
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: logical, utf16Offset: before.length + insertion.length))
            return true
        }

        func performAcrossBlocks(_ command: MarkdownEditorCommand, selection: NSRange) -> Bool {
            let units = selectedUnits(in: selection)
            guard units.count > 1 else {
                return false
            }
            switch command {
                case .toggleInline,
                     .setLink,
                     .removeLink,
                     .convertBlock,
                     .convertList: break
                default: return false
            }
            guard let bridge else {
                return false
            }
            let before = Snapshot(document: document, selectedRanges: bridge.markdownSelectedRanges, typingAttributes: bridge.markdownTypingAttributes, tableSelection: activeTableSelection)
            var replacement = document
            if case let .convertList(style) = command, units.allSatisfy({ $0.path.components.count == 1 }),
               case let .block(firstIndex) = units[0].path.components[0], case let .block(lastIndex) = units[units.count - 1].path.components[0] {
                let items = replacement.blocks[firstIndex ... lastIndex].map { MarkdownListItem(taskState: style == .task ? .unchecked : nil, blocks: [$0]) }
                let kind: MarkdownListKind = if case let .ordered(start) = style {
                    .ordered(start: start)
                } else {
                    .unordered
                }
                replacement.blocks.replaceSubrange(firstIndex ... lastIndex, with: [.list(MarkdownList(kind: kind, isTight: true, items: items))])
            } else {
                let allStyled = if case let .toggleInline(style) = command {
                    inlineStyleIsActive(style, range: selection)
                } else {
                    logicalSelections(in: selection).allSatisfy { MarkdownEditingEngine.styleIsActive(command, in: document, selection: $0) }
                }
                for unit in units.reversed() {
                    let start = max(selection.location, unit.projectionRange.location)
                    let end = min(NSMaxRange(selection), unit.projectionRange.upperBound - 1)
                    guard end >= start, let path = logicalPath(for: unit.path) else {
                        continue
                    }
                    if case let .toggleInline(style) = command, !allStyled, inlineStyleIsActive(style, range: NSRange(location: start, length: end - start)) {
                        continue
                    }
                    let logical = MarkdownLogicalSelection(path: path, utf16Offset: start - unit.projectionRange.location, utf16Length: end - start)
                    // A mixed selection applies the style only where it is missing, instead of removing it elsewhere.
                    if !allStyled, MarkdownEditingEngine.styleIsActive(command, in: replacement, selection: logical) {
                        continue
                    }
                    replacement = MarkdownEditingEngine.apply(command, to: replacement, selection: logical).document
                }
            }
            guard replacement != document else {
                return true
            }
            document = replacement
            pendingNativeEdits = []
            refreshProjection(selectedRanges: before.selectedRanges)
            publishDocumentChange()
            registerUndo(from: Snapshot(document: document, selectedRanges: bridge.markdownSelectedRanges, typingAttributes: bridge.markdownTypingAttributes), to: before)
            return true
        }
    }

    private extension ProjectionUnit.Kind {
        /// Tables, horizontal rules and HTML blocks: an edit removes the whole block or leaves it unchanged.
        var isAtomic: Bool {
            switch self {
                case .table,
                     .thematicBreak,
                     .htmlBlock: true
                case .paragraph,
                     .heading,
                     .codeBlock: false
            }
        }
    }
#endif
