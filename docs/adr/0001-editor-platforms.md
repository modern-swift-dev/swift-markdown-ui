# MarkdownUIEditor supports visionOS, and has no editor on tvOS and watchOS

The package declares six platforms for both products, but the editor was only written for iOS, Mac Catalyst and macOS and failed to compile on the others. We support visionOS, whose `UITextView` has the same TextKit 2 editing as iOS. tvOS has no editable `UITextView` and watchOS has no text view at all, so an editor there would be a separate product; we don't offer one.

SwiftPM declares platforms per package, not per product, so `MarkdownUIEditor` must still build on tvOS and watchOS or it breaks multiplatform apps that link it. Every view, theme and projection type is gated with `os(iOS) || os(visionOS)` or AppKit, never `canImport(UIKit)`, which is also true on tvOS and watchOS. What remains there is the document model, parser and editing commands. There is no CI build: `make build-all SCHEME=MarkdownUIEditor` builds the editor for all six platforms.
