# Contributing

## Set up

Use Xcode 27.3 with its bundled SDKs. After cloning, install the development tools and Git hooks:

```sh
brew bundle install
mint bootstrap
lefthook install
```

The pre-commit hook formats staged Swift files, applies SwiftLint fixes, and stages those fixes. Remaining lint violations block the commit.

## Check a change

There is no CI build: GitHub's macOS runners are too limited for this project. Before merging, run the checks locally with Xcode 27.3:

| Command | What it does |
| --- | --- |
| `make format-check` and `make lint` | Check the style. `make format` applies fixes. |
| `make build-all` | Builds MarkdownUI for all supported platforms. Add `SCHEME=MarkdownUIEditor` to build the editor. |
| `make test-macos`, `make test-ios`, `make test-maccatalyst` | Run the tests. `make test` runs all three. |
| `make test-documentation-samples` | Compiles the Swift samples of the documentation. |

`make test-ios` uses the iPhone 17 simulator with iOS 27.3. Set `IOS_SIMULATOR` to use another one. The snapshot references match iOS and macOS 27.3. Other versions can render text a pixel off.

## Documentation

The guides are Markdown files in [Documentation/Site](Documentation/Site), and the articles of the API reference are in the DocC catalogs beside the Swift targets. The [central documentation repository](https://github.com/modern-swift-dev/docs) builds both into the website. Its [README](https://github.com/modern-swift-dev/docs/blob/main/README.md) explains how guides are organized and how to preview them. A change appears on the website after the next release of this package.

The README of this repository only introduces the package. Put everything else in a guide.

Run `make test-documentation-samples` after changing a page or the API. It compiles every Swift sample of the README, the guides, and the DocC articles against the current source. The samples of a page form one program, so a sample can use what the page showed before it. Put `<!-- separate example -->` above a sample that starts over, and `<!-- not compiled: reason -->` above one that is not code to run. Samples with the title `Package.swift` are skipped. A program that imports UIKit is compiled for iOS, and the others for macOS.

The pictures in the guides show what the current code renders. The themes, the editor, and the blocked images come from the reference images of the snapshot tests. When a change alters how Markdown looks, replace the pictures too.
