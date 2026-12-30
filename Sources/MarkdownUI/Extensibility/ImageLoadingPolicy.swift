import Foundation
internal import MarkdownUICore

/// A policy that decides which URLs Markdown views may load images from.
///
/// Markdown views check each image's resolved URL against the current policy before they pass it
/// to an image provider, so the policy also applies to custom ``ImageProvider`` and
/// ``InlineImageProvider`` types. A blocked image is never requested and shows its alternative text instead.
///
/// ``DefaultImageProvider`` and ``DefaultInlineImageProvider`` also check every redirect, and an image whose redirect is
/// blocked fails to load. Custom providers that download images themselves must check redirects on their own.
///
/// To configure the policy for a view hierarchy, use the `markdownImageLoadingPolicy(_:)` modifier.
/// The following example only loads secure images from one host, which keeps untrusted Markdown
/// from fetching arbitrary remote URLs:
///
/// ```swift
/// MarkdownView(untrustedMarkdown)
///   .markdownImageLoadingPolicy(.allowing(schemes: ["https"], hosts: ["images.example.com"]))
/// ```
///
/// When the policy changes, images whose URL it now allows load, and images whose URL it now blocks show their
/// alternative text. Images that are still loading follow it for their next redirects. Redirects that were already
/// followed or blocked aren't checked again.
public struct ImageLoadingPolicy: Sendable {
    let rule: ImageURLRule

    /// Returns whether Markdown views may load an image from the given URL.
    ///
    /// - Parameter url: The image URL. A relative URL is resolved against its base URL first.
    public func allows(_ url: URL) -> Bool {
        self.rule.allows(url)
    }

    /// A policy that allows every image URL.
    ///
    /// This is the default policy.
    public static let allowAll = Self(rule: .allowAll)

    /// A policy that allows image URLs with one of the given schemes and, optionally, hosts.
    ///
    /// Schemes and hosts are compared case-insensitively. An international host matches in both its Unicode
    /// form, like `bücher.example`, and its encoded form, `xn--bcher-kva.example`. URLs without a scheme,
    /// such as a relative path without a base URL, are blocked.
    ///
    /// - Parameters:
    ///   - schemes: The allowed URL schemes, such as `"https"`, `"file"` or `"data"`.
    ///   - hosts: The allowed hosts, or `nil` to allow any host for the allowed schemes. When you pass
    ///            a set of hosts, URLs without a host, such as `data:` URLs, are blocked.
    public static func allowing(schemes: Set<String>, hosts: Set<String>? = nil) -> Self {
        Self(rule: .allowing(schemes: schemes, hosts: hosts))
    }

    /// A policy that uses a custom decision.
    ///
    /// - Parameter decision: A closure that returns whether an image may load from an absolute URL.
    public static func custom(_ decision: @escaping @Sendable (URL) -> Bool) -> Self {
        Self(rule: ImageURLRule(decision))
    }
}
