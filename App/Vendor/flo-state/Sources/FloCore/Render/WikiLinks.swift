import Foundation

/// Display/parse helpers from src/lib/wiki-links.ts used by the renderer.
package enum WikiLinks {
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "tif", "tiff", "bmp", "pdf"]

    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\|", with: "|").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    package static func splitAlias(_ raw: String) -> (target: String, alias: String?) {
        let u = Array(raw.utf16)
        guard let sep = u.firstIndex(of: 124) else { return (raw, nil) }
        let escaped = sep > 0 && u[sep - 1] == 92
        let targetEnd = escaped ? sep - 1 : sep
        let target = String(utf16CodeUnits: Array(u[0..<targetEnd]), count: targetEnd)
        let alias = String(utf16CodeUnits: Array(u[(sep + 1)...]), count: u.count - sep - 1)
        return (target, unescape(alias))
    }

    static func normalizeTarget(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
        while t.hasPrefix("/") { t.removeFirst() }
        let lower = t.lowercased()
        if lower.hasSuffix(".md") { t = String(t.dropLast(3)) } else if lower.hasSuffix(".markdown") { t = String(t.dropLast(9)) }
        return t
    }

    static func displayText(_ raw: String) -> String {
        let (target, alias) = splitAlias(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        let normalizedTarget = unescape(target)
        var path = normalizedTarget, fragment: String? = nil
        if let h = normalizedTarget.firstIndex(of: "#") {
            path = String(normalizedTarget[..<h]); fragment = String(normalizedTarget[normalizedTarget.index(after: h)...])
        }
        let np = normalizeTarget(path)
        let fallback = !np.isEmpty ? np : (fragment.map { "#" + $0 } ?? normalizedTarget)
        if let a = alias, !a.isEmpty { return a }
        if let name = np.split(separator: "/").last, np.contains("/") {
            if ["note", "paper", "understanding", "README"].contains(name) {
                return np.split(separator: "/").suffix(2).joined(separator: "/")
            }
            return String(name)
        }
        return fallback
    }

    package static func pdfPage(in target: String) -> Int? {
        guard let fragment = target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first else { return nil }
        for field in fragment.split(separator: "&") where field.hasPrefix("page=") {
            return Int(field.dropFirst(5))
        }
        return nil
    }

    static func imageEmbedTarget(_ raw: String) -> String? {
        let (target, _) = splitAlias(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        let path = unescape(target).prefix { $0 != "#" }
        let ext = (String(path) as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext) ? target : nil
    }
}
