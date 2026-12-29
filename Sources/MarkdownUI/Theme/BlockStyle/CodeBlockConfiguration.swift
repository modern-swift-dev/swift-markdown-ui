import SwiftUI

/// The properties of a Markdown code block.
///
/// The theme ``Theme/codeBlock`` block style receives a `CodeBlockConfiguration`
/// input in its `body` closure.
public struct CodeBlockConfiguration: Sendable {
    /// A type-erased view of a Markdown code block.
    public struct Label: View {
        init(_ label: some View) {
            self.body = AnyView(label)
        }

        /// The wrapped code block view.
        public let body: AnyView
    }

    /// The code block language, if present.
    public let language: String?

    /// The code block contents.
    public let content: String

    /// The code block view.
    ///
    /// Its lines are always laid out left to right, because indentation is part of the code. A horizontal
    /// scroll view around it needs the same `layoutDirection`, so that long lines open at their start in
    /// a right-to-left app.
    public let label: Label
}
