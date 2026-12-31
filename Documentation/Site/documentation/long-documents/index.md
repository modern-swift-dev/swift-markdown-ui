---
title: "Show long or streamed documents"
description: "Keep the app fast when a document is large, or when its text arrives in parts."
group: Guides
order: 8
---

# Show long or streamed documents

By default, a Markdown view parses its text on the main actor and lays out every block at each update. This is right for short texts. For a long document, or an answer that arrives word by word, change how the view lays out blocks and when it parses.

## Lay out only what is on screen

Put the view in a `ScrollView` and use the `.lazy` mode:

```swift
import MarkdownUI
import SwiftUI

struct AnswerView: View {
    let answer: String

    var body: some View {
        ScrollView {
            MarkdownView(answer)
                .markdownBlockRenderingMode(.lazy)
                .padding()
        }
    }
}
```

| Mode | Creates when needed |
| --- | --- |
| `.eager` (default) | Nothing: all blocks exist from the start |
| `.lazy` | The blocks of the document |
| `.lazyContainers` | The blocks, and also the items of lists, the parts of quotes, and the rows of tables with [set column widths](/docs/swift-markdown-ui/documentation/tables/#set-the-width-of-columns) |

The lazy modes need a scroll view. They estimate the height of blocks that were not on screen yet, so the scroll bar can jump a little. For the measured speed and the conditions for tables, see [Rendering long or streaming documents](/docs/swift-markdown-ui/documentation/markdownui/gettingstarted/#Rendering-long-or-streaming-documents).

## Show text that arrives in parts

Add each part to one string, and let the view update:

```swift
struct StreamView: View {
    let parts: AsyncStream<String>

    @State private var answer = ""

    var body: some View {
        AnswerView(answer: answer)
            .task {
                for await part in parts {
                    answer += part
                }
            }
    }
}
```

When a string grows at its end, the view usually parses only the last blocks again. A document with link definitions, such as `[label]: https://example.com`, is always parsed completely.

An unfinished document is valid Markdown. For example, a code block without its closing fence shows as a code block.

## Parse a large document in the background

Parsing a large string can block the app for a moment. With `parsing: .background`, the view keeps its previous content, or stays empty at first, until the new content is ready:

```swift
struct BookView: View {
    let book: String

    var body: some View {
        ScrollView {
            MarkdownView(book, parsing: .background)
                .markdownBlockRenderingMode(.lazy)
        }
    }
}
```

This mode parses the complete string each time. If the string changes faster than that, the view skips some versions and still shows the last one.

## Parse once and keep the result

A Markdown view keeps the parsed content of its current string, but a new view starts again. If you show the same text in several places, or in rows of a list, parse it in your model:

```swift
@MainActor @Observable final class ArticleModel {
    private(set) var content = MarkdownContent("")

    func load(_ markdown: String) async {
        content = await MarkdownContent(parsing: markdown)
    }
}

struct ArticleView: View {
    let model: ArticleModel

    var body: some View {
        MarkdownView(model.content)
    }
}
```

`MarkdownContent(parsing:)` does the work outside the main actor. `MarkdownContent(_:)` parses at once, which is fine for short texts.

## See also

- [Highlight code](/docs/swift-markdown-ui/documentation/code-highlighting/#keep-results-between-updates): cache the colors of code blocks.
- [Show images](/docs/swift-markdown-ui/documentation/images/#use-your-own-loader): keep the text in place while images load.
- [MarkdownBlockRenderingMode](/docs/swift-markdown-ui/documentation/markdownui/markdownblockrenderingmode/) in the API reference
