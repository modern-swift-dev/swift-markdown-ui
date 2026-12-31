---
title: "Highlight code"
description: "Color the code in code blocks, and give the blocks a header with a button."
group: Guides
order: 7
---

# Highlight code

MarkdownUI shows code blocks in one color. To color the code, connect a syntax highlighter, which can be a library or a type of your own.

## Write a highlighter

A highlighter receives the code and the text after the opening fence, such as `swift`, and returns a `Text`. This one colors a few Swift keywords:

```swift title="KeywordHighlighter.swift"
import MarkdownUI
import SwiftUI

struct KeywordHighlighter: CodeSyntaxHighlighter {
    func highlightCode(_ code: String, language: String?) -> Text {
        guard language == "swift" else {
            return Text(code)
        }
        var text = AttributedString(code)
        for keyword in ["let", "func", "return"] {
            var start = text.startIndex
            while let range = text[start...].range(of: keyword) {
                text[range].foregroundColor = .pink
                start = range.upperBound
            }
        }
        return Text(text)
    }
}
```

For real use, call a library that knows the languages of your content. The [demo app](https://github.com/modern-swift-dev/swift-markdown-ui/tree/main/Examples/Demo) connects Splash in this way.

## Use the highlighter

```swift
let source = """
~~~swift
let greeting = "Hello"
~~~
"""

MarkdownView(source)
    .markdownCodeSyntaxHighlighter(KeywordHighlighter())
```

The example uses `~~~` as the fence, which means the same as three backticks. The theme still sets the font, the background, and the padding of the block.

## Keep results between updates

SwiftUI can ask for the same code many times. If your highlighter is slow, wrap it in a cache. Store the cache outside `body`, so that it stays between updates:

```swift
struct SnippetView: View {
    static let highlighter = KeywordHighlighter().cached()

    let source: String

    var body: some View {
        MarkdownView(source)
            .markdownCodeSyntaxHighlighter(Self.highlighter)
    }
}
```

The cache keeps the last 64 results. Make a new cache when the colors of your highlighter change.

## Add a header to code blocks

The `codeBlock` style receives the `language`, the code as `content`, and the colored code as `label`:

```swift
MarkdownView(source)
    .markdownCodeSyntaxHighlighter(KeywordHighlighter())
    .markdownBlockStyle(\.codeBlock) { configuration in
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(configuration.language ?? "Code")
                Spacer()
                ShareLink(item: configuration.content)
            }
            .font(.caption)
            .padding(8)
            Divider()
            ScrollView(.horizontal) {
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .markdownTextStyle {
                        FontFamilyVariant(.monospaced)
                        FontSize(.em(0.85))
                    }
                    .padding()
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .background(Color.gray.opacity(0.15))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .markdownMargin(top: .zero, bottom: .em(1))
    }
```

![A gray code block with a header that has the word swift and a share button. In the code, the word let is pink](code-block.png)

The code always runs from left to right. Give the scroll view the same direction, as here, so that long lines open at their start in a right-to-left app.

## See also

- [CodeSyntaxHighlighter](/docs/swift-markdown-ui/documentation/markdownui/codesyntaxhighlighter/) and [CachedCodeSyntaxHighlighter](/docs/swift-markdown-ui/documentation/markdownui/cachedcodesyntaxhighlighter/) in the API reference
