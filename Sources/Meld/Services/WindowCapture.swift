import Accelerate
import AppKit
import ScreenCaptureKit

/// Reads single windows by verified owner and number. Never a whole display,
/// a title or audio. Images stay in memory and belong to the caller.
enum WindowCapture {
    struct Target: Sendable {
        let id: String
        let pid: pid_t
        let number: CGWindowID
    }

    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    // macOS shows its recording indicator even for one still image, so only
    // capture on a user action.

    /// At most `longest` points on either side. Delivers each window as soon
    /// as it is ready.
    static func thumbnails(of targets: [Target], longest: CGFloat) -> AsyncStream<(id: String, image: CGImage)> {
        AsyncStream { stream in
            let task = Task.detached(priority: .userInitiated) {
                defer { stream.finish() }
                guard let (_, windows) = await find(targets) else { return }
                await withTaskGroup(of: Void.self) { group in
                    for (id, window) in windows {
                        let filter = SCContentFilter(desktopIndependentWindow: window)
                        let size = filter.contentRect.size
                        guard size.width > 0, size.height > 0 else { continue }
                        let scale = min(1, longest / max(size.width, size.height))
                        let configuration = still(CGSize(width: size.width * scale, height: size.height * scale))
                        configuration.ignoreShadowsSingleWindow = true
                        group.addTask {
                            guard !Task.isCancelled, let image = try? await SCScreenshotManager
                                .captureImage(contentFilter: filter, configuration: configuration) else { return }
                            stream.yield((id, image))
                        }
                    }
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    /// Full size, for standing in for the windows themselves. They are next to
    /// each other on one display, so a single still has them all. Separate
    /// ones would have to wait for each other.
    static func pictures(of targets: [Target]) async -> [String: WindowPicture] {
        guard let (displays, windows) = await find(targets) else { return [:] }
        let area = windows.values.map(\.frame).reduce(CGRect.null) { $0.union($1) }.integral
        guard !area.isEmpty, let display = displays.first(where: { $0.frame.contains(CGPoint(x: area.midX, y: area.midY)) }) else { return [:] }
        let filter = SCContentFilter(display: display, including: Array(windows.values))
        let scale = CGFloat(filter.pointPixelScale)
        let configuration = still(CGSize(width: area.width * scale, height: area.height * scale))
        configuration.sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        configuration.ignoreShadowsDisplay = true
        guard !Task.isCancelled, let image = try? await SCScreenshotManager
            .captureImage(contentFilter: filter, configuration: configuration) else { return [:] }
        return await withTaskGroup(of: (String, WindowPicture?).self) { group in
            for (id, window) in windows {
                let part = window.frame.offsetBy(dx: -area.minX, dy: -area.minY).applying(CGAffineTransform(scaleX: scale, y: scale))
                group.addTask { (id, image.cropping(to: part).flatMap { WindowPicture($0, scale: scale) }) }
            }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
    }

    private static func find(_ targets: [Target]) async -> ([SCDisplay], [String: SCWindow])? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return nil }
        return (content.displays, targets.reduce(into: [:]) { found, target in
            found[target.id] = content.windows.first {
                $0.windowID == target.number && $0.owningApplication?.processID == target.pid
            }
        })
    }

    private static func still(_ size: CGSize) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = max(2, Int(size.width))
        configuration.height = max(2, Int(size.height))
        configuration.showsCursor = false
        configuration.shouldBeOpaque = false
        configuration.backgroundColor = .clear
        configuration.capturesAudio = false
        return configuration
    }
}

/// What a window looked like when the pointer went down.
struct WindowPicture: @unchecked Sendable {
    let sharp: CGImage
    /// Out of focus and without its rounded corners. It can be stretched to
    /// any size without distorting anything legible.
    let soft: CGImage
    /// Corner radius in points.
    let radius: CGFloat

    init?(_ image: CGImage, scale: CGFloat) {
        let edge = Self.cornerRadius(of: image)
        guard let soft = Self.soften(image, inset: edge * 0.3) else { return nil }
        sharp = image
        radius = edge / max(1, scale)
        self.soft = soft
    }

    /// Corners differ between apps. How much of one is missing tells its
    /// radius to less than a pixel.
    static func cornerRadius(of image: CGImage) -> CGFloat {
        let side = min(96, image.width / 2, image.height / 2)
        guard side > 0, let corner = image.cropping(to: CGRect(x: 0, y: 0, width: side, height: side)) else { return 0 }
        var alpha = [UInt8](repeating: 0, count: side * side)
        let drawn = alpha.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            context.draw(corner, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return 0 }
        let missing = stride(from: 0, to: alpha.count, by: side).reduce(0.0) { sum, start in
            // The window itself can be translucent, a terminal for example.
            let row = alpha[start..<start + side], full = Double(alpha[start + side - 1])
            return full == 0 ? sum : row.reduce(sum) { $0 + max(0, 1 - Double($1) / full) }
        }
        // The share of its square that the corner of a macOS window leaves out.
        return (missing / 0.232).squareRoot()
    }

    /// Blur once at a low resolution. A live filter would be recomputed over
    /// the whole pane for every frame of a drag.
    private static func soften(_ image: CGImage, inset: CGFloat) -> CGImage? {
        let factor = 256 / CGFloat(max(image.width, image.height))
        let width = max(16, Int(CGFloat(image.width) * factor)), height = max(16, Int(CGFloat(image.height) * factor))
        let space = CGColorSpace(name: CGColorSpace.sRGB)!, info = CGImageAlphaInfo.premultipliedFirst.rawValue
        var pixels = [UInt8](repeating: 0, count: width * height * 4), blurred = pixels
        return pixels.withUnsafeMutableBytes { source in
            blurred.withUnsafeMutableBytes { target in
                guard let context = CGContext(data: source.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: space, bitmapInfo: info) else { return nil }
                let bounds = CGRect(x: 0, y: 0, width: width, height: height)
                context.interpolationQuality = .high
                // Fill the transparent corners with colours found next to them.
                context.draw(image, in: bounds.insetBy(dx: -CGFloat(width) * 0.12, dy: -CGFloat(height) * 0.12))
                context.draw(image, in: bounds.insetBy(dx: -inset * factor, dy: -inset * factor))
                var a = vImage_Buffer(data: source.baseAddress, height: vImagePixelCount(height),
                                      width: vImagePixelCount(width), rowBytes: width * 4)
                var b = vImage_Buffer(data: target.baseAddress, height: vImagePixelCount(height),
                                      width: vImagePixelCount(width), rowBytes: width * 4)
                let edge = vImage_Flags(kvImageEdgeExtend)
                // The final pass writes back into the buffer behind the context.
                for (kernel, forward) in [(UInt32(13), true), (13, false)] {
                    let error = forward
                        ? vImageTentConvolve_ARGB8888(&a, &b, nil, 0, 0, kernel, kernel, nil, edge)
                        : vImageTentConvolve_ARGB8888(&b, &a, nil, 0, 0, kernel, kernel, nil, edge)
                    guard error == kvImageNoError else { return nil }
                }
                return context.makeImage()
            }
        }
    }
}
