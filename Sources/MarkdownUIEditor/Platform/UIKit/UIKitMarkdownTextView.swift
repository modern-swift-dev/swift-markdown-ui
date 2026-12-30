#if os(iOS) || os(visionOS)
    internal import MarkdownUICore
    import UIKit

    /// Receives changes made by a ``MarkdownTextView``.
    @MainActor public protocol MarkdownTextViewDelegate: AnyObject {
        /// Receives the parsed document after a user-initiated text change.
        func markdownTextView(_ textView: MarkdownTextView, didChange document: MarkdownDocument)
    }

    /// A native TextKit 2 markdown editor for iOS, Mac Catalyst, and visionOS.
    ///
    /// Construct this view with `MarkdownTextView(usingTextLayoutManager: true)`.
    @MainActor public final class MarkdownTextView: UITextView {
        /// The recipient of document changes initiated in this text view.
        public weak var markdownDelegate: any MarkdownTextViewDelegate?

        /// The native text attributes used by the editor projection.
        ///
        /// When the theme adjusts its fonts for the content size category, the editor
        /// renders them at this view's `preferredContentSizeCategory`.
        public var editorTheme: MarkdownEditorTheme {
            get { editingSession.configuredTheme }
            set {
                attachEditingSessionIfNeeded()
                editingSession.replaceTheme(newValue)
            }
        }

        /// The URL used to resolve relative image destinations.
        public var baseURL: URL? {
            get { editingSession.baseURL }
            set {
                attachEditingSessionIfNeeded()
                editingSession.replaceObjectConfiguration(baseURL: newValue, imageProvider: editingSession.imageProvider)
            }
        }

        /// The asynchronous provider used by URL-backed image attachments.
        public var imageProvider: any MarkdownEditorImageProvider? {
            get { editingSession.imageProvider }
            set {
                attachEditingSessionIfNeeded()
                editingSession.replaceObjectConfiguration(baseURL: editingSession.baseURL, imageProvider: newValue)
            }
        }

        /// The URLs the editor may load images from. Defaults to
        /// ``MarkdownEditorImageLoadingPolicy/allowAll``.
        ///
        /// Setting the policy redraws the document, so images it now blocks show their alternative
        /// text and images it now allows load.
        public var imageLoadingPolicy: MarkdownEditorImageLoadingPolicy {
            get { editingSession.imageLoadingPolicy }
            set {
                attachEditingSessionIfNeeded()
                editingSession.replaceImageLoadingPolicy(newValue)
            }
        }

        /// Whether people can change the document.
        ///
        /// When `false`, typing, pasting, dropping, table cells, task checkboxes,
        /// editing commands, and Undo and Redo leave the document unchanged. People can
        /// still select and copy text and open links. The undo history is kept, so Undo
        /// works again once the editor is editable.
        override public var isEditable: Bool {
            willSet {
                if !newValue, hasAttachedEditingSession {
                    editingSession.commitComposition()
                }
            }
            didSet {
                guard isEditable != oldValue, hasAttachedEditingSession else {
                    return
                }
                editingSession.editabilityDidChange()
            }
        }

        /// Holds the editor's undo steps. UIKit removes every step from a text view's standard undo
        /// manager when code changes the text, as each command does.
        private lazy var editorUndoManager = UndoManager()

        /// Hidden while the editor is read-only: ⌘Z, the Edit menu, shake to undo and the
        /// shortcuts bar all undo through the first responder's undo manager.
        override public var undoManager: UndoManager? {
            isEditable ? editorUndoManager : nil
        }

        /// The document displayed by the editor.
        public var document: MarkdownDocument {
            get {
                attachEditingSessionIfNeeded()
                return editingSession.document
            }
            set {
                attachEditingSessionIfNeeded()
                editingSession.replaceDocument(newValue)
            }
        }

        /// Whether typing a Markdown block marker at the start of a paragraph converts it,
        /// such as `# ` to a heading or `- ` to a bulleted list. Off by default.
        ///
        /// Undo right after a conversion restores the typed characters as text.
        public var convertsMarkdownShortcuts: Bool {
            get { editingSession.convertsMarkdownShortcuts }
            set { editingSession.convertsMarkdownShortcuts = newValue }
        }

        /// Presents the SwiftUI editor's link dialog. ⌘K is offered only while it is set.
        var presentLinkEditor: (() -> Void)?

        /// The pasteboard that the editor copies to and pastes from.
        var pasteboard = UIPasteboard.general

        /// Prevents installing the session and native delegate more than once.
        private var hasAttachedEditingSession = false
        /// Owns the document, projection, selection mapping, and undo state.
        lazy var editingSession = MarkdownEditingSession(document: MarkdownDocument()) { [weak self] document in
            guard let self else {
                return
            }
            self.markdownDelegate?.markdownTextView(self, didChange: document)
        }

        /// Forwards UIKit delegate callbacks to the editing session.
        private lazy var coordinator = Coordinator(owner: self)
        /// Recognizes taps only inside a rendered task-list marker.
        private var taskMarkerTapGesture: UITapGestureRecognizer?
        private lazy var taskCheckboxLayers: [MarkdownTaskCheckboxLayer] = []
        /// Exposes each drawn checkbox to VoiceOver.
        private lazy var taskCheckboxViews: [MarkdownTaskCheckboxAccessibilityView] = []
        /// The inputs of the last checkbox placement. Scrolling within one viewport range reuses it.
        private var taskCheckboxPlacement: TaskCheckboxPlacement?
        /// Set by explicit layout invalidations, such as a table attachment resizing without a storage edit.
        private var needsTaskCheckboxPlacement = true
        /// Incremented after every storage edit, including attribute-only task toggles.
        private var storageVersion = 0
        /// Number of checkbox placements computed. Tests use it to observe skipped layout passes.
        private(set) var taskCheckboxPlacementCount = 0
        /// Avoids recording the same edit again if UIKit also calls its delegate.
        fileprivate var isHandlingNativeInput = false

        override public func setNeedsLayout() {
            needsTaskCheckboxPlacement = true
            super.setNeedsLayout()
        }

        override public func layoutSubviews() {
            super.layoutSubviews()
            placeTaskCheckboxes()
        }

        /// Positions checkboxes for the task items in the viewport.
        ///
        /// Scrolling lays out again without moving text in content coordinates, so
        /// the previous placement is reused until one of its inputs changes.
        func placeTaskCheckboxes(force: Bool = false) {
            guard hasAttachedEditingSession else {
                return
            }
            let index = editingSession.projection.index
            let visibleRange = if let manager = textLayoutManager,
                                  let contentManager = manager.textContentManager,
                                  let viewport = manager.textViewportLayoutController.viewportRange {
                ProjectionUTF16Range(
                    location: contentManager.offset(from: contentManager.documentRange.location, to: viewport.location),
                    length: contentManager.offset(from: viewport.location, to: viewport.endLocation)
                )
            } else {
                ProjectionUTF16Range(location: 0, length: index.projectionUTF16Length)
            }
            let color = UIColor.label.resolvedColor(with: traitCollection).cgColor
            let placement = TaskCheckboxPlacement(
                visibleRange: visibleRange,
                width: bounds.width,
                textContainerInset: textContainerInset,
                storageVersion: storageVersion,
                theme: ObjectIdentifier(editingSession.theme),
                color: color
            )
            guard force || needsTaskCheckboxPlacement || placement != taskCheckboxPlacement else {
                return
            }
            needsTaskCheckboxPlacement = false
            taskCheckboxPlacement = placement
            taskCheckboxPlacementCount += 1
            var count = 0
            for offset in index.unitStartOffsets(in: visibleRange) {
                guard let checked = editingSession.taskCheckboxState(atProjectionUTF16Offset: offset),
                      let anchor = taskCheckboxAnchor(at: offset) else {
                    continue
                }
                if count == taskCheckboxLayers.count {
                    let checkbox = MarkdownTaskCheckboxLayer()
                    layer.addSublayer(checkbox)
                    taskCheckboxLayers.append(checkbox)
                    let view = MarkdownTaskCheckboxAccessibilityView(textView: self)
                    addSubview(view)
                    taskCheckboxViews.append(view)
                }
                taskCheckboxLayers[count].update(anchor: anchor, checked: checked, color: color, theme: editingSession.theme)
                taskCheckboxViews[count].update(offset: offset, checked: checked, frame: taskCheckboxLayers[count].frame)
                count += 1
            }
            while taskCheckboxLayers.count > count {
                taskCheckboxLayers.removeLast().removeFromSuperlayer()
                taskCheckboxViews.removeLast().removeFromSuperview()
            }
        }

        /// Applies a markdown editing command to the current selection.
        public func perform(_ command: MarkdownEditorCommand) {
            attachEditingSessionIfNeeded()
            editingSession.commitComposition()
            guard canPerform(command) else {
                return
            }
            if !editingSession.hasActiveTableSelection, !isFirstResponder {
                takeKeyboardFocus()
            }
            editingSession.perform(command)
        }

        /// Returns whether this view can apply a command to its current selection.
        public func canPerform(_ command: MarkdownEditorCommand) -> Bool {
            attachEditingSessionIfNeeded()
            return editingSession.canPerform(command)
        }

        override public func insertText(_ text: String) {
            guard isHandlingNativeInput || markedTextRange == nil else {
                commitMarkedText(as: text)
                return
            }
            applyEdit(replacing: selectedRange, with: text) {
                super.insertText(text)
            }
        }

        override public func insertText(_ text: String, alternatives: [String], style: UITextAlternativeStyle) {
            applyEdit(replacing: selectedRange, with: text) {
                super.insertText(text, alternatives: alternatives, style: style)
            }
        }

        override public func insertAttributedText(_ string: NSAttributedString) {
            applyEdit(replacing: selectedRange, with: string.string) {
                super.insertAttributedText(string)
            }
        }

        /// Announces an edit that UIKit applies without asking the delegate, even when the view is not
        /// editable, and applies it natively unless the session handles or rejects it.
        private func applyEdit(replacing range: NSRange, with text: String, natively: () -> Void) {
            attachEditingSessionIfNeeded()
            guard !isHandlingNativeInput, markedTextRange == nil else {
                natively()
                return
            }
            guard editingSession.shouldReplaceCharacters(in: range, with: text) else {
                return
            }
            isHandlingNativeInput = true
            defer { isHandlingNativeInput = false }
            natively()
        }

        override public func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
            guard makeRoomForMarkedText() else {
                return
            }
            super.setMarkedText(markedText, selectedRange: selectedRange)
            notifyCompositionEndIfNeeded()
        }

        /// Some input methods style their marked text.
        override public func setAttributedMarkedText(_ markedText: NSAttributedString?, selectedRange: NSRange) {
            guard makeRoomForMarkedText() else {
                return
            }
            super.setAttributedMarkedText(markedText, selectedRange: selectedRange)
            notifyCompositionEndIfNeeded()
        }

        /// Announces marked text, since UIKit does not ask the delegate before it changes storage.
        /// Returns whether the text can be composed.
        private func makeRoomForMarkedText() -> Bool {
            attachEditingSessionIfNeeded()
            return editingSession.makeRoomForMarkedText(replacing: selectedRange) != nil
        }

        /// Ends the composition when its marked text is committed, rather than at the next text or
        /// selection change.
        override public func unmarkText() {
            super.unmarkText()
            notifyCompositionEndIfNeeded()
        }

        /// Commits a composition still in progress when the view leaves its window, so it ends.
        override public func willMove(toWindow newWindow: UIWindow?) {
            if newWindow !== window, markedTextRange != nil {
                unmarkText()
            }
            super.willMove(toWindow: newWindow)
        }

        override public func replace(_ range: UITextRange, withText text: String) {
            applyEdit(replacing: nsRange(of: range), with: text) {
                super.replace(range, withText: text)
            }
        }

        override public func replace(_ range: UITextRange, withAttributedText attributedText: NSAttributedString) {
            applyEdit(replacing: nsRange(of: range), with: attributedText.string) {
                super.replace(range, withAttributedText: attributedText)
            }
        }

        /// UIKit would insert a placeholder into the text without announcing it, which would become part
        /// of the document. The caret stands in for it until the dictated text is inserted.
        override public var insertDictationResultPlaceholder: Any {
            NSObject()
        }

        override public func removeDictationResultPlaceholder(_ placeholder: Any, willInsertResult: Bool) {}

        override public func frame(forDictationResultPlaceholder placeholder: Any) -> CGRect {
            caretRect(for: selectedTextRange?.start ?? endOfDocument)
        }

        /// Like dictation, a placeholder for other expected text stays out of the document.
        override public func insertTextPlaceholder(with size: CGSize) -> UITextPlaceholder {
            UITextPlaceholder()
        }

        override public func remove(_ textPlaceholder: UITextPlaceholder) {}

        override public func deleteBackward() {
            attachEditingSessionIfNeeded()
            guard !isHandlingNativeInput, markedTextRange == nil,
                  selectedRange.location != NSNotFound else {
                super.deleteBackward()
                return
            }
            let range: NSRange
            if selectedRange.length > 0 {
                range = selectedRange
            } else if selectedRange.location > 0 {
                range = (textStorage.string as NSString).rangeOfComposedCharacterSequence(at: selectedRange.location - 1)
            } else {
                super.deleteBackward()
                return
            }
            applyEdit(replacing: range, with: "") {
                super.deleteBackward()
            }
        }

        override public func becomeFirstResponder() -> Bool {
            attachEditingSessionIfNeeded()
            let accepted = super.becomeFirstResponder()
            editingSession.onCommandStateChange?()
            return accepted
        }

        override public func didMoveToWindow() {
            super.didMoveToWindow()
            attachEditingSessionIfNeeded()
            configureNativeEditing()
        }

        override public var keyCommands: [UIKeyCommand]? {
            let commands = super.keyCommands ?? []
            return commands + [
                UIKeyCommand(
                    title: localized("Bold"),
                    action: #selector(toggleStrong),
                    input: "b",
                    modifierFlags: .command
                ),
                UIKeyCommand(
                    title: localized("Italic"),
                    action: #selector(toggleEmphasis),
                    input: "i",
                    modifierFlags: .command
                ),
                editorKeyCommand(localized("Strikethrough"), action: #selector(toggleStrikethrough), input: "x", modifierFlags: [.command, .shift]),
                editorKeyCommand(localized("Indent"), action: #selector(indentListItem), input: "\t"),
                editorKeyCommand(localized("Outdent"), action: #selector(outdentListItem), input: "\t", modifierFlags: .shift),
                editorKeyCommand(localized("Line Break"), action: #selector(insertHardLineBreak), input: "\r", modifierFlags: .shift)
            ] + (presentLinkEditor == nil ? [] : [
                editorKeyCommand(localized("Add or Edit Link"), action: #selector(presentLinkEditorFromKeyboard), input: "k", modifierFlags: .command)
            ])
        }

        private func editorKeyCommand(
            _ title: String,
            action: Selector,
            input: String,
            modifierFlags: UIKeyModifierFlags = []
        ) -> UIKeyCommand {
            let command = UIKeyCommand(title: title, action: action, input: input, modifierFlags: modifierFlags)
            command.discoverabilityTitle = title
            command.wantsPriorityOverSystemBehavior = true
            return command
        }

        override public func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            switch action {
                case #selector(toggleStrong):
                    canPerform(.toggleInline(.strong))
                case #selector(toggleEmphasis):
                    canPerform(.toggleInline(.emphasis))
                case #selector(toggleStrikethrough):
                    canPerform(.toggleInline(.strikethrough))
                case #selector(indentListItem),
                     #selector(outdentListItem):
                    // Outside a list, Tab and Shift-Tab keep their standard behavior.
                    handlesEditorShortcuts && editingSession.selectionIsInListItem
                case #selector(insertHardLineBreak):
                    handlesEditorShortcuts
                case #selector(presentLinkEditorFromKeyboard):
                    handlesEditorShortcuts && presentLinkEditor != nil && editingSession.canEditLink
                default:
                    super.canPerformAction(action, withSender: sender)
            }
        }

        fileprivate func nativeEditMenu(
            forTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard range.length > 0 else {
                return UIMenu(children: suggestedActions)
            }
            selectedRange = range
            let styles = UIMenu(title: localized("Style"), children: MarkdownEditorCommand.contextualInlineCommands.map { title, command in
                UIAction(title: title, attributes: canPerform(command) ? [] : [.disabled]) { [weak self] _ in
                    guard let self else {
                        return
                    }
                    self.selectedRange = range
                    self.perform(command)
                }
            })
            return UIMenu(children: suggestedActions + [styles])
        }

        override public func copy(_ sender: Any?) {
            guard let payload = editingSession.clipboardPayload() else {
                super.copy(sender)
                return
            }
            MarkdownEditorClipboard.write(payload, to: pasteboard)
        }

        /// Copies the selection as ``copy(_:)`` does and deletes exactly that text. A read-only editor stays unchanged.
        override public func cut(_ sender: Any?) {
            guard isEditable, let payload = editingSession.clipboardPayload() else {
                return
            }
            MarkdownEditorClipboard.write(payload, to: pasteboard)
            // `deleteBackward()` would also delete a space next to a word, which pasting doesn't add again.
            let selection = selectedRange
            editingSession.deleteText(in: selection)
            // Without its line break, a block stays and becomes selected. Pasting next must not replace it.
            if selectedRange.length > 0, selectedRange != selection {
                selectedRange = NSRange(location: selection.location, length: 0)
            }
            scrollToCaret()
        }

        override public func paste(_ sender: Any?) {
            // The plain-text fallback below must not convert a pasted marker either.
            editingSession.isPasting = true
            defer { editingSession.isPasting = false }
            guard let payload = MarkdownEditorClipboard.read(from: pasteboard), editingSession.paste(payload) else {
                super.paste(sender)
                return
            }
            scrollToCaret()
        }

        /// Pastes the plain text of the general pasteboard, without its Markdown.
        override public func pasteAndMatchStyle(_ sender: Any?) {
            pastePlainText()
        }

        /// Pastes what a paste button provides, as the paste command does.
        override public func paste(itemProviders: [NSItemProvider]) {
            paste(contentsOf: itemProviders)
        }

        @objc private func toggleStrong() {
            perform(.toggleInline(.strong))
        }

        @objc private func toggleEmphasis() {
            perform(.toggleInline(.emphasis))
        }

        @objc private func toggleStrikethrough() {
            perform(.toggleInline(.strikethrough))
        }

        @objc private func indentListItem() {
            perform(.indent)
        }

        @objc private func outdentListItem() {
            perform(.outdent)
        }

        @objc private func insertHardLineBreak() {
            // Where a hard break has no Markdown form, Shift-Return behaves like Return.
            if !editingSession.insertHardLineBreak() {
                insertText("\n")
            }
        }

        @objc private func presentLinkEditorFromKeyboard() {
            presentLinkEditor?()
        }

        /// Editor shortcuts apply only while this view itself has focus and accepts edits,
        /// so they never fire while a table cell or another view has focus.
        private var handlesEditorShortcuts: Bool {
            attachEditingSessionIfNeeded()
            return editingSession.acceptsEditorShortcuts
        }

        @objc private func textStorageDidProcessEditing() {
            storageVersion &+= 1
        }

        @objc private func toggleTaskMarker(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  let offset = taskMarkerOffset(at: recognizer.location(in: self)) else {
                return
            }
            editingSession.toggleTask(atProjectionUTF16Offset: offset)
        }

        fileprivate func textDidChange() {
            editingSession.storageDidChange()
            setNeedsLayout()
            notifyCompositionEndIfNeeded()
        }

        fileprivate func selectionDidChange() {
            editingSession.nativeSelectionDidChange()
            notifyCompositionEndIfNeeded()
        }

        fileprivate func notifyCompositionEndIfNeeded() {
            guard !markdownHasMarkedText else {
                return
            }
            editingSession.compositionDidEnd()
        }
    }

    extension UITextView {
        /// Ends a composition with the text its input method commits.
        ///
        /// Inserting that text instead would replace the marked text without the editor's own attributes,
        /// such as those of links and bold text.
        func commitMarkedText(as text: String) {
            setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
            unmarkText()
        }
    }

    /// Everything that positions task checkboxes in content coordinates.
    private struct TaskCheckboxPlacement: Equatable {
        var visibleRange: ProjectionUTF16Range
        var width: CGFloat
        var textContainerInset: UIEdgeInsets
        var storageVersion: Int
        var theme: ObjectIdentifier
        var color: CGColor
    }

    @MainActor extension MarkdownTextView: TextViewBridge {
        /// The storage mutated by UIKit and observed by the editing session.
        var markdownTextStorage: NSTextStorage {
            textStorage
        }

        /// UIKit's single selection, represented as a one-element range array.
        var markdownSelectedRanges: [NSRange] {
            get { [selectedRange] }
            set { selectedRange = newValue.first ?? NSRange(location: 0, length: 0) }
        }

        /// UIKit's attributes used when native typing inserts a character.
        var markdownTypingAttributes: [NSAttributedString.Key: Any] {
            get { typingAttributes }
            set { typingAttributes = newValue }
        }

        var markdownIsEditable: Bool {
            isEditable
        }

        var markdownIsFirstResponder: Bool {
            isFirstResponder
        }

        func takeKeyboardFocus() {
            let range = selectedRange
            _ = becomeFirstResponder()
            selectedRange = range
        }

        /// Whether UIKit currently owns a marked-text composition.
        var markdownHasMarkedText: Bool {
            markedTextRange != nil
        }

        /// Replaces projected text.
        func replaceAttributedCharacters(in range: NSRange, with replacement: NSAttributedString) {
            prepareLayout(forReplacing: range)
            markdownTextStorage.replaceCharacters(in: range, with: replacement)
            setNeedsLayout()
        }
    }

    extension MarkdownTextView: MarkdownDraggingTextView {
        var markdownEditor: MarkdownTextView? {
            self
        }

        func clipboardPayload(in range: NSRange) -> MarkdownClipboardPayload? {
            editingSession.clipboardPayload(for: [range])
        }

        func insert(_ payload: MarkdownClipboardPayload) {
            attachEditingSessionIfNeeded()
            editingSession.paste(payload)
            scrollToCaret()
        }

        func moveText(in range: NSRange, to offset: Int) {
            editingSession.moveText(in: [range], to: offset)
        }
    }

    extension MarkdownTextView {
        /// Scrolls to the heading a same-document link such as `#hello-world` points to.
        /// Returns `false`, without scrolling, for other links and unmatched fragments.
        @discardableResult func scrollToHeading(linkDestination: String) -> Bool {
            guard let range = editingSession.headingProjectionRange(forLinkDestination: linkDestination),
                  let start = position(from: beginningOfDocument, offset: range.location) else {
                return false
            }
            // `scrollRangeToVisible(_:)` does not scroll this TextKit 2 view, so scroll to the heading's line.
            scrollRectToVisible(caretRect(for: start), animated: false)
            return true
        }

        /// Shows the end of pasted text, as UIKit does after its own paste.
        private func scrollToCaret() {
            guard isScrollEnabled, let position = selectedTextRange?.end else {
                return
            }
            // Laying out makes the content as high as the new text.
            layoutIfNeeded()
            let caret = caretRect(for: position)
            let visible = bounds.inset(by: adjustedContentInset)
            // `scrollRectToVisible(_:animated:)` does not scroll this view during a paste.
            if caret.maxY > visible.maxY {
                contentOffset.y += caret.maxY - visible.maxY
            } else if caret.minY < visible.minY {
                contentOffset.y += caret.minY - visible.minY
            }
        }

        /// The action of a link in the text or a table cell that scrolls to a heading of the document, or nil
        /// for any other link.
        func headingAction(for url: URL) -> UIAction? {
            guard editingSession.headingProjectionRange(forLinkDestination: url.relativeString) != nil else {
                return nil
            }
            return UIAction { [weak self] _ in
                self?.scrollToHeading(linkDestination: url.relativeString)
            }
        }
    }

    private extension MarkdownTextView {
        func attachEditingSessionIfNeeded() {
            assert(textLayoutManager != nil)
            assert(textContainer.textLayoutManager != nil)

            guard !hasAttachedEditingSession else {
                return
            }
            super.delegate = coordinator
            linkTextAttributes = MarkdownEditorTheme.linkTextAttributes
            textDragDelegate = MarkdownTextDragging.shared
            textDropDelegate = MarkdownTextDragging.shared
            coordinator.observeUndoManager()
            NotificationCenter.default.addObserver(
                self, selector: #selector(textStorageDidProcessEditing),
                name: NSTextStorage.didProcessEditingNotification, object: textStorage
            )
            editingSession.replaceContentSizeCategory(traitCollection.preferredContentSizeCategory)
            editingSession.attach(to: self)
            hasAttachedEditingSession = true
            // Layers keep a resolved color, so checkboxes recolor as soon as the appearance changes.
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: MarkdownTextView, _) in
                view.placeTaskCheckboxes()
            }
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: MarkdownTextView, _) in
                view.editingSession.replaceContentSizeCategory(view.traitCollection.preferredContentSizeCategory)
            }
        }

        func configureNativeEditing() {
            adjustsFontForContentSizeCategory = true

            #if !os(visionOS)
                // visionOS keyboards have no input assistant.
                let bold = UIBarButtonItem(title: "B", style: .plain, target: self, action: #selector(toggleStrong))
                bold.accessibilityLabel = localized("Bold")
                let italic = UIBarButtonItem(title: "I", style: .plain, target: self, action: #selector(toggleEmphasis))
                italic.accessibilityLabel = localized("Italic")
                inputAssistantItem.leadingBarButtonGroups = [
                    UIBarButtonItemGroup(barButtonItems: [bold, italic], representativeItem: nil)
                ]
            #endif

            if taskMarkerTapGesture == nil {
                let recognizer = UITapGestureRecognizer(target: self, action: #selector(toggleTaskMarker(_:)))
                recognizer.cancelsTouchesInView = true
                recognizer.delegate = coordinator
                addGestureRecognizer(recognizer)
                taskMarkerTapGesture = recognizer
            }
        }
    }

    extension MarkdownTextView {
        func taskMarkerOffset(at point: CGPoint) -> Int? {
            guard let position = closestPosition(to: point) else {
                return nil
            }
            let offset = self.offset(from: beginningOfDocument, to: position)
            guard let range = editingSession.taskItemProjectionRange(containing: offset),
                  let anchor = taskCheckboxAnchor(at: range.location) else {
                return nil
            }
            return anchor.gutter(theme: editingSession.theme).contains(point) ? range.location : nil
        }

        /// Where the text of the task at `offset` starts.
        private func taskCheckboxAnchor(at offset: Int) -> MarkdownTaskCheckboxLayer.Anchor? {
            guard let position = position(from: beginningOfDocument, offset: offset) else {
                return nil
            }
            let textWidth = textContainer.size.width - textContainer.lineFragmentPadding
            return MarkdownTaskCheckboxLayer.Anchor(
                textRect: caretRect(for: position),
                rightToLeftEdge: editingSession.rightToLeftIndent(at: offset).map { textContainerInset.left + textWidth - $0 }
            )
        }
    }

    /// An invisible view over one drawn task checkbox that VoiceOver reads as a button toggling its task.
    ///
    /// It ignores touches, so taps still reach the text view's task-marker gesture.
    @MainActor final class MarkdownTaskCheckboxAccessibilityView: UIView {
        private weak var textView: MarkdownTextView?
        /// The projected offset of the task item's first leaf.
        private var offset = 0

        init(textView: MarkdownTextView) {
            self.textView = textView
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = true
            accessibilityTraits = .button
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        func update(offset: Int, checked: Bool, frame: CGRect) {
            self.offset = offset
            self.frame = frame
            accessibilityValue = localized(checked ? "Checked" : "Unchecked")
        }

        override var accessibilityLabel: String? {
            get { textView?.editingSession.taskCheckboxLabel(atProjectionUTF16Offset: offset) }
            set {}
        }

        override func accessibilityActivate() -> Bool {
            textView?.editingSession.toggleTask(atProjectionUTF16Offset: offset) ?? false
        }
    }

    @MainActor private final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        /// The text view whose callbacks this coordinator forwards.
        private weak var owner: MarkdownTextView?

        init(owner: MarkdownTextView) {
            self.owner = owner
        }

        func observeUndoManager() {
            // Resolve the owner's current manager in the callback because attaching
            // to a window or moving between windows can change it.
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(undoManagerDidChange(_:)),
                name: .NSUndoManagerDidUndoChange,
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(undoManagerDidChange(_:)),
                name: .NSUndoManagerDidRedoChange,
                object: nil
            )
        }

        @objc private func undoManagerDidChange(_ notification: Notification) {
            guard let owner,
                  let manager = notification.object as? UndoManager,
                  manager === owner.undoManager else {
                return
            }
            owner.editingSession.undoManagerDidChange()
        }

        func textViewDidChange(_ textView: UITextView) {
            owner?.textDidChange()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            owner?.selectionDidChange()
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            owner?.editingSession.commitComposition()
            owner?.editingSession.endUndoRun()
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            guard let owner, textView.markedTextRange == nil else {
                return true
            }
            // While it applies an edit, UIKit may also substitute text elsewhere, such as a dash.
            return owner.isHandlingNativeInput
                ? owner.editingSession.pendingEditContains(range)
                : owner.editingSession.shouldReplaceCharacters(in: range, with: text)
        }

        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            owner?.nativeEditMenu(forTextIn: range, suggestedActions: suggestedActions)
        }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case let .link(url) = textItem.content else {
                return defaultAction
            }
            return owner?.headingAction(for: url) ?? defaultAction
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldReceive touch: UITouch
        ) -> Bool {
            guard let owner else {
                return false
            }
            return owner.taskMarkerOffset(at: touch.location(in: owner)) != nil
        }
    }
#endif
