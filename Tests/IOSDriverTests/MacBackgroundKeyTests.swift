#if os(macOS)
import AmooCore
import ApplicationServices
@testable import IOSDriver
import XCTest

/// The rules that keep background input from doing a step twice or leaving old text behind.
final class MacBackgroundKeyTests: XCTestCase {
    /// Only a press that surely never reached the app may be clicked again in the foreground.
    func testOnlyAnUndeliveredPressFallsBackToTheForeground() throws {
        XCTAssertEqual(
            try SystemMacBackgroundInput.pressFailed(.actionUnsupported, role: "AXButton", appID: "com.example.notes"),
            .needsForeground(reason: "pressing AXButton failed (AXError -25206)")
        )
        for status in [AXError.cannotComplete, .failure] {
            XCTAssertThrowsError(
                try SystemMacBackgroundInput.pressFailed(status, role: "AXButton", appID: "com.example.notes")
            ) { error in
                XCTAssertTrue(String(describing: error).contains("not repeated in the foreground"), "\(error)")
            }
        }
    }
}
#endif
