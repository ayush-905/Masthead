import AppKit
import SwiftUI

/// A dot (or a symbol) that fades in and out for as long as it is on screen, at no cost to the app.
///
/// The fade is a Core Animation animation on the mark's own layer, which the window server plays by itself. The
/// same pulse written as a SwiftUI animation that repeats forever makes SwiftUI lay out and redraw the whole notch
/// on the main thread at every screen refresh: measured, a quarter of a processor core for as long as any agent
/// was working, and half a core with the notch open. Anything in the notch that moves without end belongs here.
struct PulsingMark: NSViewRepresentable {
    var color: Color
    /// The SF Symbol to draw; nil draws a filled circle.
    var symbol: String?
    var symbolPointSize: CGFloat = 11

    func makeNSView(context: Context) -> PulsingMarkView {
        PulsingMarkView()
    }

    func updateNSView(_ view: PulsingMarkView, context: Context) {
        view.show(color: NSColor(color), symbol: symbol, pointSize: symbolPointSize)
    }
}

final class PulsingMarkView: NSView {
    static let low: Float = 0.35
    static let seconds: CFTimeInterval = 0.9
    private static let key = "pulse"

    private let mark = CALayer()
    private var symbol: String?
    private var pointSize: CGFloat = 11

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(mark)
    }

    required init?(coder: NSCoder) {
        nil
    }

    /// Clicks belong to the row the mark sits in.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func show(color: NSColor, symbol: String?, pointSize: CGFloat) {
        let symbolChanged = symbol != self.symbol || pointSize != self.pointSize
        self.symbol = symbol
        self.pointSize = pointSize
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mark.backgroundColor = color.cgColor
        CATransaction.commit()
        if symbolChanged { needsLayout = true }
        // SwiftUI calls this at every update of the views around the mark, so a pulse lost along the way (the
        // panel taken off screen and put back, say) starts again by itself.
        pulse()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mark.frame = bounds
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)) {
            // The symbol cuts its shape out of the coloured layer.
            let scale = window?.backingScaleFactor ?? 2
            let shape = CALayer()
            shape.contentsScale = scale
            shape.contents = image.layerContents(forContentsScale: scale)
            shape.contentsGravity = .resizeAspect
            shape.frame = bounds
            mark.cornerRadius = 0
            mark.mask = shape
        } else {
            mark.mask = nil
            mark.cornerRadius = min(bounds.width, bounds.height) / 2
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pulse()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        pulse()
    }

    private func pulse() {
        guard window != nil, mark.animation(forKey: Self.key) == nil else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = Self.low
        fade.duration = Self.seconds
        fade.autoreverses = true
        fade.repeatCount = .infinity
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        fade.isRemovedOnCompletion = false
        mark.add(fade, forKey: Self.key)
    }
}
