import AppKit
import ApplicationServices

// `Freefall --probe-permissions` prints what macOS reports for this app right
// now and exits. A fresh process is used because a long-running one can keep
// returning an outdated answer after a permission changes.
if CommandLine.arguments.contains("--probe-permissions") {
    print("accessibility=\(AXIsProcessTrusted()) screen=\(CGPreflightScreenCaptureAccess())")
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory) // menu-bar app, no Dock icon
    app.run()
}
