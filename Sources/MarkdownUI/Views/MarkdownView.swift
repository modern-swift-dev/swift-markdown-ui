import SwiftUI

/// A view that displays read-only Markdown content.
///
/// A `Markdown` view displays rich structured text using the Markdown syntax. It is compatible with the
/// [GitHub Flavored Markdown Spec](https://github.github.com/gfm/) and can display
/// images, headings, lists (including task lists), blockquotes, code blocks, tables, and thematic breaks,
/// besides styled text and links.
///
/// The simplest way of creating a `Markdown` view is to pass a Markdown string to the
/// ``MarkdownView/init(_:baseURL:imageBaseURL:)-(String,_,_)`` initializer.
///
/// ```swift
/// let markdownString = """
///   ## Try MarkdownUI
///
///   **MarkdownUI** is a native Markdown renderer for SwiftUI
///   compatible with the
///   [GitHub Flavored Markdown Spec](https://github.github.com/gfm/).
///   """
///
/// var body: some View {
///   MarkdownView(markdownString)
/// }
/// ```
///
/// ![](MarkdownString)
///
/// A more convenient way to create a `Markdown` view is by using the ``MarkdownView/init(baseURL:imageBaseURL:content:)``
/// initializer, which takes a Markdown content builder in which you can compose the view content, either by providing Markdown strings
/// or by using an expressive domain-specific language.
///
/// ```swift
/// var body: some View {
///   MarkdownView {
///     """
///     ## Using a Markdown Content Builder
///     Use Markdown strings or an expressive domain-specific language
///     to build the content.
///     """
///     Heading(.level2) {
///       "Try MarkdownUI"
///     }
///     Paragraph {
///       Strong("MarkdownUI")
///       " is a native Markdown renderer for SwiftUI"
///       " compatible with the "
///       InlineLink(
///         "GitHub Flavored Markdown Spec",
///         destination: URL(string: "https://github.github.com/gfm/")!
///       )
///       "."
///     }
///   }
/// }
/// ```
///
/// ![](MarkdownContentBuilder)
///
/// You can also create a ``MarkdownContent`` value in your model layer and later create a `Markdown` view by passing
/// the content value to the ``MarkdownView/init(_:baseURL:imageBaseURL:)-(MarkdownContent,_,_)`` initializer. The ``MarkdownContent``
/// value pre-parses the Markdown string preventing the view from doing this step.
///
/// ```swift
/// // Somewhere in the model layer
/// let content = MarkdownContent("You can try **CommonMark** [here](https://spec.commonmark.org/dingus/).")
///
/// // Later in the view layer
/// var body: some View {
///   MarkdownView(self.model.content)
/// }
/// ```
///
/// A `Markdown` view parses its string while it renders, which can block the user interface for a
/// large document. To parse in a background task instead, pass ``MarkdownView/ParsingMode/background`` to the
/// ``MarkdownView/init(_:parsing:baseURL:imageBaseURL:)`` initializer. The view keeps showing the
/// previous content until the new string is parsed.
///
/// ```swift
/// var body: some View {
///   MarkdownView(self.model.largeMarkdownString, parsing: .background)
/// }
/// ```
///
/// To parse in your model layer without blocking the main actor, use
/// ``MarkdownContent/init(parsing:)``.
///
/// ```swift
/// let content = await MarkdownContent(parsing: largeMarkdownString)
/// ```
///
/// ### Styling Markdown
///
/// Markdown views use a basic default theme to display the contents. For more information, read about the ``Theme/basic`` theme.
///
/// ```swift
/// MarkdownView {
///   """
///   You can quote text with a `>`.
///
///   > Outside of a dog, a book is man's best friend. Inside of a
///   > dog it's too dark to read.
///
///   – Groucho Marx
///   """
/// }
/// ```
///
/// ![](BlockquoteContent)
///
/// You can customize the appearance of Markdown content by applying different themes using the `markdownTheme(_:)` modifier.
/// For example, you can apply one of the built-in themes, like ``Theme/gitHub``, to either a Markdown view or a view hierarchy that
/// contains Markdown views.
///
/// ```swift
/// MarkdownView {
///   """
///   You can quote text with a `>`.
///
///   > Outside of a dog, a book is man's best friend. Inside of a
///   > dog it's too dark to read.
///
///   – Groucho Marx
///   """
/// }
/// .markdownTheme(.gitHub)
/// ```
///
/// ![](GitHubBlockquote)
///
/// To override a specific text style from the current theme, use the `markdownTextStyle(_:textStyle:)`
/// modifier.  The following example shows how to override the ``Theme/code`` text style.
///
/// ```swift
/// MarkdownView {
///   """
///   Use `git status` to list all new or modified files
///   that haven't yet been committed.
///   """
/// }
/// .markdownTextStyle(\.code) {
///   FontFamilyVariant(.monospaced)
///   FontSize(.em(0.85))
///   ForegroundColor(.purple)
///   BackgroundColor(.purple.opacity(0.25))
/// }
/// ```
///
/// ![](CustomInlineCode)
///
/// You can also use the `markdownBlockStyle(_:body:)` modifier to override a specific block style. For example, you can
/// override only the ``Theme/blockquote`` block style, leaving other block styles untouched.
///
/// ```swift
/// MarkdownView {
///   """
///   You can quote text with a `>`.
///
///   > Outside of a dog, a book is man's best friend. Inside of a
///   > dog it's too dark to read.
///
///   – Groucho Marx
///   """
/// }
/// .markdownBlockStyle(\.blockquote) { configuration in
///   configuration.label
///     .padding()
///     .markdownTextStyle {
///       FontCapsVariant(.lowercaseSmallCaps)
///       FontWeight(.semibold)
///       BackgroundColor(nil)
///     }
///     .overlay(alignment: .leading) {
///       Rectangle()
///         .fill(Color.teal)
///         .frame(width: 4)
///     }
///     .background(Color.teal.opacity(0.5))
/// }
/// ```
///
/// ![](CustomBlockquote)
///
/// Another way to customize the appearance of Markdown content is to create your own theme. See the documentation of the
/// ``Theme`` type for more information on this subject.
///
/// ### Customizing link behavior
///
/// When a user taps or clicks on a Markdown link, the default behavior is to open Safari. However, you can customize this behavior
/// by setting the `openURL` environment value with a custom `OpenURLAction`.
///
/// ```swift
/// MarkdownView {
///   """
///   ## Try MarkdownUI
///   **MarkdownUI** is a native Markdown renderer for SwiftUI
///   compatible with the
///   [GitHub Flavored Markdown Spec](https://github.github.com/gfm/).
///   """
/// }
/// .environment(
///   \.openURL,
///   OpenURLAction { url in
///     print("Open \(url)")
///     return .handled
///   }
/// )
/// ```
///
/// Each heading's view identifier is its GitHub anchor, such as `hello-world` for `## Hello, World!`,
/// with `-1`, `-2`, … appended to repeated headings. Inside a scroll view, a link to a heading in the same
/// content, such as `[Greeting](#hello-world)`, scrolls to that heading. Other links, and heading links
/// outside a scroll view, go to the `openURL` action. With
/// ``MarkdownBlockRenderingMode/lazyContainers``, so do links to headings in quotes and lists that don't exist yet.
public struct MarkdownView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme.text) private var text
    @Environment(\.markdownBlockRenderingMode) private var blockRenderingMode
    @State private var contentCache = MarkdownContentCache()
    @State private var colorSchemeImageCache = ColorSchemeImageCache()
    @State private var backgroundParser = BackgroundMarkdownParser()
    @State private var headingIdentifierCache = HeadingIdentifierCache()
    @State private var isInScrollView = false
    @Environment(\.openURL) private var openURL
    @Environment(\.headingAnchors) private var enclosingAnchors
    @State private var ownAnchors = HeadingAnchors()

    private enum Content {
        case parsed(MarkdownContent)
        // SwiftUI compares these to decide whether the body changed, so canonically equivalent strings must differ.
        case markdown(ByteExactString)
        case backgroundMarkdown(ByteExactString)
    }

    private let content: Content
    private let baseURL: URL?
    private let imageBaseURL: URL?

    /// Creates a Markdown view from a Markdown content value.
    /// - Parameters:
    ///   - content: The Markdown content value.
    ///   - baseURL: The base URL to use when resolving Markdown URLs. If this value is `nil`, the initializer will consider all
    ///              URLs absolute. The default is `nil`.
    ///   - imageBaseURL: The base URL to use when resolving Markdown image URLs. If this value is `nil`, the initializer will
    ///                   determine image URLs using the `baseURL` parameter. The default is `nil`.
    public init(_ content: MarkdownContent, baseURL: URL? = nil, imageBaseURL: URL? = nil) {
        self.content = .parsed(content)
        self.baseURL = baseURL
        self.imageBaseURL = imageBaseURL ?? baseURL
    }

    /// The view that displays the Markdown content with the current theme.
    public var body: some View {
        let headings = self.headingIdentifierCache.headings(in: self.blocks)
        let isInScrollView = self.isInScrollView
        let openURL = self.openURL
        let baseURL = self.baseURL
        let anchors = self.enclosingAnchors ?? self.ownAnchors
        // Only `.lazy` creates all headings of a quote or list with its row. In a lazy stack inside
        // another one, SwiftUI can miss a row that it hasn't created.
        let document = self.blockRenderingMode == .lazy && self.enclosingAnchors == nil ? anchors : nil
        return ScrollViewReader { proxy in
            TextStyleAttributesReader { attributes in
                Group {
                    if self.backgroundSource != nil, headings.blocks.isEmpty {
                        // A lazy stack doesn't run the tasks of a row without a size, and the parse is one.
                        Color.clear.frame(width: 1, height: 1)
                    } else {
                        BlockSequence(headings.blocks, renderingMode: self.blockRenderingMode, document: document)
                    }
                }
                // Marker alignment is internal to each list and never leaves the view.
                .resetMarkerWidth()
                .textStyleForegroundColor(attributes.foregroundColor)
                .background(attributes.backgroundColor)
                .modifier(RootTextStyleModifier(attributes.fontProperties?.scaledSize))
            }
            .textStyle(self.text)
            .environment(\.headingAnchors, anchors)
            .environment(\.baseURL, self.baseURL)
            .environment(\.imageBaseURL, self.imageBaseURL)
            .environment(\.openURL, OpenURLAction { url in
                // Same-document links scroll to their heading when a scroll view can show it.
                guard isInScrollView, let fragment = url.headingFragment(baseURL: baseURL), headings.identifiers.contains(fragment) else {
                    openURL(url)
                    return .handled
                }
                let row = document.flatMap { document in
                    headings.blockIndex(ofHeading: fragment).map { ContainerRowID(document: document, index: $0) }
                }
                anchors.scroll(to: fragment, in: row, with: proxy) {
                    openURL(url)
                }
                return .handled
            })
            .onGeometryChange(for: Bool.self) { geometry in
                geometry.bounds(of: .scrollView) != nil
            } action: { isInScrollView in
                self.isInScrollView = isInScrollView
            }
        }
        .task(id: self.backgroundSource) {
            if let source = self.backgroundSource {
                self.backgroundParser.parse(source)
            }
        }
        .onDisappear {
            self.backgroundParser.cancel()
        }
    }

    private var backgroundSource: ByteExactString? {
        guard case let .backgroundMarkdown(source) = self.content else {
            return nil
        }
        return source
    }

    private var blocks: [BlockNode] {
        switch self.content {
            case let .parsed(content):
                self.contentCache.clear()
                self.backgroundParser.show(content)
                return self.colorSchemeImageCache.blocks(for: content, matching: self.colorScheme)
            case let .markdown(source):
                let content = self.contentCache.content(for: source.string)
                self.backgroundParser.show(content)
                return self.colorSchemeImageCache.blocks(for: content, matching: self.colorScheme)
            case .backgroundMarkdown:
                self.contentCache.clear()
                return self.colorSchemeImageCache.blocks(for: self.backgroundParser.content, matching: self.colorScheme)
        }
    }
}

public extension MarkdownView {
    /// Creates a Markdown view from a Markdown-formatted string.
    ///
    /// Parsing occurs synchronously when the view renders. The mounted view reuses
    /// its last parsed content while the source remains unchanged.
    /// - Parameters:
    ///   - markdown: The string that contains the Markdown formatting.
    ///   - baseURL: The base URL to use when resolving Markdown URLs. If this value is `nil`, the initializer will consider all
    ///              URLs absolute. The default is `nil`.
    ///   - imageBaseURL: The base URL to use when resolving Markdown image URLs. If this value is `nil`, the initializer will
    ///                   determine image URLs using the `baseURL` parameter. The default is `nil`.
    init(_ markdown: String, baseURL: URL? = nil, imageBaseURL: URL? = nil) {
        self.content = .markdown(ByteExactString(markdown))
        self.baseURL = baseURL
        self.imageBaseURL = imageBaseURL ?? baseURL
    }

    /// Creates a Markdown view from a Markdown-formatted string, parsing it in the specified mode.
    ///
    /// Use ``MarkdownView/ParsingMode/background`` to display large documents without blocking the user interface.
    /// The view keeps showing the previous content, or nothing before the first parse finishes, until
    /// the new string is parsed.
    ///
    /// ```swift
    /// var body: some View {
    ///   MarkdownView(self.model.largeMarkdownString, parsing: .background)
    /// }
    /// ```
    ///
    /// With ``MarkdownView/ParsingMode/synchronous``, this initializer behaves like
    /// ``MarkdownView/init(_:baseURL:imageBaseURL:)-(String,_,_)``.
    /// - Parameters:
    ///   - markdown: The string that contains the Markdown formatting.
    ///   - parsing: When the view parses `markdown`.
    ///   - baseURL: The base URL to use when resolving Markdown URLs. If this value is `nil`, the initializer will consider all
    ///              URLs absolute. The default is `nil`.
    ///   - imageBaseURL: The base URL to use when resolving Markdown image URLs. If this value is `nil`, the initializer will
    ///                   determine image URLs using the `baseURL` parameter. The default is `nil`.
    init(_ markdown: String, parsing: ParsingMode, baseURL: URL? = nil, imageBaseURL: URL? = nil) {
        switch parsing {
            case .synchronous:
                self.content = .markdown(ByteExactString(markdown))
            case .background:
                self.content = .backgroundMarkdown(ByteExactString(markdown))
        }
        self.baseURL = baseURL
        self.imageBaseURL = imageBaseURL ?? baseURL
    }

    /// Creates a Markdown view composed of any number of blocks.
    ///
    /// Using this initializer, you can compose the Markdown view content either by providing Markdown strings or with an expressive
    /// domain-specific language.
    ///
    /// ```swift
    /// var body: some View {
    ///   MarkdownView {
    ///     """
    ///     ## Using a Markdown Content Builder
    ///
    ///     Use Markdown strings or an expressive domain-specific language
    ///     to build the content.
    ///     """
    ///     Heading(.level2) {
    ///       "Try MarkdownUI"
    ///     }
    ///     Paragraph {
    ///       Strong("MarkdownUI")
    ///       " is a native Markdown renderer for SwiftUI"
    ///       " compatible with the "
    ///       InlineLink(
    ///         "GitHub Flavored Markdown Spec",
    ///         destination: URL(string: "https://github.github.com/gfm/")!
    ///       )
    ///       "."
    ///     }
    ///   }
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - baseURL: The base URL to use when resolving Markdown URLs. If this value is `nil`, the initializer will consider all
    ///              URLs absolute. The default is `nil`.
    ///   - imageBaseURL: The base URL to use when resolving Markdown image URLs. If this value is `nil`, the initializer will
    ///                   determine image URLs using the `baseURL` parameter. The default is `nil`.
    ///   - content: A Markdown content builder that returns the blocks that form the Markdown content.
    init(
        baseURL: URL? = nil,
        imageBaseURL: URL? = nil,
        @MarkdownContentBuilder content: () -> MarkdownContent
    ) {
        self.init(MarkdownContent(content: content), baseURL: baseURL, imageBaseURL: imageBaseURL)
    }
}

/// Hands the view's text style down to its blocks: the text size, scaled with Dynamic Type, becomes
/// the root of the sizes below, and the background is left out because the view already paints it.
private struct RootTextStyleModifier: ViewModifier {
    private static let reference: CGFloat = 1000

    @ScaledMetric private var scaledSize: CGFloat
    /// `ScaledMetric` rounds its value, so the factor for point sizes is measured on a large one.
    @ScaledMetric(relativeTo: .body) private var scaledReference = Self.reference

    init(_ size: CGFloat?) {
        self._scaledSize = ScaledMetric(wrappedValue: size ?? FontProperties.defaultSize, relativeTo: .body)
    }

    func body(content: Content) -> some View {
        let scaledSize = self.scaledSize
        let dynamicTypeScale = self.scaledReference / Self.reference
        return content.markdownTextStyle {
            RootFontSize(scaledSize: scaledSize, dynamicTypeScale: dynamicTypeScale)
            BackgroundColor(nil)
        }
    }
}

private struct RootFontSize: TextStyle {
    let scaledSize: CGFloat
    let dynamicTypeScale: CGFloat

    func _collectAttributes(in attributes: inout AttributeContainer) {
        attributes.fontProperties?.makeRoot(scaledSize: self.scaledSize, dynamicTypeScale: self.dynamicTypeScale)
    }
}

private extension URL {
    /// The heading identifier that a same-document link points to: a `#hello-world` link, or a link to
    /// `baseURL` itself with a fragment.
    func headingFragment(baseURL: URL?) -> String? {
        guard let fragment = self.fragment(percentEncoded: false) else {
            return nil
        }
        if self.relativeString.hasPrefix("#") {
            return fragment
        }
        guard let baseURL, var components = URLComponents(url: self, resolvingAgainstBaseURL: true) else {
            return nil
        }
        components.fragment = nil
        var baseComponents = URLComponents(url: baseURL, resolvingAgainstBaseURL: true)
        baseComponents?.fragment = nil
        return components.url == baseComponents?.url ? fragment : nil
    }
}
