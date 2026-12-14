import CoreGraphics

/// Maps between the pixel space of the screenshot sent to the model and global
/// screen points (top-left origin), which is what CGEvent and the accessibility
/// API use. All scaling happens here and nowhere else.
public struct ScreenGeometry: Equatable, Sendable {
    /// Display size in points.
    public var pointSize: CGSize
    /// Screenshot size in pixels, as sent to the model.
    public var shotSize: CGSize
    /// Display origin in global points.
    public var origin: CGPoint

    public init(pointSize: CGSize, shotSize: CGSize, origin: CGPoint = .zero) {
        self.pointSize = pointSize
        self.shotSize = shotSize
        self.origin = origin
    }

    public var scale: CGFloat {
        pointSize.width > 0 ? shotSize.width / pointSize.width : 1
    }

    /// Model coordinate (screenshot pixels) to global screen points, clamped to the display.
    public func toScreen(_ p: CGPoint) -> CGPoint {
        let x = min(max(p.x, 0), shotSize.width - 1) / scale
        let y = min(max(p.y, 0), shotSize.height - 1) / scale
        return CGPoint(x: origin.x + x, y: origin.y + y)
    }

    /// Model rectangle (screenshot pixels) to global screen points.
    public func toScreen(_ r: CGRect) -> CGRect {
        let a = toScreen(r.origin)
        let b = toScreen(CGPoint(x: r.maxX, y: r.maxY))
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    /// Global screen point to model coordinate.
    public func toShot(_ p: CGPoint) -> CGPoint {
        CGPoint(x: ((p.x - origin.x) * scale).rounded(), y: ((p.y - origin.y) * scale).rounded())
    }

    public func toShot(_ r: CGRect) -> CGRect {
        let a = toShot(r.origin)
        return CGRect(x: a.x, y: a.y, width: (r.width * scale).rounded(), height: (r.height * scale).rounded())
    }

    /// Largest size that keeps the aspect ratio and fits both limits. Smaller
    /// screenshots mean fewer tokens and faster turns; these limits stay well
    /// inside what the API accepts.
    public static func fit(_ size: CGSize, maxLongEdge: CGFloat = 1456, maxPixels: CGFloat = 1_150_000) -> CGSize {
        guard size.width > 0, size.height > 0 else { return size }
        let long = max(size.width, size.height)
        let factor = min(1, maxLongEdge / long, (maxPixels / (size.width * size.height)).squareRoot())
        return CGSize(width: (size.width * factor).rounded(.down), height: (size.height * factor).rounded(.down))
    }
}
