# MarkdownUI

MarkdownUI shows [GitHub Flavored Markdown](https://github.github.com/gfm/) with SwiftUI views that you can style. A second library, `MarkdownUIEditor`, lets people edit Markdown as formatted text.

**[Read the documentation](https://modern-swift-dev.github.io/docs/swift-markdown-ui/)** for the guides, the built-in themes, and the API reference.

## Install

Add the package:

```swift title="Package.swift"
dependencies: [
    .package(
        url: "https://github.com/modern-swift-dev/swift-markdown-ui",
        from: "3.7.0"
    )
]
```

Add the libraries that you need to your target:

```swift title="Package.swift"
.target(
    name: "App",
    dependencies: [
        .product(name: "MarkdownUI", package: "swift-markdown-ui"),
        .product(name: "MarkdownUIEditor", package: "swift-markdown-ui")
    ]
)
```

MarkdownUI needs Swift 6.4, and supports iOS 17, macOS 15, Mac Catalyst 17, tvOS 17, watchOS 10, and visionOS 2 or newer. The editor is not available on tvOS and watchOS. For an app in an Xcode project, see [Getting started](https://modern-swift-dev.github.io/docs/swift-markdown-ui/documentation/getting-started/#installation).

## Use

```swift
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

<img src="Documentation/Site/ship-notes.png" width="420" alt="The view from the example: a large heading with a line below it, a paragraph with bold text, a task list with one checked box, and a table with borders">

To edit Markdown, see [Get started with the editor](https://modern-swift-dev.github.io/docs/swift-markdown-ui/documentation/editor-getting-started/).

The [demo app](Examples/Demo) shows what `MarkdownUI` can do, and the [editor example](Examples/Editor/README.md) has the editor for iOS and macOS.

![The demo app: a list of topics, and the page about syntax highlighting](Examples/Demo/Screenshot.png#gh-light-mode-only)
![The demo app: a list of topics, and the page about syntax highlighting](Examples/Demo/Screenshot~dark.png#gh-dark-mode-only)

## Contribute

See [CONTRIBUTING.md](CONTRIBUTING.md). MarkdownUI is a fork of [gonzalezreal/swift-markdown-ui](https://github.com/gonzalezreal/swift-markdown-ui) by Guillermo Gonzalez. It is available under the [MIT license](LICENSE).
