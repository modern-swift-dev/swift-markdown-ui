import Foundation
internal import MarkdownUICore

/// A policy that decides which URLs Markdown editors may load images from.
///
/// Editors check each image's resolved URL against the current policy before they pass it to the
/// editor's image provider, so the policy also applies to custom ``MarkdownEditorImageProvider`` types.
/// A blocked image is never requested and shows its alternative text instead.
///
/// ``MarkdownURLSessionImageProvider`` also checks every redirect, and an image whose redirect is
/// blocked fails to load. Custom providers that download images themselves must check redirects on their own.
///
/// To configure the policy for a view hierarchy, use the `markdownEditorImageLoadingPolicy(_:)` modifier.
/// For a `MarkdownTextView`, set its `imageLoadingPolicy` property.
/// The following example only loads secure images from one host, which keeps untrusted Markdown
/// from fetching arbitrary remote URLs:
///
/// ```swift
/// MarkdownEditor(markdown: $untrustedMarkdown)
///   .markdownEditorImageLoadingPolicy(.allowing(schemes: ["https"], hosts: ["images.example.com"]))
/// ```
///
/// In SwiftUI, set the policy before the editor appears. Changing it applies to images the editor
/// displays afterwards and doesn't reload images that are already requested or shown. Setting a text
/// view's `imageLoadingPolicy` redraws the document instead.
public struct MarkdownEditorImageLoadingPolicy: Sendable {
    let rule: ImageURLRule

    /// Returns whether Markdown editors may load an image from the given URL.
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
