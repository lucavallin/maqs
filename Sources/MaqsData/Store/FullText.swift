import Foundation
internal import SQLite3

/// The rule every full-text search shares: what the user typed becomes an FTS5 expression with no syntax of its own.
enum FullText {
    /// The words of `text`, split on whitespace; none for blank text.
    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Each word an FTS5 string (inner `"` doubled), the last a prefix, joined with AND: no user text reaches FTS5 as
    /// syntax. A word with `ss` or `ß` is an OR of both spellings (``spellings(of:)``).
    ///
    /// The AND is written out because FTS5 joins only strings by juxtaposition: beside a parenthesis it is a syntax
    /// error. A written AND with a string that has no token, such as a dash, matches nothing, so words without one are
    /// left out unless there are no others.
    static func matchExpression(_ words: [String]) -> String {
        let numbered = Array(words.enumerated())
        let searchable = numbered.filter { hasToken($0.element) }
        return (searchable.isEmpty ? numbered : searchable).map { index, word in
            let star = index == words.count - 1 ? "*" : ""
            let terms = spellings(of: word).map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" + star }
            return terms.count == 1 ? terms[0] : "(" + terms.joined(separator: " OR ") + ")"
        }.joined(separator: " AND ")
    }

    /// Whether the index's `unicode61` tokenizer finds a token in `word`: a letter, a number or a private-use character,
    /// by Unicode's general category. `Character.isLetter` would also take symbols such as 🅿, which are none.
    private static func hasToken(_ word: String) -> Bool {
        word.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber, .privateUse: true
            default: false
            }
        }
    }

    /// The word as typed and, when it holds `ß` or `ss`, with every one swapped for the other. The tokenizer folds case
    /// and accents but keeps `ß`, which has no decomposition, so "grossglockner" would never find Großglockner; German
    /// writes either, and Italian and English write `ss`.
    static func spellings(of word: String) -> [String] {
        var spellings = [word]
        if word.contains("ß") {
            spellings.append(word.replacingOccurrences(of: "ß", with: "ss"))
        } else if word.range(of: "ss", options: .caseInsensitive) != nil {
            spellings.append(word.replacingOccurrences(of: "ss", with: "ß", options: .caseInsensitive))
        }
        return spellings
    }

    /// `text` for comparing whole names by the rule the search follows: case and accents dropped, `ß` as `ss`, and each
    /// run of whitespace one space.
    static func folded(_ text: String) -> String {
        words(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil))
            .joined(separator: " ").replacingOccurrences(of: "ß", with: "ss")
    }

    /// Whether `statement` last failed because FTS5 rejected the expression (`SQLITE_ERROR`), which is no match; a
    /// damaged or unreadable file fails with another code and still throws.
    static func rejected(_ statement: Statement) -> Bool {
        statement.failureCode & 0xFF == SQLITE_ERROR
    }
}
