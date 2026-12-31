---
title: "Change the editor's behavior"
description: "Set the theme, hide the toolbar, make the editor read-only, turn on Markdown shortcuts, and load images."
group: Guides
order: 9
---

# Change the editor's behavior

Each option is a view modifier. It applies to every `MarkdownEditor` inside the view, so you can set it once for your app. In the examples, `noteView` is a view that contains an editor:

```swift
import MarkdownUIEditor
import SwiftUI

struct NoteView: View {
    @Binding var note: String

    var body: some View {
        MarkdownEditor(markdown: $note)
    }
}

let noteView = NoteView(note: .constant("# Note"))
```

## Choose a theme

The editor has the themes `.basic`, `.gitHub`, and `.docC`. They set fonts and colors, and follow light and dark mode. They are simpler than the themes with the same names in `MarkdownUI`.

```swift
noteView
    .markdownEditorTheme(.docC)
```

To make your own, create a `MarkdownEditorTheme` from text attributes. You can take most of them from a built-in theme. This one is for macOS. On iOS, use `UIColor`:

```swift
import AppKit

extension MarkdownEditorTheme {
    static let brand = MarkdownEditorTheme(
        bodyAttributes: basic.bodyAttributes,
        headingAttributes: basic.headingAttributes,
        codeAttributes: basic.codeAttributes,
        sourceAttributes: basic.sourceAttributes,
        linkAttributes: [.foregroundColor: NSColor.systemTeal],
        objectPlaceholderAttributes: basic.objectPlaceholderAttributes,
        adjustsFontForContentSizeCategory: true
    )
}

noteView
    .markdownEditorTheme(.brand)
```

## Hide the toolbar

```swift
noteView
    .markdownEditorShowsFormattingToolbar(false)
```

Keyboard shortcuts and the **Style** and **Table** commands in the contextual menu still work. You can also [add your own buttons](/docs/swift-markdown-ui/documentation/editor-toolbar/).

## Make the editor read-only

```swift
noteView
    .markdownEditorIsEditable(false)
```

People can still select and copy text, and open links. To only show Markdown, use `MarkdownView`, which has more control over the look.

## Turn typed signs into formatting

By default, text such as `# ` stays text. Turn on shortcuts for people who know Markdown:

```swift
noteView
    .markdownEditorConvertsMarkdownShortcuts(true)
```

Typing `# ` at the start of a paragraph then makes a heading, and `- ` starts a list. Undo brings the typed characters back. [Markdown shortcuts while typing](/docs/swift-markdown-ui/documentation/markdownuieditor/swiftui-editor/#Markdown-shortcuts-while-typing) lists them all.

## Load images

The editor shows the alternative text of images until you give it an image provider. The built-in one loads images from the network:

```swift
struct IllustratedNoteView: View {
    @Binding var note: String
    @State private var imageProvider = MarkdownURLSessionImageProvider()

    var body: some View {
        MarkdownEditor(markdown: $note, baseURL: URL(string: "https://example.com/notes/"))
            .markdownEditorImageProvider(imageProvider)
            .markdownEditorImageLoadingPolicy(
                .allowing(schemes: ["https"], hosts: ["example.com"])
            )
    }
}
```

Keep the provider in a property, as here. A new provider at each update would load the images again. `baseURL` completes relative addresses, and the policy blocks every other server. Leave the policy out to allow all addresses.

[Tables, images, and HTML](/docs/swift-markdown-ui/documentation/markdownuieditor/tables-images-and-html/) explains which image formats load, and how to write a provider.

## See also

- [SwiftUI editor](/docs/swift-markdown-ui/documentation/markdownuieditor/swiftui-editor/)
- [MarkdownEditorTheme](/docs/swift-markdown-ui/documentation/markdownuieditor/markdowneditortheme/) in the API reference
