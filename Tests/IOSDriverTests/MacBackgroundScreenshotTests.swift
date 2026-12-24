#if os(macOS)
import AmooCore
import AppKit
@testable import IOSDriver
import XCTest

/// How captured windows are laid out and encoded. Nothing here captures the real screen.
final class MacBackgroundScreenshotTests: XCTestCase {
    private let display = CGRect(x: 1000, y: 500, width: 200, height: 100)

    func testAnAppThatIsNotRunningCannotBeCaptured() async {
        do {
            _ = try await FakeMacApp().input.screenshot(
                appID: "com.example.other",
                options: ScreenshotRequestOptions()
            )
            XCTFail("There is no app to capture")
        } catch {
            XCTAssertTrue(String(describing: error).contains("com.example.other is not running"), "\(error)")
        }
    }

    /// A window keeps its place on the display, so frames and tap points stay true on the image.
    func testAWindowIsDrawnWhereItIsOnItsDisplay() throws {
        let window = CGRect(x: 1020, y: 510, width: 50, height: 30)
        let canvas = try SystemMacBackgroundInput.canvas(for: display.size, scale: 2)
        canvas.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        canvas.fill(SystemMacBackgroundInput.placement(of: window, on: display, scale: 2))

        let shot = try encode(canvas, ScreenshotRequestOptions(format: .png))

        let image = try XCTUnwrap(NSBitmapImageRep(data: Data(shot.bytes)))
        XCTAssertEqual([image.pixelsWide, image.pixelsHigh], [400, 200])
        // The window's corners in pixels from the top left: (40, 20) to (140, 80).
        XCTAssertTrue(isRed(image, 41, 21))
        XCTAssertTrue(isRed(image, 138, 78))
        XCTAssertFalse(isRed(image, 38, 21))
        XCTAssertFalse(isRed(image, 41, 18))
        XCTAssertFalse(isRed(image, 142, 78))
        XCTAssertFalse(isRed(image, 138, 82))
    }

    /// Around the windows the canvas is dark grey, so it is not mistaken for a blank capture.
    func testTheBackdropIsGreyNotBlack() throws {
        let canvas = try SystemMacBackgroundInput.canvas(for: display.size, scale: 1)

        let shot = try encode(canvas, ScreenshotRequestOptions(format: .png), scale: 1)

        let image = try XCTUnwrap(NSBitmapImageRep(data: Data(shot.bytes)))
        let color = try XCTUnwrap(image.colorAt(x: 5, y: 5))
        XCTAssertEqual(color.redComponent, SystemMacBackgroundInput.backdropGrey, accuracy: 0.02)
        XCTAssertEqual(color.alphaComponent, 1)
    }

    /// The image may be scaled down; the geometry it reports stays the display's own.
    func testScalingChangesTheImageAndNotTheReportedGeometry() throws {
        let canvas = try SystemMacBackgroundInput.canvas(for: display.size, scale: 2)
        // swiftlint:disable:next large_tuple
        let cases: [(ScreenshotRequestOptions, [Int], Double?)] = [
            (ScreenshotRequestOptions(format: .png), [400, 200], nil),
            (ScreenshotRequestOptions(format: .png, scale: 0.25), [100, 50], 0.25),
            (ScreenshotRequestOptions(format: .png, scale: 1), [400, 200], nil),
            (ScreenshotRequestOptions(format: .jpeg, pointResolution: true, quality: 0.5), [200, 100], 0.5)
        ]
        for (options, size, applied) in cases {
            let shot = try encode(canvas, options)

            let image = try XCTUnwrap(NSBitmapImageRep(data: Data(shot.bytes)))
            XCTAssertEqual([image.pixelsWide, image.pixelsHigh], size)
            XCTAssertEqual(shot.appliedScale, applied)
            XCTAssertEqual(shot.format, options.format)
            XCTAssertEqual(shot.bytes.starts(with: [0xFF, 0xD8]), options.format == .jpeg)
            XCTAssertEqual(shot.density, 2)
            XCTAssertEqual(
                shot.geometry,
                ScreenSize(widthPoints: 200, heightPoints: 100, widthPixels: 400, heightPixels: 200, scale: 2)
            )
        }
    }

    private func encode(
        _ canvas: CGContext,
        _ options: ScreenshotRequestOptions,
        scale: Double = 2
    ) throws -> ScreenshotData {
        try SystemMacBackgroundInput.encode(
            XCTUnwrap(canvas.makeImage()),
            display: display.size,
            nativeScale: scale,
            options: options
        )
    }

    private func isRed(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) -> Bool {
        guard let color = image.colorAt(x: x, y: y) else { return false }
        return color.redComponent > 0.9 && color.greenComponent < 0.2
    }
}
#endif
