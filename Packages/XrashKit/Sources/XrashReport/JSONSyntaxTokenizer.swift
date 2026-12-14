import Foundation

/// Highlight categories for JSON crash reports (`.ips` and system state files).
public enum JSONSyntaxTokenKind: Sendable, Equatable {
    case key
    case string
    case number
    case comment
}

/// A UTF-16 range and syntax category compatible with `NSAttributedString` and `UITextView`.
public struct JSONSyntaxToken: Sendable, Equatable {
    public let range: NSRange
    public let kind: JSONSyntaxTokenKind

    public init(range: NSRange, kind: JSONSyntaxTokenKind) {
        self.range = range
        self.kind = kind
    }
}

/// Single-pass, non-recursive O(N) JSON tokenizer operating on UTF-16 code units.
///
/// Tolerates Apple `.ips` multi-document files (concatenated JSON objects),
/// `//` and `/* */` comments, and malformed or truncated input without trapping.
public enum JSONSyntaxTokenizer {
    public static func tokenize(_ text: String) -> [JSONSyntaxToken] {
        guard !text.isEmpty else { return [] }
        let units = ContiguousArray(text.utf16)
        let count = units.count
        var tokens: [JSONSyntaxToken] = []
        var i = 0

        while i < count {
            let unit = units[i]

            if unit == 0x22 { // '"'
                let start = i
                i += 1
                var closed = false
                while i < count {
                    let current = units[i]
                    if current == 0x5C { // '\'
                        i += (i + 1 < count) ? 2 : 1
                    } else if current == 0x22 { // '"'
                        i += 1
                        closed = true
                        break
                    } else if current == 0x0A || current == 0x0D { // '\n' or '\r'
                        break
                    } else {
                        i += 1
                    }
                }
                let kind: JSONSyntaxTokenKind = if closed, isFollowedByColon(in: units, from: i) {
                    .key
                } else {
                    .string
                }
                tokens.append(JSONSyntaxToken(range: NSRange(location: start, length: i - start), kind: kind))
                continue
            }

            if unit == 0x2F, i + 1 < count { // '/'
                let next = units[i + 1]
                if next == 0x2F { // '//'
                    let start = i
                    i += 2
                    while i < count, units[i] != 0x0A, units[i] != 0x0D {
                        i += 1
                    }
                    tokens.append(JSONSyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
                    continue
                }
                if next == 0x2A { // '/*'
                    let start = i
                    i += 2
                    while i < count {
                        if units[i] == 0x2A, i + 1 < count, units[i + 1] == 0x2F {
                            i += 2
                            break
                        }
                        i += 1
                    }
                    tokens.append(JSONSyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
                    continue
                }
            }

            if isNumberStart(in: units, at: i) {
                let start = i
                if unit == 0x2D { // '-'
                    i += 1
                }
                while i < count, isDigit(units[i]) {
                    i += 1
                }
                if i + 1 < count, units[i] == 0x2E, isDigit(units[i + 1]) { // '.'
                    i += 1
                    while i < count, isDigit(units[i]) {
                        i += 1
                    }
                }
                if i < count, units[i] == 0x65 || units[i] == 0x45 { // 'e' or 'E'
                    var exponent = i + 1
                    if exponent < count, units[exponent] == 0x2B || units[exponent] == 0x2D { // '+' or '-'
                        exponent += 1
                    }
                    if exponent < count, isDigit(units[exponent]) {
                        i = exponent + 1
                        while i < count, isDigit(units[i]) {
                            i += 1
                        }
                    }
                }
                tokens.append(JSONSyntaxToken(range: NSRange(location: start, length: i - start), kind: .number))
                continue
            }

            i += 1
        }

        return tokens
    }

    private static func isFollowedByColon(in units: ContiguousArray<UInt16>, from index: Int) -> Bool {
        var i = index
        let count = units.count
        while i < count, isWhitespace(units[i]) {
            i += 1
        }
        return i < count && units[i] == 0x3A // ':'
    }

    private static func isNumberStart(in units: ContiguousArray<UInt16>, at index: Int) -> Bool {
        if index > 0, isIdentifierCharacter(units[index - 1]) {
            return false
        }
        let unit = units[index]
        if isDigit(unit) {
            return true
        }
        return unit == 0x2D && index + 1 < units.count && isDigit(units[index + 1])
    }

    private static func isDigit(_ unit: UInt16) -> Bool {
        unit >= 0x30 && unit <= 0x39
    }

    private static func isWhitespace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D
    }

    private static func isIdentifierCharacter(_ unit: UInt16) -> Bool {
        (unit >= 0x41 && unit <= 0x5A)
            || (unit >= 0x61 && unit <= 0x7A)
            || unit == 0x5F
    }
}
