# Getting started

Learn how to display and style Markdown text in SwiftUI.

## Creating a Markdown view

A `MarkdownView` displays rich structured text using the Markdown syntax. It can display images,
headings, lists (including task lists), blockquotes, code blocks, tables, and thematic breaks,
besides styled text and links.

The simplest way of creating a `MarkdownView` is to pass a Markdown string to the
``MarkdownView/init(_:baseURL:imageBaseURL:)-(String,_,_)`` initializer.

```swift
let markdownString = """
  ## Try MarkdownUI

  **MarkdownUI** is a native Markdown renderer for SwiftUI
  compatible with the
  [GitHub Flavored Markdown Spec](https://github.github.com/gfm/).
  """

var body: some View {
  MarkdownView(markdownString)
}
```

![](MarkdownString)

A more convenient way to create a `MarkdownView` is by using the
``MarkdownView/init(baseURL:imageBaseURL:content:)`` initializer, which takes a Markdown content
builder in which you can compose the view content, either by providing Markdown strings or by
using an expressive domain-specific language.

```swift
var body: some View {
  MarkdownView {
    """
    ## Using a Markdown Content Builder
    Use Markdown strings or an expressive domain-specific language
    to build the content.
    """
    Heading(.level2) {
      "Try MarkdownUI"
    }
    Paragraph {
      Strong("MarkdownUI")
      " is a native Markdown renderer for SwiftUI"
      " compatible with the "
      InlineLink(
        "GitHub Flavored Markdown Spec",
        destination: URL(string: "https://github.github.com/gfm/")!
      )
      "."
    }
  }
}
```

![](MarkdownContentBuilder)

You can also create a ``MarkdownContent`` value in your model layer and later create a `MarkdownView`
by passing the content value to the ``MarkdownView/init(_:baseURL:imageBaseURL:)-(MarkdownContent,_,_)``
initializer. The ``MarkdownContent`` value pre-parses the Markdown string preventing the view from
doing this step.

```swift
// Somewhere in the model layer
let content = MarkdownContent("You can try **CommonMark** [here](https://spec.commonmark.org/dingus/).")

// Later in the view layer
var body: some View {
  MarkdownView(self.model.content)
}
```

A `MarkdownView` parses its string while it renders, which can block the user interface for a
large document. To parse in a background task instead, pass ``MarkdownView/ParsingMode/background`` to the
``MarkdownView/init(_:parsing:baseURL:imageBaseURL:)`` initializer. The view keeps showing the
previous content until the new string is parsed.

```swift
var body: some View {
  MarkdownView(self.model.largeMarkdownString, parsing: .background)
}
```

To parse in your model layer without blocking the main actor, use
``MarkdownContent/init(parsing:)``.

```swift
let content = await MarkdownContent(parsing: largeMarkdownString)
```

## Styling Markdown

Markdown views use a basic default theme to display the contents. For more information, read about
the ``Theme/basic`` theme.

```swift
MarkdownView {
  """
  You can quote text with a `>`.

  > Outside of a dog, a book is man's best friend. Inside of a
  > dog it's too dark to read.

  – Groucho Marx
  """
}
```

![](BlockquoteContent)

You can customize the appearance of Markdown content by applying different themes using the
`markdownTheme(_:)` modifier. For example, you can apply one of the built-in themes, like
``Theme/gitHub``, to either a Markdown view or a view hierarchy that contains Markdown views.

```swift
MarkdownView {
  """
  You can quote text with a `>`.

  > Outside of a dog, a book is man's best friend. Inside of a
  > dog it's too dark to read.

  – Groucho Marx
  """
}
.markdownTheme(.gitHub)
```

![](GitHubBlockquote)

To override a specific text style from the current theme, use the `markdownTextStyle(_:textStyle:)`
modifier. The following example shows how to override the ``Theme/code`` text style.

```swift
MarkdownView {
  """
  Use `git status` to list all new or modified files
  that haven't yet been committed.
  """
}
.markdownTextStyle(\.code) {
  FontFamilyVariant(.monospaced)
  FontSize(.em(0.85))
  ForegroundColor(.purple)
  BackgroundColor(.purple.opacity(0.25))
}
```

![](CustomInlineCode)

You can also use the `markdownBlockStyle(_:body:)` modifier to override a specific block style. For
example, you can override only the ``Theme/blockquote`` block style, leaving other block styles
untouched.

```swift
MarkdownView {
  """
  You can quote text with a `>`.

  > Outside of a dog, a book is man's best friend. Inside of a
  > dog it's too dark to read.

  – Groucho Marx
  """
}
.markdownBlockStyle(\.blockquote) { configuration in
  configuration.label
    .padding()
    .markdownTextStyle {
      FontCapsVariant(.lowercaseSmallCaps)
      FontWeight(.semibold)
      BackgroundColor(nil)
    }
    .overlay(alignment: .leading) {
      Rectangle()
        .fill(Color.teal)
        .frame(width: 4)
    }
    .background(Color.teal.opacity(0.5))
}
```

![](CustomBlockquote)

Another way to customize the appearance of Markdown content is to create your own theme. To create
a theme, start by instantiating an empty ``Theme`` and chain together the different text and block
styles in a single expression.

```swift
extension Theme {
  static let fancy = Theme()
    .code {
      FontFamilyVariant(.monospaced)
      FontSize(.em(0.85))
    }
    .link {
      ForegroundColor(.purple)
    }
    // More text styles...
    .paragraph { configuration in
      configuration.label
        .relativeLineSpacing(.em(0.25))
        .markdownMargin(top: 0, bottom: 16)
    }
    .listItem { configuration in
      configuration.label
        .markdownMargin(top: .em(0.25))
    }
    // More block styles...
}
```

### Limiting decoded image size

The default block and inline image providers share downloads and decoded images for
matching URLs and resolutions. By default, both decode images with at most 2048 pixels
along their longest side, which keeps a large photo from filling the decoded-image cache.
Downsampled images keep the intrinsic layout size of the original image, so this only
changes how many pixels back each point.

To use a different limit, or to decode every pixel, pass a resolution:

```swift
MarkdownView(markdownString)
  .markdownImageProvider(DefaultImageProvider(resolution: .downsampled(maximumPixelDimension: 4096)))
  .markdownInlineImageProvider(DefaultInlineImageProvider(resolution: .original))
```

The `.maximumPixelDimension(_:)` resolution also limits the longest decoded dimension, but
it changes the image's intrinsic layout size to the decoded size. Choose limits with the
desired display size and screen scale in mind. The decoded-image cache budget does not
include images retained by visible views, downloads in progress, or active decoding
allocations.

Whatever the resolution, decoding never fills a bitmap of more than 128 MB. That is enough
for 32 megapixels in most images. It is enough for more in grayscale images and in PNG images
with a palette of up to 16 colors, and for fewer in images with more than 8 bits per channel
and in animations. Larger JPEG, tiled HEIC and AVIF, and ordinary PNG images are read at a half
or a quarter of their width and height, and keep their layout size. Images that can only be
decoded as a whole, such as interlaced PNG, GIF and WebP images, fail to load instead, as do
images that are still too large at a quarter of their size and responses larger than 50 MB. Up
to four downloaded images can wait to be decoded without holding up other downloads.
Downloads use a dedicated URL session with its own HTTP cache, limited to 20 MB in memory
and 200 MB on disk. A download fails when it takes longer than 22 seconds, or when no data
arrives for 15 seconds. The time it waits for its turn doesn't count.

### Showing wide tables

Table columns shrink to fit the available width until their text would disappear. A table
that needs more space continues past the trailing edge of the Markdown view. To let people
reach every column, scroll the table in your table style:

```swift
MarkdownView(markdownString)
  .markdownBlockStyle(\.table) { configuration in
    ScrollView(.horizontal) {
      configuration.label
        .fixedSize(horizontal: false, vertical: true)
    }
  }
```

Inside a horizontal scroll view, cells keep their text on one line. The `fixedSize` modifier
keeps the last rows from being cut off. To export every column of a very wide table with
`ImageRenderer`, leave the width of its `proposedSize` unspecified, which is the default.

### Rendering long or streaming documents

``MarkdownView`` renders blocks eagerly by default, so every update lays out the whole
document. For long documents, or content that changes often such as a streamed
response, place the view in a scroll view and use `.lazy` so that only blocks near the
visible region are laid out:

```swift
ScrollView {
  MarkdownView(response)
    .markdownBlockRenderingMode(.lazy)
}
```

In one measurement with a 100 KB document, each update took about 190 ms in eager
mode and about 7 ms in lazy mode. Offscreen block sizes are estimated until the blocks
appear, so scrolling can adjust layout. Outside a scroll view, lazy modes still create
every block.

### Rendering large containers lazily

Use `.lazyContainers` inside a scroll view to defer offscreen list items and nested
blocks. Tables can also defer rows when their column widths are explicit:

```swift
ScrollView {
  MarkdownView(markdownString)
    .markdownBlockRenderingMode(.lazyContainers)
    .markdownTableColumnWidths([160, 240])
}
```

Column widths include the theme's cell padding. Tables with a different column
count, or without valid explicit widths, retain their content-sized eager layout.
Matching explicit widths also apply in eager mode. Lazy tables require standard
solid borders with positive, whole-point widths. Dashed/custom strokes and
fractional border widths retain eager rendering to preserve their appearance.
Lazy row heights and numbered
marker widths are estimated until measured, so scrolling can adjust layout.
The existing `.lazy` mode continues to defer only top-level blocks.
