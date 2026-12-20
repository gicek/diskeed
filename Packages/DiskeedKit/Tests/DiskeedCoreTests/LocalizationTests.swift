import XCTest

@testable import DiskeedCore

final class LocalizationTests: XCTestCase {
    private func bundle(_ language: String) throws -> Bundle {
        let path = try XCTUnwrap(Bundle.module.path(forResource: language, ofType: "lproj"), language)
        return try XCTUnwrap(Bundle(path: path))
    }

    func testEnglishPlurals() throws {
        let english = try bundle("en")
        func special(_ n: Int) -> String {
            String(localized: "\(n) special files, such as pipes and sockets, will not be copied.", bundle: english)
        }
        XCTAssertEqual(special(1), "1 special file, such as a pipe or socket, will not be copied.")
        XCTAssertEqual(special(2), "2 special files, such as pipes and sockets, will not be copied.")
        func more(_ n: Int) -> String { String(localized: "“\("a")” and \(n) more items", bundle: english) }
        XCTAssertEqual(more(1), "“a” and 1 more item")
        XCTAssertEqual(more(5), "“a” and 5 more items")
    }

    func testChinese() throws {
        for (language, finished, joined) in [
            ("zh-Hans", "\u{5DF2}\u{5B8C}\u{6210}", "“a”\u{548C}“b”"), ("zh-Hant", "\u{5DF2}\u{5B8C}\u{6210}", "「a」\u{548C}「b」"),
        ] {
            let chinese = try bundle(language)
            XCTAssertEqual(String(localized: "Finished", bundle: chinese), finished)
            XCTAssertEqual(String(localized: "“\("a")” and “\("b")”", bundle: chinese), joined)
        }
    }

    /// Chinese joins facts with its own comma, and sentences without a space.
    func testSeparators() throws {
        for (language, list, sentence) in [("en", ", ", " "), ("zh-Hans", "，", ""), ("zh-Hant", "，", "")] {
            let b = try bundle(language)
            XCTAssertEqual(String(localized: "list separator", defaultValue: ", ", bundle: b), list, language)
            XCTAssertEqual(String(localized: "sentence separator", defaultValue: " ", bundle: b), sentence, language)
        }
    }
}
