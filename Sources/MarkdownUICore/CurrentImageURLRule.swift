import Foundation
import os

/// A rule that can be replaced while images load with it.
package final class CurrentImageURLRule: Sendable {
    private struct State {
        var rule: ImageURLRule
        /// Rules can't be compared, so this tells whether one was replaced.
        var generation = 0
    }

    private let state: OSAllocatedUnfairLock<State>

    package init(_ rule: ImageURLRule = .allowAll) {
        state = OSAllocatedUnfairLock(initialState: State(rule: rule))
    }

    package func replace(with rule: ImageURLRule) {
        state.withLock {
            $0.rule = rule
            $0.generation += 1
        }
    }

    /// Decides with the rule that is current when it is asked.
    package var rule: ImageURLRule {
        ImageURLRule { self.allows($0) }
    }

    /// - Parameter record: Receives the decision before it is checked that the rule is still current.
    package func allows(_ url: URL, record: (Bool) -> Void = { _ in }) -> Bool {
        while true {
            // Custom rules run outside the lock.
            let (rule, generation) = state.withLock { ($0.rule, $0.generation) }
            let isAllowed = rule.allows(url)
            record(isAllowed)
            if state.withLock({ $0.generation == generation }) {
                return isAllowed
            }
        }
    }
}
