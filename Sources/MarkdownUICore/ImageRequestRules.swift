import Foundation
import os

/// The rules of every view waiting for one shared image request, and the redirects it followed.
///
/// A redirect is followed when any waiting view allows it. Views then receive the image only when
/// their own rule allows every redirect, so sharing a request never loosens a rule.
package final class ImageRequestRules: Sendable {
    private struct State {
        var rules: [UUID: ImageURLRule] = [:]
        var redirects: [URL] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    package init() {}

    package func add(_ rule: ImageURLRule, for waiterID: UUID) {
        state.withLock { $0.rules[waiterID] = rule }
    }

    package func remove(_ waiterID: UUID) {
        state.withLock { _ = $0.rules.removeValue(forKey: waiterID) }
    }

    /// The rule to follow while loading.
    package var redirectRule: ImageURLRule {
        ImageURLRule { url in
            // Custom rules run outside the lock.
            guard self.state.withLock({ Array($0.rules.values) }).contains(where: { $0.allows(url) }) else {
                return false
            }
            self.state.withLock { $0.redirects.append(url) }
            return true
        }
    }

    package var redirects: [URL] {
        state.withLock { $0.redirects }
    }

    package func allowsRedirects(for waiterID: UUID) -> Bool {
        let (rule, redirects) = state.withLock { ($0.rules[waiterID], $0.redirects) }
        return rule.map { redirects.allSatisfy($0.allows) } ?? false
    }
}
