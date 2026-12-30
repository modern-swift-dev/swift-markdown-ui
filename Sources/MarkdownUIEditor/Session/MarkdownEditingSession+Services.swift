#if os(macOS) && canImport(AppKit)
    import AppKit

    /// Replacing a selection with what a macOS service made of its plain text.
    extension MarkdownEditingSession {
        /// An image, table or rule in the selection, which the service got as readable text.
        private struct SentObject {
            /// Where its character is in the projected text.
            let location: Int
            /// The selected line it is in, and the sent text of that line.
            let line: Int
            let lineRange: NSRange
            let textRange: NSRange
            /// The document's block, for a table or rule, which has a line of its own.
            let block: MarkdownBlock?
        }

        /// A line of returned text with a character for every object in it.
        private struct ReturnedLine {
            var text: String
            var objects: [SentObject] = []

            mutating func append(_ object: SentObject) {
                text += "\u{FFFC}"
                objects.append(object)
            }

            /// The block that this line stands for, if it is a table or rule.
            var block: MarkdownBlock? {
                objects.count == 1 && text == "\u{FFFC}" ? objects[0].block : nil
            }
        }

        /// Replaces the selection with the text that a service returned for it.
        ///
        /// As many lines as the selection has keep their blocks, and their formatting when only their case changed.
        /// Other text is pasted. Images, tables and rules are never lost: each one replaces its text wherever that
        /// comes back. One whose text the service changed stays as it was, a table or rule in place of its changed
        /// text and an image at the end of its line, or of all the text when its line can't be told.
        func replaceSelection(withServiceText text: String) -> Bool {
            guard isEditable, let bridge, bridge.markdownSelectedRanges.count == 1, bridge.markdownSelectedRanges[0].length > 0 else {
                return false
            }
            let storage = bridge.markdownTextStorage
            let range = withoutPrecedingLineEnds(bridge.markdownSelectedRanges[0])
            let text = Self.normalizingSeparators(text)
            let (sent, objects) = sentText(in: range)
            guard text != sent else {
                return true
            }
            let lines = restoring(objects, sent: sent as NSString, in: text, lineCount: storage.attributedSubstring(from: range).string.components(separatedBy: "\n").count)
            let restored = lines.map(\.text).joined(separator: "\n")
            let isInPlace = objects.allSatisfy { object in
                object.block == nil || lines.indices.contains(object.line) && lines[object.line].block != nil
                    && lines[object.line].objects[0].location == object.location
            }
            if isInPlace, replaceLines(in: range, with: restored, objects: lines.flatMap(\.objects).map(\.location)) {
                return true
            }
            guard !objects.isEmpty, let unit = projection.index.unit(atProjectionUTF16Offset: range.location) else {
                return paste(MarkdownClipboardPayload(plainText: text), replacing: range)
            }
            return pasteBlocks(blocks(of: lines), replacing: range, staysApart: restored.hasSuffix("\n") && isWholeLines(range, in: unit))
        }

        /// The plain text of a range, as a service gets it, and the objects in it.
        private func sentText(in range: NSRange) -> (text: String, objects: [SentObject]) {
            guard let bridge else {
                return ("", [])
            }
            let storage = bridge.markdownTextStorage
            var sent = ""
            var objects: [SentObject] = []
            var location = range.location
            for (index, line) in (storage.string as NSString).substring(with: range).components(separatedBy: "\n").enumerated() {
                sent += index > 0 ? "\n" : ""
                let start = sent.utf16.count
                var found: [(location: Int, textRange: NSRange)] = []
                for (offset, piece) in line.components(separatedBy: "\u{FFFC}").enumerated() {
                    if offset > 0 {
                        let text = Self.readableText(ofObjectWith: storage.attributes(at: location, effectiveRange: nil)) ?? ""
                        found.append((location, NSRange(location: sent.utf16.count, length: text.utf16.count)))
                        sent += text
                        location += 1
                    }
                    sent += piece
                    location += piece.utf16.count
                }
                location += 1
                let lineRange = NSRange(location: start, length: sent.utf16.count - start)
                objects += found.map { location, textRange in
                    let unit = projection.index.unit(atProjectionUTF16Offset: location)
                    let block = unit.flatMap { $0.kind.isAtomic ? leafBlock(at: $0.path) : nil }
                    return SentObject(location: location, line: index, lineRange: lineRange, textRange: textRange, block: block)
                }
            }
            return (sent, objects)
        }

        /// The returned text with every object in it, in place of its text where that came back.
        private func restoring(_ objects: [SentObject], sent: NSString, in text: String, lineCount: Int) -> [ReturnedLine] {
            let returned = text as NSString
            var found: [(object: SentObject, range: NSRange)] = []
            var missing: [SentObject] = []
            for object in objects {
                // A line that came back tells apart objects with the same text.
                let line = returned.range(matching: object.lineRange, of: sent).flatMap { line in
                    line.length == object.lineRange.length
                        ? NSRange(location: line.location + object.textRange.location - object.lineRange.location, length: object.textRange.length) : nil
                }
                if let range = line ?? returned.range(matching: object.textRange, of: sent),
                   !found.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) {
                    found.append((object, range))
                } else {
                    missing.append(object)
                }
            }
            var lines = [ReturnedLine(text: "")]
            func append(_ text: String) {
                for (index, line) in text.components(separatedBy: "\n").enumerated() {
                    if index > 0 {
                        lines.append(ReturnedLine(text: ""))
                    }
                    lines[lines.count - 1].text += line
                }
            }
            var location = 0
            for (object, range) in found.sorted(by: { ($0.range.location, $0.object.location) < ($1.range.location, $1.object.location) }) {
                append(returned.substring(with: NSRange(location: location, length: range.location - location)))
                location = NSMaxRange(range)
                // A table or rule has a line of its own.
                if object.block != nil, !lines[lines.count - 1].text.isEmpty {
                    append("\n")
                }
                lines[lines.count - 1].append(object)
                if object.block != nil, location < returned.length, returned.character(at: location) != 0x0A {
                    append("\n")
                }
            }
            append(returned.substring(from: location))
            return missing.isEmpty ? lines : adding(missing, to: lines, sent: sent, lineCount: lineCount)
        }

        /// Adds the objects whose text didn't come back to the lines they were in, or else at the end.
        private func adding(_ missing: [SentObject], to lines: [ReturnedLine], sent: NSString, lineCount: Int) -> [ReturnedLine] {
            func add(_ images: [SentObject], to line: inout ReturnedLine) {
                for image in images {
                    line.text += line.text.isEmpty || line.text.last?.isWhitespace == true ? "" : " "
                    line.append(image)
                }
            }
            let blocks = missing.filter { $0.block != nil }
            // The lines that the text of these blocks takes up now: as many as before, or fewer of a single one.
            var changedLines = blocks.map { sent.substring(with: $0.textRange).components(separatedBy: "\n").count }
            let spareLines = lines.count - (lineCount - blocks.count)
            if blocks.count == 1, 0 ... changedLines[0] ~= spareLines {
                changedLines = [spareLines]
            }
            if changedLines.reduce(0, +) == spareLines {
                var result: [ReturnedLine] = []
                var rest = lines[...]
                var droppedObjects = false
                for index in 0 ..< lineCount {
                    if let block = blocks.firstIndex(where: { $0.line == index }) {
                        droppedObjects = droppedObjects || rest.prefix(changedLines[block]).contains { !$0.objects.isEmpty }
                        rest = rest.dropFirst(changedLines[block])
                        result.append(ReturnedLine(text: "\u{FFFC}", objects: [blocks[block]]))
                    } else {
                        var line = rest.removeFirst()
                        add(missing.filter { $0.line == index }, to: &line)
                        result.append(line)
                    }
                }
                if !droppedObjects {
                    return result
                }
            }
            var result = lines
            let last = result.lastIndex { !$0.text.isEmpty && $0.block == nil }
            let images = missing.filter { $0.block == nil }
            if let last {
                add(images, to: &result[last])
            } else if !images.isEmpty {
                result.append(ReturnedLine(text: ""))
                add(images, to: &result[result.count - 1])
            }
            return result + blocks.map { ReturnedLine(text: "\u{FFFC}", objects: [$0]) }
        }

        /// Paragraphs of returned lines, separated by blank lines, tables and rules.
        private func blocks(of lines: [ReturnedLine]) -> [MarkdownBlock] {
            var blocks: [MarkdownBlock] = []
            var paragraph: [[MarkdownInline]] = []
            func endParagraph() {
                if !paragraph.isEmpty {
                    blocks.append(.paragraph(Array(paragraph.joined(separator: [.softBreak]))))
                    paragraph = []
                }
            }
            for line in lines {
                if let block = line.block {
                    endParagraph()
                    blocks.append(block)
                } else if line.text.allSatisfy(\.isWhitespace) {
                    endParagraph()
                } else {
                    let text = NSMutableAttributedString(string: line.text)
                    restoreObjects(at: line.objects.map(\.location), in: text)
                    paragraph.append(MarkdownAttributedInlineDecoder.decode(text))
                }
            }
            endParagraph()
            return blocks
        }
    }

    private extension NSString {
        /// The range in this text of a part of another text that has as many occurrences here, whatever their case.
        func range(matching range: NSRange, of other: NSString) -> NSRange? {
            guard range.length > 0 else {
                return nil
            }
            let part = other.substring(with: range)
            let occurrences = other.occurrences(of: part)
            let ownOccurrences = self.occurrences(of: part)
            guard occurrences.count == ownOccurrences.count, let index = occurrences.firstIndex(where: { $0.location == range.location }) else {
                return nil
            }
            return ownOccurrences[index]
        }

        private func occurrences(of part: String) -> [NSRange] {
            var result: [NSRange] = []
            var start = 0
            while start < length {
                let range = range(of: part, options: .caseInsensitive, range: NSRange(location: start, length: length - start))
                guard range.location != NSNotFound else {
                    break
                }
                result.append(range)
                start = range.location + 1
            }
            return result
        }
    }
#endif
