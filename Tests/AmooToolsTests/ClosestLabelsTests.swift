@testable import AmooTools
import XCTest

final class ClosestLabelsTests: XCTestCase {
    func testOffersTheLabelsMostLikeTheOneAskedFor() {
        let labels = ["Sign In", "Sign in with email", "Settings", "Sign In", ""]
        XCTAssertEqual(
            DriverToolExecutor.closestLabels(to: "Sing In", among: labels),
            ["Sign In"]
        )
        XCTAssertEqual(DriverToolExecutor.closestLabels(to: "Sign in", among: labels).first, "Sign In")
        XCTAssertEqual(DriverToolExecutor.closestLabels(to: "Checkout", among: labels), [])
    }
}
