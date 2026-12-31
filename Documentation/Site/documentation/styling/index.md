---
title: "Change text and block styles"
description: "Replace one style of a theme, change list markers, or make a theme of your own."
group: Guides
order: 2
---

# Change text and block styles

A theme has two kinds of styles. A text style changes the font and color of words, such as inline code. A block style puts a whole part, such as a quote, in a view of yours. You can replace one style and keep the rest of the theme, or build a new theme.

## Change the look of words

Pass the style that you want to replace, and list its new properties:

```swift
import MarkdownUI
import SwiftUI

MarkdownView("Use `git status` to list all new or modified files.")
    .markdownTextStyle(\.code) {
        FontFamilyVariant(.monospaced)
        FontSize(.em(0.85))
        ForegroundColor(.purple)
        BackgroundColor(.purple.opacity(0.25))
    }
```

![A sentence in which the words git status are purple, on a light purple background](inline-code.png)

The text styles are `text`, `code`, `emphasis`, `strong`, `strikethrough`, and `link`. `text` applies to the whole document. Your style replaces the one in the theme, so repeat the properties that you want to keep, such as the monospaced font.

## Change the look of a block

A block style is a function that receives the block and returns a view. `configuration.label` is the block itself:

```swift
let quote = """
You can quote text with a `>`.

> Outside of a dog, a book is man's best friend. Inside of a
> dog it's too dark to read.
"""

MarkdownView(quote)
    .markdownBlockStyle(\.blockquote) { configuration in
        configuration.label
            .padding()
            .markdownTextStyle {
                FontCapsVariant(.lowercaseSmallCaps)
                FontWeight(.semibold)
                BackgroundColor(nil)
            }
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Color.teal)
                    .frame(width: 4)
            }
            .background(Color.teal.opacity(0.5))
    }
```

![A quote in bold small capitals, in a light teal box with a dark teal bar on its left](blockquote.png)

Inside a block style, `markdownTextStyle` without a key path changes the text of that block only.

The block styles are `heading1` to `heading6`, `paragraph`, `blockquote`, `codeBlock`, `image`, `list`, `listItem`, `table`, `tableCell`, `thematicBreak`, and the three list markers. [Code blocks](/docs/swift-markdown-ui/documentation/code-highlighting/) and [tables](/docs/swift-markdown-ui/documentation/tables/) have their own guides.

## Change list markers

Numbered and bulleted lists have ready-made markers: `decimal`, `upperRoman`, `lowerRoman`, `dash`, `disc`, `circle`, `square`, and `discCircleSquare`, which depends on the level of the list. Task lists have `checkmarkSquare`. For a marker of your own, write a block style:

```swift
let plan = """
1. Plan
2. Build

- [x] Tests
- [ ] Release
"""

MarkdownView(plan)
    .markdownNumberedListMarker(.upperRoman)
    .markdownBlockStyle(\.taskListMarker) { configuration in
        Image(systemName: configuration.isCompleted ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(configuration.isCompleted ? Color.green : Color.secondary)
            .relativeFrame(minWidth: .em(1.5), alignment: .trailing)
    }
```

![A list with the numbers I and II, and a task list with a green check mark and an empty circle](list-markers.png)

The marker of a numbered or bulleted list receives `listLevel`, which starts at 1, and `itemNumber`. A list that begins with `4.` has the item numbers 4, 5, and so on.

## Use sizes that follow the text

A size in points stays the same when you change the font size of a theme. A relative size does not:

| Size | Relative to |
| --- | --- |
| `.em(1.5)` | The font size at that place |
| `.rem(1.5)` | The font size of the whole document |

`FontSize`, `markdownMargin`, `relativePadding`, `relativeFrame`, and `relativeLineSpacing` accept them. Both kinds of font size also follow the Dynamic Type setting of the reader.

`markdownMargin(top:bottom:)` sets the space before and after a block. Between two blocks, the larger of the two margins counts.

## Make a theme

Start from an empty `Theme()` and add styles. To keep most of a built-in theme, start from that theme:

```swift
extension Theme {
    static let brand = Theme.basic
        .text {
            FontSize(16)
        }
        .link {
            ForegroundColor(Color(light: .indigo, dark: .mint))
        }
        .heading1 { configuration in
            configuration.label
                .markdownMargin(top: .rem(1.5), bottom: .rem(0.5))
                .markdownTextStyle {
                    FontFamilyVariant(.monospaced)
                    FontWeight(.bold)
                    FontSize(.em(2))
                }
        }
}

MarkdownView("# Hello")
    .markdownTheme(.brand)
```

An empty `Theme()` already makes code monospaced and emphasis italic, but its headings look like paragraphs.

`Color(light:dark:)` comes from MarkdownUI. It makes a color that follows light and dark mode.

## See also

- [Choose a built-in theme](/docs/swift-markdown-ui/documentation/built-in-themes/)
- [Theme](/docs/swift-markdown-ui/documentation/markdownui/theme/) and [TextStyle](/docs/swift-markdown-ui/documentation/markdownui/textstyle/) in the API reference
- [Better Markdown Rendering in SwiftUI](https://gonzalezreal.github.io/2023/02/18/better-markdown-rendering-in-swiftui.html), in which the author of the original library explains the design of themes
- [Unlock the Power of Markdown in SwiftUI with THIS Hack!](https://youtu.be/gVy06iJQFWQ), a video by Rebeloper
