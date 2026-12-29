import Foundation

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    extension MarkdownEditorTheme {
        /// What text views draw over links. Their own link color would replace the theme's.
        static var linkTextAttributes: [NSAttributedString.Key: Any] {
            #if os(iOS) || os(visionOS)
                [:]
            #elseif canImport(AppKit)
                [.cursor: NSCursor.pointingHand]
            #endif
        }

        /// The theme's link attributes. AppKit underlines links unless the theme says otherwise.
        var drawnLinkAttributes: [NSAttributedString.Key: Any] {
            #if os(iOS) || os(visionOS)
                linkAttributes
            #elseif canImport(AppKit)
                [.underlineStyle: NSUnderlineStyle.single.rawValue].merging(linkAttributes) { _, theme in theme }
            #endif
        }

        /// Attributes of text with an inline style.
        func attributes(for style: InlineStyle) -> [NSAttributedString.Key: Any] {
            var result: [NSAttributedString.Key: Any] = if style.isCode {
                codeAttributes
            } else if style.isHTML {
                sourceAttributes
            } else if let headingLevel = style.headingLevel {
                headingAttributes[headingLevel] ?? bodyAttributes
            } else {
                bodyAttributes
            }
            if style.linkDestination != nil {
                result.merge(drawnLinkAttributes) { _, replacement in replacement }
            }
            if style.isBold {
                result[.markdownEditorStrong] = true
            }
            if style.isItalic {
                result[.markdownEditorEmphasis] = true
            }
            if style.isCode {
                result[.markdownEditorCode] = true
            }
            if style.isHTML {
                result[.markdownEditorInlineHTML] = true
            }
            if style.isStrikethrough {
                result[.markdownEditorStrikethrough] = true
            }
            if let destination = style.linkDestination {
                result[.markdownEditorLinkDestination] = destination
                result[.link] = destination.encodingInvalidURLCharacters
            }
            if let title = style.linkTitle {
                result[.markdownEditorLinkTitle] = title
            }

            #if os(iOS) || os(visionOS)
                guard var font = result[.font] as? UIFont else {
                    return result
                }
                if style.isItalic, let italic = font.withTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic)) {
                    font = italic
                }
                if style.isBold || style.headingLevel != nil {
                    font = font.boldInSameFamily
                }
                result[.font] = font
                if style.isStrikethrough {
                    result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                return result
            #elseif canImport(AppKit)
                guard var font = result[.font] as? NSFont else {
                    return result
                }
                let wantsBold = style.isBold || style.headingLevel != nil
                if wantsBold {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
                }
                if style.isItalic {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
                }
                result[.font] = font
                if style.isStrikethrough {
                    result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                return result
            #endif
        }
    }

    #if os(iOS) || os(visionOS)
        private extension UIFont {
            func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont? {
                fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: pointSize) }
            }

            /// The bold font of this font's family, or the bold system font when the family has none.
            var boldInSameFamily: UIFont {
                let traits = fontDescriptor.symbolicTraits.union(.traitBold)
                guard traits != fontDescriptor.symbolicTraits else {
                    return self
                }
                // The bold trait only makes system fonts semibold, so they start from the bold system font.
                let system = UIFont.systemFont(ofSize: pointSize, weight: .bold).withTraits(traits)
                if let system, system.familyName == familyName {
                    return system
                }
                return withTraits(traits) ?? system ?? self
            }
        }
    #endif
#endif
