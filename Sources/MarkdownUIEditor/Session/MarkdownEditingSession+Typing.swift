import Foundation

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// A link set at the caret, or whose text is typed over, which covers the text typed there until
    /// the caret moves away.
    struct CaretLink {
        var link: MarkdownEditorLink
        /// How far the caret is from the end of the text, which typing at the caret doesn't change.
        var distanceFromEnd: Int

        /// The link that `attributes` give to the next text typed at a caret, if any.
        init?(_ attributes: [NSAttributedString.Key: Any], caret: Int, in text: NSAttributedString) {
            guard let link = MarkdownEditorLink(attributes) else {
                return nil
            }
            self.link = link
            distanceFromEnd = text.length - caret
        }

        /// Whether a selection is still the caret that the link was set at.
        func isAt(_ selection: NSRange, in text: NSAttributedString) -> Bool {
            selection.length == 0 && text.length - selection.location == distanceFromEnd
        }
    }

    extension NSAttributedString {
        /// The attributes of a character, for text typed in its place.
        func typingAttributes(ofTextAt offset: Int) -> [NSAttributedString.Key: Any] {
            var attributes = attributes(at: offset, effectiveRange: nil)
            attributes.removeValue(forKey: .attachment)
            attributes.removeValue(forKey: .markdownEditorNodeID)
            attributes.removeValue(forKey: .markdownEditorObjectKind)
            attributes.removeValue(forKey: .markdownEditorHardBreak)
            return attributes
        }
    }

    extension MarkdownEditorTheme {
        /// Attributes of the next text typed in a leaf that starts at `leafStart`.
        ///
        /// Text typed over a selection looks like the start of what it replaces. At a caret it gets
        /// the inline styles before the caret, or after it at the leaf's start. Text at the edge of a
        /// link or inline HTML stays outside it, unless `caretLink` was set there.
        func typingAttributes(
            replacing selection: NSRange,
            in text: NSAttributedString,
            leafStart: Int,
            leaf: ProjectionUnit.Kind,
            caretLink: CaretLink?
        ) -> [NSAttributedString.Key: Any] {
            let caret = selection.location
            let followsText = selection.length == 0 && caret > leafStart
            let index = followsText ? caret - 1 : min(caret, text.length - 1)
            var attributes = text.typingAttributes(ofTextAt: index)
            guard selection.length == 0 else {
                return attributes
            }
            attributes.removeValue(forKey: .markdownEditorEmptyLinksAfter)
            // The line break of an empty leaf hands its links to the first text typed.
            if followsText || (text.string as NSString).character(at: index) != 0x0A {
                attributes.removeValue(forKey: .markdownEditorEmptyLinksBefore)
            }
            let next = followsText && caret < text.length ? text.attributes(at: caret, effectiveRange: nil) : [:]
            if let caretLink, caretLink.isAt(selection, in: text) {
                setLink(caretLink.link, in: &attributes, leaf: leaf)
            } else if MarkdownEditorLink(attributes) != MarkdownEditorLink(next) {
                removeLink(from: &attributes, leaf: leaf)
            }
            if leaf != .htmlBlock, attributes[.markdownEditorInlineHTML] != nil, next[.markdownEditorInlineHTML] == nil {
                attributes.removeValue(forKey: .markdownEditorInlineHTML)
                restyle(&attributes, dropping: sourceAttributes, leaf: leaf)
            }
            return attributes
        }

        func setLink(_ link: MarkdownEditorLink, in attributes: inout [NSAttributedString.Key: Any], leaf: ProjectionUnit.Kind) {
            attributes[.markdownEditorLinkDestination] = link.destination
            attributes[.markdownEditorLinkTitle] = link.title
            restyle(&attributes, leaf: leaf)
        }

        func removeLink(from attributes: inout [NSAttributedString.Key: Any], leaf: ProjectionUnit.Kind) {
            guard attributes.removeValue(forKey: .markdownEditorLinkDestination) != nil else {
                return
            }
            attributes.removeValue(forKey: .markdownEditorLinkTitle)
            attributes.removeValue(forKey: .link)
            restyle(&attributes, dropping: drawnLinkAttributes, leaf: leaf)
        }

        /// Turns an inline style on or off. Code has no other styles.
        func toggle(_ style: MarkdownInlineStyle, in attributes: inout [NSAttributedString.Key: Any], leaf: ProjectionUnit.Kind) {
            let key: NSAttributedString.Key = switch style {
                case .strong: .markdownEditorStrong
                case .emphasis: .markdownEditorEmphasis
                case .strikethrough: .markdownEditorStrikethrough
                case .code: .markdownEditorCode
            }
            var dropped = style == .code ? codeAttributes : [:]
            // The text of a finished task is struck through as well.
            if (attributes[.markdownEditorTaskChecked] as? NSNumber)?.boolValue != true {
                dropped[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if (attributes[key] as? NSNumber)?.boolValue == true {
                attributes.removeValue(forKey: key)
            } else {
                if style == .code {
                    attributes.removeValue(forKey: .markdownEditorStrong)
                    attributes.removeValue(forKey: .markdownEditorEmphasis)
                    attributes.removeValue(forKey: .markdownEditorStrikethrough)
                    removeLink(from: &attributes, leaf: leaf)
                }
                attributes[key] = true
            }
            restyle(&attributes, dropping: dropped, leaf: leaf)
        }

        /// Gives text the theme attributes of its inline styles, without those that no longer apply.
        private func restyle(
            _ attributes: inout [NSAttributedString.Key: Any],
            dropping dropped: [NSAttributedString.Key: Any] = [:],
            leaf: ProjectionUnit.Kind
        ) {
            // Lists and quotes set their own paragraph style.
            let paragraphStyle = attributes[.paragraphStyle]
            for key in dropped.keys {
                attributes.removeValue(forKey: key)
            }
            attributes.merge(self.attributes(for: InlineStyle(attributes, in: leaf))) { _, replacement in replacement }
            attributes[.paragraphStyle] = paragraphStyle
        }
    }

    /// The attributes that the next typed text gets.
    extension MarkdownEditingSession {
        func typingAttributes(
            replacing selection: NSRange,
            in textStorage: NSTextStorage
        ) -> [NSAttributedString.Key: Any] {
            guard textStorage.length > 0 else {
                return theme.bodyAttributes
            }
            let caret = min(max(0, selection.location), textStorage.length)
            let selection = NSRange(location: caret, length: min(selection.length, textStorage.length - caret))
            let unit = projection.index.unit(atProjectionUTF16Offset: caret)
            var attributes = theme.typingAttributes(
                replacing: selection,
                in: textStorage,
                leafStart: unit?.projectionRange.location ?? 0,
                leaf: unit?.kind ?? .paragraph,
                caretLink: caretLink
            )
            if caret > 0, caret < textStorage.length, caret != unit?.projectionRange.location,
               (textStorage.string as NSString).character(at: caret - 1) == 0x0A {
                // A new line has its own list marker, indent and direction.
                attributes[.paragraphStyle] = textStorage.attribute(.paragraphStyle, at: caret, effectiveRange: nil)
            }
            return attributes
        }

        /// How far the text at `offset` starts from the right edge, or nil when its line isn't right-to-left text
        /// in a list or quote.
        func rightToLeftIndent(at offset: Int) -> CGFloat? {
            guard let storage = bridge?.markdownTextStorage, offset < storage.length,
                  let style = storage.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle,
                  style.baseWritingDirection == .rightToLeft else {
                return nil
            }
            return style.headIndent
        }

        /// Whether native edits left lines of these leaves with a list marker, indent, writing direction or inline style
        /// that they don't have in a fresh projection, such as a new line of code in a list item.
        func linesNeedRendering(at paths: [EditorNodePath]) -> Bool {
            paths.contains { path in
                projection.index.unit(at: path).map { linesNeedRendering(in: $0) || showsLeftOutStyles(in: $0) } ?? false
            }
        }

        /// Whether the text of a leaf has inline styles that the document lacks, because they would nest too deeply.
        private func showsLeftOutStyles(in unit: ProjectionUnit) -> Bool {
            // Typed text can have five: bold, italic, struck text, code and a link.
            guard unit.path.remainingNestingLevels <= 5, let storage = bridge?.markdownTextStorage,
                  let block = leafBlock(at: unit.path) else {
                return false
            }
            let range = NSRange(location: unit.projectionRange.location, length: unit.projectionRange.length - 1)
            guard NSMaxRange(range) <= storage.length, let shown = replacingRichContent(in: block, with: storage.attributedSubstring(from: range)) else {
                return false
            }
            return shown != block
        }

        private func linesNeedRendering(in unit: ProjectionUnit) -> Bool {
            let range = unit.projectionRange.nsRange
            // Only leaves in lists and quotes have paragraph styles.
            guard unit.path.components.count > 1, let storage = bridge?.markdownTextStorage, NSMaxRange(range) <= storage.length else {
                return false
            }
            // Edits never replace the last line break, so it keeps the leaf's own attributes.
            let marker = storage.attribute(.markdownEditorItemStart, at: NSMaxRange(range) - 1, effectiveRange: nil) as? String
            guard marker == storage.attribute(.markdownEditorItemStart, at: range.location, effectiveRange: nil) as? String else {
                return true
            }
            return storage.lines(ofLeaf: range, marker: marker ?? "").contains { line in
                let style = storage.attribute(.paragraphStyle, at: line.range.location, effectiveRange: nil) as? NSParagraphStyle
                return style?.markerLevels != line.markerLevels || (style?.baseWritingDirection == .rightToLeft) != line.isRightToLeft
            }
        }

        func updateTypingAttributes(
            for command: MarkdownEditorCommand,
            bridge: any TextViewBridge
        ) -> Bool {
            var attributes = bridge.markdownTypingAttributes
            let leafAtCaret = projection.index.unit(atProjectionUTF16Offset: bridge.markdownSelectedRanges.first?.location ?? 0)?.kind ?? .paragraph
            switch command {
                case let .toggleInline(style):
                    theme.toggle(style, in: &attributes, leaf: leafAtCaret)
                case let .setLink(destination, title):
                    theme.setLink(MarkdownEditorLink(destination: destination, title: title), in: &attributes, leaf: leafAtCaret)
                case .removeLink:
                    theme.removeLink(from: &attributes, leaf: leafAtCaret)
                default:
                    return false
            }
            bridge.markdownTypingAttributes = attributes
            return true
        }

        func attributedInsertion(_ string: String) -> NSAttributedString {
            NSAttributedString(string: string, attributes: bridge?.markdownTypingAttributes ?? theme.bodyAttributes)
        }
    }
#endif
