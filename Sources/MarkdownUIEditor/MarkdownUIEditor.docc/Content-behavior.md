# Content behavior

Paragraphs, headings, quotes, list items, task items, code blocks, links, tables, images, and thematic breaks stay richly projected while the editor has focus. Moving the insertion point into strong text does not reveal `**` delimiters. Typing there inherits the strong semantic attribute and updates the matching inline node.

The native attributed text carries internal semantic attributes for strong, emphasis, strikethrough, inline code, and links. TextKit edits reconcile those attributes into localized ``MarkdownInline`` changes. The editor does not keep a Markdown source draft or parse source after each keystroke. IME marked text remains under TextKit's control until composition ends.

Ordinary typing reconciles only the affected projection unit. The editor reuses live text storage and shifts later projection ranges. Unrelated table and image attachments keep their identity. Return, deletion across a block boundary, structural commands, theme changes, external document replacement, and undo restoration may rebuild the full projection.

Deleting a whole line leaves the next line's heading level, list and checkbox alone. When text joins the line before it, it takes that line's style, and an item's nested items move with its text. Return at the start of a heading moves the heading down.

A list item has one marker or checkbox, on its first line. Its other lines and blocks line up with its text, all items of a list line up beside its widest marker, and each nested level is indented further. Checkboxes are on the right of right-to-left text. An item that starts with a nested item, such as `1. - text`, shows both markers on that line. After a marker wider than one list indent, such as `1000.` or two markers, TextKit starts wrapped lines further out than the text.

Typing, commands, table changes, paste, and structural deletion are undo steps in the text view's `undoManager`, which body text and table cells share. Undoing or redoing a change to the body text while a cell has the keyboard moves the keyboard to the text. On macOS that is the window's undo manager. On iOS, Mac Catalyst, and visionOS each editor has its own.

Activating a link to a heading in the same document, such as `[Greeting](#hello-world)`, scrolls to that heading. Heading anchors follow GitHub's rules, with `-1`, `-2`, … appended to repeated headings. Other links keep the platform's default behavior.

Copying, cutting, and dragging text, and Services on macOS, carry Markdown and plain text. In the plain text, a table is its cells separated by tabs, an image is its alternative text, and a rule is `---`. Several selections on macOS are copied as separate paragraphs. Text dragged to another place in the same editor moves as one change and one undo step, whole lines stay blocks of their own, and list items join the list they are moved to. The editor prefers Markdown when structured Markdown content is available. Pasting bitmap data does not create managed image assets.

Text copied from inside a heading, list item, or quote is copied without that block's kind, so it joins the paragraph it is pasted into. A whole block, or a selection across blocks, keeps its structure. Text copied from inside code or an HTML block is plain text only. A single pasted paragraph goes where typed text would, and keeps the kind of the block it joins. Pasting several blocks never replaces a table, rule, HTML block, or code block beside the selection. Blocks pasted at the start of an HTML block go before it, and at the start of front matter after it, because front matter has to stay first. Whole lines, copied with the line break that ends them, stay apart from the line they are pasted in front of.

## Raw source

Some files contain syntax that the editor has no special editing for. It shows this syntax as raw source, like HTML, and writes it back unchanged:

- YAML front matter at the start of the document, between two `---` lines
- Footnote references such as `[^1]`, and footnote definitions with all of their lines
- GitHub alerts, which are quotes that start with a line such as `[!NOTE]`
- Link definitions such as `[label]: https://example.com` that no link in the document uses

You can edit the raw source. Undo, copy, and paste keep it. In the document it is a ``MarkdownBlock/html(_:)`` block, or a ``MarkdownInline/html(_:)`` value for a footnote reference. If you type this syntax into other text, it stays text.

Links that use a definition become inline links, and the definition is removed unless a footnote or an alert uses it too. Only line endings change in raw source: they become newlines, as in the rest of the document.

## Normalization

Markdown cannot store arbitrary font families, sizes, colors, underline, paragraph alignment, page layout, comments, or tracked changes. The editor drops those distinctions when it turns native text into ``MarkdownDocument`` and reapplies its theme from Markdown semantics. On macOS, the system's own formatting actions, such as Underline, Center,
Show Colors, or the font panel, leave the text and its look unchanged. Use the editor's commands for bold and italic.

Inline code and HTML retain their enclosing links and inline styles. Overlapping
runs use a stable nesting order: link, strong, emphasis, then strikethrough, around
the text, code, or HTML content. Adjacent equivalent wrappers merge. Markdown does
not permit nested links, so a link command keeps the visible children under one
link destination.

When punctuation would prevent a formatting delimiter from opening or closing,
serialization uses numeric character references for adjacent text. This preserves
the visible characters and formatting when the exported Markdown is parsed again.

Text that would read as Markdown, such as pipes that look like a table or a bare
web address, is escaped and stays text. In an e-mail address the at sign is escaped:
`me\@example.com` is text, while `me@example.com` is a link. Spaces at the end of a
paragraph, heading, or table cell aren't written.

Content can be nested up to 100 levels deep. A quote counts as three levels. A list, a
list item, a paragraph, a heading, an inline style, a link, and an image count as one
each, and so do a table, its row, and its cell. Quotes, lists, inline styles, links, and
images beyond that are replaced with what they contain, also in text that is typed or
pasted, and commands do nothing where they would nest deeper. List numbers go up to
999,999,999, the highest that Markdown allows, and items after that one repeat it.
Tables have up to 65,534 columns.

Plain-text paste inserts literal text, and so does dropped text without Markdown. A service that returns as many lines as were selected, such as Make Upper Case, keeps their blocks, and other plain text from Services is pasted. Images, tables, and rules always stay: one whose text the service changed or left out is kept as it was. Of rich text from other apps, only the characters are used. Asterisks and brackets in that payload remain visible characters. Carriage returns, CRLF pairs, and line and paragraph separators in plain text become newlines. A single newline becomes a soft line break, and a blank line starts a new paragraph, except inside code and HTML blocks, which keep the text as is. Markdown paste parses through ``MarkdownDocument/init(markdown:)`` and inserts the resulting semantic content. Serialization always goes through ``MarkdownDocument/markdown``.
