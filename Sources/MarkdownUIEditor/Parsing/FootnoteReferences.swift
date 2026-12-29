import Foundation

/// Markdown whose footnote references, such as `[^1]`, are replaced with placeholders.
///
/// cmark reads a placeholder as text with punctuation at both ends, like the reference itself, and
/// the text it returns can then be told apart from brackets that the source escapes.
struct FootnoteReferences {
    enum Piece {
        case text(String)
        case reference(String)
    }

    /// A character that is in every placeholder.
    ///
    /// It is from a private use area, because cmark doesn't allow control characters in addresses.
    static let placeholderMark = "\u{10FFF3}"
    private static let start = "\u{2E28}\(placeholderMark)"
    private static let end = "\u{2E29}"

    private(set) var markdown = ""
    private var sources: [String] = []

    var isEmpty: Bool {
        sources.isEmpty
    }

    init(replacingReferencesIn source: String) {
        lazy var definedLabels = source.bracketedLabels(before: ":")
        let bytes = source.utf8
        var copied = bytes.startIndex
        var index = bytes.startIndex
        var isEscaped = false
        while index < bytes.endIndex {
            let byte = bytes[index]
            if byte == UInt8(ascii: "["), !isEscaped, let end = Self.endOfReference(at: index, in: source, definedLabels: definedLabels) {
                markdown += source[copied ..< index]
                markdown += "\(Self.start)\(sources.count)\(Self.end)"
                sources.append(String(source[index ..< end]))
                copied = end
                index = end
                continue
            }
            isEscaped = byte == UInt8(ascii: "\\") && !isEscaped
            bytes.formIndex(after: &index)
        }
        markdown += source[copied...]
    }

    private static func endOfReference(
        at start: String.Index,
        in source: String,
        definedLabels: @autoclosure () -> Set<String>
    ) -> String.Index? {
        let content = source.utf8[start...].dropFirst()
        guard content.first == UInt8(ascii: "^") else {
            return nil
        }
        let label = content.dropFirst().prefix { !" \t\n[]|`".utf8.contains($0) }
        let rest = source.utf8[label.endIndex...]
        guard !label.isEmpty, rest.first == UInt8(ascii: "]") else {
            return nil
        }
        let following = rest.dropFirst()
        if following.first == UInt8(ascii: "(") {
            return nil
        }
        if following.first == UInt8(ascii: "["), following.dropFirst().first != UInt8(ascii: "^"), let close = following.firstIndex(of: UInt8(ascii: "]")) {
            // These brackets are the text of a link if the ones that follow have a definition.
            guard !definedLabels().contains(Substring(following[..<close].dropFirst()).normalizedLabel) else {
                return nil
            }
        }
        return following.startIndex
    }

    /// The text of the footnote that starts with this line, or nil if the line doesn't start one.
    static func definitionText(of line: Substring) -> Substring? {
        guard line.utf8.starts(with: start.utf8), let end = line.utf8.firstRange(of: end.utf8),
              line.utf8[end.upperBound...].first == UInt8(ascii: ":") else {
            return nil
        }
        return Substring(line.utf8[end.upperBound...].dropFirst().drop { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") })
    }

    func pieces(of text: String) -> [Piece] {
        var pieces: [Piece] = []
        var rest = text[...]
        while let start = rest.utf8.firstRange(of: Self.start.utf8), let end = rest.utf8[start.upperBound...].firstRange(of: Self.end.utf8),
              let index = Int(rest[start.upperBound ..< end.lowerBound]), sources.indices.contains(index) {
            if start.lowerBound > rest.startIndex {
                pieces.append(.text(String(rest[..<start.lowerBound])))
            }
            pieces.append(.reference(sources[index]))
            rest = rest[end.upperBound...]
        }
        if !rest.isEmpty {
            pieces.append(.text(String(rest)))
        }
        return pieces
    }

    func restoring(_ text: String) -> String {
        pieces(of: text).map { piece in
            switch piece {
                case let .text(source),
                     let .reference(source): source
            }
        }.joined()
    }
}

extension String {
    /// The normalized text between each closing bracket and the opening one before it.
    func bracketedLabels(before suffix: String = "") -> Set<String> {
        var labels: Set<String> = []
        var start: String.Index?
        for index in utf8.indices {
            if utf8[index] == UInt8(ascii: "[") {
                start = utf8.index(after: index)
            } else if utf8[index] == UInt8(ascii: "]"), let labelStart = start {
                if utf8[index...].dropFirst().starts(with: suffix.utf8) {
                    labels.insert(self[labelStart ..< index].normalizedLabel)
                }
                start = nil
            }
        }
        return labels
    }
}

extension StringProtocol {
    /// This link label in a form that is the same for all labels that match it.
    var normalizedLabel: String {
        lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
