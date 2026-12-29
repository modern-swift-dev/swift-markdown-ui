#if canImport(SwiftUI) && (os(iOS) || os(visionOS) || os(macOS))
    internal import MarkdownUICore
    import SwiftUI

    /// A SwiftUI wrapper around the platform-native Markdown editor.
    @MainActor public struct MarkdownEditor: View {
        private enum Content {
            case document(Binding<MarkdownDocument>)
            case markdown(Binding<String>)
        }

        /// The current owner's document or source binding.
        private let content: Content
        @State private var sourceCache = MarkdownEditorSourceCache()
        /// The base URL used to resolve relative image destinations.
        private let baseURL: URL?
        /// The focused command target for this editor instance.
        @StateObject private var editorContext = MarkdownEditorContext()
        /// Whether the "Add or edit link" dialog is shown, from the toolbar or ⌘K.
        @State private var showsLinkEditor = false
        @State private var linkDestination = ""
        @State private var linkTitle = ""
        @Environment(\.markdownEditorTheme) private var theme
        @Environment(\.markdownEditorShowsFormattingToolbar) private var showsFormattingToolbar
        @Environment(\.markdownEditorIsEditable) private var isEditable
        @Environment(\.markdownEditorImageProvider) private var imageProvider
        @Environment(\.markdownEditorImageLoadingPolicy) private var imageLoadingPolicy
        @Environment(\.markdownEditorConvertsMarkdownShortcuts) private var convertsMarkdownShortcuts

        /// Creates an editor for a structured Markdown document.
        public init(document: Binding<MarkdownDocument>, baseURL: URL? = nil) {
            self.content = .document(document)
            self.baseURL = baseURL
        }

        /// Creates an editor for Markdown source.
        ///
        /// The binding receives the editor's normalized Markdown after an edit.
        public init(markdown: Binding<String>, baseURL: URL? = nil) {
            self.content = .markdown(markdown)
            self.baseURL = baseURL
        }

        /// Creates a source editor that parses and serializes through a supplied cache.
        init(markdown: Binding<String>, baseURL: URL? = nil, sourceCache: MarkdownEditorSourceCache) {
            self.init(markdown: markdown, baseURL: baseURL)
            _sourceCache = State(initialValue: sourceCache)
        }

        /// The native text view and, when enabled, its SwiftUI formatting controls.
        public var body: some View {
            VStack(spacing: 0) {
                PlatformMarkdownEditor(
                    document: documentBinding,
                    theme: theme,
                    baseURL: baseURL,
                    imageProvider: imageProvider,
                    imageLoadingPolicy: imageLoadingPolicy,
                    isEditable: isEditable,
                    editorContext: editorContext,
                    convertsMarkdownShortcuts: convertsMarkdownShortcuts,
                    presentLinkEditor: presentLinkEditor
                )

                if showsFormattingToolbar {
                    MarkdownEditorFormattingToolbar(context: editorContext, presentLinkEditor: presentLinkEditor)
                }
            }
            .focusedValue(\.markdownEditorContext, editorContext)
            .alert(localized("Add or edit link"), isPresented: $showsLinkEditor) {
                TextField(localized("Link URL"), text: $linkDestination)
                TextField(localized("Title (optional)"), text: $linkTitle)
                Button(localized("Apply")) {
                    editorContext.perform(MarkdownEditorLink(destination: linkDestination, title: linkTitle).command)
                }.disabled(linkDestination.isEmpty)
                Button(localized("Cancel"), role: .cancel) {}
            }
        }

        /// Shows the link dialog. Editing a link starts from its current values; adding one starts empty.
        private func presentLinkEditor() {
            let link = editorContext.linkAtSelection
            linkDestination = link?.destination ?? ""
            linkTitle = link?.title ?? ""
            showsLinkEditor = true
        }

        private var documentBinding: Binding<MarkdownDocument> {
            switch content {
                case let .document(document):
                    sourceCache.clear()
                    return document
                case let .markdown(markdown):
                    return sourceCache.documentBinding(for: markdown)
            }
        }
    }

    /// Retains only the current source and its parsed document across binding reads.
    @MainActor final class MarkdownEditorSourceCache {
        private var cached: (source: String, document: MarkdownDocument)?
        private let parse: (String) -> MarkdownDocument
        private let serialize: (MarkdownDocument) -> String

        /// The last written source, while the binding hasn't returned it. The binding may still store it,
        /// so it must also hear of an edit that leads back to the source it returns now.
        private var unstored: String?

        init(
            parse: @escaping (String) -> MarkdownDocument = { MarkdownDocument(markdown: $0) },
            serialize: @escaping (MarkdownDocument) -> String = { $0.markdown }
        ) {
            self.parse = parse
            self.serialize = serialize
        }

        /// Adapts a source binding. The binding receives normalized Markdown after an edit.
        func documentBinding(for markdown: Binding<String>) -> Binding<MarkdownDocument> {
            Binding(
                get: { self.document(for: markdown.wrappedValue) },
                set: { document in
                    let normalized = self.source(for: document)
                    let stored = markdown.wrappedValue
                    guard stored != normalized || self.unstored != nil && self.unstored != normalized else {
                        return
                    }
                    markdown.wrappedValue = normalized
                    self.unstored = markdown.wrappedValue == stored ? normalized : nil
                }
            )
        }

        /// Serializes an editor document and remembers it as the document for that source.
        ///
        /// Reading the written source back then returns the published document
        /// itself, so the editor recognizes its own echo without reparsing it.
        /// Markdown cannot retain some editing states, such as empty paragraphs,
        /// and the published document is the one the editor already shows.
        func source(for document: MarkdownDocument) -> String {
            let source = serialize(document)
            cached = (source, document)
            return source
        }

        func document(for source: String) -> MarkdownDocument {
            if source == unstored {
                unstored = nil
            }
            if let cached, cached.source == source {
                return cached.document
            }
            cached = nil
            let document = parse(source)
            cached = (source, document)
            return document
        }

        func clear() {
            cached = nil
            unstored = nil
        }
    }

    struct MarkdownEditorFormattingToolbar: View {
        @ObservedObject var context: MarkdownEditorContext
        /// Shows the editor's link dialog, which ⌘K also presents.
        let presentLinkEditor: () -> Void
        @State private var imageSource = ""
        @State private var imageAlt = ""
        @State private var showsImageEditor = false

        var body: some View {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    commandButton("Bold", symbol: "bold", command: .toggleInline(.strong))
                    commandButton("Italic", symbol: "italic", command: .toggleInline(.emphasis))
                    commandButton("Strikethrough", symbol: "strikethrough", command: .toggleInline(.strikethrough))
                    commandButton("Inline code", symbol: "chevron.left.forwardslash.chevron.right", command: .toggleInline(.code))
                    Menu {
                        commandItem("Paragraph", command: .convertBlock(.paragraph))
                        ForEach(MarkdownHeadingLevel.allCases, id: \.self) { level in
                            commandItem("Heading \(level.rawValue)", command: .convertBlock(.heading(level)))
                        }
                        commandItem("Quote", command: .convertBlock(.blockquote))
                        commandItem("Code block", command: .convertBlock(.code(info: nil)))
                        commandItem("Horizontal rule", command: .insertThematicBreak)
                    } label: { Label(localized("Paragraph style"), systemImage: "textformat") }
                    Menu {
                        commandItem("Bulleted list", command: .convertList(.unordered))
                        commandItem("Numbered list", command: .convertList(.ordered(start: 1)))
                        commandItem("Checklist", command: .convertList(.task))
                        commandItem("Toggle checkbox", command: .toggleTask)
                        Divider()
                        commandItem("Indent", command: .indent)
                        commandItem("Outdent", command: .outdent)
                    } label: { Label(localized("Lists"), systemImage: "list.bullet") }
                    Menu {
                        commandItem("Insert table", command: .insertTable(columns: 2, bodyRows: 2))
                        Divider()
                        commandItem("Add row", command: .insertTableRow)
                        commandItem("Delete row", command: .deleteTableRow)
                        commandItem("Move row up", command: .moveTableRow(.backward))
                        commandItem("Move row down", command: .moveTableRow(.forward))
                        Divider()
                        commandItem("Add column", command: .insertTableColumn)
                        commandItem("Delete column", command: .deleteTableColumn)
                        commandItem("Move column left", command: .moveTableColumn(.backward))
                        commandItem("Move column right", command: .moveTableColumn(.forward))
                        Divider()
                        commandItem("Align left", command: .setTableColumnAlignment(.left))
                        commandItem("Align center", command: .setTableColumnAlignment(.center))
                        commandItem("Align right", command: .setTableColumnAlignment(.right))
                    } label: { Label(localized("Table"), systemImage: "tablecells") }
                    Menu {
                        Button(localized("Add or edit link"), action: presentLinkEditor)
                            .disabled(!context.commandState.canEditLink)
                        commandItem("Remove link", command: .removeLink)
                        Button(localized("Insert image")) { showsImageEditor = true }
                            .disabled(!context.commandState.canPerform(MarkdownEditorCommandState.imagePlaceholder))
                    } label: { Label(localized("Links and images"), systemImage: "link") }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .padding(8)
            }
            .alert(localized("Insert image"), isPresented: $showsImageEditor) {
                TextField(localized("Image URL"), text: $imageSource)
                TextField(localized("Alternative text"), text: $imageAlt)
                Button(localized("Insert")) {
                    context.perform(insertImageCommand)
                    imageSource = ""
                    imageAlt = ""
                }.disabled(imageSource.allSatisfy(\.isWhitespace) || !context.canPerform(insertImageCommand))
                Button(localized("Cancel"), role: .cancel) {}
            }
        }

        private var insertImageCommand: MarkdownEditorCommand {
            .insertImage(source: imageSource, title: nil, alt: imageAlt)
        }

        private func commandButton(_ title: String.LocalizationValue, symbol: String, command: MarkdownEditorCommand) -> some View {
            let title = localized(title)
            let state = context.commandState
            let isActive = state.isActive(command)
            return Button { context.perform(command) } label: { Label(title, systemImage: symbol) }
                .disabled(!state.canPerform(command))
                .tint(isActive ? Color.accentColor : Color.secondary)
                .accessibilityLabel(title)
                .accessibilityValue(localized(isActive ? "Selected" : "Not selected"))
                .help(title)
        }

        private func commandItem(_ title: String.LocalizationValue, command: MarkdownEditorCommand) -> some View {
            let title = localized(title)
            let state = context.commandState
            return Button { context.perform(command) } label: {
                if state.isActive(command) {
                    Label(title, systemImage: "checkmark")
                } else {
                    Text(title)
                }
            }
            .labelStyle(.titleAndIcon)
            .disabled(!state.canPerform(command))
        }
    }

    /// Keeps the native text view and the owner's binding in step.
    @MainActor final class MarkdownEditorCoordinator: NSObject, MarkdownTextViewDelegate {
        /// When a binding stores edits, as far as it has shown.
        private enum Storing {
            /// It hasn't stored an edit right away yet, so it may be late or never store any.
            case unknown
            /// It returns an edit as soon as it is set, so an edit it doesn't return was rejected.
            case rightAway
            /// It returned an edit only later, so it may still store any edit.
            case late
        }

        /// The binding updated after native text edits.
        private var document: Binding<MarkdownDocument>
        /// The command context bound to this native text view.
        let context: MarkdownEditorContext
        /// The value last read from the owner. Markdown source cannot retain
        /// empty editing paragraphs, so it need not equal the native document.
        private var lastBindingValue: MarkdownDocument
        private var storing = Storing.unknown

        init(document: Binding<MarkdownDocument>, context: MarkdownEditorContext) {
            self.document = document
            self.context = context
            self.lastBindingValue = document.wrappedValue
        }

        func update(
            _ binding: Binding<MarkdownDocument>,
            theme: MarkdownEditorTheme,
            baseURL: URL?,
            imageProvider: any MarkdownEditorImageProvider?,
            in textView: MarkdownTextView
        ) {
            document = binding
            let incoming = binding.wrappedValue
            var replacement = incoming != lastBindingValue ? incoming : nil
            lastBindingValue = incoming
            if let incoming = replacement, let edit = textView.editingSession.acknowledgeBindingDocument(incoming) {
                didStoreLate(edit, in: textView)
                replacement = nil
            }
            textView.editingSession.synchronizeFromBinding(
                document: replacement, theme: theme, baseURL: baseURL, imageProvider: imageProvider
            )
        }

        func markdownTextView(_ textView: MarkdownTextView, didChange document: MarkdownDocument) {
            let session = textView.editingSession
            let before = self.document.wrappedValue
            // A host that hasn't stored an earlier edit yet must also hear that this one led back to
            // the stored text.
            let isWaiting = storing != .rightAway && session.hasEarlierUnstoredEdit
            if before != document || isWaiting {
                self.document.wrappedValue = document
            }
            // Read back the binding's representation, which may normalize the
            // published document. Repeated view updates are not external edits.
            let stored = self.document.wrappedValue
            let previous = lastBindingValue
            lastBindingValue = stored
            if isWaiting, haveSameSource(stored, before), haveSameSource(stored, previous) {
                return
            }
            let edit = session.acknowledgeBindingDocument(stored, isLastEdit: !isWaiting || !haveSameSource(stored, before))
            if edit != nil, !session.hasUnstoredEdit {
                // Markdown can't hold every edit, such as an empty paragraph, and typing can lead back
                // to the stored text. So only a changed value shows that the binding stored the edit.
                if storing == .unknown, !haveSameSource(stored, before) {
                    storing = .rightAway
                }
            } else if haveSameSource(stored, previous) {
                if storing == .rightAway {
                    session.takeBackEdit()
                }
            } else if let edit {
                didStoreLate(edit, in: textView)
            } else {
                // The binding rewrote the edit, or its owner changed the value.
                session.replaceDocument(stored)
            }
        }

        /// Whether a source binding may return both documents for the same source, once as it was
        /// published and once parsed.
        private func haveSameSource(_ first: MarkdownDocument, _ second: MarkdownDocument) -> Bool {
            first == second || MarkdownDocument(markdown: first.markdown) == MarkdownDocument(markdown: second.markdown)
        }

        /// Handles a binding that returns an edit only after a later one, or after it was taken back.
        /// Only the latter is not on screen anymore.
        private func didStoreLate(_ edit: LocalEcho, in textView: MarkdownTextView) {
            if storing == .rightAway {
                textView.editingSession.showTakenBackEdit(edit)
            }
            storing = .late
        }
    }

    #if os(iOS) || os(visionOS)
        private struct PlatformMarkdownEditor: UIViewRepresentable {
            /// The binding synchronized with the UIKit editor.
            let document: Binding<MarkdownDocument>
            /// Attributes applied by the projection.
            let theme: MarkdownEditorTheme
            /// URL used for relative image references.
            let baseURL: URL?
            /// Provider used by image attachments.
            let imageProvider: any MarkdownEditorImageProvider?
            /// Decides which URLs image attachments may request.
            let imageLoadingPolicy: MarkdownEditorImageLoadingPolicy
            /// Whether the native text view accepts edits.
            let isEditable: Bool
            /// Command target installed for the focused editor.
            let editorContext: MarkdownEditorContext
            /// Whether typing Markdown block markers converts paragraphs.
            let convertsMarkdownShortcuts: Bool
            /// Presents the editor's link dialog for ⌘K.
            let presentLinkEditor: () -> Void

            func makeCoordinator() -> MarkdownEditorCoordinator {
                MarkdownEditorCoordinator(document: document, context: editorContext)
            }

            func makeUIView(context: Context) -> MarkdownTextView {
                let textView = MarkdownTextView(usingTextLayoutManager: true)
                textView.markdownDelegate = context.coordinator
                let initialDocument = document.wrappedValue
                textView.editingSession.imageLoadingPolicy = imageLoadingPolicy
                textView.editingSession.synchronizeFromBinding(
                    document: initialDocument, theme: theme, baseURL: baseURL, imageProvider: imageProvider
                )
                // Attach only after the session has its complete initial configuration.
                textView.document = initialDocument
                textView.isEditable = isEditable
                context.coordinator.context.setTextView(textView)
                textView.presentLinkEditor = presentLinkEditor
                textView.convertsMarkdownShortcuts = convertsMarkdownShortcuts
                return textView
            }

            func updateUIView(_ textView: MarkdownTextView, context: Context) {
                textView.editingSession.imageLoadingPolicy = imageLoadingPolicy
                context.coordinator.update(
                    document, theme: theme, baseURL: baseURL, imageProvider: imageProvider, in: textView
                )
                if textView.isEditable != isEditable {
                    textView.isEditable = isEditable
                }
                context.coordinator.context.setTextView(textView)
                textView.presentLinkEditor = presentLinkEditor
                textView.convertsMarkdownShortcuts = convertsMarkdownShortcuts
            }

            static func dismantleUIView(_ textView: MarkdownTextView, coordinator: MarkdownEditorCoordinator) {
                textView.markdownDelegate = nil
                textView.presentLinkEditor = nil
                coordinator.context.setTextView(nil)
            }
        }

    #elseif os(macOS)
        private struct PlatformMarkdownEditor: NSViewRepresentable {
            /// The binding synchronized with the AppKit editor.
            let document: Binding<MarkdownDocument>
            /// Attributes applied by the projection.
            let theme: MarkdownEditorTheme
            /// URL used for relative image references.
            let baseURL: URL?
            /// Provider used by image attachments.
            let imageProvider: any MarkdownEditorImageProvider?
            /// Decides which URLs image attachments may request.
            let imageLoadingPolicy: MarkdownEditorImageLoadingPolicy
            /// Whether the native text view accepts edits.
            let isEditable: Bool
            /// Command target installed for the focused editor.
            let editorContext: MarkdownEditorContext
            /// Whether typing Markdown block markers converts paragraphs.
            let convertsMarkdownShortcuts: Bool
            /// Presents the editor's link dialog for ⌘K.
            let presentLinkEditor: () -> Void

            func makeCoordinator() -> MarkdownEditorCoordinator {
                MarkdownEditorCoordinator(document: document, context: editorContext)
            }

            func makeNSView(context: Context) -> NSScrollView {
                let textView = MarkdownTextView(usingTextLayoutManager: true)
                let scrollView = NSScrollView()
                scrollView.borderType = .noBorder
                scrollView.hasVerticalScroller = true
                scrollView.autohidesScrollers = true
                textView.minSize = NSSize(width: 0, height: 0)
                textView.maxSize = NSSize(
                    width: CGFloat.greatestFiniteMagnitude,
                    height: CGFloat.greatestFiniteMagnitude
                )
                textView.isVerticallyResizable = true
                textView.isHorizontallyResizable = false
                textView.autoresizingMask = [.width]
                textView.textContainer?.containerSize = NSSize(
                    width: scrollView.contentSize.width,
                    height: CGFloat.greatestFiniteMagnitude
                )
                textView.textContainer?.widthTracksTextView = true
                scrollView.documentView = textView
                textView.markdownDelegate = context.coordinator
                let initialDocument = document.wrappedValue
                textView.editingSession.imageLoadingPolicy = imageLoadingPolicy
                textView.editingSession.synchronizeFromBinding(
                    document: initialDocument, theme: theme, baseURL: baseURL, imageProvider: imageProvider
                )
                // Attach only after the session has its complete initial configuration.
                textView.document = initialDocument
                textView.isEditable = isEditable
                context.coordinator.context.setTextView(textView)
                textView.presentLinkEditor = presentLinkEditor
                textView.convertsMarkdownShortcuts = convertsMarkdownShortcuts
                return scrollView
            }

            func updateNSView(_ scrollView: NSScrollView, context: Context) {
                guard let textView = scrollView.documentView as? MarkdownTextView else {
                    return
                }
                textView.editingSession.imageLoadingPolicy = imageLoadingPolicy
                context.coordinator.update(
                    document, theme: theme, baseURL: baseURL, imageProvider: imageProvider, in: textView
                )
                if textView.isEditable != isEditable {
                    textView.isEditable = isEditable
                }
                context.coordinator.context.setTextView(textView)
                textView.presentLinkEditor = presentLinkEditor
                textView.convertsMarkdownShortcuts = convertsMarkdownShortcuts
            }

            static func dismantleNSView(_ scrollView: NSScrollView, coordinator: MarkdownEditorCoordinator) {
                let textView = scrollView.documentView as? MarkdownTextView
                textView?.markdownDelegate = nil
                textView?.presentLinkEditor = nil
                // The window keeps its undo manager, whose steps for this editor would do nothing.
                // Leaving the window would commit marked text as another step.
                textView?.discardUndoSteps()
                coordinator.context.setTextView(nil)
            }
        }
    #endif
#endif
