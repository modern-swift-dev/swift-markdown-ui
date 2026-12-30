# Commands and focus

``MarkdownEditorCommand`` describes a typed editing action. Native text views expose `canPerform(_:)` and `perform(_:)`.

```swift
import MarkdownUIEditor
import UIKit

let textView = MarkdownTextView(usingTextLayoutManager: true)
textView.document = MarkdownDocument(markdown: "A sentence")

let command = MarkdownEditorCommand.toggleInline(.strong)
if textView.canPerform(command) {
    textView.perform(command)
}
```

Commands cover inline styling, block and list conversion, links, images, indentation, task state, thematic breaks, and table edits. A structural command is one native undo operation. `canPerform(_:)` returns `false` where a command would change nothing, such as inserting an image in a code block or converting a paragraph to a paragraph. Inline formatting and list conversion also support selections spanning multiple blocks. Inline formatting skips code blocks, tables, thematic breaks, and HTML blocks in the selection. Converting blocks next to each other to a list makes one list, which also takes the items of lists among them. A thematic break is inserted after the active block, or in place of an empty paragraph, with the insertion point after it. Choosing an active heading level, quote, or list style toggles it off: the heading becomes a paragraph, the quoted block leaves its quote, and the selected list items become paragraphs. Converting to a code block keeps images as their Markdown source and joins neighbouring selected blocks into one code block. On a code block it only changes the language, or nothing without a new one, and it is unavailable at a table or thematic break. An inline command at a collapsed insertion point changes typing attributes, so subsequent text receives the style without inserting Markdown markers. A link set there covers everything typed until the insertion point moves away. Otherwise text typed at the edge of a link stays outside it.

Select text and open its contextual menu to access **Style → Bold**, **Italic**, or **Strikethrough**. This works in ordinary document text and table cells, using a right-click on macOS or the text-editing menu on iOS. Table cells additionally offer the **Table** submenu for row, column, and alignment commands. The standard system editing actions remain available.

## Keyboard shortcuts

While the editor itself has keyboard focus, these shortcuts apply on macOS and with a hardware keyboard on iOS:

- **Tab** and **Shift-Tab** indent and outdent the list item at the caret. Shift-Tab on a top-level item turns it into a paragraph. Outside a list, both keep their standard behavior, and table cells keep using them to move between cells. See <doc:Tables-images-and-HTML> for the keys that enter and leave a table.
- **Shift-Return**, or Control-Return on macOS, inserts a hard line break in a paragraph, saved as a trailing backslash (`\`).
- **Shift-Command-X** toggles strikethrough.
- **Command-K** opens the "Add or edit link" dialog of the SwiftUI `MarkdownEditor`. The dialog edits the URL and optional title of the link at the selection. `MarkdownTextView` used directly has no Command-K, so apps add their own link interface.

The shortcuts don't fire while a table cell or another view has focus. On iOS, they appear in the hardware keyboard's discoverability overlay.

SwiftUI hosts can add controls that operate on the currently focused editor through ``MarkdownEditorContext``.

```swift
import MarkdownUIEditor
import SwiftUI

struct BoldButton: View {
    @FocusedValue(\.markdownEditorContext) private var editor

    var body: some View {
        Button("Bold") {
            editor?.perform(.toggleInline(.strong))
        }
        .disabled(editor?.canPerform(.toggleInline(.strong)) != true)
    }
}
```

The context is absent when no `MarkdownEditor` is focused. It never edits a background editor by accident.

`MarkdownEditorContext` is observable. Custom toolbars that retain a context should observe it with `@ObservedObject` and use `isActive(_:)` to display selected formatting. At a collapsed caret, inline commands apply to subsequent typing, including inside a table cell.
