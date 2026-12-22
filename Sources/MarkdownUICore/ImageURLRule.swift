import Foundation

/// Decides which image URLs may load. Both libraries' public image loading policies wrap one.
package struct ImageURLRule: Sendable {
    private let decision: @Sendable (URL) -> Bool

    package init(_ decision: @escaping @Sendable (URL) -> Bool) {
        self.decision = decision
    }

    package func allows(_ url: URL) -> Bool {
        self.decision(url.absoluteURL)
    }

    package static let allowAll = Self { _ in true }

    /// The rule for images requested by the current task, which also applies to redirects.
    ///
    /// Views set it around image provider calls, because providers receive only a URL.
    @TaskLocal package static var current = Self.allowAll

    /// Compares schemes and hosts case-insensitively. A set of hosts blocks URLs without a host.
    package static func allowing(schemes: Set<String>, hosts: Set<String>?) -> Self {
        let schemes = Set(schemes.map { $0.lowercased() })
        let hosts = hosts.map { Set($0.map { $0.lowercased() }) }
        return Self { url in
            guard let scheme = url.scheme?.lowercased(), schemes.contains(scheme) else {
                return false
            }
            guard let hosts else {
                return true
            }
            guard let host = url.host(percentEncoded: false)?.lowercased() else {
                return false
            }
            return hosts.contains(host)
        }
    }
}
