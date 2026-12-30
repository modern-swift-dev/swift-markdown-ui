internal import MarkdownUICore
import SwiftUI

extension Sequence<InlineNode> {
    func renderText(
        baseURL: URL?,
        textStyles: InlineTextStyles,
        images: [RawImageData: Image],
        softBreakMode: SoftBreak.Mode,
        attributes: AttributeContainer
    ) -> Text {
        var renderer = TextInlineRenderer(
            baseURL: baseURL,
            textStyles: textStyles,
            images: images,
            softBreakMode: softBreakMode,
            attributes: attributes
        )
        renderer.render(self)
        return renderer.finish()
    }
}

/// Marks a loaded inline image that is the content of a link, so `InlineText` can make it tappable.
struct InlineImageLink: TextAttribute {
    let url: URL
    let label: String
}

struct TextInlineRenderer {
    /// The number of images that a text shows. The images after that show their alternative text.
    ///
    /// The memory that Core Text needs to break lines grows with the number of images times the number of lines.
    static let maximumImageCount = 1000

    private var chunks = [Text("")]
    private var pendingText = AttributedString()
    /// Consecutive fragments with the same attributes, not yet in `pendingText`.
    private var pendingRun = ""
    private var pendingRunAttributes = AttributeContainer()
    /// The font most recently resolved from font properties, reused by later runs.
    private var resolvedFont: (properties: FontProperties, font: Font)?
    private(set) var textChunkCount = 0
    private var imageCount = 0

    private let baseURL: URL?
    private let textStyles: InlineTextStyles
    private let images: [RawImageData: Image]
    private let softBreakMode: SoftBreak.Mode
    private var attributes: AttributeContainer
    private var shouldSkipNextWhitespace = false
    /// The attributes of a line break that waits for content to follow it. A break that ends the
    /// text is dropped, as it would add an empty line.
    private var heldLineBreak: AttributeContainer?

    init(
        baseURL: URL?,
        textStyles: InlineTextStyles,
        images: [RawImageData: Image],
        softBreakMode: SoftBreak.Mode,
        attributes: AttributeContainer
    ) {
        self.baseURL = baseURL
        self.textStyles = textStyles
        self.images = images
        self.softBreakMode = softBreakMode
        self.attributes = attributes
    }

    mutating func render(_ inlines: some Sequence<InlineNode>) {
        for inline in inlines {
            self.render(inline)
        }
    }

    mutating func finish() -> Text {
        self.flushText()
        return self.chunks.joined()
    }

    private mutating func render(_ inline: InlineNode) {
        switch inline {
            case let .text(content):
                self.renderText(content)
            case .softBreak:
                self.renderSoftBreak()
            case .lineBreak:
                self.renderLineBreak()
            case let .code(content):
                self.renderCode(content)
            case let .html(content):
                self.renderHTML(content)
            case let .emphasis(children):
                self.renderStyled(children, style: self.textStyles.emphasis)
            case let .strong(children):
                self.renderStyled(children, style: self.textStyles.strong)
            case let .strikethrough(children):
                self.renderStyled(children, style: self.textStyles.strikethrough)
            case let .link(destination, _, children):
                self.renderLink(destination: destination, children: children)
            case let .image(source, title, children):
                self.renderImage(source: source, title: title, children: children)
        }
    }

    private mutating func renderText(_ text: String) {
        var text = text

        if self.shouldSkipNextWhitespace {
            self.shouldSkipNextWhitespace = false
            // HTML keeps other spaces, such as no-break and ideographic ones.
            text = String(text.unicodeScalars.drop(while: { $0 == " " || $0 == "\t" }))
        }

        self.append(text)
    }

    private mutating func renderSoftBreak() {
        switch self.softBreakMode {
            case .space where self.shouldSkipNextWhitespace:
                self.shouldSkipNextWhitespace = false
            case .space:
                self.append(" ")
            case .lineBreak:
                self.renderLineBreak()
        }
    }

    private mutating func renderLineBreak() {
        self.appendHeldLineBreak()
        self.heldLineBreak = self.attributes
        self.shouldSkipNextWhitespace = true
    }

    private mutating func renderCode(_ code: String) {
        self.shouldSkipNextWhitespace = false
        let savedAttributes = self.attributes
        self.attributes = self.textStyles.code.mergingAttributes(self.attributes)
        self.append(code)
        self.attributes = savedAttributes
    }

    private mutating func renderHTML(_ html: String) {
        let tag = HTMLTag(html)

        switch tag?.name.lowercased() {
            case "br":
                self.renderLineBreak()
            default:
                self.renderText(html)
        }
    }

    private mutating func renderStyled(_ children: [InlineNode], style: TextStyle) {
        let savedAttributes = self.attributes
        self.attributes = style.mergingAttributes(self.attributes)
        self.render(children)
        self.attributes = savedAttributes
    }

    private mutating func renderLink(destination: String, children: [InlineNode]) {
        let savedAttributes = self.attributes
        self.attributes = self.textStyles.link.mergingAttributes(self.attributes)
        self.attributes.link = URL(markdownDestination: destination, relativeTo: self.baseURL)
        self.render(children)
        self.attributes = savedAttributes
    }

    private mutating func renderImage(source: String, title: String, children: [InlineNode]) {
        let data = RawImageData(source: source, alt: children.renderPlainText(), title: title)

        self.imageCount += 1
        if self.imageCount <= Self.maximumImageCount, let image = self.images[data] {
            self.shouldSkipNextWhitespace = false
            self.appendHeldLineBreak()
            self.flushText()
            // Text drops link attributes from images, so the link is drawn over them instead.
            if let url = self.attributes.link {
                self.chunks.append(Text(image).customAttribute(InlineImageLink(url: url, label: data.alt)))
            } else {
                self.chunks.append(Text(image))
            }
        } else {
            self.renderText(data.alt)
        }
    }

    private mutating func append(_ text: String) {
        guard !text.isEmpty else {
            return
        }
        self.appendHeldLineBreak()
        self.append(text, attributes: self.attributes)
    }

    private mutating func appendHeldLineBreak() {
        if let attributes = self.heldLineBreak {
            self.heldLineBreak = nil
            self.append("\n", attributes: attributes)
        }
    }

    private mutating func append(_ text: String, attributes: AttributeContainer) {
        // Fragments with identical attributes form a single run of the attributed
        // string anyway, so join their text and build the run once.
        if attributes != self.pendingRunAttributes {
            self.appendPendingRun()
            self.pendingRunAttributes = attributes
        }
        self.pendingRun += text
    }

    private mutating func appendPendingRun() {
        guard !self.pendingRun.isEmpty else {
            return
        }
        // Keep the inherited attributes unresolved so nested styles can still modify
        // font properties. Resolve only the run being appended.
        var attributes = self.pendingRunAttributes
        if let fontProperties = attributes.fontProperties {
            attributes.font = self.font(for: fontProperties)
            attributes.fontProperties = nil
        }
        self.pendingText.append(AttributedString(self.pendingRun, attributes: attributes))
        self.pendingRun = ""
    }

    private mutating func font(for properties: FontProperties) -> Font {
        if let resolvedFont = self.resolvedFont, resolvedFont.properties == properties {
            return resolvedFont.font
        }
        let font = Font.withProperties(properties)
        self.resolvedFont = (properties, font)
        return font
    }

    private mutating func flushText() {
        self.appendPendingRun()
        guard !self.pendingText.characters.isEmpty else {
            return
        }
        self.chunks.append(Text(self.pendingText))
        self.pendingText = AttributedString()
        self.textChunkCount += 1
    }
}

private extension [Text] {
    /// Joins the texts as a balanced tree, because SwiftUI recurses into each side of a `+`.
    func joined() -> Text {
        guard self.count > 1 else {
            return self.first ?? Text("")
        }
        let middle = self.count / 2
        return Array(self[..<middle]).joined() + Array(self[middle...]).joined()
    }
}

private extension TextStyle {
    func mergingAttributes(_ attributes: AttributeContainer) -> AttributeContainer {
        var newAttributes = attributes
        self._collectAttributes(in: &newAttributes)
        return newAttributes
    }
}
