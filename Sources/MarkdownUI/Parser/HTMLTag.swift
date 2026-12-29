import Foundation

struct HTMLTag {
    let name: String
}

extension HTMLTag {
    private enum Constants {
        static let tagExpression = try? NSRegularExpression(pattern: "^<\\/?([a-zA-Z][a-zA-Z0-9-]*)[^>]*>")
    }

    init?(_ description: String) {
        guard let tagExpression = Constants.tagExpression,
              let match = tagExpression.firstMatch(
                  in: description,
                  range: NSRange(description.startIndex..., in: description)
              ),
              let nameRange = Range(match.range(at: 1), in: description) else {
            return nil
        }

        self.name = String(description[nameRange])
    }

    /// The number of `<br>` tags on a line that holds nothing else, or `nil` for any other line.
    static func lineBreakCount(ofLine line: Substring) -> Int? {
        let onlyLineBreaks = "^[ \\t]*(?:<\\/?[bB][rR](?:[ \\t\\/][^<>]*)?>[ \\t]*)+$"
        guard line.range(of: onlyLineBreaks, options: .regularExpression) != nil else {
            return nil
        }
        return line.count { $0 == "<" }
    }
}
