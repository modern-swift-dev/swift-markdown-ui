@testable import MarkdownUICore
import XCTest

final class LocalizationTests: XCTestCase {
    func testStringsAreTranslatedInEveryLanguage() throws {
        let key = "Table row %lld, column %lld"
        let expected = [
            "de": "Tabellenzeile 2, Spalte 3",
            "es": "Fila 2 de la tabla, columna 3",
            "fr": "Ligne 2 du tableau, colonne 3"
        ]
        // This test target has no resources, so `.module` is the bundle of MarkdownUICore.
        for (language, translation) in expected {
            let path = try XCTUnwrap(Bundle.module.path(forResource: language, ofType: "lproj"), "The catalog has no \(language) strings")
            let format = try XCTUnwrap(Bundle(path: path)).localizedString(forKey: key, value: nil, table: nil)
            XCTAssertEqual(String(format: format, 2, 3), translation)
        }
    }

    func testInterpolatedStringsFallBackToEnglish() {
        XCTAssertEqual(localized("Table row \(2), column \(3)"), "Table row 2, column 3")
    }
}
