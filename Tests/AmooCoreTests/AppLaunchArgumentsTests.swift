import AmooCore
import XCTest

final class AppLaunchArgumentsTests: XCTestCase {
    func testCommasSeparateUnlessThereIsOneArgumentPerLine() {
        XCTAssertEqual(AppLaunchArguments.parse("-uitest,fast"), ["-uitest", "fast"])
        XCTAssertEqual(AppLaunchArguments.parse("-AppleLanguages\n(en,fr)"), ["-AppleLanguages", "(en,fr)"])
        XCTAssertEqual(AppLaunchArguments.parse(nil), [])
        for arguments in [["-a", "-b"], ["(en,fr)"], ["-list", "1,2"]] {
            XCTAssertEqual(AppLaunchArguments.parse(AppLaunchArguments.joined(arguments)), arguments)
        }
    }
}
