import MastheadCore
import Foundation

// MARK: Clipboard history

func checkClipboard() {
    checkClipboardHistory()
    checkClipboardSkipRules()
    checkClipboardPlan()
    checkClipboardCapture()
    checkClipboardSecrets()
    checkClipboardBoardAndKeys()
}

private func textCapture(_ text: String, rtf: Data? = nil) -> ClipboardCapture {
    guard case .success(let capture) = ClipboardRules.capture(from: ClipboardSnapshot(text: text, rtf: rtf, sourceName: "Safari")) else {
        fatalError("test text was not kept: \(text.prefix(20))")
    }
    return capture
}

private func skip(_ snapshot: ClipboardSnapshot) -> ClipboardSkip? {
    if case .failure(let reason) = ClipboardRules.capture(from: snapshot) { return reason }
    return nil
}

private func checkClipboardHistory() {
    let start = Date(timeIntervalSince1970: 3_000_000)
    var history = ClipboardHistory()
    let first = history.add(textCapture("alpha"), now: start)
    history.add(textCapture("beta"), now: start.addingTimeInterval(1))
    check(history.entries.map(\.title) == ["beta", "alpha"], "clipboard: newest first")
    let again = history.add(textCapture("alpha", rtf: Data([1, 2, 3])), now: start.addingTimeInterval(5))
    check(history.entries.map(\.title) == ["alpha", "beta"] && again.id == first.id && again.copiedAt == start.addingTimeInterval(5),
          "clipboard: the same text again moves to the front once, keeps its id, gets a fresh date (rich text beside it changes nothing)")

    let files = ClipboardRules.capture(from: ClipboardSnapshot(filePaths: ["/d/a.pdf", "/d/b.pdf"]))
    let reversed = ClipboardRules.capture(from: ClipboardSnapshot(filePaths: ["/d/b.pdf", "/d/a.pdf"]))
    if case .success(let one) = files, case .success(let two) = reversed {
        history.add(one, now: start)
        history.add(one, now: start)
        history.add(two, now: start)
        check(history.entries.filter { $0.kind == .files }.count == 2, "clipboard: the same files in the same order are one entry; another order is a new one")
    } else {
        check(false, "clipboard: files are kept")
    }
    let picture = ClipboardRules.pictureCapture(data: Data([9, 9, 9]), type: "public.png", pixelWidth: 4, pixelHeight: 3, sourceName: nil, sourceBundleID: nil)
    if case .success(let shot) = picture {
        history.add(shot, now: start)
        history.add(shot, now: start)
        check(history.entries.filter { $0.kind == .picture }.count == 1 && history.entries.first?.title == "Picture · 4 × 3", "clipboard: the same picture bytes are one entry")
    } else {
        check(false, "clipboard: a picture is kept")
    }

    var full = ClipboardHistory()
    for number in 1...21 { full.add(textCapture("copy \(number)"), now: start.addingTimeInterval(Double(number))) }
    check(full.entries.count == ClipboardHistory.limit && full.entries.first?.title == "copy 21" && full.entries.last?.title == "copy 2",
          "clipboard: the 21st copy drops the oldest")
    var heavy = ClipboardHistory()
    for number in 1...8 {
        if case .success(let big) = ClipboardRules.pictureCapture(data: Data(repeating: UInt8(number), count: 9_000_000), type: "public.png",
                                                                 pixelWidth: number, pixelHeight: 1, sourceName: nil, sourceBundleID: nil) {
            heavy.add(big, now: start.addingTimeInterval(Double(number)))
        }
    }
    check(heavy.entries.count == 7 && heavy.entries.first?.title == "Picture · 8 × 1", "clipboard: over the memory budget the oldest leave and the newest stays")

    var picked = ClipboardHistory()
    let a = picked.add(textCapture("a"), now: start)
    picked.add(textCapture("b"), now: start.addingTimeInterval(1))
    check(picked.touch(id: a.id) && picked.entries.map(\.title) == ["a", "b"] && picked.entries.first?.copiedAt == start && picked.entries.count == 2,
          "clipboard: picking a row moves it to the front, date and count unchanged")
    check(!picked.touch(id: UUID()) && !picked.remove(id: UUID()), "clipboard: an unknown id changes nothing")
    check(picked.remove(id: a.id) && picked.payload(for: a.id) == nil && picked.entries.count == 1, "clipboard: remove drops the content too")
    let b = picked.entries[0].id
    picked.removeAll()
    check(picked.entries.isEmpty && picked.payload(for: b) == nil, "clipboard: clear leaves no content behind")

    var aging = ClipboardHistory()
    aging.add(textCapture("old"), now: start)
    aging.add(textCapture("new"), now: start.addingTimeInterval(3600))
    check(!aging.prune(now: start.addingTimeInterval(ClipboardHistory.keepFor - 1)), "clipboard: prune says when nothing left")
    check(aging.prune(now: start.addingTimeInterval(ClipboardHistory.keepFor)) && aging.entries.map(\.title) == ["new"], "clipboard: an entry leaves after 8 hours")
    let entry: Any = aging.entries[0]
    let payload: Any = ClipboardPayload.text("x", rtf: nil, html: nil)
    check(!(entry is Encodable) && !(payload is Encodable), "clipboard: entries and content cannot be encoded, so they cannot be saved by accident")
}

private func checkClipboardSkipRules() {
    let plain = ["public.utf8-plain-text"]
    check(ClipboardRules.skipReason(types: plain, frontApp: "com.apple.Safari") == nil, "clipboard: an ordinary copy passes")
    let expected: [String: ClipboardSkip] = [
        "org.nspasteboard.ConcealedType": .concealed, "com.agilebits.onepassword": .concealed, "net.antelle.keeweb": .concealed,
        "org.nspasteboard.TransientType": .transient, "de.petermaurer.TransientPasteboardType": .transient,
        "org.nspasteboard.AutoGeneratedType": .autoGenerated, "com.typeit4me.clipping": .autoGenerated, "Pasteboard generator type": .autoGenerated,
    ]
    check(expected.allSatisfy { ClipboardRules.skipReason(types: plain + [$0.key], frontApp: nil) == $0.value },
          "clipboard: password-manager and text-expander markers are skipped from the type list alone")
    check(ClipboardRules.skipReason(types: plain + [ClipboardRules.remoteType], frontApp: nil) == .remote, "clipboard: a copy from another device is skipped")
    check(ClipboardRules.skipReason(types: plain + ["org.nspasteboard.ConcealedType", ClipboardRules.remoteType, ClipboardRules.ownMarker], frontApp: "com.apple.Passwords") == .ownWrite,
          "clipboard: Masthead's own write is skipped, before any other reason")
    check(ClipboardRules.skipReason(types: plain, frontApp: "com.apple.Passwords") == .passwordApp
          && ClipboardRules.skipReason(types: plain, frontApp: "com.1password.1password") == .passwordApp, "clipboard: a copy made in a password app is skipped")
    check(ClipboardRules.skipReason(types: plain + [ClipboardRules.sourceType], frontApp: nil) == nil, "clipboard: a source label alone is no reason to skip")
    let told: Set<ClipboardSkip> = [.concealed, .remote, .passwordApp, .looksSecret, .noAccess, .tooBig]
    let all: [ClipboardSkip] = [.ownWrite, .concealed, .transient, .autoGenerated, .remote, .passwordApp, .looksSecret, .noAccess, .empty, .tooBig, .unsupported]
    check(all.allSatisfy { $0.worthTelling == told.contains($0) }, "clipboard: only the surprising skips are mentioned on the page")
    check(ClipboardAccess(rawBehavior: nil) == .allowed && ClipboardAccess(rawBehavior: 2) == .allowed && ClipboardAccess(rawBehavior: 3) == .denied
          && ClipboardAccess(rawBehavior: 0) == .ask && ClipboardAccess(rawBehavior: 1) == .ask && ClipboardAccess(rawBehavior: 7) == .ask,
          "clipboard: macOS's answer: always-allow reads, anything unsure reads nothing")
}

private func checkClipboardPlan() {
    let text = "public.utf8-plain-text"
    check(ClipboardRules.plan(itemTypes: [["public.file-url", text, "public.tiff"]]) == .files, "clipboard: a Finder copy is files, not its name or icon")
    check(ClipboardRules.plan(itemTypes: [["public.file-url"], ["public.file-url"]]) == .files, "clipboard: two files")
    check(ClipboardRules.plan(itemTypes: [["public.png"]]) == .picture(item: 0, type: "public.png"), "clipboard: a picture")
    check(ClipboardRules.plan(itemTypes: [["public.tiff", "public.png", text]]) == .picture(item: 0, type: "public.png"),
          "clipboard: picture listed before text is a picture, in the best encoding offered")
    check(ClipboardRules.plan(itemTypes: [[text, "public.tiff"]]) == .text(rtf: false, html: false, urlOnly: false), "clipboard: text listed before a picture (a spreadsheet cell) is text")
    check(ClipboardRules.plan(itemTypes: [["public.html", "public.rtf", text]]) == .text(rtf: true, html: true, urlOnly: false), "clipboard: rich text asks for its styles too")
    check(ClipboardRules.plan(itemTypes: [["public.url"]]) == .text(rtf: false, html: false, urlOnly: true), "clipboard: a link with no plain text is read from the link")
    check(ClipboardRules.plan(itemTypes: [["com.apple.webarchive"], ["dyn.abc"], ["com.microsoft.ole.source.x"]]) == .nothing && ClipboardRules.plan(itemTypes: []) == .nothing,
          "clipboard: nothing readable is nothing")
}

private func checkClipboardCapture() {
    check(skip(ClipboardSnapshot(text: " \n\t ")) == .empty && skip(ClipboardSnapshot()) == .empty, "clipboard: blank text is not kept")
    check(skip(ClipboardSnapshot(text: String(repeating: "a b ", count: 300_000))) == .tooBig, "clipboard: text over 1 MB is not kept")
    if case .success(let kept) = ClipboardRules.capture(from: ClipboardSnapshot(text: "hello", rtf: Data(count: 2_000_001), html: Data(count: 10))),
       case .text(_, let rtf, let html) = kept.payload {
        check(rtf == nil && html?.count == 10, "clipboard: oversized styling is dropped, the text kept")
    } else {
        check(false, "clipboard: text with oversized styling is kept")
    }
    check({ if case .failure(.tooBig) = ClipboardRules.pictureCapture(data: Data(count: 10_000_001), type: "public.png", pixelWidth: 1, pixelHeight: 1, sourceName: nil, sourceBundleID: nil) { return true } else { return false } }(),
          "clipboard: a picture over 10 MB is not kept")
    check(ClipboardRules.pictureIsReadable(byteCount: 40_000_000) && !ClipboardRules.pictureIsReadable(byteCount: 40_000_001)
          && skip(ClipboardSnapshot(picture: Data(count: 40_000_001), pictureType: "public.tiff")) == .tooBig, "clipboard: a picture over 40 MB is dropped before converting it")

    func kind(_ text: String, url: Bool = false) -> ClipboardKind? {
        if case .success(let capture) = ClipboardRules.capture(from: ClipboardSnapshot(text: text, hasURLType: url)) { return capture.kind }
        return nil
    }
    check(kind("https://github.com/org/repo/pull/12") == .link && kind("  https://example.com/a  \n") == .link && kind("Example", url: true) == .link, "clipboard: a lone web address is a link")
    check(kind("see https://example.com/a for more") == .text && kind("https://a.com https://b.com") == .text && kind("http://") == .text && kind("ftp://example.com/x") == .text,
          "clipboard: a sentence with a link, two links, a bare scheme and ftp are text")

    check(ClipboardText.title("\n\n   first   line\t here \nsecond") == "first line here", "clipboard: the title is the first non-blank line, tidied")
    check(ClipboardText.title(String(repeating: "x", count: 300)).count == ClipboardRules.titleLength, "clipboard: titles are cut to 120 characters")
    check(ClipboardText.lineCount("a\n\nb\n") == 3 && ClipboardText.lineCount("one") == 1, "clipboard: line count")
    check(ClipboardText.linkTitle("https://www.example.com/docs/page?token=abc#frag") == "example.com/docs/page" && ClipboardText.linkTitle("https://example.com/") == "example.com",
          "clipboard: a link shows host and path only: no scheme, www., query or fragment")
    check(ClipboardText.filesTitle(["/d/a.pdf"]) == "a.pdf" && ClipboardText.filesTitle(["/d/a.pdf", "/d/b", "/d/c"]) == "a.pdf + 2 more" && ClipboardText.folderName(["/Users/me/Downloads/a.pdf"]) == "Downloads",
          "clipboard: file titles and their folder")
    check(ClipboardText.pictureTitle(width: 4, height: 3) == "Picture · 4 × 3" && ClipboardText.pictureTitle(width: 0, height: 0) == "Picture", "clipboard: picture title")
    check(ClipboardText.sizeText(412) == "412 bytes" && ClipboardText.sizeText(12_400) == "12 KB" && ClipboardText.sizeText(2_100_000) == "2.1 MB", "clipboard: sizes")
    if case .success(let lines) = ClipboardRules.capture(from: ClipboardSnapshot(text: "a\nb\nc", sourceName: "Xcode", sourceBundleID: "com.apple.dt.Xcode")) {
        check(lines.detail == "3 lines" && lines.sourceName == "Xcode" && lines.title == "a", "clipboard: several lines say how many, and where from")
    } else {
        check(false, "clipboard: several lines are kept")
    }
}

/// Made up for these checks: none of them is a real credential. Built in pieces so secret scanners stay quiet.
private func fake(_ prefix: String, _ length: Int) -> String {
    let alphabet = Array("A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8S9t0U1v2W3x4Y5z6")
    return prefix + String((0..<length).map { alphabet[$0 % alphabet.count] })
}

private func checkClipboardSecrets() {
    let jwt = ["eyJ" + "hbGciOiJIUzI1NiJ9", "eyJ" + "zdWIiOiIxMjM0NTY3ODkwIn0", "SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV"].joined(separator: ".")
    let spotted: [(String, String)] = [
        ("a GitHub token", fake("ghp" + "_", 36)),
        ("a GitHub fine-grained token", fake("github" + "_pat_", 40)),
        ("an Anthropic key", fake("sk-" + "ant-", 40)),
        ("a long sk- key", fake("sk" + "-", 40)),
        ("an AWS key id", "AKIA" + "IOSFODNN7EXAMPLE"),
        ("a Slack token", fake("xoxb" + "-", 30)),
        ("a GitLab token", fake("glpat" + "-", 20)),
        ("a JWT", jwt),
        ("a Bearer header in a curl line", "curl -H \"Authorization: Bearer " + fake("", 32) + "\" https://api.example.com/v1/me"),
        ("a password in a database address", "postgres://admin:" + "s3cretPassw0rd" + "@db.example.com:5432/app"),
        ("a password setting", "DB_PASSWORD=" + "hunter2hunter2"),
        ("an exported key", "export API_KEY=" + "abcd1234efgh5678"),
        ("a signed link", "https://bucket.s3.amazonaws.com/file.pdf?X-Amz-Signature=" + fake("", 40) + "&X-Amz-Date=20261205"),
        ("a link with an access token", "https://example.com/callback?access_token=" + fake("", 24)),
        ("a private key", "-----BEGIN OPENSSH " + "PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH PRIVATE KEY-----"),
        ("a generated password", "Tr0ub4dor&3xYz!Q"),
        ("an npm token", fake("npm" + "_", 36)),
        ("a random value in an ordinary-looking setting", "SESSION_ID=" + fake("", 40)),
        ("a generated password in a flag", "--db-pass=" + "Tr0ub4dor&3xYz!Q"),
        ("a camel-case key setting", "apiKey=" + "abcd1234efgh"),
        ("a bare TOKEN setting", "TOKEN=" + "abcdefgh1234"),
        ("a Redis address with a password and no user", "redis://:" + "s3cretPassw0rd" + "@cache.example.com:6379/0"),
        ("a Slack webhook address", "https://hooks.slack.com/services/" + "T00000000/B00000000/" + fake("", 24)),
        ("a base64 key with padding", "QWxhZGRpbjpPcGVuU2VzYW1lMTIzNDU2Nzg5MEFCQ0Q" + "=="),
        ("a random 40-character key", "wJalrXUtnFEMI/K7MDENG/bPxRfiCY" + "EXAMPLEKEY12"),
    ]
    for (name, text) in spotted {
        check(ClipboardSecrets.looksSecret(text), "clipboard: \(name) is spotted")
    }
    let everyday: [(String, String)] = [
        ("a git commit id", "9fceb02d0ae598e95dc970b74767f19372d61af8"),
        ("a short commit id", "e305ddf20"),
        ("a UUID", "95741fbc-ab3b-4bec-bfc7-8d4e9cdcc893"),
        ("a sha256 digest", "sha256:2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae"),
        ("a branch name", "feature/ABC-12345-reporting-dashboard-v2-widgets"),
        ("a release branch", "release/ts-core-26nov2026"),
        ("a file path", "/Users/me/Projects/app/Sources/App/Model/AppModel.swift"),
        ("a pull request link", "https://github.com/org/repo/pull/1146"),
        ("a long code name", "handleOAuth2CallbackV3ForTenant42Dashboard"),
        ("an email", "first.last@example.com"),
        ("a ticket id", "ABC-12345"),
        ("a date and time", "2026-12-05T09:30:00+05:30"),
        ("code that mentions a token", "const token = getToken(req)"),
        ("code that mentions a password", "password: user.password,"),
        ("a command", "npm run docker-migrate:seed"),
        ("a sentence about tokens", "The token expires after an hour, so refresh the password page."),
        ("a plain setting", "MASTHEAD_TEST_MODE=1"),
        ("code that reads an npm setting", "const ua = process.env.npm_config_user_agent"),
        ("a setting whose name only contains KEY", "KEYCLOAK_URL=https://auth.example.com/realms/main"),
        ("a key prefix setting", "REDIS_KEY_PREFIX=myapp:prod"),
        ("a token address setting", "TOKEN_URL=https://oauth2.googleapis.com/token"),
        ("a search word", "keyword=engagement"),
        ("a React key attribute", "key={item.id}"),
        ("an id from a link", "companyId=5371"),
        ("a region setting", "AWS_REGION=us-east-1"),
        ("a command flag", "--maxWorkers=2"),
        ("a link with paging", "https://example.com/list?page=2&sort=name"),
        ("a SQL line", "SELECT id, email FROM employees WHERE company_id = 7 LIMIT 10;"),
    ]
    for (name, text) in everyday {
        check(!ClipboardSecrets.looksSecret(text), "clipboard: \(name) is kept (\(ClipboardSecrets.matchedRule(in: text) ?? "no rule"))")
    }
    check(skip(ClipboardSnapshot(text: "notes\nfor later\ntoken " + fake("ghp" + "_", 36) + "\nend")) == .looksSecret, "clipboard: a secret on line 3 of a longer copy drops the copy")
}

private func checkClipboardBoardAndKeys() {
    let fallback = ClipboardBoardChoice.named("dev.masthead.test.42")
    check(ClipboardBoardChoice.resolve(testMode: true, environment: [:], pid: 42) == fallback
          && ClipboardBoardChoice.resolve(testMode: true, environment: [ClipboardBoardChoice.variable: ""], pid: 42) == fallback
          && ClipboardBoardChoice.resolve(testMode: true, environment: [ClipboardBoardChoice.variable: "Apple CFPasteboard general"], pid: 42) == fallback
          && ClipboardBoardChoice.resolve(testMode: true, environment: [ClipboardBoardChoice.variable: "dev.masthead.test."], pid: 42) == fallback,
          "clipboard: a test copy never gets the real clipboard, whatever it is told")
    check(ClipboardBoardChoice.resolve(testMode: true, environment: [ClipboardBoardChoice.variable: "dev.masthead.test.rt-7"], pid: 42) == .named("dev.masthead.test.rt-7"),
          "clipboard: a test copy uses the private board it is given")
    check(ClipboardBoardChoice.resolve(testMode: false, environment: [ClipboardBoardChoice.variable: "dev.masthead.test.rt-7"], pid: 42) == .general,
          "clipboard: the real app uses the real clipboard and ignores the variable")

    let home = ClipboardCursor()
    check(ClipboardKeys.press(.digit(3), cursor: ClipboardCursor(row: 2, top: 2), count: 12) == .copy(4), "clipboard keys: a number copies that row on show")
    check(ClipboardKeys.press(.digit(5), cursor: home, count: 3) == .none && ClipboardKeys.press(.digit(0), cursor: home, count: 3) == .none, "clipboard keys: a number past the end does nothing")
    check(ClipboardKeys.press(.pick, cursor: ClipboardCursor(row: 2, top: 0), count: 5) == .copy(2) && ClipboardKeys.press(.pick, cursor: home, count: 0) == .none,
          "clipboard keys: Return copies the highlighted row, nothing on an empty list")
    check(ClipboardKeys.press(.down, cursor: ClipboardCursor(row: 8, top: 0), count: 12) == .cursor(ClipboardCursor(row: 9, top: 1)), "clipboard keys: down past the 9th row slides the list")
    check(ClipboardKeys.press(.up, cursor: ClipboardCursor(row: 1, top: 1), count: 12) == .cursor(ClipboardCursor(row: 0, top: 0)), "clipboard keys: up slides it back")
    check(ClipboardKeys.press(.up, cursor: home, count: 12) == .none && ClipboardKeys.press(.down, cursor: ClipboardCursor(row: 11, top: 3), count: 12) == .none, "clipboard keys: both stop at the ends")
    check(ClipboardKeys.press(.remove, cursor: ClipboardCursor(row: 4, top: 0), count: 6) == .remove(4) && ClipboardKeys.press(.remove, cursor: home, count: 0) == .none, "clipboard keys: remove takes the highlighted row")
    check(ClipboardKeys.clamp(ClipboardCursor(row: 15, top: 9), count: 4) == ClipboardCursor(row: 3, top: 0) && ClipboardKeys.clamp(ClipboardCursor(row: 2, top: 5), count: 0) == home,
          "clipboard keys: the highlight stays in range when the list shrinks")
}
