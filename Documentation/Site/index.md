---
title: "MarkdownUI"
description: "Show Markdown with SwiftUI views that you can style, and let people edit it without seeing its syntax."
---

<a id="markdown-that-belongs-in-swiftui"></a>
<a id="latest-stable-release"></a>
<a id="a-swiftui-renderer-with-github-flavored-markdown-at-its-core"></a>
<a id="the-markdown-people-put-in-real-app-content"></a>

Notes, chat messages, release notes, and help pages often come as Markdown. SwiftUI's `Text` understands bold text and links, but it has no headings, lists, tables, code blocks, or images.

MarkdownUI shows a whole [GitHub Flavored Markdown](https://github.github.com/gfm/) document with SwiftUI views. A theme sets how each part looks, and you can replace one style or all of them. A second library, `MarkdownUIEditor`, lets people [edit Markdown](/docs/swift-markdown-ui/documentation/editor-getting-started/) as formatted text.

<a id="start-with-a-markdownview-then-make-it-yours"></a>
<a id="markdown-in-the-view-hierarchy"></a>

```swift title="ReleaseNotesView.swift"
import MarkdownUI
import SwiftUI

struct ReleaseNotesView: View {
    let notes = """
    ## Ship notes

    MarkdownUI renders **GitHub Flavored Markdown** in SwiftUI.

    - [x] Parse the text
    - [ ] Choose a theme

    | Block | Rendered as |
    | --- | --- |
    | Table | A grid |
    | Code | `monospaced` text |
    """

    var body: some View {
        MarkdownView(notes)
            .markdownTheme(.gitHub)
    }
}
```

<a id="rendered-result-ship-notes"></a>

![The view from the example: a large heading with a line below it, a paragraph with bold text, a task list with one checked box, and a table with borders](ship-notes.png)

## When not to use it

- **One line with bold text or a link.** `Text("Read the **new** [guide](https://example.com)")` needs no package.
- **The content is HTML.** MarkdownUI shows HTML tags as text, except `<br>`. Use a web view.
- **The content needs syntax outside GitHub Flavored Markdown**, such as footnotes or formulas. See [supported Markdown](/docs/swift-markdown-ui/documentation/supported-markdown/).

## Compared with Text and AttributedString

Foundation can parse Markdown too, and `Text` shows the result:

```swift
Text(try AttributedString(markdown: "## Ship notes\n\nWith **bold** text."))
```

`Text` keeps the inline styles and leaves out everything else. This is the same document as above:

![The same document in a Text: one paragraph in which the heading, the sentences, the task items, and the table cells follow each other without spaces](text.png)

| | `Text` with `AttributedString` | MarkdownUI |
| --- | --- | --- |
| Bold, italic, strikethrough, inline code, links | Yes | Yes |
| Headings, lists, quotes, code blocks, tables | Their text only, without line breaks. Task items keep `[x]`. | A view for each |
| Images | Their alternative text | Loaded from the network, your assets, or your own loader |
| Styles | You change the attributes of each part | [Themes](/docs/swift-markdown-ui/documentation/built-in-themes/) and [styles](/docs/swift-markdown-ui/documentation/styling/) |
| Setup | None | A package, which uses swift-cmark |

The option `.inlineOnlyPreservingWhitespace` of `AttributedString` keeps the line breaks. Signs such as `##` and `|` then stay in the text.

## Compared with the original MarkdownUI

This package is a fork of [gonzalezreal/swift-markdown-ui](https://github.com/gonzalezreal/swift-markdown-ui), which is in maintenance mode. The fork adds an editor, faster updates of long documents, and control over which images load. The original supports older systems. [Move from the original MarkdownUI](/docs/swift-markdown-ui/documentation/original-markdownui/) lists what to change.

<a id="start-with-the-pieces-you-will-use"></a>

## Next steps

- [Get started](/docs/swift-markdown-ui/documentation/getting-started/): add the package and show a first document.
- [Get started with the editor](/docs/swift-markdown-ui/documentation/editor-getting-started/): let people write Markdown.
- [Choose a built-in theme](/docs/swift-markdown-ui/documentation/built-in-themes/): see the three themes in light and dark mode.
- [Show long or streamed documents](/docs/swift-markdown-ui/documentation/long-documents/): keep scrolling and updates fast.
