import AppKit

/// Saves pictures of Masthead's own windows. An app may capture its own windows without Screen Recording permission.
enum Capture {
    /// The window as it is on screen, optionally cropped to a rectangle in screen coordinates.
    static func window(_ window: NSWindow, crop: NSRect? = nil) -> NSImage? {
        guard let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber), [.boundsIgnoreFraming, .bestResolution]),
              image.width > 1 else { return nil }
        let frame = window.frame
        guard let crop else { return NSImage(cgImage: image, size: frame.size) }
        // Screen points (origin bottom left) to image pixels (origin top left).
        let scale = CGFloat(image.width) / frame.width
        let pixels = CGRect(x: (crop.minX - frame.minX) * scale, y: (frame.maxY - crop.maxY) * scale,
                            width: crop.width * scale, height: crop.height * scale).integral
        guard let cropped = image.cropping(to: pixels) else { return nil }
        return NSImage(cgImage: cropped, size: crop.size)
    }

    static func writePNG(_ image: NSImage, to path: String) -> Bool {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }
}
