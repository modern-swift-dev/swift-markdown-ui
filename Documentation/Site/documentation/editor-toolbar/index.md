---
title: "Add your own formatting buttons"
description: "Control the focused Markdown editor from a toolbar, a menu, or any other view."
group: Guides
order: 10
---

# Add your own formatting buttons

The editor has a toolbar with all commands. If you need fewer buttons, or want them in another place, hide it and send commands to the editor yourself.

## Find the editor

The editor that has the keyboard publishes a `MarkdownEditorContext`. Read it with `@FocusedValue`, and send it a command:

```swift
import MarkdownUIEditor
import SwiftUI

struct BoldButton: View {
    @FocusedValue(\.markdownEditorContext) private var editor

    var body: some View {
        Button("Bold", systemImage: "bold") {
            editor?.perform(.toggleInline(.strong))
        }
        .disabled(editor?.canPerform(.toggleInline(.strong)) != true)
    }
}
```

The context is `nil` when no editor has the keyboard, so the button is then off. After a command, the keyboard goes back to the text.

## Show which styles are on

The context tells you when the selection changes. Observe it in a view of its own to show the current style:

```swift
struct FormattingBar: View {
    @ObservedObject var editor: MarkdownEditorContext

    var body: some View {
        HStack {
            button("Bold", symbol: "bold", command: .toggleInline(.strong))
            button("Heading", symbol: "textformat.size", command: .convertBlock(.heading(.two)))
            button("Checklist", symbol: "checklist", command: .convertList(.task))
        }
    }

    private func button(_ title: String, symbol: String, command: MarkdownEditorCommand) -> some View {
        Button(title, systemImage: symbol) {
            editor.perform(command)
        }
        .labelStyle(.iconOnly)
        .tint(editor.isActive(command) ? .accentColor : .secondary)
        .disabled(!editor.canPerform(command))
    }
}
```

## Put it together

Hide the built-in toolbar, and show yours while the editor has the keyboard:

```swift
struct NoteScreen: View {
    @State private var note = "# Note"
    @FocusedValue(\.markdownEditorContext) private var editor

    var body: some View {
        VStack {
            if let editor {
                FormattingBar(editor: editor)
            }
            MarkdownEditor(markdown: $note)
                .markdownEditorShowsFormattingToolbar(false)
        }
    }
}
```

## Commands

| Command | Examples |
| --- | --- |
| Text | `.toggleInline(.emphasis)`, `.setLink(destination:title:)`, `.removeLink` |
| Blocks | `.convertBlock(.blockquote)`, `.convertBlock(.code(info: "swift"))`, `.insertThematicBreak` |
| Lists | `.convertList(.unordered)`, `.toggleTask`, `.indent`, `.outdent` |
| Tables | `.insertTable(columns: 2, bodyRows: 2)`, `.insertTableRow`, `.setTableColumnAlignment(.center)` |
| Images | `.insertImage(source:title:alt:)` |

`canPerform(_:)` is false when a command would change nothing, for example a table command outside a table.

## See also

- [Commands and focus](/docs/swift-markdown-ui/documentation/markdownuieditor/commands-and-focus/): what each command does, and the keyboard shortcuts.
- [MarkdownEditorCommand](/docs/swift-markdown-ui/documentation/markdownuieditor/markdowneditorcommand/) in the API reference
