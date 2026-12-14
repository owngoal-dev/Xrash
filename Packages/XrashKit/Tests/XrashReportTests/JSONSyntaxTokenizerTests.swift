import XCTest
@testable import XrashReport

final class JSONSyntaxTokenizerTests: XCTestCase {
    private func slices(in text: String) -> [(String, JSONSyntaxTokenKind)] {
        let nsText = text as NSString
        return JSONSyntaxTokenizer.tokenize(text).map { token in
            (nsText.substring(with: token.range), token.kind)
        }
    }

    func testEmptyAndWhitespaceInputs() {
        XCTAssertEqual(JSONSyntaxTokenizer.tokenize(""), [])
        XCTAssertEqual(JSONSyntaxTokenizer.tokenize("   \n\t\r\n  "), [])
    }

    func testKeysStringsAndNumbers() {
        let json = """
        {
          "name": "Fila",
          "pid" : 42,
          "offset": -123,
          "ratio": 0.45,
          "small": 1e-5,
          "large": 3.14E+2,
          "flags": [true, false, null, "ok", 0]
        }
        """
        let result = slices(in: json)
        XCTAssertEqual(result.map(\.0), [
            "\"name\"", "\"Fila\"",
            "\"pid\"", "42",
            "\"offset\"", "-123",
            "\"ratio\"", "0.45",
            "\"small\"", "1e-5",
            "\"large\"", "3.14E+2",
            "\"flags\"", "\"ok\"", "0",
        ])
        XCTAssertEqual(result.map(\.1), [
            .key, .string,
            .key, .number,
            .key, .number,
            .key, .number,
            .key, .number,
            .key, .number,
            .key, .string, .number,
        ])
    }

    func testEscapedStringsAndKeys() {
        let json = #"{"a\"b\\c": "line\n\"quoted\"\\\u0041", "colon:in:value": "not:key"}"#
        let result = slices(in: json)
        XCTAssertEqual(result.map(\.0), [
            #" "a\"b\\c" "#.trimmingCharacters(in: .whitespaces),
            #""line\n\"quoted\"\\\u0041""#,
            #""colon:in:value""#,
            #""not:key""#,
        ])
        XCTAssertEqual(result.map(\.1), [.key, .string, .key, .string])
    }

    func testKeyWithMultilineWhitespaceBeforeColon() {
        let json = "\"key\"\n\t  :\n\"value\""
        let result = slices(in: json)
        XCTAssertEqual(result.map(\.0), ["\"key\"", "\"value\""])
        XCTAssertEqual(result.map(\.1), [.key, .string])
    }

    func testCommentsLineAndBlock() {
        let json = """
        // header comment
        {
          /* block comment with "ignored" and 123 */
          "id": 7 // trailing
        }
        """
        let result = slices(in: json)
        XCTAssertEqual(result.map(\.0), [
            "// header comment",
            "/* block comment with \"ignored\" and 123 */",
            "\"id\"",
            "7",
            "// trailing",
        ])
        XCTAssertEqual(result.map(\.1), [.comment, .comment, .key, .number, .comment])
    }

    func testAppleIPSMultiDocumentFormat() {
        let ips = """
        {"app_name":"Xrash","bug_type":"309","timestamp":"2026-09-21"}
        {"uptime":1234,"procName":"Xrash","faultingThread":0}
        """
        let result = slices(in: ips)
        XCTAssertEqual(result.map(\.0), [
            "\"app_name\"", "\"Xrash\"",
            "\"bug_type\"", "\"309\"",
            "\"timestamp\"", "\"2026-09-21\"",
            "\"uptime\"", "1234",
            "\"procName\"", "\"Xrash\"",
            "\"faultingThread\"", "0",
        ])
        XCTAssertEqual(result.map(\.1), [
            .key, .string,
            .key, .string,
            .key, .string,
            .key, .number,
            .key, .string,
            .key, .number,
        ])
    }

    func testUnicodeAndEmojiUTF16Ranges() {
        let json = "{\"emoji\":\"😀🚀中文\",\"count\":99}"
        let tokens = JSONSyntaxTokenizer.tokenize(json)
        let nsText = json as NSString
        XCTAssertEqual(tokens.count, 4)
        XCTAssertEqual(nsText.substring(with: tokens[0].range), "\"emoji\"")
        XCTAssertEqual(tokens[0].kind, .key)
        XCTAssertEqual(nsText.substring(with: tokens[1].range), "\"😀🚀中文\"")
        XCTAssertEqual(tokens[1].kind, .string)
        // Surrogate pairs: 2 UTF-16 units per emoji + 2 BMP CJK chars + 2 quotes = 8 UTF-16 units.
        XCTAssertEqual(tokens[1].range.length, 8)
        XCTAssertEqual(nsText.substring(with: tokens[2].range), "\"count\"")
        XCTAssertEqual(tokens[2].kind, .key)
        XCTAssertEqual(nsText.substring(with: tokens[3].range), "99")
        XCTAssertEqual(tokens[3].kind, .number)
    }

    func testMalformedAndTruncatedInputsDoNotCrashOrLoop() {
        let cases = [
            "{\"unterminated\": \"abc\\",
            "{\"unterminated\": \"abc\n\"next\": 1}",
            "/* unterminated block comment",
            "/ stray slash - stray minus 1. 1e 1e+ --5",
            "\"\"\"\"\"",
            "utf8 123",
        ]
        for input in cases {
            let tokens = JSONSyntaxTokenizer.tokenize(input)
            let length = (input as NSString).length
            for token in tokens {
                XCTAssertGreaterThanOrEqual(token.range.location, 0)
                XCTAssertGreaterThan(token.range.length, 0)
                XCTAssertLessThanOrEqual(NSMaxRange(token.range), length)
            }
        }

        // Verify partial recovery on unterminated string across newline.
        let recovered = slices(in: "{\"a\": \"oops\n\"b\": 2}")
        XCTAssertEqual(recovered.map(\.0), ["\"a\"", "\"oops", "\"b\"", "2"])
        XCTAssertEqual(recovered.map(\.1), [.key, .string, .key, .number])

        // Verify digits attached to an identifier are not tokenized as numbers.
        let ident = slices(in: "utf8 123")
        XCTAssertEqual(ident.map(\.0), ["123"])
        XCTAssertEqual(ident.map(\.1), [.number])
    }
}
