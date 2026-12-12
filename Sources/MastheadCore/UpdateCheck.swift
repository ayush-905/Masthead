import Foundation

/// Whether a newer release of Masthead is on GitHub. The app only tells the person: it never downloads or installs
/// anything, and the only link it ever opens is a page of its own repository.
public enum UpdateCheck {
    public static let repository = "ayush-905/Masthead"
    /// GitHub's answer for the newest published release (drafts and pre-releases are never "latest").
    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    public static let releasesPage = URL(string: "https://github.com/\(repository)/releases/latest")!
    /// At most one look a day.
    public static let interval: TimeInterval = 24 * 60 * 60

    public struct Release: Equatable, Sendable {
        public let version: String
        public let page: URL

        public init(version: String, page: URL) {
            self.version = version
            self.page = page
        }
    }

    /// Reads GitHub's answer: the release's tag is its version ("v0.2.0" or "0.2.0"). The page is the one GitHub
    /// names only when it is an https page of this repository; anything else falls back to the releases page.
    public static func release(fromJSON data: Data) -> Release? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String, !numbers(of: tag).isEmpty else { return nil }
        var page = releasesPage
        if let text = object["html_url"] as? String, let url = URL(string: text), isOurPage(url) { page = url }
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, page: page)
    }

    static func isOurPage(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "github.com" && url.path.hasPrefix("/\(repository)/") && url.user == nil
    }

    /// True when `candidate` is a later version than `current`. The numbers are compared part by part, so "0.10.0"
    /// is later than "0.9.2"; a leading "v" and anything from a "-" or "+" on are ignored, and a missing part
    /// counts as 0. A version that can't be read is never newer.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        let new = numbers(of: candidate), old = numbers(of: current)
        guard !new.isEmpty, !old.isEmpty else { return false }
        for index in 0..<max(new.count, old.count) {
            let a = index < new.count ? new[index] : 0, b = index < old.count ? old[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    /// "v0.10.2-beta" → [0, 10, 2]; empty when any part is not a plain number.
    static func numbers(of version: String) -> [Int] {
        var text = Substring(version.trimmingCharacters(in: .whitespacesAndNewlines))
        if text.hasPrefix("v") || text.hasPrefix("V") { text = text.dropFirst() }
        if let cut = text.firstIndex(where: { $0 == "-" || $0 == "+" }) { text = text[..<cut] }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 4 else { return [] }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 6, part.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(part) else { return [] }
            numbers.append(number)
        }
        return numbers
    }

    /// Whether it is time to look again. A last look in the future (the clock was set back) counts as none.
    public static func isDue(lastCheck: Date?, now: Date) -> Bool {
        guard let lastCheck, lastCheck <= now else { return true }
        return now.timeIntervalSince(lastCheck) >= interval
    }
}
