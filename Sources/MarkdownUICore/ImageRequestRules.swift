import Foundation
import os

/// The rules of every view waiting for one shared image request, and the redirects it followed.
///
/// A redirect is followed when any waiting view allows it. Views then receive the image only when
/// their own rule allows every redirect, so sharing a request never loosens a rule. A view that joins
/// after a redirect it allows was refused needs a new request, so sharing never tightens a rule either.
package final class ImageRequestRules: Sendable {
    /// What a waiting view receives when the request ends.
    package enum Delivery {
        case result
        case blockedRedirect
        /// The view needs a new request that follows its own rule.
        case retry(ImageURLRule)
    }

    private struct State {
        var rules: [UUID: ImageURLRule] = [:]
        var redirects: Set<URL> = []
        var refusedRedirect: URL?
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
            let isAllowed = self.state.withLock { Array($0.rules.values) }.contains { $0.allows(url) }
            self.state.withLock {
                if isAllowed {
                    $0.redirects.insert(url)
                } else {
                    $0.refusedRedirect = url
                }
            }
            return isAllowed
        }
    }

    package var redirects: Set<URL> {
        state.withLock { $0.redirects }
    }

    /// - Parameters:
    ///   - hasFailed: Whether the request failed, as it does when a redirect is refused.
    ///   - reusedRedirects: The redirects of the cached image that the request reuses, or none.
    package func delivery(for waiterID: UUID, hasFailed: Bool, reusedRedirects: Set<URL>) -> Delivery {
        let state = state.withLock { $0 }
        guard let rule = state.rules[waiterID], state.redirects.allSatisfy(rule.allows) else {
            return .blockedRedirect
        }
        let joinedAfterRefusal = hasFailed && state.refusedRedirect.map(rule.allows) == true
        return joinedAfterRefusal || !reusedRedirects.allSatisfy(rule.allows) ? .retry(rule) : .result
    }
}
