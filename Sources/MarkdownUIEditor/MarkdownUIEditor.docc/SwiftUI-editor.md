# SwiftUI editor

Use a document binding when the app needs structured Markdown. Use a string binding when it stores Markdown source.

```swift
import MarkdownUIEditor
import SwiftUI

struct DocumentEditor: View {
    @State private var document = MarkdownDocument(markdown: "# Draft")

    var body: some View {
        MarkdownEditor(document: $document)
            .markdownEditorTheme(.gitHub)
    }
}
```

The string initializer parses the binding value on input and writes normalized Markdown after an edit.

Assign a new value to the binding to replace the document, such as when opening
another note or restoring a saved version. Use a document binding when you also
need to retain empty paragraphs during editing; Markdown source normalizes them.

Replacing the document removes the editor's undo and redo steps, so Undo never
changes another note. Assigning the value the editor just wrote keeps them.

The editor shows what the binding holds. When a binding changes an edit, such as
one that limits the length of the text, the editor shows the changed value right
away and keeps the caret at the same text.

Markdown source can't hold a space at the end of a paragraph or an empty
paragraph. When a changed value lacks one of them at the caret, the editor keeps
it on screen, so the next word doesn't join the previous one.

A binding can also reject an edit by keeping its earlier value. Once a binding
has stored an edit right away, the editor takes rejected edits back at once.
Until then it keeps the text on screen, because the binding may only be slow:
one that saves after a pause, for example, can store the text later. So a
binding that rejects every edit from the first one on keeps showing them. A
binding that stores its first edit right away and later ones after a delay can
lose what is typed before its first delayed store; store every edit right away
and delay only the saving instead.

```swift
import MarkdownUIEditor
import SwiftUI

struct SourceEditor: View {
    @State private var markdown = "A [relative link](guide.md)"

    var body: some View {
        MarkdownEditor(markdown: $markdown, baseURL: URL(string: "https://example.com/docs/")!)
            .markdownEditorShowsFormattingToolbar(false)
    }
}
```

`baseURL` resolves relative image URLs in the editor projection. It does not rewrite the Markdown document.

Apply `markdownEditorIsEditable(false)` to show a document read-only. People can still select and copy text and open links, but typing, pasting, dropping, table cells, task checkboxes, and formatting commands leave the document unchanged. Changing the value takes effect immediately.

`MarkdownEditorTheme` belongs to this product. It is not `MarkdownUI.Theme` and does not require the renderer. Choose `.basic`, `.gitHub`, or `.docC`, or initialize a theme with native attributed-string attributes. Bold text and headings use the bold font of the theme font's family. On iOS, iPadOS, and Mac Catalyst the built-in themes follow Dynamic Type; a custom theme follows it only when initialized with `adjustsFontForContentSizeCategory: true`.

The default toolbar includes bold, italic, strikethrough, inline code, paragraph styles, lists, links, images, and table commands. Its enabled and selected states follow the current selection. Commands return keyboard focus to the edited text or table cell so typing can continue after using a control.

## Markdown shortcuts while typing

Turn on `markdownEditorConvertsMarkdownShortcuts(_:)` to convert a paragraph when the user types a Markdown block marker at its start. It is off by default.

| Typed | Becomes |
|---|---|
| `#` … `######` then space | Heading of that level |
| `-`, `*` or `+` then space | Bulleted list item |
| A number, then `.` or `)`, then space | Numbered list item starting at that number |
| `[ ] ` / `[x] ` | Unchecked / checked task item |
| `> ` | Block quote |
| Three backticks, an optional info string, then Return | Code block with that info string |

Undo right after a conversion restores the typed characters as text. Markers don't convert inside code blocks, while an input method is composing text, or, for list markers, inside a list.
