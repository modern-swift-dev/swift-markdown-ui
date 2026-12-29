import Foundation

/// How alike two elements are that ``pairedIndices(_:_:similarity:)`` may pair.
enum PairSimilarity {
    /// Never paired.
    static let none = 0
    /// Paired only when nothing speaks for another pair.
    static let weak = 2
    /// The same element.
    static let same = 1000

    /// The similarity of elements that share some of their parts, but aren't the same.
    static func partial(_ shared: Int, of count: Int) -> Int {
        count == 0 ? none : (same - 1) * shared / count
    }
}

/// Finds the elements of a changed sequence that the elements of the original one became, in order.
/// Returns the new index of each old element, or nil for removed ones.
///
/// Among equally good pairs the last ones win, as elements are more often added before others than after them.
func pairedIndices(_ oldCount: Int, _ newCount: Int, similarity: (_ old: Int, _ new: Int) -> Int) -> [Int?] {
    var pairs = [Int?](repeating: nil, count: oldCount)
    var old = 0 ..< oldCount
    var new = 0 ..< newCount
    while let last = old.last, let newLast = new.last, similarity(last, newLast) == PairSimilarity.same {
        pairs[last] = newLast
        old.removeLast()
        new.removeLast()
    }
    while let first = old.first, let newFirst = new.first, similarity(first, newFirst) == PairSimilarity.same {
        pairs[first] = newFirst
        old.removeFirst()
        new.removeFirst()
    }
    // Comparing everything with everything takes too long, so pair what is at the same place from the end.
    guard old.count * new.count <= 40000 else {
        for (index, newIndex) in zip(old.reversed(), new.reversed()) where similarity(index, newIndex) > PairSimilarity.none {
            pairs[index] = newIndex
        }
        return pairs
    }
    // The best total similarity of the first `row` old and `column` new elements.
    let width = new.count + 1
    var totals = [Int](repeating: 0, count: (old.count + 1) * width)
    var similarities = totals
    for (row, index) in old.enumerated() {
        for (column, newIndex) in new.enumerated() {
            let similarity = similarity(index, newIndex)
            let cell = (row + 1) * width + column + 1
            similarities[cell] = similarity
            totals[cell] = max(totals[cell - 1], totals[cell - width], totals[cell - width - 1] + similarity)
        }
    }
    var row = old.count
    var column = new.count
    while row > 0, column > 0 {
        let cell = row * width + column
        if similarities[cell] > PairSimilarity.none, totals[cell] == totals[cell - width - 1] + similarities[cell] {
            pairs[old.lowerBound + row - 1] = new.lowerBound + column - 1
            row -= 1
            column -= 1
        } else if totals[cell] == totals[cell - width] {
            row -= 1
        } else {
            column -= 1
        }
    }
    return pairs
}

/// Finds where positions of a text are after someone else changed the text, by the lines and words
/// around them. Offsets are in UTF-16.
struct TextPositionMap {
    private final class Line {
        let text: Substring
        let start: Int
        let length: Int
        /// The text without regard to case, as hosts may change it. Most lines are unchanged and don't need it.
        private(set) lazy var folded = Array(text.lowercased().utf8)

        init(text: Substring, start: Int) {
            self.text = text
            self.start = start
            self.length = text.utf16.count
        }
    }

    private let old: [Line]
    private let new: [Line]
    /// The new line of each old line.
    private let pairs: [Int?]

    init(from old: String, to new: String) {
        let oldLines = Self.lines(of: old)
        let newLines = Self.lines(of: new)
        self.old = oldLines
        self.new = newLines
        self.pairs = pairedIndices(oldLines.count, newLines.count) { Self.similarity(oldLines[$0], newLines[$1]) }
    }

    func callAsFunction(_ range: NSRange) -> NSRange {
        let start = position(range.location)
        return NSRange(location: start, length: range.length == 0 ? 0 : max(start, position(NSMaxRange(range))) - start)
    }

    /// Whether the line at an offset is still there, with at most half of it changed.
    func recognizesLine(at offset: Int) -> Bool {
        guard let index = lineIndex(at: offset), let pair = pairs[index] else {
            return false
        }
        return Self.similarity(old[index], new[pair]) >= PairSimilarity.same / 2
    }

    private func lineIndex(at offset: Int) -> Int? {
        old.lastIndex { $0.start <= offset }
    }

    private func position(_ offset: Int) -> Int {
        guard let index = lineIndex(at: offset) else {
            return 0
        }
        guard let pair = pairs[index] else {
            // The line is gone, so stay after the text that was before it.
            return pairs[..<index].last { $0 != nil }?.map { new[$0].start + new[$0].length } ?? 0
        }
        // The start of a text stays its start when the first line is another one.
        if offset == 0, Self.similarity(old[index], new[pair]) <= PairSimilarity.weak {
            return 0
        }
        let characters = Array(old[index].text)
        let newCharacters = Array(new[pair].text)
        var remaining = offset - old[index].start
        let column = characters.prefix { character in
            remaining -= character.utf16.count
            return remaining >= 0
        }.count
        return new[pair].start + Self.length(newCharacters.prefix(Self.column(column, from: characters, to: newCharacters)))
    }

    private static func lines(of text: String) -> [Line] {
        var start = 0
        return text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { text in
            let line = Line(text: Substring(text), start: start)
            start += line.length + 1
            return line
        }
    }

    private static func length(_ characters: some Sequence<Character>) -> Int {
        characters.reduce(0) { $0 + $1.utf16.count }
    }

    private static func similarity(_ old: Line, _ new: Line) -> Int {
        guard old.text != new.text, old.folded != new.folded else {
            return PairSimilarity.same
        }
        guard !old.folded.isEmpty, !new.folded.isEmpty else {
            return PairSimilarity.weak - 1
        }
        let (prefix, suffix) = commonEnds(old.folded[...], new.folded[...])
        return max(PairSimilarity.weak, PairSimilarity.partial(prefix + suffix, of: max(old.folded.count, new.folded.count)))
    }

    /// How many elements the start and the end of two sequences share.
    private static func commonEnds<Element: Equatable>(_ old: ArraySlice<Element>, _ new: ArraySlice<Element>) -> (prefix: Int, suffix: Int) {
        let count = min(old.count, new.count)
        var prefix = 0
        while prefix < count, old[old.startIndex + prefix] == new[new.startIndex + prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < count - prefix, old[old.endIndex - 1 - suffix] == new[new.endIndex - 1 - suffix] {
            suffix += 1
        }
        return (prefix, suffix)
    }

    /// The column in a changed line, in characters.
    private static func column(_ column: Int, from old: [Character], to new: [Character]) -> Int {
        guard column > 0, old != new else {
            return column
        }
        let oldWords = words(of: old)
        let newWords = words(of: new)
        let oldTexts = oldWords.map { String(old[$0]).lowercased() }
        let newTexts = newWords.map { String(new[$0]).lowercased() }
        let pairs = pairedIndices(oldWords.count, newWords.count) {
            oldTexts[$0] == newTexts[$1] ? PairSimilarity.same : PairSimilarity.none
        }
        // The word that ends at the column or contains it.
        guard let word = oldWords.firstIndex(where: { $0.upperBound >= column }) else {
            return new.count
        }
        if let pair = pairs[word] {
            return newWords[pair].lowerBound + min(column - oldWords[word].lowerBound, newWords[pair].count)
        }
        // The changed text around the column, between words that stayed.
        let previous = pairs[..<word].lastIndex { $0 != nil }
        let next = pairs[word...].firstIndex { $0 != nil }
        let oldStart = previous.map { oldWords[$0].upperBound } ?? 0
        let oldText = old[oldStart ..< (next.map { oldWords[$0].lowerBound } ?? old.count)]
        let newStart = previous.flatMap { pairs[$0] }.map { newWords[$0].upperBound } ?? 0
        let newText = new[newStart ..< (next.flatMap { pairs[$0] }.map { newWords[$0].lowerBound } ?? new.count)]
        let (prefix, suffix) = commonEnds(oldText, newText)
        let offset = column - oldStart
        if offset <= prefix {
            return newStart + offset
        }
        if offset >= oldText.count - suffix {
            return newStart + newText.count - (oldText.count - offset)
        }
        return newStart + min(offset, newText.count - suffix)
    }

    /// Runs of letters and digits, and every other character on its own.
    private static func words(of characters: [Character]) -> [Range<Int>] {
        var words: [Range<Int>] = []
        var isInWord = false
        for (index, character) in characters.enumerated() {
            let isWordCharacter = character.isLetter || character.isNumber
            if isWordCharacter, isInWord, let last = words.last {
                words[words.count - 1] = last.lowerBound ..< index + 1
            } else {
                words.append(index ..< index + 1)
            }
            isInWord = isWordCharacter
        }
        return words
    }
}
