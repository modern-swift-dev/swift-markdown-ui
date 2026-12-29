import Foundation

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// The attributes that the next typed text gets.
    extension MarkdownEditingSession {
        func typingAttributes(
            at offset: Int,
            in textStorage: NSTextStorage
        ) -> [NSAttributedString.Key: Any] {
            guard textStorage.length > 0 else {
                return theme.bodyAttributes
            }
            let clampedOffset = min(max(0, offset), textStorage.length)
            let unitStart = projection.index.unit(atProjectionUTF16Offset: clampedOffset)?.projectionRange.location
            let index = if clampedOffset > 0, clampedOffset != unitStart {
                clampedOffset - 1
            } else {
                min(clampedOffset, textStorage.length - 1)
            }
            var attributes = typingAttributes(ofTextAt: index, in: textStorage)
            if index < clampedOffset {
                removeSemanticsEnding(at: clampedOffset, from: &attributes, in: textStorage)
                if clampedOffset < textStorage.length, (textStorage.string as NSString).character(at: index) == 0x0A {
                    // A new line has its own list marker, indent and direction.
                    attributes[.paragraphStyle] = textStorage.attribute(.paragraphStyle, at: clampedOffset, effectiveRange: nil)
                }
            }
            return attributes
        }

        /// The attributes of a character, for text typed in its place.
        func typingAttributes(ofTextAt offset: Int, in textStorage: NSTextStorage) -> [NSAttributedString.Key: Any] {
            var attributes = textStorage.attributes(at: offset, effectiveRange: nil)
            attributes.removeValue(forKey: .attachment)
            attributes.removeValue(forKey: .markdownEditorNodeID)
            attributes.removeValue(forKey: .markdownEditorObjectKind)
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

        /// Whether native edits left lines of these leaves with a list marker, indent or writing direction that
        /// they don't have in a fresh projection, such as a new line of code in a list item.
        func linesNeedRendering(at paths: [EditorNodePath]) -> Bool {
            paths.contains { path in
                projection.index.unit(at: path).map(linesNeedRendering) ?? false
            }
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

        /// Text typed right after a link or inline HTML is plain text, while other
        /// inline styles carry over. Typing strictly inside the run still extends it.
        func removeSemanticsEnding(
            at offset: Int,
            from attributes: inout [NSAttributedString.Key: Any],
            in textStorage: NSTextStorage
        ) {
            let next = offset < textStorage.length ? textStorage.attributes(at: offset, effectiveRange: nil) : [:]
            if let destination = attributes[.markdownEditorLinkDestination] as? String,
               next[.markdownEditorLinkDestination] as? String != destination {
                attributes.removeValue(forKey: .markdownEditorLinkDestination)
                attributes.removeValue(forKey: .markdownEditorLinkTitle)
                attributes.removeValue(forKey: .link)
                let base = if (attributes[.markdownEditorCode] as? NSNumber)?.boolValue == true {
                    theme.codeAttributes
                } else if case let .heading(level)? = projection.index.unit(atProjectionUTF16Offset: offset - 1)?.kind {
                    theme.headingAttributes[level] ?? theme.bodyAttributes
                } else {
                    theme.bodyAttributes
                }
                attributes[.foregroundColor] = base[.foregroundColor]
            }
            if (attributes[.markdownEditorInlineHTML] as? NSNumber)?.boolValue == true,
               (next[.markdownEditorInlineHTML] as? NSNumber)?.boolValue != true {
                attributes.removeValue(forKey: .markdownEditorInlineHTML)
            }
        }

        func updateTypingAttributes(
            for command: MarkdownEditorCommand,
            bridge: any TextViewBridge
        ) -> Bool {
            var attributes = bridge.markdownTypingAttributes
            switch command {
                case let .toggleInline(style):
                    let key: NSAttributedString.Key = switch style {
                        case .strong: .markdownEditorStrong
                        case .emphasis: .markdownEditorEmphasis
                        case .strikethrough: .markdownEditorStrikethrough
                        case .code: .markdownEditorCode
                    }
                    let wasEnabled = (attributes[key] as? NSNumber)?.boolValue == true
                        || (attributes[key] as? Bool) == true
                    if wasEnabled {
                        attributes.removeValue(forKey: key)
                    } else {
                        if style == .code {
                            removeNonCodeInlineSemantics(from: &attributes)
                            attributes.merge(theme.codeAttributes) { _, replacement in replacement }
                        }
                        attributes[key] = true
                    }
                    applyVisualTypingStyle(
                        style,
                        enabled: !wasEnabled,
                        to: &attributes,
                        bridge: bridge
                    )
                case let .setLink(destination, title):
                    attributes[.markdownEditorLinkDestination] = destination
                    attributes[.link] = destination.encodingInvalidURLCharacters
                    if let title {
                        attributes[.markdownEditorLinkTitle] = title
                    } else {
                        attributes.removeValue(forKey: .markdownEditorLinkTitle)
                    }
                    attributes.merge(theme.linkAttributes) { _, replacement in replacement }
                case .removeLink:
                    attributes.removeValue(forKey: .markdownEditorLinkDestination)
                    attributes.removeValue(forKey: .markdownEditorLinkTitle)
                    attributes.removeValue(forKey: .link)
                default:
                    return false
            }
            bridge.markdownTypingAttributes = attributes
            return true
        }

        func removeNonCodeInlineSemantics(
            from attributes: inout [NSAttributedString.Key: Any]
        ) {
            attributes.removeValue(forKey: .markdownEditorStrong)
            attributes.removeValue(forKey: .markdownEditorEmphasis)
            attributes.removeValue(forKey: .markdownEditorStrikethrough)
            attributes.removeValue(forKey: .markdownEditorLinkDestination)
            attributes.removeValue(forKey: .markdownEditorLinkTitle)
            attributes.removeValue(forKey: .link)
        }

        func applyVisualTypingStyle(
            _ style: MarkdownInlineStyle,
            enabled: Bool,
            to attributes: inout [NSAttributedString.Key: Any],
            bridge: any TextViewBridge
        ) {
            switch style {
                case .strikethrough:
                    if enabled || (attributes[.markdownEditorTaskChecked] as? NSNumber)?.boolValue == true {
                        attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    } else {
                        attributes.removeValue(forKey: .strikethroughStyle)
                    }
                case .code:
                    if enabled {
                        attributes.merge(theme.codeAttributes) { _, replacement in replacement }
                    } else {
                        let offset = bridge.markdownSelectedRanges.first?.location ?? 0
                        let base = projection.index.unit(atProjectionUTF16Offset: offset).flatMap { unit in
                            if case let .heading(level) = unit.kind {
                                return theme.headingAttributes[level]
                            }
                            return theme.bodyAttributes
                        } ?? theme.bodyAttributes
                        attributes.merge(base) { _, replacement in replacement }
                    }
                case .strong,
                     .emphasis:
                    #if os(iOS) || os(visionOS)
                        guard let font = attributes[.font] as? UIFont else {
                            return
                        }
                        var traits = font.fontDescriptor.symbolicTraits
                        let trait: UIFontDescriptor.SymbolicTraits = style == .strong ? .traitBold : .traitItalic
                        if enabled {
                            traits.insert(trait)
                        } else {
                            traits.remove(trait)
                        }
                        if let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
                            attributes[.font] = UIFont(descriptor: descriptor, size: font.pointSize)
                        }
                    #elseif canImport(AppKit)
                        guard let font = attributes[.font] as? NSFont else {
                            return
                        }
                        let trait: NSFontTraitMask = style == .strong ? .boldFontMask : .italicFontMask
                        attributes[.font] = enabled
                            ? NSFontManager.shared.convert(font, toHaveTrait: trait)
                            : NSFontManager.shared.convert(font, toNotHaveTrait: trait)
                    #endif
            }
        }

        func attributedInsertion(_ string: String) -> NSAttributedString {
            NSAttributedString(string: string, attributes: bridge?.markdownTypingAttributes ?? theme.bodyAttributes)
        }
    }
#endif
