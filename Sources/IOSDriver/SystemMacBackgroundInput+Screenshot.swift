#if os(macOS)
import AmooCore
import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

extension SystemMacBackgroundInput {
    /// What fills the display around the app's windows: a dark grey, not black, so a small window
    /// on a large display is not mistaken for a blank capture.
    static let backdropGrey: CGFloat = 0.16

    /// Captures each of the app's on-screen windows alone and draws them, back to front, where
    /// they are on the app's display.
    ///
    /// A display capture limited to the app's windows would be one call, but it draws them from the
    /// display's top-left corner instead of where they are, so each window is captured on its own.
    public func screenshot(appID: String, options: ScreenshotRequestOptions) async throws -> ScreenshotData {
        guard let app = findApp(appID) else {
            throw AmooError.commandFailed(command: "screenshot \(appID)", output: "\(appID) is not running.")
        }
        let display = MacDisplays.hostDisplay(pid: app.pid)
        let nativeScale = MacDisplays.scale(of: display.id)
        let windows = MacDisplays.windows(pid: app.pid).filter { $0.frame.intersects(display.bounds) }
        Self.logger.debug(
            "Capturing app windows",
            context: "feature=macos-background action=screenshot app=\(appID) windows=\(windows.count)"
        )
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            Self.logger.error(
                "Listing windows failed",
                error: error,
                context: "feature=macos-background action=screenshot app=\(appID)"
            )
            throw AmooError.commandFailed(command: "screenshot \(appID)", output: error.localizedDescription)
        }
        let byNumber = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        let shareable = windows.reversed().compactMap { window in byNumber[window.number].map { (window, $0) } }
        guard !shareable.isEmpty else {
            throw AmooError.commandFailed(
                command: "screenshot \(appID)",
                output: "\(appID) has no window on screen on its display."
            )
        }
        let canvas = try Self.canvas(for: display.bounds.size, scale: nativeScale)
        for (window, shareable) in shareable {
            let image = try await Self.capture(shareable, scale: nativeScale, appID: appID)
            canvas.draw(image, in: Self.placement(of: window.frame, on: display.bounds, scale: nativeScale))
        }
        guard let composed = canvas.makeImage() else {
            throw AmooError.commandFailed(
                command: "screenshot \(appID)",
                output: "The app's windows could not be composed."
            )
        }
        return try Self.encode(composed, display: display.bounds.size, nativeScale: nativeScale, options: options)
    }

    /// Where a window at `frame` is drawn on the canvas of `display`, in pixels. Both are in global
    /// points, measured down from the top; the canvas measures up from the bottom.
    static func placement(of frame: CGRect, on display: CGRect, scale: Double) -> CGRect {
        CGRect(
            x: (frame.minX - display.minX) * scale,
            y: (display.maxY - frame.maxY) * scale,
            width: frame.width * scale,
            height: frame.height * scale
        )
    }

    static func canvas(for size: CGSize, scale: Double) throws -> CGContext {
        guard let context = CGContext(
            data: nil,
            width: Int((size.width * scale).rounded()),
            height: Int((size.height * scale).rounded()),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw AmooError.commandFailed(command: "screenshot", output: "Could not allocate the screenshot canvas.")
        }
        context.setFillColor(red: backdropGrey, green: backdropGrey, blue: backdropGrey, alpha: 1)
        context.fill(CGRect(origin: .zero, size: CGSize(width: context.width, height: context.height)))
        return context
    }

    private static func capture(_ window: SCWindow, scale: Double, appID: String) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        configuration.width = Int((window.frame.width * scale).rounded())
        configuration.height = Int((window.frame.height * scale).rounded())
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        do {
            return try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: window),
                configuration: configuration
            )
        } catch {
            logger.error(
                "Window capture failed",
                error: error,
                context: "feature=macos-background action=screenshot app=\(appID) window=\(window.windowID)"
            )
            throw AmooError.commandFailed(command: "screenshot \(appID)", output: error.localizedDescription)
        }
    }

    /// Scales and encodes `image` as the companion would have, reporting the same geometry.
    static func encode(
        _ image: CGImage,
        display: CGSize,
        nativeScale: Double,
        options: ScreenshotRequestOptions
    ) throws -> ScreenshotData {
        let requested = options.pointResolution ? 1 / nativeScale : options.scale
        let applied = requested.flatMap { $0 > 0 && $0 < 1 ? $0 : nil }
        let output = try applied.map { try resize(image, by: $0) } ?? image
        let data = NSMutableData()
        let type = options.format == .jpeg ? UTType.jpeg : UTType.png
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw AmooError.commandFailed(command: "screenshot", output: "Could not encode the screenshot.")
        }
        var properties: [CFString: Any] = [:]
        if options.format == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = options.quality ?? 0.8
        }
        CGImageDestinationAddImage(destination, output, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw AmooError.commandFailed(command: "screenshot", output: "Could not encode the screenshot.")
        }
        return ScreenshotData(
            bytes: [UInt8](data as Data),
            format: options.format,
            appliedScale: applied,
            density: nativeScale,
            geometry: ScreenSize(
                widthPoints: display.width,
                heightPoints: display.height,
                widthPixels: display.width * nativeScale,
                heightPixels: display.height * nativeScale,
                scale: nativeScale
            )
        )
    }

    private static func resize(_ image: CGImage, by fraction: Double) throws -> CGImage {
        let width = max(Int((Double(image.width) * fraction).rounded()), 1)
        let height = max(Int((Double(image.height) * fraction).rounded()), 1)
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw AmooError.commandFailed(command: "screenshot", output: "Could not scale the screenshot.")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else {
            throw AmooError.commandFailed(command: "screenshot", output: "Could not scale the screenshot.")
        }
        return scaled
    }
}
#endif
