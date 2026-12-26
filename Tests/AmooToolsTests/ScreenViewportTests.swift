import AmooCore
@testable import AmooTools
import XCTest

final class ScreenViewportTests: XCTestCase {
    /// Android's screen size is already in the pixels its element frames use, although its element
    /// geometry reports dp at more than one pixel each.
    func testAScreenReportedInFrameUnitsIsNotScaledByTheDensity() async {
        let driver = MockDriver()
        await driver.setGeometry(ElementGeometry(unit: "dp", framesPerUnit: 2.625))
        await driver.setScreenSize(
            ScreenSize(widthPoints: 1080, heightPoints: 2400, widthPixels: 1080, heightPixels: 2400, scale: 1)
        )
        let viewport = await DriverToolExecutor(driver: driver).screenViewport(driver: driver)
        XCTAssertEqual(viewport, Rect(x: 0, y: 0, width: 1080, height: 2400))
    }
}
