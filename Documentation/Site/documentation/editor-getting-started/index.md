---
title: "Get started with the editor"
description: "Add MarkdownUIEditor and let people edit Markdown as formatted text."
group: Start
order: 2
---

# Get started with the editor

`MarkdownEditor` is a text view that shows formatted text and stores Markdown. People see bold text and checkboxes instead of `**` and `[ ]`. It works on iOS, macOS, Mac Catalyst, and visionOS.

![The editor with a large heading, a paragraph with bold, italic, and struck text, an indented quote, a numbered list, two checkboxes, and a line of code](editor.png)

The editor is a library of its own. You can use it without `MarkdownUI`, which only shows Markdown.

## Installation

Add the package as in [Getting started](/docs/swift-markdown-ui/documentation/getting-started/#installation). Then add the `MarkdownUIEditor` library to your target:

```swift title="Package.swift"
.target(
    name: "App",
    dependencies: [
        .product(name: "MarkdownUIEditor", package: "swift-markdown-ui")
    ]
)
```

## Edit a string

Give the editor a binding to your Markdown:

```swift title="NotesEditor.swift"
import MarkdownUIEditor
import SwiftUI

struct NotesEditor: View {
    @State private var markdown = "# Notes\n\nStart writing."

    var body: some View {
        MarkdownEditor(markdown: $markdown)
            .markdownEditorTheme(.gitHub)
    }
}
```

After each edit, the binding receives the new Markdown. The editor writes it in its own way: the meaning stays the same, but signs and spaces can differ from the text that you loaded.

A toolbar below the text has buttons for styles, lists, tables, links, and images:

![The view from the example on macOS: the heading Notes, a line of text, and a row of eight buttons at the bottom](toolbar.png)

Formatted text stays formatted while people edit it. Text that they type inside a bold part becomes bold too:

![The editor with the words bold selection selected. They are bold, and no Markdown signs are visible](editor-selection.png)

Tables are grids with cells to type in:

![A table in the editor with a header and two rows. Long text wraps inside its cell](editor-table.png)

## Edit a structured document

To read or change parts of a document in code, bind a `MarkdownDocument` instead. Its blocks are Swift enums:

```swift
struct DocumentEditor: View {
    @State private var document = MarkdownDocument(markdown: "# Shopping\n\n- [ ] Milk")

    var body: some View {
        VStack {
            MarkdownEditor(document: $document)
            Button("Add coffee") {
                document.blocks.append(.paragraph([.text("Pick up coffee too.")]))
            }
        }
    }
}
```

`document.markdown` gives you the Markdown. Choose this binding also when people can leave empty paragraphs, because Markdown can't store them.

## Show a preview

To show the result with a `MarkdownView`, add both libraries and use the same string:

```swift
import MarkdownUI

struct EditorWithPreview: View {
    @State private var markdown = "# Notes"

    var body: some View {
        HStack(spacing: 0) {
            MarkdownEditor(markdown: $markdown)
            Divider()
            ScrollView {
                MarkdownView(markdown)
                    .markdownTheme(.gitHub)
                    .padding()
            }
        }
    }
}
```

The two libraries have separate themes. `markdownTheme(_:)` changes the view, and `markdownEditorTheme(_:)` changes the editor.

## Next steps

In these guides:

- [Change the editor's behavior](/docs/swift-markdown-ui/documentation/editor-options/): theme, read-only mode, shortcuts, and images.
- [Add your own formatting buttons](/docs/swift-markdown-ui/documentation/editor-toolbar/)

In the articles of the API reference:

- [SwiftUI editor](/docs/swift-markdown-ui/documentation/markdownuieditor/swiftui-editor/): how bindings work, also when they reject or delay an edit.
- [Markdown documents](/docs/swift-markdown-ui/documentation/markdownuieditor/markdown-documents/): what a document keeps.
- [Native text views](/docs/swift-markdown-ui/documentation/markdownuieditor/native-text-views/): use the editor with UIKit or AppKit.
- [Content behavior](/docs/swift-markdown-ui/documentation/markdownuieditor/content-behavior/): typing, copy and paste, undo, and the Markdown that the editor writes.
- [Tables, images, and HTML](/docs/swift-markdown-ui/documentation/markdownuieditor/tables-images-and-html/)
- [Platform behavior](/docs/swift-markdown-ui/documentation/markdownuieditor/platform-behavior/): Dynamic Type, languages, and differences between systems.

The [example app](https://github.com/modern-swift-dev/swift-markdown-ui/tree/main/Examples/Editor) has the editor for iOS and macOS.
