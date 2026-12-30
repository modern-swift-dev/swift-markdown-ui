import Foundation
internal import MarkdownUICore

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    private struct PendingNativeEdit {
        var path: EditorNodePath
        var unitRange: NSRange
        var projectionDelta: Int
    }

    /// A published edit that a binding may still echo back.
    struct LocalEcho {
        /// The state right after the edit.
        fileprivate var state: MarkdownEditingSession.Snapshot
        /// The document as a Markdown source binding reads it back, parsed on first use.
        fileprivate var sourceDocument: MarkdownDocument?
    }

    /// The projected rich text of one table cell's content.
    private struct ProjectedTableCell {
        var content: [MarkdownInline]
        var text: NSAttributedString
    }

    struct ActiveTableSelection: Equatable, Sendable {
        var path: EditorNodePath
        var cell: MarkdownTableCellSelection
    }

    /// An input method composition whose text TextKit can't put in place by itself, for example
    /// because it replaces a selection across blocks or starts a paragraph next to a table.
    private struct StructuralComposition {
        /// The state before the composition, which cancelling it or one Undo restores.
        var origin: MarkdownEditingSession.Snapshot
        /// The document with the composed text still empty.
        var started: MarkdownDocument
    }

    /// What becomes of an edit that the platform is about to make.
    enum EditResolution: Equatable {
        /// The platform makes the edit, and the session reconciles it afterwards.
        case native
        /// The session made the edit itself, leaving the caret after its text.
        case handled(caret: Int)
        /// The edit changes nothing, like one that covers only part of a table.
        case rejected
    }

    /// A native text edit that TextKit is about to apply, kept until it is reconciled.
    private struct NativeEdit {
        /// The state that undoing the edit restores.
        var origin: MarkdownEditingSession.Snapshot
        /// The text the edit replaces, or nil when it replaces several ranges.
        var range: NSRange?
        /// Whether the edit only removes text.
        var isDeletion = false
        /// The edited leaves, or none when the edit wasn't announced.
        var leaves: [PendingNativeEdit]
    }

    /// Edits that share one undo step, so one undo reverts a run of typing.
    private enum UndoRun: Equatable {
        /// Any edits of one table cell.
        case tableCell(EditorNodePath, MarkdownTableCellPosition)
        /// Typing, which text inserted at the offset continues.
        case insertion(at: Int)
        /// Deleting, which removing the text before or after the offset continues.
        case deletion(at: Int)
    }

    /// The undo step of the latest edit, which further edits of its run join.
    @MainActor private final class OpenUndoStep {
        var run: UndoRun
        /// The state after the latest edit, which redo restores.
        var current: MarkdownEditingSession.Snapshot
        /// The undo manager that has the step.
        private(set) weak var undoManager: UndoManager?

        init(run: UndoRun, current: MarkdownEditingSession.Snapshot, undoManager: UndoManager?) {
            self.run = run
            self.current = current
            self.undoManager = undoManager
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

        #if os(iOS) || os(visionOS)
            /// Text size of the native view, which scales themes that adjust for it.
            private(set) var contentSizeCategory = UIContentSizeCategory.large
        #endif

        /// Base URL used by URL-backed image attachments.
        private(set) var baseURL: URL? {
            didSet { configurationDidChange() }
        }

        /// Provider used by URL-backed image attachments.
        private(set) var imageProvider: any MarkdownEditorImageProvider? {
            didSet { configurationDidChange() }
        }

        /// Decides which resolved image URLs attachments may request. Policies can't be compared,
        /// so a change applies to attachments projected afterwards without a full rebuild.
        var imageLoadingPolicy: MarkdownEditorImageLoadingPolicy

        /// Platform adapter that owns TextKit storage and native selection.
        private(set) weak var bridge: any TextViewBridge?
        /// Delivers committed document changes to the owning text view.
        private let onDocumentChange: (MarkdownDocument) -> Void
        /// Suppresses delayed binding echoes of documents the session recently published.
        private var pendingLocalEchoes: [LocalEcho] = []
        /// The state before the edit that is being published, which taking it back restores.
        private var publishedOrigin: Snapshot?
        /// Prevents bridge callbacks from treating projection installation as user input.
        private(set) var isUpdatingBridge = false
        /// Defers parsing until an IME composition completes.
        private var needsCompositionFlush = false
        /// The current composition, when the session made room for its text.
        private var structuralComposition: StructuralComposition?
        /// Whether an edit only makes room for a composition, so it isn't published or undone by itself.
        private var isStartingComposition = false
        /// Native text was rendered with a previous configuration, so no block of it can be kept.
        private var needsFullProjection = false
        /// Native edit captured before TextKit mutates the attributed storage.
        private var pendingNativeEdit: NativeEdit?
        /// Nested table selection that currently owns keyboard focus.
        private(set) var activeTableSelection: ActiveTableSelection?
        /// The last table cell projected to read its inline styles, reused while its content is unchanged.
        private var projectedTableCell: ProjectedTableCell?
        /// The link set at the caret, until the caret moves away.
        private(set) var caretLink: CaretLink?
        /// The undo step that the next edit may join, ended by any other undo step, undo or redo of
        /// its undo manager. The manager owns it, so it also ends when the manager drops it.
        private weak var openUndoStep: OpenUndoStep?
        /// The undo managers that got steps of this session: on macOS, those of the windows the
        /// view was in, and on other platforms the editor's own.
        private let undoManagers = NSHashTable<UndoManager>.weakObjects()

        var onCommandStateChange: (() -> Void)?
        /// Whether typing a Markdown block marker at the start of a paragraph converts it.
        var convertsMarkdownShortcuts = false
        /// Whether the current edit comes from a paste, which never converts a Markdown block marker.
        var isPasting = false

        static let nonWhitespaceCharacters = CharacterSet.whitespacesAndNewlines.inverted

        var hasActiveTableSelection: Bool {
            activeTableSelection != nil
        }

        /// Whether the text view accepts edits. A read-only session keeps its document.
        var isEditable: Bool {
            bridge?.markdownIsEditable ?? true
        }

        static func editableDocument(_ document: MarkdownDocument) -> MarkdownDocument {
            document.blocks.isEmpty ? MarkdownDocument(blocks: [.paragraph([])]) : document
        }

        /// Creates a session with document state and projection configuration.
        init(
            document: MarkdownDocument,
            theme: MarkdownEditorTheme = .basic,
            baseURL: URL? = nil,
            imageProvider: any MarkdownEditorImageProvider? = nil,
            imageLoadingPolicy: MarkdownEditorImageLoadingPolicy = .allowAll,
            onDocumentChange: @escaping (MarkdownDocument) -> Void = { _ in }
        ) {
            self.document = Self.editableDocument(document)
            self.configuredTheme = theme
            #if os(iOS) || os(visionOS)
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

        /// Whether the platform makes an edit itself, which records it before TextKit mutates storage.
        func shouldReplaceCharacters(in range: NSRange, with replacement: String) -> Bool {
            guard resolveEdit(replacing: range, with: replacement) == .native else {
                return false
            }
            bridge?.prepareLayout(forReplacing: range)
            return true
        }

        /// The resolution of an edit that the session just made.
        var handledEdit: EditResolution {
            .handled(caret: bridge?.markdownSelectedRanges.first?.location ?? 0)
        }

        /// Records a native edit before TextKit mutates storage.
        ///
        /// Structural edits are intercepted here. Ordinary text edits proceed and
        /// are reconciled from the attributed leaf in `storageDidChange()`.
        private func resolveEdit(replacing range: NSRange, with replacement: String) -> EditResolution {
            guard !isUpdatingBridge else {
                return .native
            }
            guard isEditable else {
                return .rejected
            }
            // AppKit reports each marked-text step here, but the index is not updated
            // until the composition ends, so its units cannot locate structural edits.
            if needsCompositionFlush || bridge?.markdownHasMarkedText == true {
                recordComposition(in: range)
                return .native
            }
            // Pasted text brings its own formatting.
            if range.length > 0, !isPasting, replaceLines(in: range, with: replacement) {
                return handledEdit
            }
            guard let downstreamUnit = projection.index.unit(
                atProjectionUTF16Offset: min(range.location, projection.index.projectionUTF16Length)
            ) else {
                return .native
            }
            if convertsMarkdownShortcuts, !isPasting, range.length == 0,
               convertMarkdownShortcut(typing: replacement, at: range.location) {
                return handledEdit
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
                return replaceProjectedRange(range, with: attributedInsertion(replacement))
            }
            let atomicBlockEdit = resolveAtomicBlockEdit(in: range, with: replacement, startingIn: unit)
            guard atomicBlockEdit == .native else {
                return atomicBlockEdit
            }
            if handleCodeBlockEdgeEdit(in: range, with: replacement, startingIn: unit) {
                return handledEdit
            }
            if replacement == "\n", unit.kind != .codeBlock, handleReturn(in: unit, replacing: range) {
                return handledEdit
            }
            if changesListItemLines(in: range, with: replacement, unit: unit) {
                return replaceText(in: range, of: unit, with: attributedInsertion(replacement)) ? handledEdit : .native
            }
            if range.location == projection.index.projectionUTF16Length, range.length == 0 {
                let end = NSRange(location: max(0, range.location - 1), length: 0)
                return replaceProjectedRange(end, with: attributedInsertion(replacement))
            }
            if range.length > 0, NSMaxRange(range) == unit.projectionRange.upperBound {
                return replaceProjectedRange(range, with: attributedInsertion(replacement))
            }
            if !replacement.isEmpty {
                keepLink(typedOver: range)
            }
            pendingNativeEdit = NativeEdit(origin: currentSnapshot, range: range, isDeletion: replacement.isEmpty, leaves: [PendingNativeEdit(
                path: unit.path,
                unitRange: unit.projectionRange.nsRange,
                projectionDelta: replacement.utf16.count - range.length
            )])
            return .native
        }

        /// Whether a change the platform makes along with an announced edit stays in that edit's leaf,
        /// so both are reconciled together.
        func pendingEditContains(_ range: NSRange) -> Bool {
            guard let bridge, let leaf = pendingNativeEdit?.leaves.first?.unitRange else {
                return true
            }
            let appliedDelta = bridge.markdownTextStorage.length - projection.index.projectionUTF16Length
            return range.location >= leaf.location && NSMaxRange(range) < NSMaxRange(leaf) + appliedDelta
        }

        /// Prepares for marked text to replace a range, before the composition's first step changes storage.
        ///
        /// Marked text goes where typed text would. When TextKit can't put it there by itself, the
        /// session first makes room for it with a structural edit. Returns the range that the marked
        /// text replaces, or nil when typed text would be rejected.
        func makeRoomForMarkedText(replacing range: NSRange) -> NSRange? {
            guard !isUpdatingBridge, !needsCompositionFlush else {
                return range
            }
            guard isEditable, let bridge else {
                return nil
            }
            let origin = currentSnapshot
            pendingNativeEdit = nil
            isStartingComposition = true
            defer { isStartingComposition = false }
            let start: NSRange
            switch resolveEdit(replacing: range, with: "\u{E000}") {
                case .native:
                    recordComposition(in: range)
                    bridge.prepareLayout(forReplacing: range)
                    return range
                case .rejected:
                    return nil
                case let .handled(caret):
                    start = NSRange(location: caret - 1, length: 0)
            }
            // The structural edit typed a placeholder, whose place and style the marked text takes.
            guard let unit = projection.index.unit(atProjectionUTF16Offset: start.location) else {
                return nil
            }
            let typingAttributes = bridge.markdownTextStorage.typingAttributes(ofTextAt: start.location)
            isUpdatingBridge = true
            bridge.replaceAttributedCharacters(in: NSRange(location: start.location, length: 1), with: NSAttributedString())
            bridge.markdownSelectedRanges = [start]
            isUpdatingBridge = false
            reconcileRichEdit(
                PendingNativeEdit(path: unit.path, unitRange: unit.projectionRange.nsRange, projectionDelta: -1),
                bridge: bridge,
                isOnlyEdit: true
            )
            bridge.markdownTypingAttributes = typingAttributes
            recordComposition(in: start)
            // One undo step reverts the composed text along with the structural edit.
            pendingNativeEdit?.origin = origin
            pendingNativeEdit?.range = nil
            structuralComposition = StructuralComposition(origin: origin, started: document)
            return start
        }

        /// Records the leaf that a composition edits.
        ///
        /// Platforms report each composition step's own length change, or none at
        /// all, so the edit is reconciled from the storage length when it ends.
        private func recordComposition(in range: NSRange) {
            guard !needsCompositionFlush else {
                return
            }
            keepLink(typedOver: range)
            needsCompositionFlush = true
            let unit = projection.index.unit(atProjectionUTF16Offset: min(range.location, projection.index.projectionUTF16Length))
            pendingNativeEdit = NativeEdit(
                origin: currentSnapshot,
                range: range,
                leaves: unit.map { [PendingNativeEdit(path: $0.path, unitRange: $0.projectionRange.nsRange, projectionDelta: 0)] } ?? []
            )
        }

        /// Ends the link open at the caret, here or in a table cell, before the document changes around it.
        private func endCaretLink() {
            caretLink = nil
            activeTableController?.caretLink = nil
        }

        /// Keeps the link of selected text open for the text typed over it. Pasted text brings its own.
        private func keepLink(typedOver range: NSRange) {
            guard !isPasting, range.length > 0, let bridge, bridge.markdownSelectedRanges == [range] else {
                return
            }
            caretLink = CaretLink(bridge.markdownTypingAttributes, caret: NSMaxRange(range), in: bridge.markdownTextStorage)
        }

        /// Commits text still being composed, here or in a table cell, before another edit.
        func commitComposition() {
            activeTableController?.commitComposition?()
            if let bridge, bridge.markdownHasMarkedText {
                bridge.unmarkText()
            }
        }

        /// Ends a composition without keeping its text, because the whole document is about to change.
        private func discardComposition() {
            // Nothing is left to reconcile when the composition ends, so its text isn't published.
            needsFullProjection = needsFullProjection || needsCompositionFlush
            needsCompositionFlush = false
            pendingNativeEdit = nil
            structuralComposition = nil
            isUpdatingBridge = true
            commitComposition()
            if let active = activeTableSelection, let controller = activeTableController,
               case let .table(table)? = leafBlock(at: active.path), controller.table != table {
                controller.present(table)
            }
            isUpdatingBridge = false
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
            pendingNativeEdit = NativeEdit(
                origin: currentSnapshot,
                range: nil,
                leaves: edits.values.sorted { $0.unitRange.location < $1.unitRange.location }
            )
            for range in ranges {
                bridge?.prepareLayout(forReplacing: range)
            }
            return true
        }

        /// Acknowledges a value read back from a binding after publication and returns the edit it
        /// came from, if any. Once acknowledged, the same value can later be restored intentionally.
        ///
        /// The same text may have been typed twice. A value that was there before the last edit was
        /// published can only be the first of them, so the later edits stay unstored.
        @discardableResult func acknowledgeBindingDocument(_ value: MarkdownDocument, isLastEdit: Bool = false) -> LocalEcho? {
            // A binding that stores the published value returns it unchanged, which
            // compares by storage identity. Only a normalized read-back needs the
            // echo's source round trip, and each echo computes it at most once.
            let indices = pendingLocalEchoes.indices
            for index in isLastEdit ? Array(indices.reversed()) : Array(indices) {
                if value == pendingLocalEchoes[index].state.document {
                    defer { pendingLocalEchoes.removeFirst(index + 1) }
                    return pendingLocalEchoes[index]
                }
                let sourceDocument = pendingLocalEchoes[index].sourceDocument ??
                    MarkdownDocument(markdown: pendingLocalEchoes[index].state.document.markdown)
                pendingLocalEchoes[index].sourceDocument = sourceDocument
                if value == sourceDocument {
                    defer { pendingLocalEchoes.removeFirst(index + 1) }
                    return pendingLocalEchoes[index]
                }
            }
            return nil
        }

        /// Removes the undo and redo steps of this editor, which belong to a document it no longer
        /// shows. The host's own steps stay.
        func removeUndoSteps() {
            openUndoStep = nil
            for undoManager in undoManagers.allObjects {
                undoManager.removeAllActions(withTarget: self)
            }
        }

        /// Whether a binding has not returned the last published document yet.
        var hasUnstoredEdit: Bool {
            !pendingLocalEchoes.isEmpty
        }

        /// Whether a binding has not returned a document from before the last published one yet.
        var hasEarlierUnstoredEdit: Bool {
            pendingLocalEchoes.count > 1
        }

        /// Synchronizes a binding without letting delayed echoes overwrite newer edits.
        @discardableResult func replaceDocumentFromBinding(_ replacement: MarkdownDocument) -> Bool {
            guard acknowledgeBindingDocument(replacement) == nil else {
                return false
            }
            return replaceDocument(replacement, isStoredInBinding: true)
        }

        /// Replaces the document from an external owner, preserving selection where possible.
        ///
        /// A document that answers an edit, or that a binding stored, may come from Markdown source.
        /// White space or an empty paragraph at the caret stays then, although the source can't hold it.
        @discardableResult func replaceDocument(_ replacement: MarkdownDocument, isStoredInBinding: Bool = false) -> Bool {
            pendingLocalEchoes.removeAll()

            let replacement = Self.editableDocument(replacement)
            guard replacement != structuralComposition?.origin.document ?? document else {
                return false
            }
            if replacement == publishedOrigin?.document {
                takeBackEdit()
                return true
            }
            discardComposition()
            endCaretLink()
            let answersEdit = publishedOrigin != nil
            let typed = answersEdit || isStoredInBinding ? caretText : nil
            document = replacement
            let focusedCell = focusedTableCell
            activeTableSelection = nil
            let ranges = bridge?.markdownSelectedRanges ?? []
            let text = bridge.map { String($0.markdownTextStorage.string) }
            refreshProjection(selectedRanges: ranges)
            let position = text.flatMap { text in
                bridge.map { TextPositionMap(from: text, to: $0.markdownTextStorage.string) }
            }
            if let bridge, let position {
                isUpdatingBridge = true
                bridge.markdownSelectedRanges = restoredRanges(ranges.map { position($0) }, in: projection)
                isUpdatingBridge = false
                selectionDidChange()
            }
            removeUndoSteps()
            if let focusedCell {
                restoreFocus(to: focusedCell)
            }
            if let typed, let position, let kept = documentKeeping(typed, movedBy: position, onlyInSameText: !answersEdit) {
                document = kept.document
                activeTableSelection = tableSelection(for: kept.selection)
                refreshProjection(selectedRanges: projectionRange(for: kept.selection).map { [$0] } ?? [])
            }
            onCommandStateChange?()
            return true
        }

        /// Takes back the edit that is being published, because its owner didn't store it. The
        /// steps before it can still be undone, and a binding may still return it later.
        func takeBackEdit() {
            guard let origin = publishedOrigin else {
                return
            }
            show(origin)
            onCommandStateChange?()
        }

        /// Shows an edit again that was taken back, because its binding stored it later after all.
        func showTakenBackEdit(_ edit: LocalEcho) {
            pendingLocalEchoes.removeAll()
            discardComposition()
            show(edit.state)
            removeUndoSteps()
            onCommandStateChange?()
        }

        /// Shows the document, selection and typing attributes of another state. The keyboard moves from
        /// a table cell to the text when that has the selection.
        private func show(_ snapshot: Snapshot) {
            let wasInCell = activeTableSelection != nil
            document = snapshot.document
            caretLink = snapshot.caretLink
            activeTableSelection = validated(snapshot.tableSelection, in: snapshot.document)
            pendingNativeEdit = nil
            refreshProjection(selectedRanges: snapshot.selectedRanges)
            if wasInCell, activeTableSelection == nil {
                bridge?.takeKeyboardFocus()
            }
            // After a theme change, the caret keeps the attributes of the text around it.
            if snapshot.theme === theme {
                bridge?.markdownTypingAttributes = snapshot.typingAttributes
            }
        }

        /// Applies one representable update using at most one projection rebuild.
        /// A nil document preserves the native draft when its binding is unchanged.
        func synchronizeFromBinding(
            document replacement: MarkdownDocument?,
            theme replacementTheme: MarkdownEditorTheme,
            baseURL: URL?,
            imageProvider: any MarkdownEditorImageProvider?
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
            renderConfiguration()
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
            renderConfiguration()
        }

        #if os(iOS) || os(visionOS)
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
                renderConfiguration()
            }
        #endif

        /// Stores an owner's theme and the projection theme it produces.
        private func configure(_ replacement: MarkdownEditorTheme) {
            configuredTheme = replacement
            #if os(iOS) || os(visionOS)
                theme = replacement.scaled(to: contentSizeCategory)
            #else
                theme = replacement
            #endif
        }

        func replaceObjectConfiguration(
            baseURL: URL?,
            imageProvider: any MarkdownEditorImageProvider?
        ) {
            guard self.baseURL != baseURL || !sameImageProvider(self.imageProvider, imageProvider) else {
                return
            }
            self.baseURL = baseURL
            self.imageProvider = imageProvider
            renderConfiguration()
        }

        /// Replaces the image loading policy and redraws the document with it. Policies can't be
        /// compared, so this always redraws.
        func replaceImageLoadingPolicy(_ policy: MarkdownEditorImageLoadingPolicy) {
            imageLoadingPolicy = policy
            needsFullProjection = true
            renderConfiguration()
        }

        /// Renders the document with a new configuration, once text still being composed is committed.
        private func renderConfiguration() {
            guard !needsCompositionFlush else {
                return
            }
            if let controller = activeTableController, controller.isComposing?() == true {
                controller.onCompositionEnd = { [weak self] in self?.compositionDidEnd() }
                return
            }
            installFullProjection(selectedRanges: bridge?.markdownSelectedRanges ?? [])
        }

        /// Handles a selection change of the native view. Moving the caret ends a run of typing,
        /// except when a native edit in progress moves it.
        func nativeSelectionDidChange() {
            if !isUpdatingBridge, pendingNativeEdit == nil, let bridge, !bridge.markdownHasMarkedText,
               let step = openUndoStep, step.current.tableSelection == nil,
               bridge.markdownSelectedRanges != step.current.selectedRanges {
                endUndoRun()
            }
            selectionDidChange()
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
            if caretLink?.isAt(selection, in: bridge.markdownTextStorage) == false {
                caretLink = nil
            }
            bridge.markdownTypingAttributes = typingAttributes(replacing: selection, in: bridge.markdownTextStorage)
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

        /// Refreshes command state after any undo or redo, including one of the host's own steps.
        /// The editor's steps have already restored the document and its text.
        func undoManagerDidChange() {
            onCommandStateChange?()
        }

        /// Flushes a deferred IME edit with the structural fallback enabled.
        func compositionDidEnd() {
            if needsCompositionFlush {
                reconcileRichStorageChange()
            }
            if needsFullProjection, !isUpdatingBridge, let bridge, !bridge.markdownHasMarkedText {
                renderConfigurationAfterCurrentEvent()
            }
        }

        /// Renders a configuration that changed during a composition. The composition may end because
        /// focus moves or the view leaves its window, which replacing table cells would disturb, so
        /// this waits until that event, including any mouse tracking, is over.
        private func renderConfigurationAfterCurrentEvent() {
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.needsFullProjection else {
                        return
                    }
                    self.renderConfiguration()
                }
            }
        }

        /// Applies a structural command and registers the result as one undo operation.
        func perform(_ command: MarkdownEditorCommand) {
            defer { onCommandStateChange?() }
            guard canPerform(command), let bridge, let nativeSelection = bridge.markdownSelectedRanges.first else {
                return
            }
            if let active = activeTableSelection, active.cell.range.length == 0,
               !editsLinkAtCaret(command, caret: logicalSelection(for: active)),
               updateTableTypingAttributes(for: command) {
                return
            }
            if activeTableSelection == nil, nativeSelection.length > 0,
               performAcrossBlocks(command, selection: nativeSelection) {
                return
            }
            if activeTableSelection == nil,
               nativeSelection.length == 0,
               !editsLinkAtCaret(command, caret: logicalSelection(for: nativeSelection)),
               updateTypingAttributes(for: command, bridge: bridge) {
                caretLink = CaretLink(bridge.markdownTypingAttributes, caret: nativeSelection.location, in: bridge.markdownTextStorage)
                return
            }
            guard let logicalSelection = activeTableSelection.flatMap({ logicalSelection(for: $0) })
                ?? logicalSelection(for: nativeSelection) else {
                return
            }

            let result = MarkdownEditingEngine.apply(command, to: document, selection: logicalSelection)
            guard result.document != document else {
                return
            }

            let before = currentSnapshot
            activeTableSelection = tableSelection(for: result.selection)
            commit(result.document, undoingTo: before, selectedRanges: [projectionRange(for: result.selection) ?? nativeSelection])
        }

        /// Whether a link command at a collapsed caret changes the link around it,
        /// rather than only the attributes of subsequent typing.
        private func editsLinkAtCaret(_ command: MarkdownEditorCommand, caret: MarkdownLogicalSelection?) -> Bool {
            switch command {
                case .setLink,
                     .removeLink:
                    guard let caret else {
                        return false
                    }
                    return MarkdownEditingEngine.apply(command, to: document, selection: caret).document != document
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
            return unit.path.isInListItem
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
                  case .paragraph? = leafBlock(at: unit.path) else {
                return false
            }
            var attributes = bridge.markdownTypingAttributes
            attributes[.markdownEditorHardBreak] = true
            return replaceText(in: range, of: unit, with: NSAttributedString(string: "\n", attributes: attributes))
        }

        /// Converts a paragraph when the user completes a Markdown block marker at its start.
        ///
        /// Typing the marker and converting it are separate undo steps, so the user can
        /// keep a literal `# ` by undoing right away.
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
                theme: theme,
                caretLink: caretLink,
                tableSelection: nil
            )
            if typed != "\n" {
                recordTextReplacement(from: currentSnapshot, to: before, replacing: NSRange(location: location, length: 0), withLength: typed.utf16.count)
                separateNextUndoStep()
            }
            commit(result.document, undoingTo: before, selectedRanges: [projectionRange(for: result.selection) ?? NSRange(location: start, length: 0)])
            return true
        }

        /// Toggles the task item containing a projected text position.
        ///
        /// Marker hit testing is platform-specific, but the semantic lookup and
        /// document mutation belong here so taps and clicks use normal undo and
        /// change publication.
        @discardableResult func toggleTask(atProjectionUTF16Offset offset: Int) -> Bool {
            commitComposition()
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
            commit(result.document, selectedRanges: bridge.markdownSelectedRanges)
            return true
        }

        /// Whether the checkbox beside the leaf at `offset` is checked, or nil when the leaf has no checkbox.
        /// Only the first leaf of a task has one.
        func taskCheckboxState(atProjectionUTF16Offset offset: Int) -> Bool? {
            guard let storage = bridge?.markdownTextStorage, offset < storage.length,
                  storage.attribute(.markdownEditorItemStart, at: offset, effectiveRange: nil) != nil else {
                return nil
            }
            return (storage.attribute(.markdownEditorTaskChecked, at: offset, effectiveRange: nil) as? NSNumber)?.boolValue
        }

        /// Returns the projected range of the leaf at a position when it has a task's checkbox.
        func taskItemProjectionRange(containing offset: Int) -> NSRange? {
            guard offset >= 0,
                  offset <= projection.index.projectionUTF16Length,
                  let unit = projection.index.unit(atProjectionUTF16Offset: offset),
                  taskCheckboxState(atProjectionUTF16Offset: unit.projectionRange.location) != nil,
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
                return localized("Task")
            }
            let text = (bridge.markdownTextStorage.string as NSString).substring(with: range)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? localized("Task") : text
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
            commitComposition()
            guard let bridge, let range = bridge.markdownSelectedRanges.first else {
                return false
            }
            // A paste at the start of a table or rule line goes before it, like typed text.
            if let unit = projection.index.unit(atProjectionUTF16Offset: range.location), isAtStartOfTableOrRule(range, unit) {
                let blocks = payload.markdown.map { MarkdownDocument(markdown: $0).blocks }
                    ?? payload.plainText.map { Self.plainTextBlocks(Self.normalizingSeparators($0)) }
                    ?? []
                return blocks.isEmpty || insertBlocks(blocks, before: unit)
            }
            let insertion: NSAttributedString
            if let unit = projection.index.unit(atProjectionUTF16Offset: range.location), unit.kind == .codeBlock,
               NSMaxRange(range) < unit.projectionRange.upperBound,
               let text = payload.plainText ?? payload.markdown {
                // Code block content is plain text, so a paste inside one stays in it.
                insertion = attributedInsertion(Self.normalizingSeparators(text))
            } else if let markdown = payload.markdown {
                let parsed = MarkdownDocument(markdown: markdown)
                if parsed.blocks.count != 1 || !isParagraph(parsed.blocks[0]) {
                    return pasteBlockFragment(parsed, replacing: range)
                }
                let projected = makeProjection(document: parsed).attributedString
                let length = max(0, projected.length - 1)
                insertion = projected.attributedSubstring(from: NSRange(location: 0, length: length))
            } else if let plainText = payload.plainText {
                let text = Self.normalizingSeparators(plainText)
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
            if let unit = projection.index.unit(atProjectionUTF16Offset: range.location),
               NSMaxRange(range) > unit.projectionRange.upperBound || range.location == projection.index.projectionUTF16Length {
                let effective = range.location == projection.index.projectionUTF16Length
                    ? NSRange(location: max(0, range.location - 1), length: range.length) : range
                return replaceProjectedRange(effective, with: insertion) != .native
            }
            if let unit = projection.index.unit(atProjectionUTF16Offset: range.location), !unit.kind.isAtomic,
               changesListItemLines(in: range, with: insertion.string, unit: unit) {
                return replaceText(in: range, of: unit, with: insertion)
            }
            guard shouldReplaceCharacters(in: range, with: insertion.string) else {
                return true
            }
            bridge.replaceAttributedCharacters(
                in: range,
                with: insertion
            )
            // Pasted text brings its own formatting, so a link open at the caret ends.
            caretLink = nil
            bridge.markdownSelectedRanges = [
                NSRange(location: range.location + insertion.length, length: 0)
            ]
            storageDidChange()
            return true
        }
    }

    extension MarkdownEditingSession {
        /// Document and native selections captured for an undo operation.
        struct Snapshot {
            /// Structured state to restore.
            var document: MarkdownDocument
            /// Projection ranges to restore after rebuilding.
            var selectedRanges: [NSRange]
            /// Collapsed-caret semantic and visual typing state.
            var typingAttributes: [NSAttributedString.Key: Any]
            /// The theme that `typingAttributes` were made with.
            var theme: MarkdownEditorTheme
            /// The link open for the next text typed.
            var caretLink: CaretLink?
            /// Nested cell focus to restore with the document projection.
            var tableSelection: ActiveTableSelection?

            init(
                document: MarkdownDocument,
                selectedRanges: [NSRange],
                typingAttributes: [NSAttributedString.Key: Any],
                theme: MarkdownEditorTheme,
                caretLink: CaretLink?,
                tableSelection: ActiveTableSelection? = nil
            ) {
                self.document = document
                self.selectedRanges = selectedRanges
                self.typingAttributes = typingAttributes
                self.theme = theme
                self.caretLink = caretLink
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
                return MarkdownProjectionBuilder.ReusableAttachments(
                    in: text,
                    range: NSRange(location: 0, length: text.length),
                    replacements: MarkdownProjectionBuilder.tables(in: document.blocks.indices, of: document),
                    insertedBlocks: document.blocks.count - projection.sourceDocument.blocks.count
                )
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
        private func refreshProjection(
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
                let changeDelta = change.new.count - change.old.count
                // Tables and images in the replaced text keep their attachments, grids and image requests.
                let attachments = MarkdownProjectionBuilder.ReusableAttachments(
                    in: textStorage,
                    range: NSRange(location: range.location - lengthDelta, length: range.length),
                    replacements: MarkdownProjectionBuilder.tables(in: change.new, of: document),
                    blockDelta: blockDelta,
                    insertedBlocks: changeDelta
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
            if openUndoStep?.run != selection.map({ .tableCell(path, $0.position) }) {
                openUndoStep = nil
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

        func sameImageProvider(
            _ first: any MarkdownEditorImageProvider?,
            _ second: any MarkdownEditorImageProvider?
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

        /// Projects a table cell's content once for every style query against it.
        func projectedText(of content: [MarkdownInline]) -> NSAttributedString {
            if let projectedTableCell, projectedTableCell.content == content {
                return projectedTableCell.text
            }
            let text = makeProjection(document: MarkdownDocument(blocks: [.paragraph(content)])).attributedString
            projectedTableCell = ProjectedTableCell(content: content, text: text)
            return text
        }

        /// Applies a table change reported by its controller. Consecutive edits of
        /// one cell share an undo step.
        func applyTableReplacement(_ replacement: MarkdownDocument, at path: EditorNodePath, editedCell: MarkdownTableCellPosition?) {
            guard replacement != document else {
                return
            }
            var before = currentSnapshot
            if let selection = activeTableController?.selectionBeforeEdit {
                before.tableSelection?.cell = selection
            }
            document = replacement
            pendingNativeEdit = nil
            if !projection.reconcileTable(at: path, document: replacement) {
                refreshProjection(selectedRanges: before.selectedRanges)
            }
            publishDocumentChange(from: before)
            let after = currentSnapshot
            let run = editedCell.map { UndoRun.tableCell(path, $0) }
            recordEdit(from: before, to: after, as: run, joining: joinableUndoStep.flatMap { $0.run == run ? $0 : nil })
        }

        /// Brings the document up to date with a native edit and records it as an undo step.
        func reconcileRichStorageChange() {
            // The document still holds the state before an edit that wasn't announced.
            let edit = pendingNativeEdit ?? NativeEdit(origin: currentSnapshot, range: nil, leaves: [])
            pendingNativeEdit = nil
            let composition = structuralComposition
            structuralComposition = nil
            if composition != nil {
                // Making room for the composition changed text around it as well, so all is rendered again.
                needsFullProjection = true
            }
            let previousDocument = document
            let previousLength = projection.index.projectionUTF16Length
            reconcileNativeText(edit.leaves)
            let delta = projection.index.projectionUTF16Length - previousLength
            if let composition, document == composition.started {
                // Cancelling a composition also takes back the edit that made room for it.
                document = composition.origin.document
                caretLink = composition.origin.caretLink
                refreshProjection(selectedRanges: composition.origin.selectedRanges)
                bridge?.markdownTypingAttributes = composition.origin.typingAttributes
                return
            }
            if document != previousDocument {
                publishDocumentChange(from: edit.origin)
            }
            guard document != edit.origin.document else {
                return
            }
            guard let range = edit.range, !isPasting else {
                registerUndo(from: currentSnapshot, to: edit.origin)
                return
            }
            // UIKit may remove only the last mark of a character, or also a space next to a word.
            let replacedRange = edit.isDeletion ? NSRange(location: NSMaxRange(range) + delta, length: -delta) : range
            recordTextReplacement(from: edit.origin, to: currentSnapshot, replacing: replacedRange, withLength: replacedRange.length + delta)
        }

        private func reconcileNativeText(_ leaves: [PendingNativeEdit]) {
            guard let bridge else {
                return
            }

            needsCompositionFlush = false
            var edits = leaves
            if edits.count == 1 {
                // The index still describes the text before the edit, so the storage length holds the
                // real length change. A composition, or UIKit's Backspace, may not match the announced one.
                edits[0].projectionDelta = bridge.markdownTextStorage.length - projection.index.projectionUTF16Length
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
                        }
                        break
                    }
                }
                if linesNeedRendering(at: edits.map(\.path)) {
                    refreshProjection(selectedRanges: bridge.markdownSelectedRanges)
                }
                selectionDidChange()
                return
            }
            let selectedOffset = bridge.markdownSelectedRanges.first?.location ?? 0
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
                return
            }

            document = replacement
            if linesNeedRendering(at: [path]) {
                refreshProjection(selectedRanges: bridge.markdownSelectedRanges)
            }
            selectionDidChange()
        }

        /// Reconciles one native edit, returning false when it was rejected and the text rebuilt.
        @discardableResult private func reconcileRichEdit(_ edit: PendingNativeEdit, bridge: any TextViewBridge, isOnlyEdit: Bool) -> Bool {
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
            document = replacement
            return true
        }

        /// Replaces native text that the session could not map back to the document.
        ///
        /// A rejected edit that TextKit applied inside one known leaf only needs that
        /// leaf's block rendered again. Edits located by guessing rebuild everything.
        private func rebuildAfterUnsafeNativeEdit(selectedRanges: [NSRange], rejecting edit: PendingNativeEdit? = nil) {
            guard let edit else {
                installFullProjection(selectedRanges: selectedRanges)
                return
            }
            refreshProjection(selectedRanges: selectedRanges, rejecting: edit)
        }

        /// Reports the document to its owner, who may replace it before this returns. So an edit
        /// is published once, when the text and the index show all of it.
        ///
        /// - Parameter origin: The state before the edit.
        func publishDocumentChange(from origin: Snapshot) {
            guard !isStartingComposition else {
                return
            }
            onCommandStateChange?()
            pendingLocalEchoes.append(LocalEcho(state: currentSnapshot))
            if pendingLocalEchoes.count > 32 {
                pendingLocalEchoes.removeFirst(pendingLocalEchoes.count - 32)
            }
            let outerOrigin = publishedOrigin
            publishedOrigin = origin
            onDocumentChange(document)
            publishedOrigin = outerOrigin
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

        /// The state to capture before or after an edit.
        var currentSnapshot: Snapshot {
            let selectedRanges = bridge?.markdownSelectedRanges ?? []
            return Snapshot(
                document: document,
                selectedRanges: selectedRanges,
                typingAttributes: bridge?.markdownTypingAttributes ?? [:],
                theme: theme,
                // The link of selected text opens when the text is typed over.
                caretLink: selectedRanges.first?.length == 0 ? caretLink : nil,
                tableSelection: activeTableSelection
            )
        }

        /// Replaces the document as one undo step: updates native text, publishes the change and records the undo.
        ///
        /// - Parameters:
        ///   - replacement: The edited document.
        ///   - previous: The state that undo restores, or `nil` for the current one.
        ///   - keepsCaretLink: Whether a link set at the caret stays open, as it does while typing.
        ///   - selectedRanges: The ranges to select, resolved against the refreshed projection.
        func commit(
            _ replacement: MarkdownDocument,
            undoingTo previous: Snapshot? = nil,
            keepsCaretLink: Bool = false,
            selectedRanges: @autoclosure () -> [NSRange]
        ) {
            let previous = previous ?? currentSnapshot
            // Typing a shortcut's marker is an undo step that the owner never gets.
            let origin = previous.document == document ? previous : currentSnapshot
            document = replacement
            pendingNativeEdit = nil
            if !keepsCaretLink {
                endCaretLink()
            }
            refreshProjection(selectedRanges: selectedRanges())
            publishDocumentChange(from: origin)
            guard document != origin.document else {
                if previous.document != origin.document {
                    removeUndoSteps()
                }
                return
            }
            registerUndo(from: currentSnapshot, to: previous)
        }

        /// The open undo step, unless the text view uses another undo manager by now.
        private var joinableUndoStep: OpenUndoStep? {
            openUndoStep.flatMap { $0.undoManager === bridge?.undoManager ? $0 : nil }
        }

        /// Makes the next edit its own undo step.
        @objc func endUndoRun() {
            openUndoStep = nil
        }

        /// Records replaced text as an undo step, or as part of the open one when it continues its run.
        private func recordTextReplacement(from previous: Snapshot, to current: Snapshot, replacing range: NSRange, withLength length: Int) {
            var run: UndoRun?
            var joinedStep: OpenUndoStep?
            if length == 0 {
                run = .deletion(at: range.location)
                if let step = joinableUndoStep, step.run == .deletion(at: range.location) || step.run == .deletion(at: NSMaxRange(range)) {
                    joinedStep = step
                }
            } else if range.length == 0 || previous.selectedRanges == [range] {
                run = .insertion(at: range.location + length)
                if range.length == 0, let step = joinableUndoStep, step.run == .insertion(at: range.location) {
                    joinedStep = step
                }
            }
            recordEdit(from: previous, to: current, as: run, joining: joinedStep)
            if joinedStep == nil {
                bridge?.undoManager?.setActionName(localized("Typing"))
            }
        }

        /// Records an edit as an undo step that later edits of `run` can join, or as part of an open step.
        private func recordEdit(from previous: Snapshot, to current: Snapshot, as run: UndoRun?, joining step: OpenUndoStep?) {
            guard let run, current.document != previous.document else {
                registerUndo(from: current, to: previous)
                return
            }
            if let step {
                step.run = run
                step.current = current
                return
            }
            let step = OpenUndoStep(run: run, current: current, undoManager: bridge?.undoManager)
            registerUndo(to: previous) { step.current }
            openUndoStep = step
        }

        /// Closes the undo group of the current event, so its next step is undone on its own.
        private func separateNextUndoStep() {
            // Groups the host opened must stay balanced and get every edit.
            guard let undoManager = bridge?.undoManager, undoManager.groupsByEvent, undoManager.groupingLevel == 1 else {
                return
            }
            undoManager.endUndoGrouping()
            undoManager.beginUndoGrouping()
        }

        /// Registers an undo step between two states, unless the owner took the edit back.
        func registerUndo(from current: Snapshot, to previous: Snapshot, using undoManager: UndoManager? = nil) {
            guard current.document != previous.document else {
                return
            }
            registerUndo(to: previous, using: undoManager) { current }
        }

        /// Registers an undo step that restores `previous`, with a redo step back to
        /// the state `current` returns when the undo runs. Ends the open undo step.
        func registerUndo(to previous: Snapshot, using undoManager: UndoManager? = nil, from current: @escaping @MainActor () -> Snapshot) {
            guard !isStartingComposition else {
                return
            }
            openUndoStep = nil
            guard let manager = undoManager ?? bridge?.undoManager else {
                return
            }
            observe(manager)
            manager.registerUndo(withTarget: self) { [weak manager] session in
                MainActor.assumeIsolated {
                    session.restore(previous, inverse: current(), undoManager: manager)
                }
            }
        }

        /// Ends the run of typing when the undo manager gets a step of anyone else, which opens a
        /// group unless it is in the same event, or when it undoes or redoes a step.
        private func observe(_ undoManager: UndoManager) {
            guard !undoManagers.contains(undoManager) else {
                return
            }
            undoManagers.add(undoManager)
            for name in [Notification.Name.NSUndoManagerDidOpenUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(endUndoRun), name: name, object: undoManager)
            }
        }

        func restore(_ snapshot: Snapshot, inverse: Snapshot, undoManager: UndoManager?) {
            discardComposition()
            let origin = currentSnapshot
            show(snapshot)
            publishDocumentChange(from: origin)
            if document != inverse.document {
                registerUndo(from: snapshot, to: inverse, using: undoManager)
            }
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
    }
#endif
