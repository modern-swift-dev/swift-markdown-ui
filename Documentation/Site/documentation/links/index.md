---
title: "Handle links"
description: "Resolve relative links, run your own code when someone opens a link, and link to headings."
group: Guides
order: 5
---

# Handle links

A link in a Markdown view uses SwiftUI's `openURL` action, which opens the browser by default. Replace it to show a page in your app, or to block some addresses.

## Run your own code

```swift
import MarkdownUI
import SwiftUI

struct HelpView: View {
    @State private var topic: String?

    var body: some View {
        MarkdownView("Read about [accounts](myapp://help/accounts) or visit our [website](https://example.com).")
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "myapp" else {
                    return .systemAction
                }
                topic = url.lastPathComponent
                return .handled
            })
    }
}
```

Return `.handled` when your code did the work, `.discarded` to do nothing, and `.systemAction` to open the address as usual.

## Resolve relative links

Pass a base address. Your action then receives the complete address:

```swift
MarkdownView("See the [next page](page-2).", baseURL: URL(string: "https://example.com/docs/"))
```

Images use this address too, unless you give them [their own](/docs/swift-markdown-ui/documentation/images/#resolve-relative-addresses).

## Link to a heading

Every heading has an anchor that follows GitHub's rules: `## Hello, World!` becomes `hello-world`. When a heading repeats, the next ones get `-1`, `-2`, and so on. In a scroll view, a link to an anchor scrolls to the heading:

```swift
let manual = """
Go to [Installation](#installation).

## Installation

Open the box.
"""

ScrollView {
    MarkdownView(manual)
}
```

Outside a scroll view, the link goes to the `openURL` action. With the `.lazyContainers` mode for [long documents](/docs/swift-markdown-ui/documentation/long-documents/), so does a link to a heading in a quote or list that is not on screen yet.

To scroll from your own code, use the anchor with a `ScrollViewReader`:

```swift
ScrollViewReader { proxy in
    Button("Show installation") {
        proxy.scrollTo("installation", anchor: .top)
    }
    ScrollView {
        MarkdownView(manual)
    }
}
```

## Style links

Replace the `link` text style of the theme, as in [Change text and block styles](/docs/swift-markdown-ui/documentation/styling/#change-the-look-of-words):

```swift
MarkdownView("[A link](https://example.com)")
    .markdownTextStyle(\.link) {
        ForegroundColor(.teal)
        UnderlineStyle(.single)
    }
```
