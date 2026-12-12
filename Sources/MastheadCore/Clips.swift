import Foundation

/// A screenshot, screen recording or dropped file kept in the notch, to drag into Claude or any other app.
public struct Clip: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case screenshot
        case recording
        case file
    }

    public var id: UUID
    public var path: String
    public var kind: Kind
    public var addedAt: Date

    public init(id: UUID = UUID(), path: String, kind: Kind, addedAt: Date) {
        self.id = id
        self.path = path
        self.kind = kind
        self.addedAt = addedAt
    }

    public var url: URL { URL(fileURLWithPath: path) }
    public var name: String { url.lastPathComponent }
}

/// The clips in the notch, newest first: a few at most, each kept for a day, one entry per file.
public struct ClipShelf: Codable, Equatable, Sendable {
    public static let limit = 6
    public static let keepFor: TimeInterval = 24 * 3600

    public private(set) var clips: [Clip]

    public init(clips: [Clip] = []) {
        self.clips = Array(clips.prefix(Self.limit))
    }

    /// Puts the file at the front; the same file again moves there instead of showing twice.
    @discardableResult
    public mutating func add(path: String, kind: Clip.Kind, now: Date = Date()) -> Clip {
        clips.removeAll { $0.path == path }
        let clip = Clip(path: path, kind: kind, addedAt: now)
        clips.insert(clip, at: 0)
        if clips.count > Self.limit { clips.removeLast(clips.count - Self.limit) }
        return clip
    }

    public mutating func remove(id: UUID) {
        clips.removeAll { $0.id == id }
    }

    public mutating func removeAll() {
        clips.removeAll()
    }

    /// A clip's file was renamed or moved within the screenshot folder: keep the clip, at its new path.
    public mutating func move(from oldPath: String, to newPath: String) {
        guard oldPath != newPath, clips.contains(where: { $0.path == oldPath }) else { return }
        clips.removeAll { $0.path == newPath }
        if let index = clips.firstIndex(where: { $0.path == oldPath }) { clips[index].path = newPath }
    }

    /// Drops clips older than a day and clips whose file is gone. True when something was dropped.
    @discardableResult
    public mutating func prune(now: Date = Date(), exists: (String) -> Bool) -> Bool {
        let kept = clips.filter { now.timeIntervalSince($0.addedAt) < Self.keepFor && exists($0.path) }
        guard kept.count != clips.count else { return false }
        clips = kept
        return true
    }
}

/// Where macOS saves screenshots and screen recordings, and how to tell them from other files.
public enum ScreenCaptures {
    /// macOS marks every screenshot and screen recording it saves with one of these, whatever the file's name or language.
    public static let screenshotAttribute = "com.apple.metadata:kMDItemIsScreenCapture"
    public static let recordingAttribute = "com.apple.metadata:kMDItemIsScreenRecording"
    /// Points a test copy of the app at its own folder, so tests never watch the real Desktop.
    public static let folderVariable = "MASTHEAD_SCREENSHOTS"

    /// The folder set in the Screenshot app (Options → Save to), else the Desktop. MASTHEAD_SCREENSHOTS wins.
    public static func folder(environment: [String: String] = TestHooks.environment,
                              savedLocation: String? = savedLocation(),
                              home: String = NSHomeDirectory()) -> URL {
        if let override = environment[folderVariable], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let desktop = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("Desktop", isDirectory: true)
        guard let saved = savedLocation?.trimmingCharacters(in: .whitespaces), !saved.isEmpty else { return desktop }
        let expanded = saved == "~" ? home : saved.hasPrefix("~/") ? home + saved.dropFirst(1) : saved
        var isFolder: ObjCBool = false
        guard expanded.hasPrefix("/"), FileManager.default.fileExists(atPath: expanded, isDirectory: &isFolder), isFolder.boolValue else {
            return desktop
        }
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    /// The Screenshot app's "Save to" folder, read fresh each time so a change is followed.
    public static func savedLocation() -> String? {
        let domain = "com.apple.screencapture" as CFString
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue("location" as CFString, domain) as? String
    }

    /// .screenshot or .recording when macOS marked the file as one; nil for any other file.
    public static func kind(of url: URL) -> Clip.Kind? {
        if hasAttribute(recordingAttribute, url.path) { return .recording }
        if hasAttribute(screenshotAttribute, url.path) { return .screenshot }
        return nil
    }

    private static func hasAttribute(_ name: String, _ path: String) -> Bool {
        getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW) >= 0
    }

    public struct Found: Equatable, Sendable {
        public var path: String
        public var kind: Clip.Kind
    }

    public struct Scan: Equatable, Sendable {
        /// New screenshots and recordings, oldest first.
        public var added: [Found] = []
        /// Ones seen before under another name: renamed or moved within the folder.
        public var moved: [(from: String, to: String)] = []

        public init() {}

        public static func == (lhs: Scan, rhs: Scan) -> Bool {
            lhs.added == rhs.added && lhs.moved.map(\.from) == rhs.moved.map(\.from) && lhs.moved.map(\.to) == rhs.moved.map(\.to)
        }
    }

    /// Screenshots and recordings saved in the folder at or after `since`. `seen` maps each file already reported
    /// (by its file number, which a rename keeps) to its path, so a renamed screenshot is not announced again.
    public static func scan(_ folder: URL, since: Date, seen: inout [UInt64: String]) -> Scan {
        let keys: [URLResourceKey] = [.creationDateKey, .isRegularFileKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            return Scan()
        }
        var found: [(path: String, kind: Clip.Kind, number: UInt64, created: Date)] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let created = values.creationDate, created >= since.addingTimeInterval(-1),
                  let kind = kind(of: url), let number = fileNumber(url.path) else { continue }
            // The listing spells paths through resolved links (/private/var); keep the folder's own spelling.
            found.append((folder.appendingPathComponent(url.lastPathComponent).path, kind, number, created))
        }
        var scan = Scan()
        for file in found.sorted(by: { $0.created < $1.created }) {
            if let earlier = seen[file.number] {
                if earlier != file.path { scan.moved.append((earlier, file.path)) }
            } else {
                scan.added.append(Found(path: file.path, kind: file.kind))
            }
            seen[file.number] = file.path
        }
        return scan
    }

    private static func fileNumber(_ path: String) -> UInt64? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return UInt64(info.st_ino)
    }
}
