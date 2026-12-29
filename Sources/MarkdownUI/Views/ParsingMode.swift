public extension MarkdownView {
    /// Controls when a Markdown view parses its Markdown-formatted string.
    enum ParsingMode: Sendable {
        /// Parses the string on the main actor while the view computes its body.
        ///
        /// The view shows the content of a new string as soon as it updates. This is the behavior of
        /// ``MarkdownView/init(_:baseURL:imageBaseURL:)-(String,_,_)``.
        case synchronous
        /// Parses the string in a background task.
        ///
        /// The view keeps showing the previous content, or nothing before the first parse finishes,
        /// until the new string is parsed. When the new string keeps the first or the last quarter
        /// of the one being parsed, as the next part of a stream or an edit does, that parse
        /// finishes and is shown, so a string that changes faster than the view can parse it still
        /// updates. Any other string cancels it, so the view doesn't show a document that you have
        /// already left. Use this mode for large documents, whose parsing would otherwise block the
        /// user interface.
        case background
    }
}
