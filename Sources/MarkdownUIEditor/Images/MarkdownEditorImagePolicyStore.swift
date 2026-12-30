import Foundation
internal import MarkdownUICore
import os

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// An editor's image loading policy, shared by all of its images, including those in table cells.
    ///
    /// Images ask it when they load, however late that is, and hear when the policy is replaced.
    @MainActor final class MarkdownEditorImagePolicyStore {
        private(set) var policy: MarkdownEditorImageLoadingPolicy
        fileprivate let currentRule: CurrentImageURLRule
        private let loaders = NSHashTable<MarkdownImageViewLoader>.weakObjects()

        init(_ policy: MarkdownEditorImageLoadingPolicy = .allowAll) {
            self.policy = policy
            self.currentRule = CurrentImageURLRule(policy.rule)
        }

        /// Hides and stops the images that the new policy decides differently about, without loading them again.
        /// - Returns: Whether there are any.
        func replace(with policy: MarkdownEditorImageLoadingPolicy) -> Bool {
            self.policy = policy
            currentRule.replace(with: policy.rule)
            return loaders.allObjects.count { $0.policyDidChange() } > 0
        }

        func add(_ loader: MarkdownImageViewLoader) {
            loaders.add(loader)
        }
    }

    /// The URLs an image needs, which are its own and those it is redirected to, and whether the policy allows them.
    ///
    /// Policies can't be compared, but a new one matters to an image only if it decides differently about these.
    final class MarkdownImagePolicyDecisions: Sendable {
        private let currentRule: CurrentImageURLRule
        private let decisions = OSAllocatedUnfairLock(initialState: [URL: Bool]())

        @MainActor init(_ store: MarkdownEditorImagePolicyStore) {
            currentRule = store.currentRule
        }

        /// The rule to load the image with. It may be asked on any thread.
        var rule: ImageURLRule {
            ImageURLRule { self.allows($0) }
        }

        func allows(_ url: URL) -> Bool {
            currentRule.allows(url) { isAllowed in
                self.decisions.withLock { $0[url] = isAllowed }
            }
        }

        /// Decides about the same URLs again.
        /// - Returns: Whether a decision changed.
        func update() -> Bool {
            let previous = decisions.withLock { $0 }
            // Every URL is asked about, so that all decisions are up to date afterwards.
            let changed = previous.filter { url, wasAllowed in allows(url) != wasAllowed }
            return !changed.isEmpty
        }
    }
#endif
