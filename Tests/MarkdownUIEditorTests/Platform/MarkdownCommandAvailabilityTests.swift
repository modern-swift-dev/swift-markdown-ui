#if os(macOS) || os(iOS) || os(visionOS)
    @testable import MarkdownUIEditor
    import XCTest

    #if os(macOS)
        import AppKit
    #else
        import UIKit
    #endif

    /// A command that is enabled changes something, a command shown as active is, and the caret is at the result.
    @MainActor final class MarkdownCommandAvailabilityTests: XCTestCase {
        /// What the toolbar offers, and the link that the tested documents have.
        private static let commands = MarkdownEditorCommandState.toolbarCommands + [.setLink(destination: "u", title: nil)]
        private static let table = "| h |\n|---|\n| c |"

        func testTextTypedAfterInsertingARuleGoesBelowIt() {
            let cases: [(source: String, caret: Int, expected: String)] = [
                ("abc", 3, "abc\n\n---\n\nnext"),
                ("abc\n\ndef", 1, "abc\n\n---\n\nnext\n\ndef"),
                ("", 0, "---\n\nnext"),
                ("> abc\n\ndef", 3, "> abc\n>\n> ---\n>\n> next\n\ndef"),
                ("```\nabc\n```", 1, "```\nabc\n```\n\n---\n\nnext"),
                ("---", 1, "---\n\n---\n\nnext"),
                (Self.table, 1, Self.table + "\n\n---\n\nnext")
            ]
            for (source, caret, expected) in cases {
                let host = RecordingHost()
                let editor = MarkdownTextView.editing(source, in: self)
                editor.markdownDelegate = host
                editor.selectedRange = NSRange(location: caret, length: 0)

                editor.perform(.insertThematicBreak)
                for character in "next" {
                    editor.type(String(character))
                }

                XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected), source)
                XCTAssertEqual(host.published.count, 5, source)
                XCTAssertEqual(host.published.last, editor.document, source)
                editor.assertProjectsDocument(source)
            }
        }

        func testInsertingARuleReplacesOnlyAnEmptyParagraph() {
            let empty = MarkdownBlock.paragraph([])
            let text = MarkdownBlock.paragraph([.text("a")])
            let emptyHeading = MarkdownBlock.heading(level: .one, content: [])
            let cases: [(blocks: [MarkdownBlock], caret: Int, expected: [MarkdownBlock])] = [
                ([empty], 0, [.thematicBreak]),
                ([text, empty, text], 2, [text, .thematicBreak, text]),
                ([.blockquote([empty])], 0, [.blockquote([.thematicBreak])]),
                ([text], 0, [text, .thematicBreak]),
                ([emptyHeading], 0, [emptyHeading, .thematicBreak])
            ]
            for (blocks, caret, expected) in cases {
                let editor = MarkdownTextView.editing("", in: self)
                let original = MarkdownDocument(blocks: blocks)
                editor.document = original
                editor.selectedRange = NSRange(location: caret, length: 0)
                let undoManager = editor.undoManager

                editor.perform(.insertThematicBreak)
                XCTAssertEqual(editor.document.blocks, expected)

                undoManager?.undo()
                if undoManager != nil {
                    XCTAssertEqual(editor.document, original)
                }
            }
        }

        func testConvertingSeveralBlocksToAListMakesOneList() {
            let ordered = MarkdownEditorCommand.convertList(.ordered(start: 1))
            let bulleted = MarkdownEditorCommand.convertList(.unordered)
            let cases: [(source: String, first: String, last: String, command: MarkdownEditorCommand, expected: String)] = [
                ("> a\n>\n> b", "a", "b", ordered, "> 1. a\n> 2. b"),
                ("> a\n>\n> b\n>\n> c", "b", "c", ordered, "> a\n>\n> 1. b\n> 2. c"),
                ("> > a\n> >\n> > b", "a", "b", bulleted, "> > - a\n> > - b"),
                ("p\n\n- a\n- b\n\nq", "p", "q", bulleted, "- p\n- a\n- b\n- q"),
                ("p\n\n- a\n- b\n\nq", "p", "a", ordered, "1. p\n2. a\n3. b\n\nq"),
                ("p\n\n1. a\n2. b\n\nq", "b", "q", bulleted, "p\n\n- a\n- b\n- q"),
                ("- a\n\n1. b", "a", "b", ordered, "1. a\n2. b"),
                ("- [x] a\n- [ ] b\n\nq", "a", "q", .convertList(.task), "- [x] a\n- [ ] b\n- [ ] q"),
                ("- a\n\n  - b\n\nq", "b", "q", bulleted, "- a\n\n  - b\n\n- q"),
                ("p\n\n> a\n\nq", "p", "q", bulleted, "- p\n- > a\n- q"),
                ("- a\n  - b\n- c", "a", "c", ordered, "1. a\n   1. b\n2. c")
            ]
            for (source, first, last, command, expected) in cases {
                let host = RecordingHost()
                let editor = MarkdownTextView.editing(source, in: self)
                editor.markdownDelegate = host
                let text = editor.projectedText as NSString
                let start = text.range(of: first).location
                let selection = NSRange(location: start, length: text.range(of: last).location + 1 - start)
                editor.selectedRange = selection

                XCTAssertTrue(editor.canPerform(command), source)
                editor.perform(command)

                XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected), source)
                XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), editor.document, source)
                XCTAssertEqual(host.published, [editor.document], source)
                XCTAssertEqual(editor.selectedRange, selection, source)
                XCTAssertTrue(editor.editingSession.isActive(command), source)
                editor.assertProjectsDocument(source)
            }
        }

        func testInlineStylesToggleOffAcrossBlocksThatCannotHaveThem() {
            let styles: [MarkdownInlineStyle] = [.strong, .emphasis, .strikethrough, .code]
            for block in ["```\nx\n```", "---", Self.table, "<div>x</div>", "![x](u)"] {
                for style in styles {
                    let source = "a\n\n\(block)\n\nb"
                    let editor = MarkdownTextView.editing(source, in: self)
                    editor.document = MarkdownDocument(markdown: source)
                    let original = editor.document
                    editor.selectedRange = NSRange(location: 0, length: editor.projectedText.utf16.count - 1)
                    let command = MarkdownEditorCommand.toggleInline(style)
                    let message = "\(style) over \(block)"
                    XCTAssertFalse(editor.editingSession.isActive(command), message)

                    editor.perform(command)
                    XCTAssertNotEqual(editor.document, original, message)
                    XCTAssertTrue(editor.editingSession.isActive(command), message)

                    editor.perform(command)
                    XCTAssertEqual(editor.document, original, message)
                    XCTAssertFalse(editor.editingSession.isActive(command), message)
                }
            }
        }

        func testInlineStylesToggleOffWhenTheSelectionStartsOrEndsInsideInlineHTML() {
            let styles: [MarkdownInlineStyle] = [.strong, .emphasis, .strikethrough]
            let cases: [(source: String, start: Int, length: Int, styled: String)] = [
                ("a <b>b</b> c\n\ne", 3, 11, "a <b>*b</b> c*\n\n*e*"),
                ("e\n\na <b>b</b> c", 0, 11, "*e*\n\n*a <b>b*</b> c"),
                ("a <i><b>b</b></i> c", 3, 10, "a <i>*<b>b</b>*</i> c")
            ]
            for (source, start, length, styled) in cases {
                for style in styles {
                    let marker = switch style {
                        case .strong: "**"
                        case .emphasis: "*"
                        case .strikethrough: "~~"
                        case .code: "`"
                    }
                    let editor = MarkdownTextView.editing(source, in: self)
                    let original = editor.document
                    let host = RecordingHost()
                    editor.markdownDelegate = host
                    editor.selectedRange = NSRange(location: start, length: length)
                    let command = MarkdownEditorCommand.toggleInline(style)
                    let message = "\(style) in \(source)"

                    editor.perform(command)
                    XCTAssertEqual(editor.document.markdown, styled.replacingOccurrences(of: "*", with: marker) + "\n", message)
                    XCTAssertTrue(editor.editingSession.isActive(command), message)
                    XCTAssertTrue(editor.canPerform(command), message)

                    editor.perform(command)
                    XCTAssertEqual(editor.document, original, message)
                    XCTAssertFalse(editor.editingSession.isActive(command), message)
                    XCTAssertEqual(host.published.count, 2, message)
                }
            }
        }

        func testInlineStyleIsNotActiveWhereItCannotApply() {
            for source in ["```\nx\n```", "---\n\n---", "a\n\n---"] {
                let editor = MarkdownTextView.editing(source, in: self)
                editor.selectedRange = NSRange(location: 1, length: 1)
                XCTAssertFalse(editor.editingSession.isActive(.toggleInline(.strong)), source)
                XCTAssertFalse(editor.canPerform(.toggleInline(.strong)), source)
            }
        }

        func testBlockStyleStateCoversTheWholeSelection() {
            let cases: [(source: String, style: MarkdownBlockStyle, expected: Bool)] = [
                ("a\n\n# b", .paragraph, false),
                ("a\n\nb", .paragraph, true),
                ("a\n\n---\n\nb", .paragraph, true),
                ("---\n\n---", .paragraph, false),
                ("```\na\n```\n\nb", .code(info: nil), false),
                ("```\na\n```\n\n```\nb\n```", .code(info: nil), true),
                ("# a\n\n---\n\n# b", .heading(.one), true),
                ("# a\n\n## b", .heading(.one), false)
            ]
            for (source, style, expected) in cases {
                let editor = MarkdownTextView.editing(source, in: self)
                editor.selectedRange = NSRange(location: 0, length: editor.projectedText.utf16.count - 1)
                XCTAssertEqual(editor.editingSession.isActive(.convertBlock(style)), expected, "\(style) in \(source)")
            }
        }

        func testConvertingSeveralBlocksKeepsThemSelected() {
            let editor = MarkdownTextView.editing("```\none\n```\n\n```\ntwo\n```\n\nafter", in: self)
            editor.selectedRange = NSRange(location: 0, length: 9)
            let heading = MarkdownEditorCommand.convertBlock(.heading(.two))

            editor.perform(heading)
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "## one\n\n## two\n\nafter"))
            XCTAssertTrue(editor.editingSession.isActive(heading))

            editor.perform(heading)
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "one\n\ntwo\n\nafter"))
        }

        func testAnEmptyCodeBlockCanBeQuotedAndListed() {
            let commands: [MarkdownEditorCommand] = [.convertBlock(.blockquote), .convertList(.unordered)]
            for command in commands {
                for caret in 0 ... 1 {
                    let editor = MarkdownTextView.editing("```\n```", in: self)
                    editor.selectedRange = NSRange(location: caret, length: 0)
                    XCTAssertTrue(editor.canPerform(command))
                    editor.perform(command)
                    XCTAssertTrue(editor.editingSession.isActive(command), "\(command) at \(caret)")
                }
            }
        }

        func testRemoveLinkIsAvailableForALinkInAnySelectedBlock() {
            let editor = MarkdownTextView.editing("a\n\n[b](u)", in: self)
            editor.selectedRange = NSRange(location: 0, length: 3)
            XCTAssertTrue(editor.canPerform(.removeLink))

            editor.perform(.removeLink)

            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "a\n\nb"))
            XCTAssertFalse(editor.canPerform(.removeLink))
        }

        func testSettingTheLinkThatIsAlreadyThereIsUnavailableButTheLinkCanBeEdited() {
            let same = MarkdownEditorCommand.setLink(destination: "v", title: nil)
            let other = MarkdownEditorCommand.setLink(destination: "w", title: nil)
            for (range, sameIsAvailable) in [
                (NSRange(location: 3, length: 0), false), (NSRange(location: 2, length: 2), false), (NSRange(location: 0, length: 4), true)
            ] {
                let editor = MarkdownTextView.editing("a [cd](v)", in: self)
                editor.selectedRange = range
                XCTAssertEqual(editor.canPerform(same), sameIsAvailable, "\(range)")
                XCTAssertTrue(editor.canPerform(other), "\(range)")
                XCTAssertTrue(editor.editingSession.canEditLink, "\(range)")
                let state = MarkdownEditorCommandState(canPerform: editor.canPerform, isActive: { editor.editingSession.isActive($0) })
                XCTAssertTrue(state.canEditLink, "\(range)")
            }
            let editor = MarkdownTextView.editing("[ab](https://)\n\n---", in: self)
            editor.selectedRange = NSRange(location: 1, length: 0)
            XCTAssertTrue(editor.editingSession.canEditLink, "The link is what a new link starts as")
            editor.selectedRange = NSRange(location: 3, length: 1)
            XCTAssertFalse(editor.editingSession.canEditLink, "A rule can't be a link")
        }

        func testInsertedImageSourceIsTrimmedOrRejected() {
            for source in ["https://x.invalid/a.png\n", "https://x.invalid/a.png\t", " https://x.invalid/a.png"] {
                let editor = MarkdownTextView.editing("x", in: self)
                editor.selectedRange = NSRange(location: 1, length: 0)

                editor.perform(.insertImage(source: source, title: nil, alt: "a"))

                let expected = MarkdownDocument(markdown: "x![a](https://x.invalid/a.png)")
                XCTAssertEqual(editor.document, expected, source.debugDescription)
                XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), expected, source.debugDescription)
            }
            for source in ["https://x.invalid/\na.png", "a\u{7}.png"] {
                let editor = MarkdownTextView.editing("x", in: self)
                let command = MarkdownEditorCommand.insertImage(source: source, title: nil, alt: "a")
                XCTAssertFalse(editor.canPerform(command), source.debugDescription)
                editor.editingSession.perform(command)
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: "x"), source.debugDescription)
            }
        }

        func testCanPerformAgreesWithPerformInATableCell() throws {
            let sources = [
                "| ab |\n|---|\n| c |", "> | ab |\n> |---|\n> | c |", "- | [ab](u) |\n  |---|\n  | c |",
                "| a<br />b |\n|---|\n| c |", "| a<b>b</b> |\n|---|\n| c |"
            ]
            let uneven = MarkdownTable(
                alignments: [.none],
                header: MarkdownTableRow(cells: [MarkdownTableCell(content: [.text("ab")])]),
                rows: [MarkdownTableRow(cells: []), MarkdownTableRow(cells: [MarkdownTableCell(content: []), MarkdownTableCell(content: [])])]
            )
            for document in sources.map(MarkdownDocument.init(markdown:)) + [MarkdownDocument(blocks: [.table(uneven)])] {
                for range in [(0, 0), (1, 0), (0, 2), (1, 1), (2, 0)].map(NSRange.init(location:length:)) {
                    for command in Self.commands {
                        let bridge = CommandBridge()
                        let session = MarkdownEditingSession(document: document)
                        session.attach(to: bridge)
                        let original = session.document
                        let table = try XCTUnwrap(bridge.markdownTextStorage.attribute(.attachment, at: 0, effectiveRange: nil) as? MarkdownTableAttachment)
                        table.controller.updateSelection(at: MarkdownTableCellPosition(section: .header, column: 0), range: range)
                        let typing = table.controller.activeTypingAttributes as NSDictionary
                        let isEnabled = session.canPerform(command)

                        session.perform(command)

                        let isChanged = session.document != original || !typing.isEqual(to: table.controller.activeTypingAttributes)
                        XCTAssertEqual(isEnabled, isChanged, "\(command) at \(range) in \(document.markdown)")
                    }
                }
            }
        }

        /// Tries every command at every caret and selection in and next to every kind of block.
        func testCanPerformAgreesWithPerformAtEveryKindOfBlock() {
            let blocks = [
                "ab", "# ab", "```\nab\n```", "```\n```", "<div>ab</div>", "---", Self.table, "> ab", "- ab", "- [x] ab", "1. a\n   - b",
                "**a** b", "[ab](u)", "![a](u)", "`ab`", "a<b>b</b>"
            ]
            for block in blocks {
                for source in [block, "c\n\n\(block)\n\n---"] {
                    assertCommandsMatch(in: MarkdownDocument(markdown: source))
                }
            }
        }

        private func assertCommandsMatch(in document: MarkdownDocument, file: StaticString = #filePath, line: UInt = #line) {
            let bridge = CommandBridge()
            var published: [MarkdownDocument] = []
            let session = MarkdownEditingSession(document: document) { published.append($0) }
            session.attach(to: bridge)
            for location in 0 ... bridge.markdownTextStorage.length {
                for length in 0 ... bridge.markdownTextStorage.length - location {
                    let range = NSRange(location: location, length: length)
                    for command in Self.commands {
                        bridge.markdownSelectedRanges = [range]
                        session.selectionDidChange()
                        let message = "\(command) at \(range) in \(document.markdown.debugDescription)"
                        let typing = bridge.markdownTypingAttributes as NSDictionary
                        let isEnabled = session.canPerform(command)
                        if case .toggleInline = command, session.isActive(command) {
                            XCTAssertTrue(isEnabled, message, file: file, line: line)
                        }

                        session.perform(command)

                        let isChanged = session.document != document
                        XCTAssertEqual(isEnabled, isChanged || !typing.isEqual(to: bridge.markdownTypingAttributes), message, file: file, line: line)
                        XCTAssertEqual(published, isChanged ? [session.document] : [], message, file: file, line: line)
                        session.replaceDocument(document)
                        published = []
                    }
                }
            }
        }
    }

    @MainActor private final class CommandBridge: TextViewBridge {
        let markdownTextStorage = NSTextStorage()
        var markdownSelectedRanges = [NSRange(location: 0, length: 0)]
        var markdownTypingAttributes: [NSAttributedString.Key: Any] = [:]
        let markdownHasMarkedText = false
        let undoManager: UndoManager? = nil

        func unmarkText() {}

        func replaceAttributedCharacters(in range: NSRange, with replacement: NSAttributedString) {
            markdownTextStorage.replaceCharacters(in: range, with: replacement)
        }
    }
#endif
