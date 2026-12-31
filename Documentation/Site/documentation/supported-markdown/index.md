---
title: "Supported Markdown"
description: "Which Markdown syntax the view and the editor support, how they show the rest, and their limits."
group: Reference
order: 1
---

# Supported Markdown

MarkdownUI follows the [GitHub Flavored Markdown specification](https://github.github.com/gfm/) and uses the same parser as GitHub, cmark-gfm.

## Syntax

`MarkdownView` and `MarkdownEditor` both support:

| Kind | Syntax |
| --- | --- |
| Blocks | Paragraphs, headings, quotes, code blocks, thematic breaks |
| Lists | Bulleted, numbered, and task lists, also inside each other |
| Tables | With an alignment for each column |
| Text styles | Strong, emphasis, strikethrough, inline code |
| Links and images | With an address in the text or in a definition, and with a title |
| Autolinks | Web and email addresses without any syntax, such as `www.example.com` |

They differ in what they do with other syntax:

| Syntax | `MarkdownView` | `MarkdownEditor` |
| --- | --- | --- |
| HTML | Shows the tags as text. `<br>` is a line break. | Shows the source, and keeps it. In a table cell, `<br>` is a line break. |
| Footnotes | Not supported | Shows the source, and keeps it |
| Alerts, such as `> [!NOTE]` | Shows a quote that contains `[!NOTE]` | Shows the source, and keeps it |
| YAML front matter | Reads it as Markdown, usually a line and a heading. Remove it first. | Shows the source, and keeps it |
| Formulas, emoji codes such as `:smile:` | Shows them as text | Shows them as text |

[Content behavior](/docs/swift-markdown-ui/documentation/markdownuieditor/content-behavior/) describes what the editor keeps and what it changes when it writes Markdown.

## Line breaks

A single line break inside a paragraph is a space, as the specification says. To show it as a line break, for example in chat messages, change the mode:

```swift
import MarkdownUI
import SwiftUI

MarkdownView("First line\nSecond line")
    .markdownSoftBreakMode(.lineBreak)
```

## Limits

| What | Limit | What happens after it |
| --- | --- | --- |
| Nested content | 100 levels. A quote counts as three. | The content stays, without the deeper quotes, lists, and styles |
| Images in the text of one paragraph, heading, or table cell | 1,000 | The others show their alternative text |
| Columns of a table | 65,534 | The text is not a table |
| Number of a list item | 999,999,999 | A larger number does not start a list. Later items repeat the highest number. |

Images have limits of their own: see [Limiting decoded image size](/docs/swift-markdown-ui/documentation/markdownui/gettingstarted/#Limiting-decoded-image-size).

## Platforms

Everything in `MarkdownUI` works on all platforms of the package. `MarkdownUIEditor` has no editor on tvOS and watchOS. [Platform behavior](/docs/swift-markdown-ui/documentation/markdownuieditor/platform-behavior/) explains why, and how to use the library in an app for several platforms.
