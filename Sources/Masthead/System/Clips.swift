import AppKit
import MastheadCore
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Watches the Screenshot app's folder and reports each new screenshot or screen recording once.
@MainActor
final class ClipWatcher {
    /// Called after every look at the folder, with what is new and what was renamed (often nothing).
    private let onScan: (ScreenCaptures.Scan) -> Void
    /// The folder when it can't be read (macOS asks once whether Masthead may see the Desktop), nil once it can.
    private let onProblem: (String?) -> Void
    /// Only captures saved after the app started count; older ones are never announced.
    private let since = Date()
    private var seen: [UInt64: String] = [:]
    private var source: DispatchSourceFileSystemObject?
    private var scans: [DispatchWorkItem] = []
    /// The folder being watched or being opened.
    private var target: URL?
    private var opening = false
    /// The folder being watched now.
    private(set) var folder: URL?

    init(onScan: @escaping (ScreenCaptures.Scan) -> Void, onProblem: @escaping (String?) -> Void) {
        self.onScan = onScan
        self.onProblem = onProblem
    }

    /// Starts watching the folder, follows it to a new place after "Save to" changed, or stops (nil). Called again
    /// every minute, so a folder that could not be opened is tried again (after access is allowed in System Settings).
    func watch(_ wanted: URL?) {
        if let wanted, wanted.standardizedFileURL == target?.standardizedFileURL, source != nil || opening { return }
        stop()
        guard let wanted else {
            onProblem(nil)
            return
        }
        target = wanted
        opening = true
        // The first look into the Desktop, Documents or Downloads makes macOS ask the person, and open() waits for
        // their answer. Never on the main thread: it draws the notch and answers the hooks.
        let done: (Int32, String?) -> Void = { [weak self] descriptor, failure in
            guard let self else {
                if descriptor >= 0 { close(descriptor) }
                return
            }
            self.opened(descriptor, wanted, failure: failure)
        }
        DispatchQueue.global(qos: .utility).async {
            let descriptor = open(wanted.path, O_EVTONLY)
            let failure = descriptor < 0 ? String(cString: strerror(errno)) : nil
            DispatchQueue.main.async { MainActor.assumeIsolated { done(descriptor, failure) } }
        }
    }

    private func opened(_ descriptor: Int32, _ wanted: URL, failure: String?) {
        // Stopped, or moved on to another folder, while macOS was asking.
        guard opening, wanted == target else {
            if descriptor >= 0 { close(descriptor) }
            return
        }
        opening = false
        guard descriptor >= 0 else {
            log("cannot watch \(wanted.path) for screenshots: \(failure ?? "unknown error")")
            onProblem(wanted.path)
            return
        }
        onProblem(nil)
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let source = self.source else { return }
                // The folder itself went away or moved: look for it again at the next check.
                if !source.data.isDisjoint(with: [.delete, .rename]) { self.stop() } else { self.changed() }
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        folder = wanted
        log("watching \(wanted.path) for screenshots")
    }

    func stop() {
        scans.forEach { $0.cancel() }
        scans = []
        source?.cancel()
        source = nil
        folder = nil
        target = nil
        opening = false
    }

    /// macOS may add its "screen capture" mark a moment after the file appears, so look twice.
    private func changed() {
        scans.forEach { $0.cancel() }
        scans = [0.4, 2.0].map { delay in
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.scan() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

    private func scan() {
        guard let folder else { return }
        onScan(ScreenCaptures.scan(folder, since: since, seen: &seen))
    }
}

/// Puts a clip on the clipboard the way the app it is pasted into expects it.
enum ClipPasteboard {
    /// A screenshot goes on as the picture itself, like one taken with ⌃ held, so ⌘V in Claude pastes the image.
    /// Recordings and other files go on as the file.
    @MainActor
    static func copy(_ clip: Clip) {
        let item = NSPasteboardItem()
        if clip.kind == .screenshot, let data = try? Data(contentsOf: clip.url),
           let type = UTType(filenameExtension: clip.url.pathExtension), type.conforms(to: .image) {
            item.setData(data, forType: NSPasteboard.PasteboardType(type.identifier))
        } else {
            item.setString(clip.url.absoluteString, forType: .fileURL)
        }
        // Stamped as Masthead's own write, so the clipboard history doesn't record it as a new copy.
        OwnPasteboard.write { $0.writeObjects([item]) }
    }

    /// What a drag out of the notch carries: the file itself.
    static func dragItem(_ clip: Clip) -> NSItemProvider {
        let provider = NSItemProvider(object: clip.url as NSURL)
        provider.suggestedName = clip.name
        return provider
    }

    /// The files in a drop onto the notch.
    static func fileURLs(in providers: [NSItemProvider], done: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { MainActor.assumeIsolated { done(urls) } }
    }
}

/// Pictures of clips, made once per file by Quick Look (the same previews Finder shows).
@MainActor
final class ClipThumbnails {
    /// The small tiles in the strip.
    static let shared = ClipThumbnails(size: CGSize(width: 160, height: 100), limit: 40)
    /// The large picture under the strip while the pointer rests on a tile: sharp enough to read.
    static let previews = ClipThumbnails(size: CGSize(width: 900, height: 560), limit: 6)
    private let size: CGSize
    private let limit: Int
    private var cache: [String: NSImage] = [:]

    private init(size: CGSize, limit: Int) {
        self.size = size
        self.limit = limit
    }

    func cached(_ clip: Clip) -> NSImage? {
        cache[clip.path]
    }

    func load(_ clip: Clip) async -> NSImage {
        if let image = cache[clip.path] { return image }
        let request = QLThumbnailGenerator.Request(fileAt: clip.url, size: size, scale: 2, representationTypes: .all)
        let image = (try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request))?.nsImage
            ?? NSWorkspace.shared.icon(forFile: clip.path)
        if cache.count >= limit { cache.removeAll() }
        cache[clip.path] = image
        return image
    }
}

extension Clip.Kind {
    var title: String {
        switch self {
        case .screenshot: return "Screenshot"
        case .recording: return "Screen recording"
        case .file: return "File"
        }
    }
}
