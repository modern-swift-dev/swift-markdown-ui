# Platform behavior

On iOS, Mac Catalyst, and visionOS, `MarkdownTextView` subclasses `UITextView`. It supports touch selection, Dynamic Type, undo and redo through its own undo manager, hardware keyboard commands, edit menus, drag and drop, and an input assistant with bold and italic actions. visionOS has no input assistant, so offer those actions in your own controls there.

Dynamic Type applies on UIKit only. The built-in themes scale body, heading, code, and table cell text with the view's content size category, keeping their sizes relative to each other, and the editor renders the document again at the new size when the text size changes, keeping the selection. Custom themes keep their font sizes unless they opt in with `adjustsFontForContentSizeCategory`; their fonts are then the sizes at the default (Large) category and scale like the built-in themes.

On macOS, `MarkdownTextView` subclasses `NSTextView`. AppKit has no content size category, so theme fonts keep their sizes. `MarkdownEditor` places it in an `NSScrollView`. The view uses the responder chain for standard commands and supports the Format menu, keyboard shortcuts, find, spelling, substitutions, mouse selection, services, and native undo.

Smart quotes, smart dashes, spelling correction, text completion, and data detection follow the settings in macOS, as in any `NSTextView`. Set properties such as `isAutomaticDashSubstitutionEnabled` on the view to change them. Table cells share these settings with the view, also when the user changes one in a cell. The editor never applies smart quotes, smart dashes, spelling correction, or text replacements in code or HTML.

Both text views use TextKit 2. Their public editor APIs are the same where UIKit and AppKit permit it: set `document`, assign `editorTheme`, observe `markdownDelegate`, and call `canPerform(_:)` or `perform(_:)`.

## Languages

The formatting toolbar, menus, keyboard shortcut titles, and accessibility labels are available in English, French, German, and Spanish. They follow the languages your app supports, so they appear in one of them only when your app is localized in it too.

## tvOS and watchOS

There is no editor on tvOS and watchOS: neither has a text view that can host rich TextKit 2 editing. `MarkdownUIEditor` still builds there, so a multiplatform target can link it, but it contains only ``MarkdownDocument`` and the other platform-neutral types. Put code that uses `MarkdownEditor`, `MarkdownTextView`, or `MarkdownEditorTheme` inside `#if os(iOS) || os(macOS) || os(visionOS)`. To show Markdown on those platforms, use `MarkdownUI`.
