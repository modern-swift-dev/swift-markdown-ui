#if os(macOS) && canImport(AppKit)
    import AppKit
    internal import MarkdownUICore
    import UniformTypeIdentifiers

    /// Receives document changes made through a ``MarkdownTextView``.
    @MainActor public protocol MarkdownTextViewDelegate: AnyObject {
        /// Receives the parsed document after a user-initiated text change.
        func markdownTextView(_ textView: MarkdownTextView, didChange document: MarkdownDocument)
    }

    /// A native AppKit Markdown editor backed by TextKit 2.
    ///
    /// Create this view with `MarkdownTextView(usingTextLayoutManager: true)`.
    @MainActor public final class MarkdownTextView: NSTextView {
        /// The Markdown document currently displayed by the text view.
        public var document: MarkdownDocument {
            get {
                editingSession.document
            }
            set {
                attachEditingSessionIfNeeded()
                editingSession.replaceDocument(newValue)
            }
        }

        /// The recipient of document changes initiated in this text view.
        public weak var markdownDelegate: any MarkdownTextViewDelegate?

        /// The native text attributes used by the editor projection.
        public var editorTheme: MarkdownEditorTheme {
            get { editingSession.theme }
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

        /// Whether typing a Markdown block marker at the start of a paragraph converts it,
        /// such as `# ` to a heading or `- ` to a bulleted list. Off by default.
        ///
        /// Undo right after a conversion restores the typed characters as text.
        public var convertsMarkdownShortcuts: Bool {
            get { editingSession.convertsMarkdownShortcuts }
            set { editingSession.convertsMarkdownShortcuts = newValue }
        }

        /// Presents the SwiftUI editor's link dialog. ⌘K is handled only while it is set.
        var presentLinkEditor: (() -> Void)?

        /// The pasteboard that the editor copies to and pastes from.
        var pasteboard = NSPasteboard.general

        /// Whether the text being dragged was already moved inside this view, which AppKit would do at the end.
        private var movedDraggedText = false

        /// The empty document used before the lazy editing session attaches.
        private let initialDocument = MarkdownDocument()
        /// Prevents installing the session and native delegate more than once.
        private var hasAttachedEditingSession = false

        /// Owns the document, projection, selection mapping, and undo state.
        lazy var editingSession = MarkdownEditingSession(document: initialDocument) { [weak self] document in
            guard let self else {
                return
            }
            self.markdownDelegate?.markdownTextView(self, didChange: document)
        }

        /// The undo manager that records nothing while AppKit asks whether text may change.
        private var mutedUndoManager: UndoManager?
        /// Whether AppKit is committing marked text, which it first replaces with empty marked text.
        private var isUnmarkingText = false

        /// Forwards AppKit delegate callbacks to the editing session.
        private lazy var coordinator = Coordinator(owner: self)
        private lazy var taskCheckboxLayers: [MarkdownTaskCheckboxLayer] = []
        /// Exposes each drawn checkbox to assistive technologies.
        private lazy var taskCheckboxElements: [MarkdownTaskCheckboxAccessibilityElement] = []

        /// Changes the selection, and updates selected images while it is dragged.
        override public func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
            super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
            if stillSelecting {
                NotificationCenter.default.post(name: .markdownSelectionIsChanging, object: self)
            }
        }

        /// Lays out the text and places a checkbox beside each visible task item.
        override public func layout() {
            super.layout()
            guard hasAttachedEditingSession, window != nil else {
                return
            }
            wantsLayer = true
            var count = 0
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
            for offset in index.unitStartOffsets(in: visibleRange) {
                guard let checked = editingSession.taskCheckboxState(atProjectionUTF16Offset: offset),
                      let anchor = taskCheckboxAnchor(at: offset) else {
                    continue
                }
                if count == taskCheckboxLayers.count {
                    let checkbox = MarkdownTaskCheckboxLayer()
                    layer?.addSublayer(checkbox)
                    taskCheckboxLayers.append(checkbox)
                    taskCheckboxElements.append(MarkdownTaskCheckboxAccessibilityElement(textView: self))
                }
                taskCheckboxLayers[count].update(anchor: anchor, checked: checked, color: taskCheckboxColor, theme: editorTheme)
                taskCheckboxElements[count].update(offset: offset, checked: checked, frame: taskCheckboxLayers[count].frame)
                count += 1
            }
            while taskCheckboxLayers.count > count {
                taskCheckboxLayers.removeLast().removeFromSuperlayer()
                taskCheckboxElements.removeLast()
            }
        }

        /// Recolors the task checkboxes for the new appearance.
        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            let color = taskCheckboxColor
            for checkbox in taskCheckboxLayers {
                checkbox.strokeColor = color
            }
        }

        /// The label color in this view's appearance, which layers can't resolve themselves.
        private var taskCheckboxColor: CGColor {
            var color = NSColor.labelColor.cgColor
            effectiveAppearance.performAsCurrentDrawingAppearance {
                color = NSColor.labelColor.cgColor
            }
            return color
        }

        /// Returns the standard accessibility children followed by one checkbox for each visible task item.
        /// Pressing a checkbox toggles its task.
        override public func accessibilityChildren() -> [Any]? {
            (super.accessibilityChildren() ?? []) + taskCheckboxElements
        }

        /// Applies a structural Markdown editing command to the current selection.
        public func perform(_ command: MarkdownEditorCommand) {
            attachEditingSessionIfNeeded()
            editingSession.commitComposition()
            guard canPerform(command) else {
                return
            }
            if !editingSession.hasActiveTableSelection, window?.firstResponder !== self {
                takeKeyboardFocus()
            }
            editingSession.perform(command)
            if editingSession.hasActiveTableSelection, let cell = window?.firstResponder as? NSTextView, cell.isDescendant(of: self) {
                cell.scrollRangeToVisible(cell.selectedRange())
            }
        }

        /// Returns whether this view can apply a command to its current selection.
        public func canPerform(_ command: MarkdownEditorCommand) -> Bool {
            attachEditingSessionIfNeeded()
            return editingSession.canPerform(command)
        }

        /// Attaches the editing session if needed and tries to make this view the first responder.
        ///
        /// The view must use TextKit 2, or the app stops with a precondition failure.
        override public func becomeFirstResponder() -> Bool {
            attachEditingSessionIfNeeded()
            let accepted = super.becomeFirstResponder()
            editingSession.onCommandStateChange?()
            return accepted
        }

        /// Adds or removes strong emphasis. Does nothing when ``canPerform(_:)`` returns `false`, such as in
        /// a read-only editor.
        @IBAction public func toggleBoldface(_ sender: Any?) {
            perform(.toggleInline(.strong))
        }

        /// Adds or removes emphasis. Does nothing when ``canPerform(_:)`` returns `false`.
        @IBAction public func toggleItalics(_ sender: Any?) {
            perform(.toggleInline(.emphasis))
        }

        /// Adds or removes strikethrough. Does nothing when ``canPerform(_:)`` returns `false`.
        @IBAction public func toggleStrikethrough(_ sender: Any?) {
            perform(.toggleInline(.strikethrough))
        }

        /// Turns the current block or list into a bulleted list, removing any task checkboxes. In a bulleted
        /// list without checkboxes, it instead takes the current item out of the list.
        @IBAction public func toggleUnorderedList(_ sender: Any?) {
            perform(.convertList(.unordered))
        }

        /// Turns the current block or list into a numbered list that starts at 1, removing any task
        /// checkboxes. In a numbered list, it instead takes the current item out of the list.
        @IBAction public func toggleOrderedList(_ sender: Any?) {
            perform(.convertList(.ordered(start: 1)))
        }

        /// Always `nil`, so AppKit's own formatting, such as underline, colors and fonts, changes nothing.
        /// Markdown formatting goes through ``perform(_:)`` and actions such as ``toggleBoldface(_:)``.
        override public var rangesForUserCharacterAttributeChange: [NSValue]? { nil }
        /// Always `nil`, because Markdown doesn't store paragraph styles such as alignment.
        override public var rangesForUserParagraphAttributeChange: [NSValue]? { nil }

        /// AppKit applies writing directions without asking for the ranges above.
        /// Does nothing, because Markdown doesn't store writing directions.
        override public func makeBaseWritingDirectionNatural(_ sender: Any?) {}
        /// Does nothing, because Markdown doesn't store writing directions.
        override public func makeBaseWritingDirectionLeftToRight(_ sender: Any?) {}
        /// Does nothing, because Markdown doesn't store writing directions.
        override public func makeBaseWritingDirectionRightToLeft(_ sender: Any?) {}
        /// Does nothing, because Markdown doesn't store writing directions.
        override public func makeTextWritingDirectionNatural(_ sender: Any?) {}
        /// Does nothing, because Markdown doesn't store writing directions.
        override public func makeTextWritingDirectionLeftToRight(_ sender: Any?) {}
        /// Does nothing, because Markdown doesn't store writing directions.
        override public func makeTextWritingDirectionRightToLeft(_ sender: Any?) {}

        /// Moves left, into the table that the caret is beside.
        override public func moveLeft(_ sender: Any?) {
            moveCaret { super.moveLeft(sender) }
        }

        /// Moves right, into the table that the caret is beside.
        override public func moveRight(_ sender: Any?) {
            moveCaret { super.moveRight(sender) }
        }

        /// Moves up, into the last row of a table on the line above.
        override public func moveUp(_ sender: Any?) {
            moveCaret(toLine: .backward) { super.moveUp(sender) }
        }

        /// Moves down, into the first row of a table on the line below.
        override public func moveDown(_ sender: Any?) {
            moveCaret(toLine: .forward) { super.moveDown(sender) }
        }

        /// Starts a new list item for Return, or leaves the list from an empty item. Outside a list, Return
        /// keeps its standard behavior.
        override public func insertNewline(_ sender: Any?) {
            attachEditingSessionIfNeeded()
            guard editingSession.selectionIsInListItem, !hasMarkedText() else {
                super.insertNewline(sender)
                return
            }
            // AppKit's own list handling would only change the paragraph style of an empty line.
            insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        /// Indents the list item at the caret. Outside a list, Tab keeps its standard behavior.
        override public func insertTab(_ sender: Any?) {
            guard handlesEditorShortcuts, editingSession.selectionIsInListItem else {
                super.insertTab(sender)
                return
            }
            perform(.indent)
        }

        /// Outdents the list item at the caret, turning a top-level item into a paragraph.
        /// Outside a list, Shift-Tab keeps its standard behavior.
        override public func insertBacktab(_ sender: Any?) {
            guard handlesEditorShortcuts, editingSession.selectionIsInListItem else {
                super.insertBacktab(sender)
                return
            }
            perform(.outdent)
        }

        /// Inserts a hard line break for Shift-Return in a paragraph, and handles other keys as usual.
        override public func keyDown(with event: NSEvent) {
            // Shift-Return inserts a hard line break, saved as a trailing backslash.
            if event.charactersIgnoringModifiers == "\r",
               event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .shift,
               handlesEditorShortcuts,
               editingSession.insertHardLineBreak() {
                scrollToCaret()
                return
            }
            super.keyDown(with: event)
        }

        /// Handles ⇧⌘X for strikethrough and, inside ``MarkdownEditor``, ⌘K for the link dialog. Other key
        /// equivalents keep their standard behavior.
        override public func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard handlesEditorShortcuts else {
                return super.performKeyEquivalent(with: event)
            }
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            switch (event.charactersIgnoringModifiers?.lowercased(), modifiers) {
                case ("x", [.command, .shift]) where canPerform(.toggleInline(.strikethrough)):
                    perform(.toggleInline(.strikethrough))
                    return true
                case ("k", .command) where presentLinkEditor != nil && editingSession.canEditLink:
                    presentLinkEditor?()
                    return true
                default:
                    return super.performKeyEquivalent(with: event)
            }
        }

        /// Enables formatting and list actions only when the editor can apply them. Also titles Undo and Redo
        /// menu items after their change, and disables them while the view is read-only.
        override public func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
            switch item.action {
                case #selector(toggleBoldface(_:)):
                    canPerform(.toggleInline(.strong))
                case #selector(toggleItalics(_:)):
                    canPerform(.toggleInline(.emphasis))
                case #selector(toggleStrikethrough(_:)):
                    canPerform(.toggleInline(.strikethrough))
                case #selector(toggleUnorderedList(_:)):
                    canPerform(.convertList(.unordered))
                case #selector(toggleOrderedList(_:)):
                    canPerform(.convertList(.ordered(start: 1)))
                case #selector(undo(_:)):
                    validateUndoItem(item, title: \.undoMenuItemTitle, isAvailable: \.canUndo)
                case #selector(redo(_:)):
                    validateUndoItem(item, title: \.redoMenuItemTitle, isAvailable: \.canRedo)
                default:
                    super.validateUserInterfaceItem(item)
            }
        }

        /// Handles the Edit menu's Undo before the window does, so a read-only editor ignores it.
        @objc func undo(_ sender: Any?) {
            guard isEditable else {
                return
            }
            undoManager?.undo()
        }

        /// Handles the Edit menu's Redo before the window does, so a read-only editor ignores it.
        @objc func redo(_ sender: Any?) {
            guard isEditable else {
                return
            }
            undoManager?.redo()
        }

        /// Names the Undo or Redo menu item after the change it reverts, as the window does.
        /// The item is disabled while the editor is read-only; its history is kept.
        private func validateUndoItem(
            _ item: any NSValidatedUserInterfaceItem,
            title: KeyPath<UndoManager, String>,
            isAvailable: KeyPath<UndoManager, Bool>
        ) -> Bool {
            guard let undoManager else {
                return false
            }
            (item as? NSMenuItem)?.title = undoManager[keyPath: title]
            return isEditable && undoManager[keyPath: isAvailable]
        }

        /// Returns the standard contextual menu. When text is selected, it adds a Style submenu and, inside
        /// ``MarkdownEditor``, an item that opens the link dialog.
        override public func menu(for event: NSEvent) -> NSMenu? {
            let selection = markdownSelectedRanges
            let menu = (super.menu(for: event)?.copy() as? NSMenu) ?? NSMenu()
            if selection.contains(where: { $0.length > 0 }) {
                markdownSelectedRanges = selection
            }
            guard selectedRange.length > 0 else {
                return menu
            }
            menu.addItem(.separator())
            let styleMenu = NSMenu(title: localized("Style"))
            styleMenu.autoenablesItems = false
            for (title, command) in MarkdownEditorCommand.contextualInlineCommands {
                let item = NSMenuItem(title: title, action: #selector(performContextFormatting(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = command
                item.isEnabled = canPerform(command)
                if command == .toggleInline(.strikethrough) {
                    item.keyEquivalent = "x"
                    item.keyEquivalentModifierMask = [.command, .shift]
                }
                styleMenu.addItem(item)
            }
            let styleItem = NSMenuItem(title: localized("Style"), action: nil, keyEquivalent: "")
            styleItem.submenu = styleMenu
            menu.addItem(styleItem)
            if presentLinkEditor != nil {
                let linkItem = NSMenuItem(title: localized("Add or Edit Link…"), action: #selector(presentLinkEditorFromMenu(_:)), keyEquivalent: "k")
                linkItem.target = self
                linkItem.keyEquivalentModifierMask = .command
                menu.addItem(linkItem)
            }
            return menu
        }

        @objc private func presentLinkEditorFromMenu(_ sender: NSMenuItem) {
            presentLinkEditor?()
        }

        @objc private func performContextFormatting(_ sender: NSMenuItem) {
            guard let command = sender.representedObject as? MarkdownEditorCommand else {
                return
            }
            perform(command)
        }

        /// Toggles a task when its checkbox is clicked in an editable view, and otherwise handles the click as usual.
        override public func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if let offset = taskMarkerOffset(at: point),
               editingSession.toggleTask(atProjectionUTF16Offset: offset) {
                return
            }
            super.mouseDown(with: event)
        }

        /// Asks the editing session whether text may change, without recording AppKit's own undo
        /// step for it. The session records a step that restores the document along with the text.
        override public func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
            let undoManager = undoManager
            let outerUndoManager = mutedUndoManager
            undoManager?.disableUndoRegistration()
            mutedUndoManager = undoManager
            defer {
                mutedUndoManager = outerUndoManager
                undoManager?.enableUndoRegistration()
            }
            return super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
        }

        /// Inserts a hard line break for Control-Return in a paragraph. In other text it acts like Return.
        override public func insertLineBreak(_ sender: Any?) {
            attachEditingSessionIfNeeded()
            if !editingSession.insertHardLineBreak() {
                insertNewline(sender)
            }
        }

        /// Makes the next typed text its own undo step. Call it when you save the document, so typing
        /// afterwards marks the document as edited again.
        override public func breakUndoCoalescing() {
            super.breakUndoCoalescing()
            // AppKit may call this before the session exists.
            if hasAttachedEditingSession {
                editingSession.endUndoRun()
            }
        }

        /// Runs an edit of the session, whose undo steps are recorded even while AppKit's aren't.
        fileprivate func recordingUndo<Result>(_ edit: () -> Result) -> Result {
            let undoManager = mutedUndoManager
            undoManager?.enableUndoRegistration()
            defer { undoManager?.disableUndoRegistration() }
            return edit()
        }

        /// AppKit asks whether the first marked text may change storage before it reports marked
        /// text, so the composition is announced first, as on UIKit.
        override public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            attachEditingSessionIfNeeded()
            let replacesSelection = replacementRange.location == NSNotFound
            guard let range = editingSession.makeRoomForMarkedText(
                replacing: replacesSelection ? self.selectedRange() : replacementRange
            ) else {
                return
            }
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacesSelection ? replacementRange : range)
            if !isUnmarkingText {
                // Deleting all of its marked text cancels a composition.
                notifyCompositionEndIfNeeded()
            }
        }

        /// AppKit commits marked text here without posting a text change.
        override public func unmarkText() {
            isUnmarkingText = true
            super.unmarkText()
            isUnmarkingText = false
            notifyCompositionEndIfNeeded()
        }

        /// Commits a composition still in progress when the view leaves its window, so it ends.
        override public func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window, hasMarkedText() {
                unmarkText()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        /// Removes the undo steps of an editor that goes away, after committing marked text without a step.
        func discardUndoSteps() {
            let undoManager = undoManager
            undoManager?.disableUndoRegistration()
            editingSession.commitComposition()
            undoManager?.enableUndoRegistration()
            editingSession.removeUndoSteps()
        }

        /// Copies the selection to the general pasteboard as Markdown and plain text. Without a selection to
        /// convert, it keeps the standard behavior. Cutting copies the same way.
        override public func copy(_ sender: Any?) {
            guard let payload = editingSession.clipboardPayload() else {
                super.copy(sender)
                return
            }
            MarkdownEditorClipboard.write(payload, to: pasteboard)
        }

        /// Copies the selection as ``copy(_:)`` does and deletes it.
        override public func cut(_ sender: Any?) {
            let selection = selectedRange()
            super.cut(sender)
            // Without its line break, a block stays and becomes selected. Pasting next must not replace it.
            if selectedRange().length > 0, selectedRange() != selection {
                setSelectedRange(NSRange(location: selection.location, length: 0))
            }
        }

        /// Pastes from the general pasteboard, preferring its Markdown over its plain text, except in a
        /// code block, which takes the plain text. A read-only editor stays unchanged.
        override public func paste(_ sender: Any?) {
            if pasteContents(of: pasteboard) {
                scrollToCaret()
            }
        }

        /// Markdown and plain text, which dragging the selection and Services offer, as copying does.
        override public var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
            [NSPasteboard.PasteboardType(UTType.markdown.identifier), .string]
        }

        /// Writes the selection as Markdown or plain text.
        override public func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
            let payload = editingSession.clipboardPayload()
            guard let text = type == .string ? payload?.plainText : payload?.markdown else {
                return false
            }
            return pasteboard.setString(text, forType: type)
        }

        /// What pasting, dropping and Services read. Only the text of rich text is used, and the address of a URL.
        override public var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
            writablePasteboardTypes + [.rtfd, .rtf, .URL, .fileURL]
        }

        /// What can be dropped, which is what pasting reads.
        override public var acceptableDragTypes: [NSPasteboard.PasteboardType] {
            readablePasteboardTypes
        }

        /// Replaces the selection with the contents of a pasteboard, as pasting does. Reading a plain string
        /// leaves out the pasteboard's Markdown.
        override public func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
            pasteContents(of: pasteboard, onlyPlainText: type == .string)
        }

        /// Replaces the selection with what a service made of it. Plain text with as many lines as the selection
        /// keeps the blocks and, when only its case changed, the formatting. Anything else is pasted. Images,
        /// tables and rules stay, also when the service changed the text that stands for them.
        override public func readSelection(from pasteboard: NSPasteboard) -> Bool {
            attachEditingSessionIfNeeded()
            if isEditable, let payload = MarkdownEditorClipboard.read(from: pasteboard), payload.markdown == nil, let text = payload.plainText {
                editingSession.commitComposition()
                if editingSession.replaceSelection(withServiceText: text) {
                    return true
                }
            }
            return pasteContents(of: pasteboard)
        }

        private func pasteContents(of pasteboard: NSPasteboard, onlyPlainText: Bool = false) -> Bool {
            attachEditingSessionIfNeeded()
            guard isEditable, var payload = MarkdownEditorClipboard.read(from: pasteboard) ?? readRichTextOrURL(from: pasteboard) else {
                return false
            }
            if onlyPlainText, payload.plainText != nil {
                payload.markdown = nil
            }
            return editingSession.paste(payload)
        }

        private func readRichTextOrURL(from pasteboard: NSPasteboard) -> MarkdownClipboardPayload? {
            let richText = pasteboard.data(forType: .rtfd).flatMap { NSAttributedString(rtfd: $0, documentAttributes: nil) }
                ?? pasteboard.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
            let url = NSURL(from: pasteboard).map { ($0 as URL).pastedText }
            return (richText?.string ?? url).map { MarkdownClipboardPayload(plainText: $0) }
        }

        /// Moves the selection when it is dropped inside this view, and inserts anything else that is dropped.
        override public func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            guard isEditable, sender.draggingSource as? NSTextView === self,
                  !sender.draggingSourceOperationMask.isDisjoint(with: [.move, .generic]) else {
                return super.performDragOperation(sender)
            }
            movedDraggedText = true
            editingSession.moveText(
                in: markdownSelectedRanges.filter { $0.length > 0 },
                to: characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
            )
            return true
        }

        /// Ends a drag. Text that ``performDragOperation(_:)`` moved is not deleted once more.
        override public func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            super.draggingSession(session, endedAt: screenPoint, operation: movedDraggedText ? .copy : operation)
            movedDraggedText = false
        }
    }

    extension MarkdownTextView {
        /// Scrolls to the heading a same-document link such as `#hello-world` points to.
        /// Returns `false`, without scrolling, for other links and unmatched fragments.
        func scrollToHeading(linkDestination: String) -> Bool {
            guard let range = editingSession.headingProjectionRange(forLinkDestination: linkDestination) else {
                return false
            }
            scrollRangeToVisible(range)
            return true
        }

        /// Handles a clicked `.link` value in the text or a table cell. Returning `false` keeps AppKit's
        /// default handling for every link but one to a heading of the document.
        func scrollToHeading(link: Any) -> Bool {
            ((link as? String) ?? (link as? URL)?.relativeString).map(scrollToHeading(linkDestination:)) ?? false
        }
    }

    extension MarkdownTextView {
        /// Moves keyboard focus out of the active table, to the caret position right before or after it.
        func leaveTable(moving direction: MarkdownMoveDirection) {
            guard let path = editingSession.activeTableSelection?.path,
                  let unit = editingSession.projection.index.unit(at: path) else {
                return
            }
            window?.makeFirstResponder(self)
            setSelectedRange(NSRange(location: unit.projectionRange.location + (direction == .forward ? 1 : 0), length: 0))
        }

        /// Moves the caret natively, and into the table that it moved over or, moving by lines, reached.
        ///
        /// A table is one character. The caret can be on either side of it, where typing starts a paragraph.
        private func moveCaret(toLine direction: MarkdownMoveDirection? = nil, natively: () -> Void) {
            let start = selectedRange()
            guard start.length == 0, !hasMarkedText(), hasAttachedEditingSession else {
                return natively()
            }
            let index = editingSession.projection.index
            let startUnit = index.unit(atProjectionUTF16Offset: start.location)
            if let direction, let startUnit, startUnit.kind == .table,
               (start.location > startUnit.projectionRange.location) == (direction == .backward) {
                enterTable(startUnit, moving: direction, byLine: true)
                return
            }
            natively()
            let end = selectedRange()
            guard end.length == 0, end != start, let unit = index.unit(atProjectionUTF16Offset: end.location), unit.kind == .table else {
                return
            }
            if let direction {
                if unit.path != startUnit?.path {
                    enterTable(unit, moving: direction, byLine: true)
                }
            } else if unit.path == startUnit?.path, abs(end.location - start.location) == 1,
                      min(start.location, end.location) == unit.projectionRange.location {
                enterTable(unit, moving: end.location > start.location ? .forward : .backward, byLine: false)
            }
        }

        private func enterTable(_ unit: ProjectionUnit, moving direction: MarkdownMoveDirection, byLine: Bool) {
            guard let controller = editingSession.tableController(for: unit) else {
                return
            }
            let position = switch direction {
                case .forward: MarkdownTableCellPosition(row: 0, column: 0)
                case .backward: MarkdownTableCellPosition(row: controller.table.rows.count, column: byLine ? 0 : controller.columnCount - 1)
            }
            controller.onCellEntry?(position, direction)
        }

        func taskMarkerOffset(at point: NSPoint) -> Int? {
            let offset = characterIndexForInsertion(at: point)
            guard let range = editingSession.taskItemProjectionRange(containing: offset),
                  let anchor = taskCheckboxAnchor(at: range.location) else {
                return nil
            }
            return anchor.gutter(theme: editorTheme).contains(point) ? range.location : nil
        }

        /// Where the text of the task at `offset` starts.
        private func taskCheckboxAnchor(at offset: Int) -> MarkdownTaskCheckboxLayer.Anchor? {
            guard let window else {
                return nil
            }
            var actualRange = NSRange()
            // A caret in an empty last line would be reported at the left edge, without the line's indent.
            let screenRect = firstRect(forCharacterRange: NSRange(location: offset, length: 1), actualRange: &actualRange)
            let textWidth = textContainer.map { $0.size.width - $0.lineFragmentPadding } ?? bounds.width
            return MarkdownTaskCheckboxLayer.Anchor(
                textRect: convert(window.convertFromScreen(screenRect), from: nil),
                rightToLeftEdge: editingSession.rightToLeftIndent(at: offset).map { textContainerOrigin.x + textWidth - $0 }
            )
        }
    }

    private extension MarkdownTextView {
        /// Editor shortcuts apply only while this view itself has focus and accepts edits,
        /// so they never fire while a table cell or another view has focus.
        var handlesEditorShortcuts: Bool {
            attachEditingSessionIfNeeded()
            return editingSession.acceptsEditorShortcuts
        }

        /// Scrolls to the caret after an edit made by the session. AppKit does that only for its own edits.
        func scrollToCaret() {
            // Lines after the edit still have their old positions until they are laid out.
            textLayoutManager?.textViewportLayoutController.layoutViewport()
            scrollRangeToVisible(selectedRange())
        }

        func attachEditingSessionIfNeeded() {
            guard !hasAttachedEditingSession else {
                return
            }
            guard textLayoutManager != nil else {
                preconditionFailure("MarkdownTextView requires TextKit 2. Use init(usingTextLayoutManager: true).")
            }

            allowsUndo = true
            linkTextAttributes = MarkdownEditorTheme.linkTextAttributes
            usesFindBar = true
            delegate = coordinator
            coordinator.observeUndoManager()
            hasAttachedEditingSession = true
            editingSession.attach(to: self)
        }
    }

    /// Exposes one drawn task checkbox as a checkbox that toggles its task.
    @MainActor final class MarkdownTaskCheckboxAccessibilityElement: NSAccessibilityElement {
        /// AppKit declares the accessibility methods below nonisolated but calls them on the
        /// main thread, so they read these properties there and hop onto the main actor.
        private nonisolated(unsafe) weak var textView: MarkdownTextView?
        /// The projected offset of the task item's first leaf.
        private nonisolated(unsafe) var offset = 0

        init(textView: MarkdownTextView) {
            self.textView = textView
            super.init()
            setAccessibilityRole(.checkBox)
            setAccessibilityParent(textView)
        }

        func update(offset: Int, checked: Bool, frame: CGRect) {
            self.offset = offset
            setAccessibilityValue(NSNumber(value: checked))
            setAccessibilityFrameInParentSpace(frame)
        }

        override func accessibilityLabel() -> String? {
            let textView = textView, offset = offset
            return MainActor.assumeIsolated {
                textView?.editingSession.taskCheckboxLabel(atProjectionUTF16Offset: offset)
            }
        }

        override func accessibilityPerformPress() -> Bool {
            let textView = textView, offset = offset
            return MainActor.assumeIsolated {
                textView?.editingSession.toggleTask(atProjectionUTF16Offset: offset) ?? false
            }
        }
    }

    @MainActor private final class Coordinator: NSObject, NSTextViewDelegate {
        /// The text view whose callbacks this coordinator forwards.
        weak var owner: MarkdownTextView?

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

        func textDidChange(_ notification: Notification) {
            owner?.textDidChange()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            owner?.selectionDidChange()
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedCharRange: NSRange,
            replacementString: String?
        ) -> Bool {
            guard let replacementString else {
                return false
            }
            return allowsReplacing([affectedCharRange], with: [replacementString])
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextInRanges affectedRanges: [NSValue],
            replacementStrings: [String]?
        ) -> Bool {
            // Without replacement strings only attributes would change, which Markdown doesn't store.
            guard let replacementStrings else {
                return false
            }
            guard replacementStrings.count == affectedRanges.count else {
                return true
            }
            return allowsReplacing(affectedRanges.map(\.rangeValue), with: replacementStrings)
        }

        private func allowsReplacing(_ ranges: [NSRange], with replacements: [String]) -> Bool {
            guard let owner else {
                return true
            }
            let isNativeEdit = owner.recordingUndo {
                ranges.count > 1
                    ? owner.editingSession.shouldReplaceCharacters(in: ranges, with: replacements)
                    : owner.editingSession.shouldReplaceCharacters(in: ranges[0], with: replacements[0])
            }
            if !isNativeEdit, owner.isEditable {
                owner.scrollToCaret()
            }
            return isNativeEdit
        }

        func textView(
            _ textView: NSTextView,
            didCheckTextIn range: NSRange,
            types checkingTypes: NSTextCheckingTypes,
            options: [NSSpellChecker.OptionKey: Any],
            results: [NSTextCheckingResult],
            orthography: NSOrthography,
            wordCount: Int
        ) -> [NSTextCheckingResult] {
            textView.resultsThatKeepCode(results)
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            owner?.scrollToHeading(link: link) ?? false
        }

        func textDidEndEditing(_ notification: Notification) {
            owner?.editingSession.commitComposition()
            owner?.editingSession.endUndoRun()
        }
    }

    extension NSTextView {
        /// `results` without smart quotes, smart dashes, autocorrections and text replacements in code or HTML.
        func resultsThatKeepCode(_ results: [NSTextCheckingResult]) -> [NSTextCheckingResult] {
            let substitutions: NSTextCheckingResult.CheckingType = [.quote, .dash, .correction, .replacement]
            return results.filter { result in
                !substitutions.contains(result.resultType) || !containsCode(in: result.range)
            }
        }

        private func containsCode(in range: NSRange) -> Bool {
            guard let textStorage, NSMaxRange(range) <= textStorage.length else {
                return false
            }
            var containsCode = false
            textStorage.enumerateAttributes(in: range) { attributes, _, stop in
                if attributes[.markdownEditorCode] != nil || attributes[.markdownEditorInlineHTML] != nil {
                    containsCode = true
                    stop.pointee = true
                }
            }
            return containsCode
        }
    }

    private extension MarkdownTextView {
        func textDidChange() {
            editingSession.storageDidChange()
            needsLayout = true
            notifyCompositionEndIfNeeded()
        }

        func selectionDidChange() {
            editingSession.nativeSelectionDidChange()
            notifyCompositionEndIfNeeded()
        }

        func notifyCompositionEndIfNeeded() {
            guard !markdownHasMarkedText else {
                return
            }
            editingSession.compositionDidEnd()
        }
    }

    extension MarkdownTextView: TextViewBridge {
        /// The storage mutated by AppKit and observed by the editing session.
        var markdownTextStorage: NSTextStorage {
            guard let textStorage else {
                preconditionFailure("MarkdownTextView must have a text storage")
            }
            return textStorage
        }

        /// All native selections, expressed in projection UTF-16 offsets.
        var markdownSelectedRanges: [NSRange] {
            get {
                selectedRanges.map(\.rangeValue)
            }
            set {
                selectedRanges = newValue.map(NSValue.init(range:))
            }
        }

        /// AppKit's attributes used when native typing inserts a character.
        var markdownTypingAttributes: [NSAttributedString.Key: Any] {
            get { typingAttributes }
            set { typingAttributes = newValue }
        }

        var markdownIsEditable: Bool {
            isEditable
        }

        var markdownIsFirstResponder: Bool {
            window?.firstResponder === self
        }

        func takeKeyboardFocus() {
            let ranges = selectedRanges
            window?.makeFirstResponder(self)
            selectedRanges = ranges
        }

        /// Whether AppKit currently owns a marked-text composition.
        var markdownHasMarkedText: Bool {
            hasMarkedText()
        }

        /// Replaces projected text without adding the projection refresh to undo history.
        func replaceAttributedCharacters(in range: NSRange, with replacement: NSAttributedString) {
            let undoManager = undoManager
            let wasUndoRegistrationEnabled = undoManager?.isUndoRegistrationEnabled ?? false
            if wasUndoRegistrationEnabled {
                undoManager?.disableUndoRegistration()
            }
            prepareLayout(forReplacing: range)
            markdownTextStorage.replaceCharacters(in: range, with: replacement)
            needsLayout = true
            if wasUndoRegistrationEnabled {
                undoManager?.enableUndoRegistration()
            }
        }
    }
#endif
