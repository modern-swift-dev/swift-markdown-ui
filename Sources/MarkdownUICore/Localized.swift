import Foundation

/// Text for people to read, in the app's language when `Localizable.xcstrings` has it and in English otherwise.
package func localized(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: .module)
}
