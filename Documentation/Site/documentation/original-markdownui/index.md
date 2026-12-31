---
title: "Move from the original MarkdownUI"
description: "What differs from gonzalezreal/swift-markdown-ui 2.4.1, and what to change in your code."
group: Guides
order: 11
---

# Move from the original MarkdownUI

This package is a fork of [gonzalezreal/swift-markdown-ui](https://github.com/gonzalezreal/swift-markdown-ui). The original is in maintenance mode, and its author now works on [Textual](https://github.com/gonzalezreal/textual), a different library. Themes, styles, and the types to build content are the same in both, so most apps need few changes.

## What to change

1. Replace the address of the package with `https://github.com/modern-swift-dev/swift-markdown-ui`, and its version with `from: "{{version}}"`. With an older version, you get a release of the original. The names of the package and of the `MarkdownUI` library stay the same.
2. Rename the view `Markdown` to `MarkdownView`.
3. If the compiler asks for it, make your own image providers and syntax highlighters `Sendable`. Structs with simple properties already are.

## What differs

| | Original 2.4.1 | This package |
| --- | --- | --- |
| Oldest systems | iOS 15, macOS 12, tvOS 15, watchOS 8 | Newer: see the [overview](/docs/swift-markdown-ui/) |
| visionOS | Not declared | Supported |
| Editor | None | [`MarkdownUIEditor`](/docs/swift-markdown-ui/documentation/editor-getting-started/) |
| Long documents | Every block is laid out | [Lazy modes, and parsing in the background](/docs/swift-markdown-ui/documentation/long-documents/) |
| Images | Every address loads | [A policy](/docs/swift-markdown-ui/documentation/images/#block-images-that-you-dont-trust) can block addresses, and large images use less memory |
| An image that fails to load | An empty place | A warning sign |
| Anchors of headings | An own format | [GitHub's rules](/docs/swift-markdown-ui/documentation/links/#link-to-a-heading). Check your calls to `scrollTo`. |
| Dependencies of the library | NetworkImage and swift-cmark | swift-cmark |

To move from version 1 of the original, read [Migrating to MarkdownUI 2](/docs/swift-markdown-ui/documentation/markdownui/migratingtoversion2/) first.
