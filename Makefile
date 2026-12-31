SHELL := /bin/bash

# Override with a shell-quoted file list to check only changed Swift files.
SWIFT_FILES ?= .

setup:

	brew bundle install
	brew upgrade
	brew cleanup
	brew autoremove
	mint bootstrap
	lefthook install

lint:

	mint run --no-install realm/SwiftLint lint --config .swiftlint.yml --strict --quiet --force-exclude $(SWIFT_FILES)

format-check:
	mint run --no-install nicklockwood/SwiftFormat $(SWIFT_FILES) --config .swiftformat --lint --quiet

format:

	mint run --no-install nicklockwood/SwiftFormat $(SWIFT_FILES) --config .swiftformat --quiet
	mint run --no-install realm/SwiftLint lint --config .swiftlint.yml --fix --quiet --force-exclude $(SWIFT_FILES)

examples:

	cd Examples/Editor && xcodegen generate

SCHEME := MarkdownUI
# Override it to test on another simulator.
IOS_SIMULATOR ?= platform=iOS Simulator,name=iPhone 17,OS=27.3

# Goes through a script, because tests that leave windows behind can end the login session.
test-macos:
	set -o pipefail && Scripts/test-macos.sh 2>&1 | mint run --no-install cpisciotta/xcbeautify -q

test-ios:
	set -o pipefail && xcodebuild test -scheme $(SCHEME) -sdk iphonesimulator -destination "$(IOS_SIMULATOR)" 2>&1 | mint run --no-install cpisciotta/xcbeautify -q

# A Mac Catalyst test bundle has no host app, so UIKit can't create the windows that
# these test classes put views in. They run on iOS instead.
CATALYST_SKIPPED_TESTS := $(addprefix MarkdownUIEditorTests/, \
	MarkdownAtomicBlockEditingTests MarkdownCodeBlockEditingTests \
	MarkdownCommandAvailabilityTests MarkdownCompositionTests MarkdownEditingSessionTests \
	MarkdownEditorAppearanceTests MarkdownEditorListBindingTests MarkdownHeadingAndListEditingTests \
	MarkdownHostChangeTests MarkdownPasteboardTests MarkdownPastingTests MarkdownTableAttachmentTests \
	MarkdownTaskCheckboxLayerTests MarkdownTextViewDynamicTypeTests MarkdownTextViewReadOnlyTests \
	MarkdownTextViewSnapshotTests MarkdownTextViewTests MarkdownUndoTests) \
	$(addprefix MarkdownUITests/, BlockMarginTests MarkdownAccessibilityTests TableDecorationTests)

test-maccatalyst:
	set -o pipefail && xcodebuild test -scheme $(SCHEME) -sdk macosx -destination 'platform=macOS,variant=Mac Catalyst' \
		$(foreach test,$(CATALYST_SKIPPED_TESTS),-skip-testing:$(test)) 2>&1 | mint run --no-install cpisciotta/xcbeautify -q

build-macos:
	set -o pipefail && xcodebuild build -scheme $(SCHEME) -sdk macosx -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO 2>&1 | mint run --no-install cpisciotta/xcbeautify -q

build-ios:
	set -o pipefail && xcodebuild build -scheme $(SCHEME) -sdk iphoneos -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO 2>&1 | mint run --no-install cpisciotta/xcbeautify -q

build-tvos:
	set -o pipefail && xcodebuild build -scheme $(SCHEME) -sdk appletvos -destination 'generic/platform=tvOS' CODE_SIGNING_ALLOWED=NO 2>&1 | mint run --no-install cpisciotta/xcbeautify -q

build-watchos:
	set -o pipefail && xcodebuild build -scheme $(SCHEME) -sdk watchos -destination 'generic/platform=watchOS' CODE_SIGNING_ALLOWED=NO 2>&1 | mint run --no-install cpisciotta/xcbeautify -q

build-visionos:
	set -o pipefail && xcodebuild build -scheme $(SCHEME) -sdk xros -destination 'generic/platform=visionOS' CODE_SIGNING_ALLOWED=NO 2>&1 | mint run --no-install cpisciotta/xcbeautify -q

build-maccatalyst:
	set -o pipefail && xcodebuild build -scheme $(SCHEME) -sdk macosx -destination 'generic/platform=macOS,variant=Mac Catalyst' CODE_SIGNING_ALLOWED=NO 2>&1 | mint run --no-install cpisciotta/xcbeautify -q

build-example-ios: examples
	set -o pipefail && xcodebuild build -project Examples/Editor/Editor.xcodeproj -scheme Editor-iOS -sdk iphoneos -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO 2>&1 | mint run --no-install cpisciotta/xcbeautify -q

build-example-macos: examples
	set -o pipefail && xcodebuild build -project Examples/Editor/Editor.xcodeproj -scheme Editor-macOS -sdk macosx -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO 2>&1 | mint run --no-install cpisciotta/xcbeautify -q

# Compiles the Swift samples of the README, the guides and the DocC articles.
test-documentation-samples:
	Scripts/check-documentation-samples.sh

test: test-all

test-all: test-macos test-ios test-maccatalyst

build-all: build-macos build-ios build-tvos build-watchos build-visionos build-maccatalyst

.PHONY: setup lint format format-check examples test test-macos test-ios test-maccatalyst test-documentation-samples build-example-ios build-example-macos build-macos build-ios build-tvos build-watchos build-visionos build-maccatalyst test-all build-all
