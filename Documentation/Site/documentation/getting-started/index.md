---
title: "Getting started"
description: "Add MarkdownUI to a package or an Xcode project, and show a first Markdown document."
group: Start
order: 1
---

<a id="create-a-markdown-view"></a>
<a id="requirements"></a>

# Getting started

Add the package, show a Markdown string, and choose a theme. To let people edit Markdown, see [Get started with the editor](/docs/swift-markdown-ui/documentation/editor-getting-started/).

<a id="install-with-swift-package-manager"></a>

## Installation

In a Swift package, add MarkdownUI to your dependencies:

```swift title="Package.swift"
.package(
    url: "https://github.com/modern-swift-dev/swift-markdown-ui",
    from: "{{version}}"
)
```

Then add the `MarkdownUI` library to the target that shows Markdown:

```swift title="Package.swift"
.target(
    name: "App",
    dependencies: [
        .product(name: "MarkdownUI", package: "swift-markdown-ui")
    ]
)
```

In an Xcode project:

1. Choose **File > Add Package Dependencies…**
2. Enter `https://github.com/modern-swift-dev/swift-markdown-ui` in the search field.
3. Add the **MarkdownUI** library to your app target.

<a id="render-your-first-string"></a>

## Show a Markdown string

```swift title="WelcomeView.swift"
import MarkdownUI
import SwiftUI

struct WelcomeView: View {
    let text = """
    ## Welcome

    This text is **Markdown**. It has a [link](https://github.github.com/gfm/) and a list:

    1. Write Markdown
    2. Show it
    """

    var body: some View {
        MarkdownView(text)
    }
}
```

![A heading that says Welcome, a paragraph with bold text and a blue link, and a numbered list with two items](first-view.png)

`MarkdownView` is as high as its content. Put it in a `ScrollView` if the text can be longer than the screen.

<a id="style-the-result"></a>

## Choose a theme

The view uses the `basic` theme until you set another one. A theme applies to every Markdown view inside the view that you set it on, so you can set it once near the root of your app:

```swift
struct ArticleView: View {
    let article: String

    var body: some View {
        ScrollView {
            MarkdownView(article)
                .padding()
        }
        .markdownTheme(.gitHub)
    }
}
```

[Choose a built-in theme](/docs/swift-markdown-ui/documentation/built-in-themes/) shows all of them.

## Next steps

- <a id="resolve-links-and-images"></a>[Show images](/docs/swift-markdown-ui/documentation/images/) and [handle links](/docs/swift-markdown-ui/documentation/links/), also with relative addresses.
- [Change text and block styles](/docs/swift-markdown-ui/documentation/styling/), or make your own theme.
- <a id="render-long-or-streaming-documents"></a><a id="pre-parse-content-you-keep"></a>[Show long or streamed documents](/docs/swift-markdown-ui/documentation/long-documents/), and parse Markdown before you show it.
- The [getting started article](/docs/swift-markdown-ui/documentation/markdownui/gettingstarted/) of the API reference has more details on the same steps.
- The [demo app](https://github.com/modern-swift-dev/swift-markdown-ui/tree/main/Examples/Demo) shows each feature on a screen of its own.
