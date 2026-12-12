import MastheadCore
import Foundation

/// The daily look for a newer release: reading GitHub's answer, comparing versions, and when to look again.
func checkUpdateCheck() {
    func newer(_ a: String, _ b: String) -> Bool { UpdateCheck.isNewer(a, than: b) }
    check(newer("0.2.0", "0.1.0") && newer("0.1.1", "0.1.0") && newer("1.0.0", "0.9.9"), "updates: a later version is newer")
    check(newer("0.10.0", "0.9.2"), "updates: parts are compared as numbers, not text")
    check(!newer("0.1.0", "0.1.0") && !newer("0.1", "0.1.0") && !newer("0.1.0", "0.1"), "updates: the same version is not newer, with or without a last part")
    check(!newer("0.0.9", "0.1.0"), "updates: an older release is not newer")
    check(newer("v0.2.0", "0.1.0") && newer("0.2.0-beta", "0.1.0") && !newer("0.1.0+build5", "0.1.0"), "updates: a leading v and a suffix are ignored")
    check(!newer("latest", "0.1.0") && !newer("", "0.1.0") && !newer("0.2.x", "0.1.0") && !newer("0.2.0", "dev") && !newer("1..2", "0.1.0"),
          "updates: a version that can't be read is never newer")
    check(!newer("99999999999999999999.0", "0.1.0") && !newer("1.2.3.4.5", "0.1.0"), "updates: an absurd version is not read")

    let answer = Data(#"{"tag_name":"v0.2.0","html_url":"https://github.com/ayush-905/Masthead/releases/tag/v0.2.0","draft":false}"#.utf8)
    let release = UpdateCheck.release(fromJSON: answer)
    check(release?.version == "0.2.0" && release?.page.absoluteString == "https://github.com/ayush-905/Masthead/releases/tag/v0.2.0", "updates: GitHub's answer gives the version and its page")
    func page(_ link: String) -> String? {
        UpdateCheck.release(fromJSON: Data(#"{"tag_name":"0.2.0","html_url":"\#(link)"}"#.utf8))?.page.absoluteString
    }
    let fallback = UpdateCheck.releasesPage.absoluteString
    check(page("https://evil.example/Masthead.dmg") == fallback && page("http://github.com/ayush-905/Masthead/releases/tag/v0.2.0") == fallback
          && page("https://github.com/someone-else/Masthead/releases/tag/v0.2.0") == fallback && page("https://github.com.evil.example/ayush-905/Masthead/x") == fallback
          && page("https://user@github.com/ayush-905/Masthead/releases") == fallback && page("file:///Applications/Calculator.app") == fallback,
          "updates: a link that is not an https page of this repository is never opened")
    check(UpdateCheck.release(fromJSON: Data(#"{"message":"Not Found"}"#.utf8)) == nil && UpdateCheck.release(fromJSON: Data("<html>".utf8)) == nil
          && UpdateCheck.release(fromJSON: Data(#"{"tag_name":"nightly"}"#.utf8)) == nil, "updates: no release, an error page or an unreadable tag gives nothing")

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    check(UpdateCheck.isDue(lastCheck: nil, now: now), "updates: the first look is due")
    check(!UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-3600), now: now) && UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-24 * 3600), now: now),
          "updates: one look a day")
    check(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(3600), now: now), "updates: a last look in the future counts as none")
}
