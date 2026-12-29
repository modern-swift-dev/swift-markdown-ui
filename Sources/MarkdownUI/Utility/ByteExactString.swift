import Foundation

/// A string that is equal to another only when their UTF-8 bytes are.
///
/// `String` treats canonically equivalent text as equal, but cmark, URLs, and syntax highlighters
/// can tell it apart, so caches compare their sources with this type.
struct ByteExactString: Hashable, Sendable {
    let string: String

    init(_ string: String) {
        self.string = string
    }

    /// Views compare their source on every update, so an unchanged one is equal without reading it,
    /// and other bytes are compared in bulk.
    static func == (lhs: Self, rhs: Self) -> Bool {
        // `withUTF8` copies a string that doesn't store its UTF-8 bytes, as one from Objective-C may
        // not. An unchanged one is still the same object.
        if !lhs.string.isContiguousUTF8, (lhs.string as NSString) === (rhs.string as NSString) {
            return true
        }
        return lhs.withBytes { lhs in
            rhs.withBytes { rhs in
                lhs.hasSameBytes(as: rhs)
            }
        }
    }

    /// Whether this source is `earlier` after a stream or an edit: it still starts with the first
    /// quarter of `earlier`, or still ends with its last quarter.
    func isRevision(of earlier: Self) -> Bool {
        self.withBytes { bytes in
            earlier.withBytes { earlierBytes in
                let count = earlierBytes.count / 4
                return count <= bytes.count
                    && (UnsafeBufferPointer(rebasing: bytes.prefix(count))
                        .hasSameBytes(as: UnsafeBufferPointer(rebasing: earlierBytes.prefix(count)))
                        || UnsafeBufferPointer(rebasing: bytes.suffix(count))
                        .hasSameBytes(as: UnsafeBufferPointer(rebasing: earlierBytes.suffix(count))))
            }
        }
    }

    private func withBytes<Result>(_ body: (UnsafeBufferPointer<UInt8>) -> Result) -> Result {
        var string = self.string
        return string.withUTF8(body)
    }

    func hash(into hasher: inout Hasher) {
        var string = self.string
        string.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
    }
}

private extension UnsafeBufferPointer<UInt8> {
    func hasSameBytes(as other: Self) -> Bool {
        self.count == other.count
            && (self.baseAddress == other.baseAddress || memcmp(self.baseAddress, other.baseAddress, self.count) == 0)
    }
}
