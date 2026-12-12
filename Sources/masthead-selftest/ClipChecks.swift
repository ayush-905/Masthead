import MastheadCore
import Foundation

// MARK: Screenshot clips

func checkClips() throws {
    checkClipShelf()
    checkScreenshotFolder()
    try checkCaptureScan()
}

private func checkClipShelf() {
    let start = Date(timeIntervalSince1970: 1_000_000)
    var shelf = ClipShelf()
    let first = shelf.add(path: "/s/a.png", kind: .screenshot, now: start)
    shelf.add(path: "/s/b.mov", kind: .recording, now: start)
    check(shelf.clips.map(\.path) == ["/s/b.mov", "/s/a.png"], "clips: newest first")
    let again = shelf.add(path: "/s/a.png", kind: .screenshot, now: start)
    check(shelf.clips.map(\.path) == ["/s/a.png", "/s/b.mov"] && again.id != first.id, "clips: the same file again moves to the front, once")
    for index in 0..<10 { shelf.add(path: "/s/\(index).png", kind: .screenshot, now: start) }
    check(shelf.clips.count == ClipShelf.limit && shelf.clips.first?.path == "/s/9.png", "clips: at most \(ClipShelf.limit), oldest drop off")

    shelf = ClipShelf()
    shelf.add(path: "/s/old.png", kind: .screenshot, now: start)
    shelf.add(path: "/s/gone.png", kind: .screenshot, now: start.addingTimeInterval(23 * 3600))
    shelf.add(path: "/s/new.png", kind: .screenshot, now: start.addingTimeInterval(23 * 3600))
    let changed = shelf.prune(now: start.addingTimeInterval(24 * 3600 + 1)) { $0 != "/s/gone.png" }
    check(changed && shelf.clips.map(\.path) == ["/s/new.png"], "clips: a day old or a deleted file leaves the notch")
    check(!shelf.prune(now: start.addingTimeInterval(24 * 3600 + 2)) { _ in true }, "clips: prune says when nothing changed")

    shelf.add(path: "/s/x.png", kind: .screenshot, now: start)
    shelf.move(from: "/s/new.png", to: "/s/renamed.png")
    check(shelf.clips.map(\.path) == ["/s/x.png", "/s/renamed.png"], "clips: a renamed file keeps its place")
    shelf.move(from: "/s/renamed.png", to: "/s/x.png")
    check(shelf.clips.map(\.path) == ["/s/x.png"], "clips: a rename onto another clip's path leaves one")
    shelf.move(from: "/s/nothing.png", to: "/s/other.png")
    check(shelf.clips.map(\.path) == ["/s/x.png"], "clips: moving an unknown file changes nothing")
    let id = shelf.clips[0].id
    shelf.remove(id: id)
    check(shelf.clips.isEmpty, "clips: remove one")

    shelf.add(path: "/s/keep.png", kind: .file, now: start)
    let decoded = (try? JSONEncoder().encode(shelf)).flatMap { try? JSONDecoder().decode(ClipShelf.self, from: $0) }
    check(decoded == shelf, "clips: saved and read back")
}

private func checkScreenshotFolder() {
    let home = NSTemporaryDirectory() + "cn-home-\(getpid())"
    let saved = home + "/Pictures/Shots"
    try? FileManager.default.createDirectory(atPath: saved, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: home) }
    check(ScreenCaptures.folder(environment: [:], savedLocation: nil, home: home).path == home + "/Desktop", "screenshot folder: the Desktop by default")
    check(ScreenCaptures.folder(environment: [:], savedLocation: "~/Pictures/Shots", home: home).path == saved, "screenshot folder: Save to with ~")
    check(ScreenCaptures.folder(environment: [:], savedLocation: saved, home: home).path == saved, "screenshot folder: Save to as a full path")
    check(ScreenCaptures.folder(environment: [:], savedLocation: home + "/Missing", home: home).path == home + "/Desktop", "screenshot folder: a missing folder falls back to the Desktop")
    check(ScreenCaptures.folder(environment: [:], savedLocation: "Pictures", home: home).path == home + "/Desktop", "screenshot folder: a relative path falls back to the Desktop")
    check(ScreenCaptures.folder(environment: [ScreenCaptures.folderVariable: "/tmp/test-shots"], savedLocation: saved, home: home).path == "/tmp/test-shots",
          "screenshot folder: a test copy's own folder wins")
}

/// The mark macOS puts on screenshots and recordings: a binary property list holding true.
private let captureMark: [UInt8] = [
    0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x30, 0x30, 0x09, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x01, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x09,
]

private func mark(_ url: URL, _ attribute: String) {
    _ = captureMark.withUnsafeBufferPointer { setxattr(url.path, attribute, $0.baseAddress, $0.count, 0, 0) }
}

private func checkCaptureScan() throws {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cn-shots-\(getpid())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let manager = FileManager.default

    let old = folder.appendingPathComponent("Screenshot old.png")
    manager.createFile(atPath: old.path, contents: Data([1]))
    mark(old, ScreenCaptures.screenshotAttribute)
    try manager.setAttributes([.creationDate: Date().addingTimeInterval(-600)], ofItemAtPath: old.path)
    let since = Date().addingTimeInterval(-60)

    let shot = folder.appendingPathComponent("Screenshot 2026-12-05 at 10.00.00.png")
    let movie = folder.appendingPathComponent("Screen Recording 2026-12-05 at 10.01.00.mov")
    let plain = folder.appendingPathComponent("notes.png")
    let hidden = folder.appendingPathComponent(".Screenshot temp.png")
    for file in [shot, movie, plain, hidden] { manager.createFile(atPath: file.path, contents: Data([1])) }
    try manager.setAttributes([.creationDate: Date().addingTimeInterval(-5)], ofItemAtPath: shot.path)
    mark(shot, ScreenCaptures.screenshotAttribute)
    mark(movie, ScreenCaptures.recordingAttribute)
    mark(hidden, ScreenCaptures.screenshotAttribute)

    check(ScreenCaptures.kind(of: shot) == .screenshot, "captures: a screenshot is told by macOS's mark")
    check(ScreenCaptures.kind(of: movie) == .recording, "captures: a screen recording too")
    check(ScreenCaptures.kind(of: plain) == nil, "captures: a plain picture is not a screenshot, whatever its name")

    var seen: [UInt64: String] = [:]
    let first = ScreenCaptures.scan(folder, since: since, seen: &seen)
    check(first.added.map(\.path) == [shot.path, movie.path], "captures: new ones, oldest first; not older ones, plain files or hidden files")
    check(first.added.map(\.kind) == [.screenshot, .recording], "captures: each with its kind")
    check(ScreenCaptures.scan(folder, since: since, seen: &seen) == ScreenCaptures.Scan(), "captures: each reported once")

    let renamed = folder.appendingPathComponent("login bug.png")
    try manager.moveItem(at: shot, to: renamed)
    let third = ScreenCaptures.scan(folder, since: since, seen: &seen)
    check(third.added.isEmpty && third.moved.map(\.from) == [shot.path] && third.moved.map(\.to) == [renamed.path],
          "captures: a renamed screenshot is a move, not a new one")
    check(ScreenCaptures.scan(folder.appendingPathComponent("missing"), since: since, seen: &seen) == ScreenCaptures.Scan(),
          "captures: a missing folder finds nothing")
}
