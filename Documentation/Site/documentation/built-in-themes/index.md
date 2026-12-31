---
title: "Choose a built-in theme"
description: "Compare the basic, GitHub, and DocC themes in light and dark mode."
group: Guides
order: 1
---

# Choose a built-in theme

A theme sets the fonts, colors, and spacing of every part of a document. MarkdownUI has three. Set one with `markdownTheme(_:)`:

```swift
import MarkdownUI
import SwiftUI

struct HelpView: View {
    let text: String

    var body: some View {
        MarkdownView(text)
            .markdownTheme(.docC)
    }
}
```

The colors of the GitHub and DocC themes follow light and dark mode. Every picture below shows the same document.

- **[Basic](#basic)**: text that looks like the rest of your app. It uses your text and accent colors, and adds little decoration.
- **[GitHub](#github)**: content that people know from GitHub, such as a README.
- **[DocC](#docc)**: documentation in the style of Apple's developer website.

## Basic

This is the default theme.

| Light | Dark |
| --- | --- |
| ![The basic theme in light mode: bold headings, an italic quote with an indent, code without a background, and a table with gray borders](basic-light.png) | ![The basic theme in dark mode, with light text on black](basic-dark.png) |

## GitHub

Large headings have a line below them. Code has a gray background, a quote has a bar beside it, and every second table row is shaded.

| Light | Dark |
| --- | --- |
| ![The GitHub theme in light mode: lines below the first two headings, a gray code block, a quote with a bar, and a table with a shaded row](github-light.png) | ![The GitHub theme in dark mode, with dark gray code and table backgrounds](github-dark.png) |

This theme also sets a background color for its text. To give the space around the view the same color, read it from the theme:

```swift
struct ReadmeView: View {
    let text: String

    var body: some View {
        ScrollView {
            MarkdownView(text)
                .padding()
        }
        .background(Theme.gitHub.textBackgroundColor)
        .markdownTheme(.gitHub)
    }
}
```

## DocC

Quotes are rounded boxes, images are centered, and tables have horizontal lines only.

| Light | Dark |
| --- | --- |
| ![The DocC theme in light mode: rounded boxes for the quote and the code block, a centered image, and a table with horizontal lines](docc-light.png) | ![The DocC theme in dark mode, with dark gray boxes](docc-dark.png) |

DocC has no checkboxes, so this theme shows task items with bullets. Readers can't see which tasks are done. If your content has task lists, add `.markdownTaskListMarker(.checkmarkSquare)`, or [a marker of your own](/docs/swift-markdown-ui/documentation/styling/#change-list-markers).

## See also

- [Change text and block styles](/docs/swift-markdown-ui/documentation/styling/): replace one style of a theme, or make your own.
- [Theme](/docs/swift-markdown-ui/documentation/markdownui/theme/) in the API reference: every style that a theme has.
