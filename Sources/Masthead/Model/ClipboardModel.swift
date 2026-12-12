import AppKit
import MastheadCore

/// Clipboard history: watches the pasteboard and keeps the last copies in memory, so one can be put back.
/// Nothing is written to disk and nothing is read until macOS reports that reading is always allowed.
@MainActor
final class ClipboardModel: ObservableObject {
    enum Watching: String {
        case on, paused, off
    }

    // Each of these is assigned only when its value really changes: any change re-runs the notch's layout.
    @Published private(set) var entries: [ClipboardEntry] = []
    @Published private(set) var watching: Watching = .off
    @Published private(set) var access: ClipboardAccess = .allowed
    /// Why the last copy was not kept, when that is worth saying; cleared by the next copy that is kept.
    @Published private(set) var lastSkip: ClipboardSkip?

    private var history = ClipboardHistory()
    private var thumbnails: [UUID: NSImage] = [:]
    /// The pasteboard's change count already dealt with.
    private var lastSeen = 0
    private var timer: Timer?
    private let board: NSPasteboard
    private let testMode: Bool
    private let pictureQueue = DispatchQueue(label: "dev.masthead.clipboard.pictures", qos: .utility)
    private var loggedBehavior: Int?
    private var hasLoggedBehavior = false
    /// The app in front at the previous look. A copy is noticed up to half a second late, and by then the person
    /// has often switched away from the password app it was made in.
    private var frontAtLastLook: String?
    /// A copy whose first look found nothing readable is looked at once more: the other app may still be writing it.
    private var retriedCount: Int?
    /// Bumped by clear(): a picture still being prepared when the history was cleared or switched off is dropped.
    private var clearCount = 0

    // For tests only: move the clock, pretend macOS answered differently, pretend another app was in front (once).
    var clockOffset: TimeInterval = 0
    var accessOverride: ClipboardAccess?
    var frontAppOverride: String?

    init(board: NSPasteboard, testMode: Bool) {
        self.board = board
        self.testMode = testMode
    }

    static func make(testMode: Bool) -> ClipboardModel {
        ClipboardModel(board: AppPasteboard.board, testMode: testMode)
    }

    private var now: Date { Date().addingTimeInterval(clockOffset) }

    /// The Settings switch and Pause. Starting and resuming take the pasteboard's count without reading it, so
    /// what was copied before, or while paused or off, is never picked up. Off forgets everything.
    func update(enabled: Bool, paused: Bool) {
        let wanted: Watching = !enabled ? .off : paused ? .paused : .on
        guard wanted != watching else { return }
        watching = wanted
        guard wanted != .off else {
            timer?.invalidate()
            timer = nil
            clear()
            return
        }
        lastSeen = board.changeCount
        if wanted == .on { refreshAccess() }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// One look at the pasteboard. With nothing new it touches no published value.
    func check() {
        guard watching != .off else { return }
        let pretending = frontAppOverride != nil
        let front = frontApp()
        let earlier = frontAtLastLook
        // A test's one-shot app is not remembered for the next look.
        frontAtLastLook = pretending ? nil : front.bundle
        let count = board.changeCount
        guard count != lastSeen else {
            if history.prune(now: now) { publish() }
            return
        }
        let before = lastSeen
        lastSeen = count
        // Paused: the copy is passed over without being read, now or later.
        guard watching == .on else { return }

        let types = ClipboardReader.types(board)
        if let reason = ClipboardRules.skipReason(types: types, frontApp: front.bundle) ?? ClipboardRules.skipReason(types: types, frontApp: earlier) {
            return note(reason)
        }
        // Not a single content call has been made so far. Only read when macOS says reading is always allowed:
        // otherwise each read could raise an alert or wait a minute on one.
        refreshAccess()
        guard access == .allowed else { return note(.noAccess) }

        let plan = ClipboardRules.plan(itemTypes: ClipboardReader.itemTypes(board))
        guard plan != .nothing else { return lookAgainOrNote(.unsupported, count: count, before: before) }
        var snapshot = ClipboardReader.snapshot(board, plan: plan)
        snapshot.sourceName = front.name
        snapshot.sourceBundleID = front.bundle
        if types.contains(ClipboardRules.sourceType),
           let marked = board.string(forType: NSPasteboard.PasteboardType(ClipboardRules.sourceType)), !marked.isEmpty {
            if ClipboardRules.passwordApps.contains(marked) { return note(.passwordApp) }
            snapshot.sourceBundleID = marked
            snapshot.sourceName = Self.appName(marked) ?? front.name
        }
        // Something newer was copied while this one was being read: leave it for the next look.
        guard board.changeCount == count else {
            lastSeen = before
            return
        }
        if case .picture = plan { return keepPicture(snapshot) }
        switch ClipboardRules.capture(from: snapshot) {
        case .success(let capture): keep(capture, thumbnail: nil)
        case .failure(.empty): lookAgainOrNote(.empty, count: count, before: before)
        case .failure(let reason): note(reason)
        }
    }

    /// Nothing readable at the first look at a copy: the next look tries once more, in case the other app had only
    /// cleared the clipboard and not yet written to it. The second time it is settled.
    private func lookAgainOrNote(_ reason: ClipboardSkip, count: Int, before: Int) {
        guard retriedCount != count else { return note(reason) }
        retriedCount = count
        lastSeen = before
    }

    /// Re-reads macOS's answer; called at each new copy and each time the page is opened with the shortcut.
    func refreshAccess() {
        let current: ClipboardAccess
        if testMode {
            current = accessOverride ?? .allowed
        } else {
            let raw = ClipboardReader.accessBehavior(board)
            if !hasLoggedBehavior || raw != loggedBehavior {
                hasLoggedBehavior = true
                loggedBehavior = raw
                log("clipboard: macOS paste access is \(raw.map(String.init) ?? "not asked on this macOS") (2 means always allowed)")
            }
            current = ClipboardAccess(rawBehavior: raw)
        }
        if current != access { access = current }
    }

    /// Puts the entry back on the clipboard, stamped as Masthead's own write so it is not recorded again.
    func copyAgain(_ id: UUID) -> ClipboardEntry? {
        guard let payload = history.payload(for: id), let entry = entries.first(where: { $0.id == id }) else { return nil }
        lastSeen = OwnPasteboard.write(source: entry.sourceBundleID ?? "") { board in
            switch payload {
            case .text(let text, let rtf, let html):
                let item = NSPasteboardItem()
                item.setString(text, forType: .string)
                if let rtf { item.setData(rtf, forType: .rtf) }
                if let html { item.setData(html, forType: .html) }
                board.writeObjects([item])
            case .picture(let data, let type):
                let item = NSPasteboardItem()
                item.setData(data, forType: NSPasteboard.PasteboardType(type))
                board.writeObjects([item])
            case .files(let paths):
                board.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
            }
        }
        history.touch(id: id)
        publish()
        log("clipboard: copied again, \(entry.kind.rawValue)")
        return entry
    }

    func remove(_ id: UUID) {
        guard history.remove(id: id) else { return }
        thumbnails[id] = nil
        publish()
    }

    func clear() {
        clearCount += 1
        history.removeAll()
        thumbnails = [:]
        publish()
        if lastSkip != nil { lastSkip = nil }
    }

    func thumbnail(for id: UUID) -> NSImage? {
        thumbnails[id]
    }

    // MARK: Private

    private func keep(_ capture: ClipboardCapture, thumbnail: NSImage?) {
        let entry = history.add(capture, now: now)
        if let thumbnail { thumbnails[entry.id] = thumbnail }
        publish()
        if lastSkip != nil { lastSkip = nil }
        // Kind and size only: what was copied never goes in the log.
        log("clipboard: kept \(entry.kind.rawValue), \(entry.byteCount) bytes")
    }

    /// Pictures are measured, thumbnailed and (TIFF) converted off the main thread, then kept.
    private func keepPicture(_ snapshot: ClipboardSnapshot) {
        guard let data = snapshot.picture, let type = snapshot.pictureType, !data.isEmpty else { return note(.empty) }
        guard ClipboardRules.pictureIsReadable(byteCount: data.count) else { return note(.tooBig) }
        let name = snapshot.sourceName, bundle = snapshot.sourceBundleID
        let startedAt = clearCount
        let finish: (ClipboardReader.PreparedPicture) -> Void = { [weak self] prepared in
            guard let self, self.watching != .off, self.clearCount == startedAt else { return }
            switch ClipboardRules.pictureCapture(data: prepared.data, type: prepared.type, pixelWidth: prepared.width, pixelHeight: prepared.height,
                                                 sourceName: name, sourceBundleID: bundle) {
            case .success(let capture):
                self.keep(capture, thumbnail: prepared.thumbnail.map { NSImage(cgImage: $0, size: NSSize(width: 36, height: 24)) })
            case .failure(let reason):
                self.note(reason)
            }
        }
        pictureQueue.async {
            let prepared = ClipboardReader.prepare(picture: data, type: type)
            DispatchQueue.main.async { MainActor.assumeIsolated { finish(prepared) } }
        }
    }

    private func note(_ reason: ClipboardSkip) {
        if reason.worthTelling, lastSkip != reason { lastSkip = reason }
        if reason != .ownWrite { log("clipboard: not kept (\(reason.rawValue))") }
    }

    private func publish() {
        let current = history.entries
        if current != entries { entries = current }
        let ids = Set(current.map(\.id))
        if thumbnails.keys.contains(where: { !ids.contains($0) }) { thumbnails = thumbnails.filter { ids.contains($0.key) } }
    }

    /// The app the copy was made in. While the notch has the keyboard that is Masthead itself (a copy in Notes).
    private func frontApp() -> (name: String?, bundle: String?) {
        if let pretend = frontAppOverride {
            frontAppOverride = nil
            return (Self.appName(pretend) ?? pretend, pretend)
        }
        // A test copy never asks the real desktop: its results depend only on what the test sets.
        if testMode { return (nil, nil) }
        if NSApp.keyWindow != nil { return ("Masthead", Bundle.main.bundleIdentifier) }
        let app = NSWorkspace.shared.frontmostApplication
        // With the screen locked the "front app" is the login window: no label is better than that one.
        if app?.bundleIdentifier == "com.apple.loginwindow" { return (nil, nil) }
        return (app?.localizedName, app?.bundleIdentifier)
    }

    private static func appName(_ bundleId: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}
