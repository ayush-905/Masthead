import AppKit
import MastheadCore
import ImageIO
import UniformTypeIdentifiers

/// The pasteboard the app uses: the real clipboard, or a private named one in a test copy. This is the only place
/// in the app that names the general pasteboard, so a test copy can never read or write the person's clipboard.
@MainActor
enum AppPasteboard {
    static let choice = ClipboardBoardChoice.resolve(testMode: TestHooks.environment["MASTHEAD_TEST_MODE"] == "1",
                                                     environment: TestHooks.environment, pid: getpid())
    static let board: NSPasteboard = {
        switch choice {
        case .general: return NSPasteboard.general
        case .named(let name): return NSPasteboard(name: NSPasteboard.Name(name))
        }
    }()

    /// "general", or the private board's name, for the status line: taken from the pasteboard really in use, so a
    /// test fails if a test copy ever holds the real one.
    static var name: String {
        board.name == NSPasteboard.Name.general ? "general" : board.name.rawValue
    }
}

/// Everything Masthead itself puts on the clipboard goes through here, so the clipboard history can tell its own
/// writes (a clicked clip, the wrap-up text, a copy picked again) from the person's copies and never records them.
@MainActor
enum OwnPasteboard {
    /// Clears the board, lets `fill` write, then stamps it as Masthead's. `source` is the bundle id of the app the
    /// content first came from, when known. Returns the board's change count after the write.
    @discardableResult
    static func write(source: String = "", _ fill: (NSPasteboard) -> Void) -> Int {
        let board = AppPasteboard.board
        board.clearContents()
        fill(board)
        let own = NSPasteboard.PasteboardType(ClipboardRules.ownMarker)
        let from = NSPasteboard.PasteboardType(ClipboardRules.sourceType)
        board.addTypes(source.isEmpty ? [own] : [own, from], owner: nil)
        board.setString("", forType: own)
        if !source.isEmpty { board.setString(source, forType: from) }
        return board.changeCount
    }
}

/// Reads the pasteboard for the clipboard history. Type lists first (macOS never asks about those), then only what
/// the plan names. Main thread only.
@MainActor
enum ClipboardReader {
    static func types(_ board: NSPasteboard) -> [String] {
        (board.types ?? []).map(\.rawValue)
    }

    static func itemTypes(_ board: NSPasteboard) -> [[String]] {
        (board.pasteboardItems ?? []).map { $0.types.map(\.rawValue) }
    }

    /// NSPasteboard's accessBehavior (macOS 15.4 and later): 0 default, 1 ask, 2 always allow, 3 always deny.
    /// Nil on older systems. The SDK this app builds with doesn't declare it, so it is called by name.
    static func accessBehavior(_ board: NSPasteboard) -> Int? {
        let selector = NSSelectorFromString("accessBehavior")
        guard board.responds(to: selector), let method = class_getInstanceMethod(type(of: board), selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Int
        return unsafeBitCast(method_getImplementation(method), to: Getter.self)(board, selector)
    }

    /// Reads only what the plan names. Files are listed, never opened.
    static func snapshot(_ board: NSPasteboard, plan: ClipboardReadPlan) -> ClipboardSnapshot {
        let items = board.pasteboardItems ?? []
        var snapshot = ClipboardSnapshot()
        switch plan {
        case .nothing:
            break
        case .files:
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            snapshot.filePaths = urls.prefix(ClipboardRules.maxFiles).map(\.path)
        case .picture(let index, let type):
            guard items.indices.contains(index) else { break }
            snapshot.picture = items[index].data(forType: NSPasteboard.PasteboardType(type))
            snapshot.pictureType = type
        case .text(let rtf, let html, let urlOnly):
            let url = NSPasteboard.PasteboardType(ClipboardRules.urlType)
            snapshot.hasURLType = items.contains { $0.types.contains(url) }
            if urlOnly {
                snapshot.text = items.first { $0.types.contains(url) }?.string(forType: url)
                break
            }
            let textual = items.filter { item in item.types.contains { ClipboardRules.textTypes.contains($0.rawValue) } }
            let strings = textual.compactMap { $0.string(forType: .string) }
            snapshot.text = strings.isEmpty ? nil : strings.joined(separator: "\n")
            if rtf { snapshot.rtf = textual.first?.data(forType: .rtf) }
            if html { snapshot.html = textual.first?.data(forType: .html) }
        }
        return snapshot
    }

    struct PreparedPicture: @unchecked Sendable {
        let data: Data
        let type: String
        let width: Int
        let height: Int
        let thumbnail: CGImage?
    }

    /// Off the main thread: the picture's size, a small thumbnail, and TIFF (what screenshots copied with ⌃ arrive
    /// as, uncompressed) turned into PNG. Other encodings are kept as they are.
    nonisolated static func prepare(picture data: Data, type: String) -> PreparedPicture {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return PreparedPicture(data: data, type: type, width: 0, height: 0, thumbnail: nil)
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 144]
        let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        guard type == UTType.tiff.identifier, CGImageSourceGetCount(source) > 0 else {
            return PreparedPicture(data: data, type: type, width: width, height: height, thumbnail: thumbnail)
        }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
            return PreparedPicture(data: data, type: type, width: width, height: height, thumbnail: thumbnail)
        }
        // From the source, not a bare image, so the resolution (a Retina picture's 144 dpi), colour profile and
        // orientation go into the PNG and the picture pastes at its original size.
        CGImageDestinationAddImageFromSource(destination, source, 0, nil)
        guard CGImageDestinationFinalize(destination) else {
            return PreparedPicture(data: data, type: type, width: width, height: height, thumbnail: thumbnail)
        }
        return PreparedPicture(data: png as Data, type: UTType.png.identifier, width: width, height: height, thumbnail: thumbnail)
    }
}
