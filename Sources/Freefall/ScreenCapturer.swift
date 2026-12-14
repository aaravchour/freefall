import AppKit
import FreefallCore
import ScreenCaptureKit

struct Screenshot {
    let base64: String
    let geometry: ScreenGeometry
}

/// Captures the main display with ScreenCaptureKit, leaving Freefall's own
/// windows (overlay, status pill) out of the picture.
@MainActor
final class ScreenCapturer {
    private var cachedContent: SCShareableContent?
    private var cachedAt = Date.distantPast

    private func shareableContent() async throws -> SCShareableContent {
        if let cachedContent, Date().timeIntervalSince(cachedAt) < 5 { return cachedContent }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        cachedContent = content
        cachedAt = Date()
        return content
    }

    /// Full-display screenshot, scaled to fit the model's image limits.
    func capture() async throws -> Screenshot {
        let (filter, display) = try await filterForMainDisplay()
        let pointSize = CGSize(width: display.width, height: display.height)
        let shotSize = ScreenGeometry.fit(pointSize)
        let config = SCStreamConfiguration()
        config.width = Int(shotSize.width)
        config.height = Int(shotSize.height)
        config.showsCursor = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let geometry = ScreenGeometry(pointSize: pointSize, shotSize: CGSize(width: image.width, height: image.height),
                                      origin: display.frame.origin)
        return Screenshot(base64: try Self.jpegBase64(image), geometry: geometry)
    }

    /// A region of the screen (in global points) at higher detail, for the zoom action.
    func capture(region: CGRect) async throws -> String {
        let (filter, display) = try await filterForMainDisplay()
        let local = region.offsetBy(dx: -display.frame.origin.x, dy: -display.frame.origin.y)
            .intersection(CGRect(x: 0, y: 0, width: display.width, height: display.height))
        guard local.width >= 1, local.height >= 1 else { throw ActionError("The zoom region is outside the screen.") }
        // Use the display's native (Retina) pixels for the region, then fit to the limits.
        let native = CGSize(width: local.width * 2, height: local.height * 2)
        let size = ScreenGeometry.fit(native)
        let config = SCStreamConfiguration()
        config.sourceRect = local
        config.width = max(1, Int(size.width))
        config.height = max(1, Int(size.height))
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return try Self.jpegBase64(image)
    }

    private func filterForMainDisplay() async throws -> (SCContentFilter, SCDisplay) {
        let content = try await shareableContent()
        let mainID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
            throw ActionError("No display available to capture.")
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == pid }
        return (SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: []), display)
    }

    private static func jpegBase64(_ image: CGImage) throws -> String {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else {
            throw ActionError("Couldn't encode the screenshot.")
        }
        return data.base64EncodedString()
    }
}

struct ActionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
