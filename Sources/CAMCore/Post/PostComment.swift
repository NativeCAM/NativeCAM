import Foundation

/// How the G-code posts write text into a comment (#373): one cleaner, so a reader looking for a toolpath's name in a
/// posted file can match it the way it was written.
public enum PostComment {
    /// `s` as a comment's text in a G-code file: parentheses swapped for braces (a strict parser can't nest them, and
    /// Avid's posts do the same), an inch mark spelled "in", ×, ° and dashes spelled in ASCII, and anything else that
    /// isn't printable ASCII dropped. Cleaning it twice changes nothing.
    public static func cleaned(_ s: String) -> String {
        s.replacingOccurrences(of: "(", with: "{")
            .replacingOccurrences(of: ")", with: "}")
            .replacingOccurrences(of: "\"", with: "in")
            .replacingOccurrences(of: "×", with: "x")
            .replacingOccurrences(of: "°", with: "deg")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
            .unicodeScalars.filter { $0.isASCII && $0.value >= 32 }
            .map(String.init).joined()
    }
}
