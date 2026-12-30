import Foundation
internal import MarkdownUICore

#if os(iOS) || os(visionOS)
    import UIKit

    /// The image type returned by image providers on UIKit platforms.
    public typealias MarkdownEditorPlatformImage = UIImage
#elseif canImport(AppKit)
    import AppKit

    /// The image type returned by image providers on AppKit.
    public typealias MarkdownEditorPlatformImage = NSImage
#endif

/// The Markdown fields that describe an image reference.
public struct MarkdownImageMetadata: Hashable, Sendable {
    /// Destination URL or relative path from the Markdown image syntax.
    public var source: String
    /// Optional Markdown image title.
    public var title: String?
    /// Alternative text shown for accessibility and loading fallback.
    public var altText: String

    /// Creates image metadata from its Markdown fields.
    public init(source: String, title: String? = nil, altText: String) {
        self.source = source
        self.title = title
        self.altText = altText
    }

    static func altText(for content: [MarkdownInline]) -> String {
        content.map { inline in
            switch inline {
                case let .text(value),
                     let .code(value),
                     let .html(value): value
                case .softBreak,
                     .lineBreak: "\n"
                case let .emphasis(children),
                     let .strong(children),
                     let .strikethrough(children),
                     let .link(_, _, children),
                     let .image(_, _, children): altText(for: children)
            }
        }.joined()
    }
}

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// A type that loads the images a Markdown editor displays.
    ///
    /// Set a provider with the `markdownEditorImageProvider(_:)` modifier, or the `imageProvider` property
    /// of a `MarkdownTextView`. There is none by default, and images then show their alternative text, as
    /// they do while loading and after ``image(for:)`` throws. Editors request only URLs that the image
    /// loading policy allows.
    ///
    /// Editors tell providers apart by identity, so keep one instance, for example in `@State`, instead
    /// of creating one each time a view's body is evaluated.
    @MainActor public protocol MarkdownEditorImageProvider: AnyObject, Sendable {
        /// Loads a platform image for a resolved image URL.
        func image(for url: URL) async throws -> MarkdownEditorPlatformImage
    }

    /// Loads remote image data with `URLSession` and decodes it as a platform image.
    ///
    /// Images are decoded off the main actor at the resolution image attachments display them,
    /// while keeping the point size that native platform decoding reports. Downloads use a
    /// dedicated URL session with its own HTTP cache, limited to 20 MB in memory and 200 MB on
    /// disk. A download fails when it takes longer than 22 seconds, or when no data arrives for
    /// 15 seconds. The time it waits for its turn doesn't count.
    ///
    /// Loading fails for a response over 50 MB, and for a file in which any image, frame or page has more than
    /// 128 megapixels (128 × 1,024 × 1,024 pixels) or can't be decoded with a bitmap of at most 128 MB. That is
    /// enough for 32 megapixels in most images. It is enough for more in grayscale images and in PNG images with a
    /// palette of up to 16 colors, and for fewer in images with more than 8 bits per channel and in animations.
    /// Larger images load if their format can be read at a reduced size, as JPEG, tiled HEIC and AVIF, and most PNG
    /// images can.
    /// Only bitmap formats load. For SVG and PDF files, use a provider of your own.
    @MainActor public final class MarkdownURLSessionImageProvider: MarkdownEditorImageProvider {
        let loader: MarkdownEditorImageLoader

        /// Creates the provider.
        ///
        /// Providers created this way share one bounded cache of decoded images, so editors
        /// showing the same image reuse it instead of each keeping its own copy.
        public init() {
            self.loader = MarkdownEditorImageLoader.shared
        }

        init(loader: MarkdownEditorImageLoader) {
            self.loader = loader
        }

        /// Downloads and decodes an image, reusing decoded images cached by this provider's loader.
        public func image(for url: URL) async throws -> MarkdownEditorPlatformImage {
            try await loader.image(for: url.absoluteURL)
        }

    }

    /// Errors raised by built-in image providers.
    public enum MarkdownEditorImageProviderError: Error, Hashable, Sendable {
        /// Downloaded data could not be decoded as an image.
        case invalidImageData
    }

    /// Owns an image attachment's request for its native views, retaining a completed image
    /// across detach/reattach cycles.
    @MainActor final class MarkdownImageViewLoader {
        let provider: any MarkdownEditorImageProvider?
        let url: URL?
        /// The rule redirects must follow. A blocked URL has no provider.
        let rule: ImageURLRule
        private var task: Task<Void, Never>?
        private var image: MarkdownEditorPlatformImage?
        /// The views waiting for the request in progress, by identity.
        private var waiting: [ObjectIdentifier: @MainActor (MarkdownEditorPlatformImage) -> Void] = [:]

        init(provider: any MarkdownEditorImageProvider?, url: URL?, rule: ImageURLRule = .allowAll) {
            self.provider = provider
            self.url = url
            self.rule = rule
        }

        deinit { task?.cancel() }

        /// Calls `onLoad` with the image once it is loaded, starting the request unless one is in progress.
        func start(for view: AnyObject, onLoad: @escaping @MainActor (MarkdownEditorPlatformImage) -> Void) {
            if let image {
                onLoad(image); return
            }
            guard let provider, let url else {
                return
            }
            waiting[ObjectIdentifier(view)] = onLoad
            guard task == nil else {
                return
            }
            task = Task { @MainActor [weak self, rule] in
                do {
                    let image = try await ImageURLRule.$current.withValue(rule) {
                        try await provider.image(for: url)
                    }
                    try Task.checkCancellation()
                    guard let self else {
                        return
                    }
                    self.image = image
                    self.task = nil
                    let waiting = self.waiting.values
                    self.waiting = [:]
                    waiting.forEach { $0(image) }
                } catch {
                    guard !Task.isCancelled else {
                        return
                    }
                    self?.task = nil
                    self?.waiting = [:]
                }
            }
        }

        /// Stops waiting for `view`, and cancels the request if no view waits for it on the next turn
        /// of the main actor. A view replacing this one, as when the attachment's text is replaced or
        /// a table cell is rendered again, waits in the same turn and keeps the request.
        func cancel(for view: AnyObject) {
            waiting[ObjectIdentifier(view)] = nil
            Task { @MainActor [weak self] in
                guard let self, self.waiting.isEmpty else {
                    return
                }
                self.task?.cancel()
                self.task = nil
            }
        }
    }

    /// Keeps an image attachment's loader while the URL and provider it loads with are unchanged.
    @MainActor final class MarkdownImageRequest {
        private var loader: MarkdownImageViewLoader?

        nonisolated init() {}

        func loader(provider: any MarkdownEditorImageProvider?, url: URL?, rule: ImageURLRule) -> MarkdownImageViewLoader {
            if let loader, loader.provider === provider, loader.url == url {
                return loader
            }
            let loader = MarkdownImageViewLoader(provider: provider, url: url, rule: rule)
            self.loader = loader
            return loader
        }
    }

    /// A TextKit attachment that owns image metadata and creates a native image view.
    public final class MarkdownImageAttachment: NSTextAttachment, @unchecked Sendable {
        /// Native image views draw loaded images aspect-fit into this fixed size.
        static let imageViewSize = CGSize(width: 240, height: 160)

        /// The image view's size in a line `lineWidth` wide: ``imageViewSize``, narrowed to the line
        /// with the same 3:2 shape so it never overflows.
        static func imageViewSize(fittingLineWidth lineWidth: CGFloat) -> CGSize {
            guard lineWidth.isFinite, lineWidth > 0, lineWidth < imageViewSize.width else {
                return imageViewSize
            }
            return CGSize(width: lineWidth, height: lineWidth * imageViewSize.height / imageViewSize.width)
        }

        /// Current Markdown metadata for the attachment.
        public private(set) var metadata: MarkdownImageMetadata
        /// Original inline alt content, retained independently of its accessible text.
        var altContent: [MarkdownInline]
        /// Base URL used to resolve relative image destinations.
        public let baseURL: URL?
        /// Optional asynchronous loader for the resolved URL.
        public let imageProvider: any MarkdownEditorImageProvider?
        /// Callback invoked when a native view changes the image metadata.
        public var onChange: ((MarkdownImageMetadata) -> Void)?
        /// The editor path reported by `onChange`, updated when earlier blocks change.
        var pathReference: EditorPathReference?
        /// Decides whether native views may request ``resolvedURL`` from ``imageProvider``.
        var imageLoadingPolicy = MarkdownEditorImageLoadingPolicy.allowAll

        /// The provider native views may request ``resolvedURL`` from, or `nil` when the policy blocks it.
        var permittedImageProvider: any MarkdownEditorImageProvider? {
            guard let url = resolvedURL, !imageLoadingPolicy.allows(url) else {
                return imageProvider
            }
            return nil
        }

        /// The request of this attachment's image. Native views share it, since TextKit
        /// creates a new view each time the attachment's text is replaced.
        let imageRequest = MarkdownImageRequest()

        /// Absolute image URL after resolving `metadata.source` against `baseURL`.
        public var resolvedURL: URL? {
            URL(markdownDestination: metadata.source, relativeTo: baseURL)?.absoluteURL
        }

        /// Creates an attachment from Markdown metadata and optional URL resolution support.
        public init(
            metadata: MarkdownImageMetadata,
            baseURL: URL? = nil,
            imageProvider: any MarkdownEditorImageProvider? = nil,
            onChange: ((MarkdownImageMetadata) -> Void)? = nil
        ) {
            self.metadata = metadata
            self.altContent = [.text(metadata.altText)]
            self.baseURL = baseURL
            self.imageProvider = imageProvider
            self.onChange = onChange
            super.init(data: nil, ofType: "com.modernswiftdev.markdown-ui-editor.url-image")
            allowsTextAttachmentView = true
            lineLayoutPadding = 2
        }

        /// Restores an empty attachment from an archive. Metadata is not archived.
        public required init?(coder: NSCoder) {
            self.metadata = MarkdownImageMetadata(source: "", altText: "")
            self.altContent = []
            self.baseURL = nil
            self.imageProvider = nil
            self.onChange = nil
            super.init(coder: coder)
            allowsTextAttachmentView = true
        }

        /// Replaces image metadata and notifies the projection owner when it changes.
        public func updateMetadata(_ metadata: MarkdownImageMetadata) {
            guard self.metadata != metadata else {
                return
            }
            if self.metadata.altText != metadata.altText {
                altContent = [.text(metadata.altText)]
            }
            self.metadata = metadata
            onChange?(metadata)
        }

        /// Sizes the image view for the line it is laid out in, inside the indent of a list or quote.
        /// TextKit 2 asks for this too, and a table measuring its cells' text asks for it with an
        /// unlimited line.
        override public func attachmentBounds(
            for textContainer: NSTextContainer?,
            proposedLineFragment lineFrag: CGRect,
            glyphPosition position: CGPoint,
            characterIndex charIndex: Int
        ) -> CGRect {
            // The proposed line is as wide as the text container, so it includes the indent.
            let lineWidth = max(1, lineFrag.width - Self.indent(at: charIndex, in: textContainer))
            return CGRect(origin: .zero, size: Self.imageViewSize(fittingLineWidth: lineWidth))
        }

        /// The indent that TextKit 2 lays out a paragraph with, which for a list differs from the indent in
        /// the text storage.
        private static func indent(at charIndex: Int, in textContainer: NSTextContainer?) -> CGFloat {
            guard let contentManager = textContainer?.textLayoutManager?.textContentManager,
                  let location = contentManager.location(contentManager.documentRange.location, offsetBy: charIndex) else {
                return 0
            }
            var indent: CGFloat = 0
            contentManager.enumerateTextElements(from: location) { element in
                if let text = (element as? NSTextParagraph)?.attributedString, text.length > 0 {
                    indent = (text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? 0
                }
                return false
            }
            return indent
        }

        #if os(iOS) || os(visionOS)
            /// Returns a UIKit attachment view provider for this image.
            override public func viewProvider(
                for parentView: UIView?,
                location: any NSTextLocation,
                textContainer: NSTextContainer?
            ) -> NSTextAttachmentViewProvider? {
                MarkdownImageAttachmentViewProvider(
                    textAttachment: self,
                    parentView: parentView,
                    textLayoutManager: textContainer?.textLayoutManager,
                    location: location
                )
            }
        #elseif canImport(AppKit)
            /// Returns an AppKit attachment view provider for this image.
            override public func viewProvider(
                for parentView: NSView?,
                location: any NSTextLocation,
                textContainer: NSTextContainer?
            ) -> NSTextAttachmentViewProvider? {
                MarkdownImageAttachmentViewProvider(
                    textAttachment: self,
                    parentView: parentView,
                    textLayoutManager: textContainer?.textLayoutManager,
                    location: location
                )
            }
        #endif
    }
#endif

#if os(iOS) || os(visionOS)
    /// Creates the UIKit view for a `MarkdownImageAttachment` and starts image loading.
    public final class MarkdownImageAttachmentViewProvider: NSTextAttachmentViewProvider {
        /// Creates and starts loading the native UIKit image view.
        override public func loadView() {
            guard let attachment = textAttachment as? MarkdownImageAttachment else {
                view = nil
                return
            }
            let altText = attachment.metadata.altText
            let request = attachment.imageRequest
            let provider = attachment.permittedImageProvider
            let url = attachment.resolvedURL
            let rule = attachment.imageLoadingPolicy.rule
            let imageView = MainActor.assumeIsolated {
                UIKitMarkdownImageView(altText: altText, loader: request.loader(provider: provider, url: url, rule: rule))
            }
            tracksTextAttachmentViewBounds = true
            view = imageView
        }
    }

    @MainActor private final class UIKitMarkdownImageView: UIView {
        private let imageView = UIImageView()
        private let altLabel = UILabel()
        private let loader: MarkdownImageViewLoader

        init(altText: String, loader: MarkdownImageViewLoader) {
            self.loader = loader
            super.init(frame: CGRect(origin: .zero, size: MarkdownImageAttachment.imageViewSize))
            isAccessibilityElement = true
            accessibilityLabel = altText
            accessibilityTraits = .image

            imageView.contentMode = .scaleAspectFit
            imageView.translatesAutoresizingMaskIntoConstraints = false
            altLabel.text = altText
            altLabel.textColor = .secondaryLabel
            altLabel.font = .preferredFont(forTextStyle: .caption1)
            altLabel.textAlignment = .center
            altLabel.numberOfLines = 2
            altLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(imageView)
            addSubview(altLabel)
            // TextKit sets this view's frame, starting from its initial size.
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
                imageView.topAnchor.constraint(equalTo: topAnchor),
                imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
                altLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                altLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                altLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
            loadImage()
        }

        required init?(coder: NSCoder) {
            nil
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                loader.cancel(for: self)
            } else {
                loadImage()
            }
        }

        private func loadImage() {
            loader.start(for: self) { [weak self] image in self?.show(image) }
        }

        func show(_ image: UIImage) {
            imageView.image = image
            altLabel.isHidden = true
        }
    }
#elseif canImport(AppKit)
    /// Creates the AppKit view for a `MarkdownImageAttachment` and starts image loading.
    public final class MarkdownImageAttachmentViewProvider: NSTextAttachmentViewProvider {
        /// Creates and starts loading the native AppKit image view.
        override public func loadView() {
            guard let attachment = textAttachment as? MarkdownImageAttachment else {
                view = nil
                return
            }
            let altText = attachment.metadata.altText
            let request = attachment.imageRequest
            let provider = attachment.permittedImageProvider
            let url = attachment.resolvedURL
            let rule = attachment.imageLoadingPolicy.rule
            let imageView = MainActor.assumeIsolated {
                AppKitMarkdownImageView(altText: altText, request: request, loader: request.loader(provider: provider, url: url, rule: rule))
            }
            tracksTextAttachmentViewBounds = true
            view = imageView
        }
    }

    extension Notification.Name {
        /// Posted by the editor's text views while the selection is dragged, when AppKit doesn't post
        /// `NSTextView.didChangeSelectionNotification`.
        static let markdownSelectionIsChanging = Notification.Name("MarkdownUIEditor.selectionIsChanging")
    }

    /// Tints a selected image, which covers the selection color that the text view draws behind it.
    @MainActor private final class SelectionTintView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.selectedTextBackgroundColor.withAlphaComponent(0.5).setFill()
            bounds.fill(using: .sourceOver)
        }
    }

    @MainActor private final class AppKitMarkdownImageView: NSView {
        private let imageView = NSImageView()
        private let altLabel = NSTextField(wrappingLabelWithString: "")
        private let selectionTint = SelectionTintView()
        private let loader: MarkdownImageViewLoader
        /// Identifies this view's attachment in the text.
        private let request: MarkdownImageRequest
        private static let selectionNotifications = [NSTextView.didChangeSelectionNotification, .markdownSelectionIsChanging]

        init(altText: String, request: MarkdownImageRequest, loader: MarkdownImageViewLoader) {
            self.request = request
            self.loader = loader
            super.init(frame: NSRect(origin: .zero, size: MarkdownImageAttachment.imageViewSize))
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel(altText)

            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            imageView.translatesAutoresizingMaskIntoConstraints = false
            altLabel.stringValue = altText
            altLabel.textColor = .secondaryLabelColor
            altLabel.font = .preferredFont(forTextStyle: .caption1)
            altLabel.alignment = .center
            altLabel.maximumNumberOfLines = 2
            altLabel.cell?.truncatesLastVisibleLine = true
            altLabel.isSelectable = false
            altLabel.translatesAutoresizingMaskIntoConstraints = false
            selectionTint.isHidden = true
            selectionTint.frame = bounds
            selectionTint.autoresizingMask = [.width, .height]
            addSubview(imageView)
            addSubview(altLabel)
            addSubview(selectionTint)
            // TextKit sets this view's frame, starting from its initial size.
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
                imageView.topAnchor.constraint(equalTo: topAnchor),
                imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
                altLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                altLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                altLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
            loadImage()
        }

        required init?(coder: NSCoder) {
            nil
        }

        /// Shows no accessibility children, because this view is the image's one element.
        override func accessibilityChildren() -> [Any]? {
            []
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for name in Self.selectionNotifications {
                NotificationCenter.default.removeObserver(self, name: name, object: nil)
            }
            if window == nil {
                loader.cancel(for: self)
            } else {
                loadImage()
                for name in Self.selectionNotifications {
                    NotificationCenter.default.addObserver(self, selector: #selector(updateSelection), name: name, object: textView)
                }
                updateSelection()
            }
        }

        /// The editor or table cell showing this view.
        private var textView: NSTextView? {
            sequence(first: self as NSView, next: \.superview).lazy.compactMap { $0 as? NSTextView }.first
        }

        @objc private func updateSelection() {
            var isSelected = false
            if let textView, let storage = textView.textStorage {
                let text = NSRange(location: 0, length: storage.length)
                for value in textView.selectedRanges {
                    storage.enumerateAttribute(.attachment, in: NSIntersectionRange(value.rangeValue, text)) { value, _, stop in
                        if (value as? MarkdownImageAttachment)?.imageRequest === request {
                            isSelected = true
                            stop.pointee = true
                        }
                    }
                }
            }
            // Without an image, the selection color is visible behind the alternative text.
            selectionTint.isHidden = !isSelected || imageView.image == nil
        }

        private func loadImage() {
            loader.start(for: self) { [weak self] image in self?.show(image) }
        }

        func show(_ image: NSImage) {
            imageView.image = image
            altLabel.isHidden = true
            updateSelection()
        }
    }
#endif
// Creates an image attachment and configures its native view support.
// Restores an empty attachment from an archive. Metadata is not archived.
