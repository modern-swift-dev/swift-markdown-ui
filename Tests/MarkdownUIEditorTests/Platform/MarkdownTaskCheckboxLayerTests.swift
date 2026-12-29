#if os(macOS) || os(iOS) || os(visionOS)
    @testable import MarkdownUIEditor
    import XCTest

    #if canImport(UIKit)
        import UIKit
    #else
        import AppKit
    #endif

    @MainActor final class MarkdownTaskCheckboxLayerTests: XCTestCase {
        func testMovingAndRecoloringCheckboxReusesShape() throws {
            let layer = MarkdownTaskCheckboxLayer()
            let theme = MarkdownEditorTheme.basic
            let black = CGColor(gray: 0, alpha: 1)
            let gray = CGColor(gray: 0.5, alpha: 1)
            let rect = CGRect(x: 70, y: 30, width: 1, height: 20)
            layer.update(anchor: .init(textRect: rect), checked: true, color: black, theme: theme)
            let firstPath = try XCTUnwrap(layer.path)
            let firstFrame = layer.frame

            for offset in 1 ... 20 {
                layer.update(anchor: .init(textRect: rect.offsetBy(dx: 0, dy: CGFloat(offset))), checked: true, color: gray, theme: theme)
                XCTAssertTrue(try XCTUnwrap(layer.path) === firstPath)
                XCTAssertEqual(layer.frame.minY, firstFrame.minY + CGFloat(offset))
                XCTAssertEqual(layer.strokeColor, gray)
            }
        }

        func testTogglingAndChangingFontSizeRebuildShape() throws {
            let layer = MarkdownTaskCheckboxLayer()
            let theme = MarkdownEditorTheme.basic
            let rect = CGRect(x: 70, y: 30, width: 1, height: 20)
            let color = CGColor(gray: 0, alpha: 1)
            layer.update(anchor: .init(textRect: rect), checked: false, color: color, theme: theme)
            let uncheckedPath = try XCTUnwrap(layer.path)
            layer.update(anchor: .init(textRect: rect), checked: true, color: color, theme: theme)
            let checkedPath = try XCTUnwrap(layer.path)
            XCTAssertNotEqual(checkedPath, uncheckedPath)

            #if canImport(UIKit)
                let font = UIFont.systemFont(ofSize: 40)
            #else
                let font = NSFont.systemFont(ofSize: 40)
            #endif
            let larger = MarkdownEditorTheme(
                bodyAttributes: [.font: font], headingAttributes: [:], codeAttributes: [:],
                sourceAttributes: [:], linkAttributes: [:], objectPlaceholderAttributes: [:]
            )
            let previousSize = layer.frame.size
            layer.update(anchor: .init(textRect: rect), checked: true, color: color, theme: larger)
            XCTAssertNotEqual(try XCTUnwrap(layer.path), checkedPath)
            XCTAssertGreaterThan(layer.frame.width, previousSize.width)
            XCTAssertEqual(layer.frame.width, 48)
            XCTAssertEqual(layer.lineWidth, 4)
        }

        func testTaskWithSeveralBlocksHasOneCheckbox() throws {
            let editor = laidOutEditor("- [ ] first\n  soft\n\n  second\n\n  > quoted\n- [x] done\n\n  more")
            XCTAssertEqual(checkboxes(in: editor).count, 2)

            // Below the checkbox, beside the second paragraph.
            let box = try XCTUnwrap(checkboxes(in: editor).first).frame
            let second = try XCTUnwrap(lineRects(of: "second", in: editor).first)
            XCTAssertEqual(editor.taskMarkerOffset(at: CGPoint(x: box.midX, y: box.midY)), 0)
            XCTAssertNil(editor.taskMarkerOffset(at: CGPoint(x: box.midX, y: second.midY)))
        }

        func testCheckboxIsRightOfRightToLeftText() throws {
            // Digits come first in the second text, which starts at the left edge of the digits.
            for text in ["\u{5e9}\u{5dc}\u{5d5}\u{5dd} \u{5e2}\u{5d5}\u{5dc}\u{5dd}", "12 \u{5e9}\u{5dc}\u{5d5}\u{5dd}", String(repeating: "\u{5e9}\u{5dc}\u{5d5}\u{5dd} ", count: 40) + "\u{5e9}"] {
                for source in ["- [ ] \(text)", "- [ ] abc\n- [ ] \(text)\n- [ ] end", "- a\n  - [ ] \(text)", "1. - [ ] \(text)"] {
                    try assertCheckboxIsRightOf(text, in: laidOutEditor(source))
                }
            }
        }

        func testCheckboxMovesWithTheWritingDirectionWhileTyping() throws {
            let editor = laidOutEditor("- [ ] a\n- [ ] ")
            editor.selectedRange = NSRange(location: 2, length: 0)
            let left = checkboxes(in: editor).map(\.frame.minX)
            for character in ["\u{5e9}", "\u{5dc}", "x"] {
                editor.type(character)
            }
            layOut(editor)
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "- [ ] a\n- [ ] \u{5e9}\u{5dc}x"))
            try assertCheckboxIsRightOf("\u{5e9}\u{5dc}x", in: editor)

            editor.selectedRange = NSRange(location: 2, length: 2)
            editor.pressBackspace()
            layOut(editor)
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "- [ ] a\n- [ ] x"))
            XCTAssertEqual(checkboxes(in: editor).map(\.frame.minX), left)
        }

        private func assertCheckboxIsRightOf(_ text: String, in editor: MarkdownTextView, file: StaticString = #filePath, line: UInt = #line) throws {
            let rects = lineRects(of: text, in: editor)
            let first = try XCTUnwrap(rects.first, file: file, line: line)
            let box = try XCTUnwrap(checkboxes(in: editor).map(\.frame).first { $0.minY < first.midY && $0.maxY > first.midY }, file: file, line: line)
            XCTAssertFalse(rects.contains { $0.insetBy(dx: 1, dy: 1).intersects(box) }, "\(box) covers \(rects)", file: file, line: line)
            let edge = rects.filter { abs($0.midY - first.midY) < 1 }.map(\.maxX).max() ?? 0
            XCTAssertGreaterThan(box.minX, edge, file: file, line: line)
            XCTAssertLessThan(box.minX, edge + 30, file: file, line: line)
            let offset = (editor.markdownTextStorage.string as NSString).range(of: text).location
            XCTAssertEqual(editor.taskMarkerOffset(at: CGPoint(x: box.midX, y: box.midY)), offset, file: file, line: line)
            XCTAssertNil(editor.taskMarkerOffset(at: CGPoint(x: first.midX, y: first.midY)), file: file, line: line)
        }

        private func checkboxes(in editor: MarkdownTextView) -> [MarkdownTaskCheckboxLayer] {
            #if canImport(UIKit)
                let layers = editor.layer.sublayers
            #else
                let layers = editor.layer?.sublayers
            #endif
            return (layers ?? []).compactMap { $0 as? MarkdownTaskCheckboxLayer }
        }

        /// The frame of each line of the text, in the editor's coordinates.
        private func lineRects(of text: String, in editor: MarkdownTextView) -> [CGRect] {
            let range = (editor.markdownTextStorage.string as NSString).range(of: text)
            guard let manager = editor.textLayoutManager, let content = manager.textContentManager,
                  let start = content.location(content.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length), let textRange = NSTextRange(location: start, end: end) else {
                return []
            }
            #if canImport(UIKit)
                let origin = CGPoint(x: editor.textContainerInset.left, y: editor.textContainerInset.top)
            #else
                let origin = editor.textContainerOrigin
            #endif
            var rects: [CGRect] = []
            manager.enumerateTextSegments(in: textRange, type: .standard) { _, rect, _, _ in
                rects.append(rect.offsetBy(dx: origin.x, dy: origin.y))
                return true
            }
            return rects
        }

        private func laidOutEditor(_ markdown: String) -> MarkdownTextView {
            let editor = MarkdownTextView.editing(markdown, in: self)
            #if canImport(AppKit) && !targetEnvironment(macCatalyst)
                let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 480), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = editor
                window.makeFirstResponder(editor)
                addTeardownBlock { @MainActor in window.contentView = nil }
            #endif
            layOut(editor)
            return editor
        }

        private func layOut(_ editor: MarkdownTextView) {
            if let manager = editor.textLayoutManager {
                manager.ensureLayout(for: manager.documentRange)
            }
            #if canImport(UIKit)
                editor.setNeedsLayout()
                editor.layoutIfNeeded()
            #else
                editor.needsLayout = true
                editor.layoutSubtreeIfNeeded()
            #endif
        }
    }
#endif
