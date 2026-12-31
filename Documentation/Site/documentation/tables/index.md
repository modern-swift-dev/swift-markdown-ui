---
title: "Style tables"
description: "Change the borders, backgrounds, and cells of tables, and show wide tables."
group: Guides
order: 6
---

# Style tables

Set the borders and backgrounds of tables in the `table` block style. The examples in this guide use this table:

```swift
import MarkdownUI
import SwiftUI

let commands = """
| Command | Description |
| --- | --- |
| git status | List all new or modified files |
| git diff | Show file differences that haven't been staged |
| git log | Show the commit history |
"""
```

## Change borders and backgrounds

```swift
MarkdownView(commands)
    .markdownBlockStyle(\.table) { configuration in
        configuration.label
            .markdownTableBorderStyle(
                TableBorderStyle(.horizontalBorders, color: .teal)
            )
            .markdownTableBackgroundStyle(
                .alternatingRows(Color.teal.opacity(0.15), Color.clear, header: Color.teal.opacity(0.4))
            )
    }
```

![A table with teal horizontal lines, a teal header, and a light teal background in every second row](table.png)

Choose the borders with `allBorders`, `outsideBorders`, `insideBorders`, `horizontalBorders`, `insideHorizontalBorders`, or `insideVerticalBorders`. For dashed lines, pass a `strokeStyle` instead of a width.

To choose the background of each cell, use `TableBackgroundStyle` with a function that receives the row and the column. Row 0 is the header.

## Change cells

The `tableCell` block style receives the `row`, the `column`, and the `content` of each cell. Use it for the padding and font:

```swift
MarkdownView(commands)
    .markdownBlockStyle(\.tableCell) { configuration in
        configuration.label
            .markdownTextStyle {
                if configuration.row == 0 {
                    FontWeight(.bold)
                } else if configuration.column == 0 {
                    FontFamilyVariant(.monospaced)
                }
            }
            .padding(8)
    }
```

A column's alignment comes from the Markdown: `:---` is leading, `:---:` is centered, and `---:` is trailing.

## Set the width of columns

Columns take the width of their content. To choose the widths, pass one for each column, with the padding of the cells included:

```swift
MarkdownView(commands)
    .markdownTableColumnWidths([120, 280])
```

A table with another number of columns ignores the widths.

## Show wide tables

Columns become narrower to fit the view, but a table with many columns can still continue past its edge. [Showing wide tables](/docs/swift-markdown-ui/documentation/markdownui/gettingstarted/#Showing-wide-tables) shows how to let people scroll it sideways.

## See also

- [Build Markdown in Swift](/docs/swift-markdown-ui/documentation/composing-content/): make a table from an array.
- [Rendering large containers lazily](/docs/swift-markdown-ui/documentation/markdownui/gettingstarted/#Rendering-large-containers-lazily): keep tables with many rows fast.
