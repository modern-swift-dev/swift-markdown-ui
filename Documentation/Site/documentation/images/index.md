---
title: "Show images"
description: "Load images from the network, from your assets, or with your own loader, and block images from addresses that you don't trust."
group: Guides
order: 4
---

# Show images

MarkdownUI loads images from the network without any setup. Read this guide when your content has relative addresses, when the images are in your app, or when the Markdown comes from someone else.

## Resolve relative addresses

Pass the address that relative links and images belong to. If your images are on another server, pass it as `imageBaseURL`:

```swift
import MarkdownUI
import SwiftUI

MarkdownView(
    "[Guide](guide) ![Diagram](images/diagram.png)",
    baseURL: URL(string: "https://example.com/docs/"),
    imageBaseURL: URL(string: "https://cdn.example.com/")
)
```

Without `imageBaseURL`, images use `baseURL`.

## Know which provider loads an image

MarkdownUI has two kinds of image, and each has its own provider:

| Image | Provider | Can it have a style? |
| --- | --- | --- |
| A paragraph or table cell that contains only images | `ImageProvider`, set with `markdownImageProvider(_:)` | Yes, with the `image` block style |
| An image in a heading, or beside text in a paragraph or table cell | `InlineImageProvider`, set with `markdownInlineImageProvider(_:)` | No |

With the built-in providers, both kinds become smaller when they are wider than the space for them. If your content has both kinds, set both providers.

While an image loads, its place in a paragraph of its own is empty. If the load fails, the default provider shows a warning sign there. An image in a line of text shows its alternative text until it has loaded, and also if the load fails.

## Show images from your assets

The asset providers use the last part of the address as the name of the image:

```swift
MarkdownView("""
![A dog](dog)

A ![small dog](smallDog) in a line of text.
""")
.markdownImageProvider(.asset)
.markdownInlineImageProvider(.asset)
```

For images in a package or framework, or with other names, make the provider yourself:

```swift
MarkdownView("![A dog](https://example.com/photos/dog.png)")
    .markdownImageProvider(
        AssetImageProvider(
            name: { url in url.deletingPathExtension().lastPathComponent },
            bundle: .main
        )
    )
```

## Use your own loader

An image provider returns any view. This one shows a gray area of a fixed shape while the image loads, so the text below does not move:

```swift
struct FixedRatioImageProvider: ImageProvider {
    let aspectRatio: CGFloat

    func makeImage(url: URL?) -> some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Color.gray.opacity(0.2)
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .clipped()
    }
}

MarkdownView("![A lake](https://example.com/lake.jpg)")
    .markdownImageProvider(FixedRatioImageProvider(aspectRatio: 4 / 3))
```

An `InlineImageProvider` returns an `Image` for a line of text instead of a view. Make its type `Hashable`, so that loaded images stay when the view updates.

Use these protocols to connect an image library, for example one that plays animated GIFs. The [demo app](https://github.com/modern-swift-dev/swift-markdown-ui/tree/main/Examples/Demo) does this with SDWebImageSwiftUI.

## Block images that you don't trust

A Markdown document can make your app send a request to any address, for example to count its readers. For content from other people, allow only the servers that you know:

```swift
let comment = "![Photo](https://images.example.com/1.png) ![Counter](https://tracker.example.net/pixel.gif)"

MarkdownView(comment)
    .markdownImageLoadingPolicy(
        .allowing(schemes: ["https"], hosts: ["images.example.com"])
    )
```

MarkdownUI never requests a blocked image, whichever provider you use. It shows the alternative text instead:

![A view with a blue outline. Two blocked images appear as their alternative text, and an allowed photo of a dog appears below them](blocked-images.png)

The default providers also check redirects. A provider of your own that downloads images must check them itself. For other rules, use `.custom` with a function that receives the address.

## Style images

```swift
MarkdownView("![A lake](https://example.com/lake.jpg)")
    .markdownBlockStyle(\.image) { configuration in
        configuration.label
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .shadow(radius: 8, y: 8)
            .markdownMargin(top: .em(1.6), bottom: .em(1.6))
    }
```

## Show another image in dark mode

Add `#gh-light-mode-only` or `#gh-dark-mode-only` to the address of an image, as on GitHub. Each image then appears in one mode only:

```md
![Logo](logo.png#gh-light-mode-only)
![Logo](logo-dark.png#gh-dark-mode-only)
```

## Limits

The default providers make large images smaller to save memory. [Limiting decoded image size](/docs/swift-markdown-ui/documentation/markdownui/gettingstarted/#Limiting-decoded-image-size) lists the limits and shows how to change the resolution. [Supported Markdown](/docs/swift-markdown-ui/documentation/supported-markdown/#limits) has the number of images that one paragraph can show.

## See also

- [ImageProvider](/docs/swift-markdown-ui/documentation/markdownui/imageprovider/), [InlineImageProvider](/docs/swift-markdown-ui/documentation/markdownui/inlineimageprovider/), and [ImageLoadingPolicy](/docs/swift-markdown-ui/documentation/markdownui/imageloadingpolicy/) in the API reference
- [Change the editor's behavior](/docs/swift-markdown-ui/documentation/editor-options/#load-images): the editor has its own image settings.
