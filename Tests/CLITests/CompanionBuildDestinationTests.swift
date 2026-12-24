@testable import CLI
import XCTest

final class CompanionBuildDestinationTests: XCTestCase {
    func testOnlyAnUnnamedSimulatorBuildsForAny() {
        for unnamed in ["", "booted"] {
            XCTAssertTrue(CompanionManager.buildsForAnySimulator(CompanionConfig(deviceUDID: unnamed)))
        }
        XCTAssertFalse(CompanionManager.buildsForAnySimulator(CompanionConfig(deviceUDID: "SIM-1")))
        XCTAssertFalse(CompanionManager.buildsForAnySimulator(
            CompanionConfig(deviceUDID: "booted", isPhysicalDevice: true)
        ))
    }
}
