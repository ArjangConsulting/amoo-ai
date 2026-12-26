@testable import AmooTools
import XCTest

final class HostLoadHintTests: XCTestCase {
    func testAnOverloadedHostIsNamed() {
        XCTAssertTrue(DriverToolExecutor.hostLoadHint(load: 500, cores: 16).contains("500 on 16 cores"))
        XCTAssertEqual(DriverToolExecutor.hostLoadHint(load: 32, cores: 16), "")
        XCTAssertEqual(DriverToolExecutor.hostLoadHint(load: nil, cores: 16), "")
    }
}
