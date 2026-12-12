import AppKit

setvbuf(stdout, nil, _IOLBF, 0)

MainActor.assumeIsolated {
    let app = NSApplication.shared
    // Before the app reads its settings or opens its files: what a copy called Crowsnest left behind comes first.
    CarryOver.run()
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
