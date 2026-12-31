---
title: "Build Markdown in Swift"
description: "Compose a document from Swift values, make tables and lists from your data, and turn content into text or HTML."
group: Guides
order: 3
---

# Build Markdown in Swift

When a document contains values from your app, you can build it from Swift types instead of a string. Swift then checks the structure, and special characters in your data stay text.

## Compose a view

```swift
import MarkdownUI
import SwiftUI

struct Hero {
    let name: String
    let realName: String
}

struct HeroesView: View {
    let heroes = [
        Hero(name: "Black Widow", realName: "Natalia Romanova"),
        Hero(name: "She-Hulk", realName: "Jennifer Walters")
    ]

    var body: some View {
        MarkdownView {
            Heading(.level2) { "Heroes" }
            Paragraph {
                "There are "
                Strong("\(heroes.count) heroes")
                " in this list."
            }
            TextTable(heroes) {
                TextTableColumn(title: "Name", value: \.name)
                TextTableColumn(title: "Real name", value: \.realName)
            }
        }
    }
}
```

![A heading that says Heroes, a sentence with bold text, and a table with two names and two real names](composed.png)

| Part | Types |
| --- | --- |
| Blocks | `Heading`, `Paragraph`, `Blockquote`, `CodeBlock`, `BulletedList`, `NumberedList`, `TaskList`, `TextTable`, `ThematicBreak` |
| Text in a block | `Strong`, `Emphasis`, `Strikethrough`, `Code`, `InlineLink`, `InlineImage`, `SoftBreak`, `LineBreak`, and strings |

You can use `if`, `switch`, and `for` between the parts.

## Mix with Markdown strings

A string at the top level of the builder, in a `Blockquote`, or inside `ListItem { }` or `TaskListItem { }` is parsed as Markdown. A string inside `Paragraph` or `Heading`, or directly in a list, is plain text:

```swift
MarkdownView {
    "This string has **bold** text."
    Paragraph {
        "This one shows two asterisks: **"
    }
    TaskList {
        TaskListItem(isCompleted: true) { "Parse Markdown" }
        TaskListItem { "Choose a theme" }
    }
}
```

## Make a list from data

```swift
let steps = ["Draft", "Review", "Publish"]

MarkdownView {
    BulletedList(of: steps)
    NumberedList(of: steps, start: 4) { step in
        ListItem {
            Paragraph { Emphasis(step) }
        }
    }
}
```

## Keep content outside a view

`MarkdownContent` holds a parsed document. It takes a string or the same builder, and `MarkdownView` accepts it. It can also turn a document into other formats:

```swift
let content = MarkdownContent {
    Heading(.level1) { "Report" }
    "All **good**."
}

let markdown = content.renderMarkdown()
let html = content.renderHTML()
let plainText = content.renderPlainText()
```

`renderHTML()` leaves out raw HTML from the source and puts a comment in its place. `renderPlainText()` drops the styles and puts tabs between table cells, which is useful for search or for a preview line.

## See also

- [Show long or streamed documents](/docs/swift-markdown-ui/documentation/long-documents/): parse a large string without blocking the app.
- [MarkdownContent](/docs/swift-markdown-ui/documentation/markdownui/markdowncontent/) and [TextTable](/docs/swift-markdown-ui/documentation/markdownui/texttable/) in the API reference
