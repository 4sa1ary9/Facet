import Foundation

/// Port of `src/lib/paths.ts`. String semantics follow JS (UTF-16 indices).
public enum LinkPaths {
    static let markdownEscapable = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~ \t")

    static func unescapeMarkdownDestination(_ path: String) -> String {
        var result = ""
        let chars = Array(path)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count, markdownEscapable.contains(chars[i + 1]) {
                result.append(chars[i + 1])
                i += 2
                continue
            }
            result.append(c)
            i += 1
        }
        return result
    }

    public static func normalizeMarkdownDestination(_ destination: String) -> String {
        var normalized = AppRegex.trim(destination)
        if normalized.hasPrefix("<") && normalized.hasSuffix(">") && normalized.count >= 2 {
            normalized = AppRegex.trim(String(normalized.dropFirst().dropLast()))
        } else if normalized == "<>" {
            normalized = ""
        }
        return unescapeMarkdownDestination(normalized)
    }

    /// Wraps destinations containing whitespace or `<>` in angle brackets.
    public static func formatMarkdownDestination(_ destination: String) -> String {
        guard AppRegex.test(destination, "[\(AppRegex.ws.dropFirst().dropLast())<>]") else { return destination }
        let escaped = destination.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
        return "<\(escaped)>"
    }
}
