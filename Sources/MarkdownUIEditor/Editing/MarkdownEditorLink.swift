import Foundation

/// A link's destination and title, as the link dialog shows and edits them.
struct MarkdownEditorLink: Equatable {
    var destination: String
    var title: String?

    /// Sets the link at the selection. An empty title means the link has no title.
    var command: MarkdownEditorCommand {
        .setLink(destination: destination, title: title?.isEmpty == false ? title : nil)
    }
}

#if os(iOS) || os(visionOS) || canImport(AppKit)
    extension MarkdownEditorLink {
        /// The link of text with these attributes, if any.
        init?(_ attributes: [NSAttributedString.Key: Any]) {
            guard let destination = attributes[.markdownEditorLinkDestination] as? String else {
                return nil
            }
            self.init(destination: destination, title: attributes[.markdownEditorLinkTitle] as? String)
        }
    }
#endif
