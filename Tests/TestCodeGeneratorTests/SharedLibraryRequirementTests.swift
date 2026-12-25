import AmooCore
import Foundation
import StudioProtocol
@testable import TestCodeGenerator
import TestCommons
import XCTest

final class SharedLibraryRequirementTests: XCTestCase {
    private var scratch: TemporaryDirectory!

    override func setUpWithError() throws {
        scratch = try TemporaryDirectory()
        try FileManager.default.createDirectory(
            at: scratch.url.appending(path: ".git"), withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try scratch.remove()
    }

    private func resolve(_ version: String, at path: String = "Package.resolved") throws {
        let file = scratch.url.appending(path: path)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let pin = #"{"identity":"swifttestcommons","state":{"version":"\#(version)"}}"#
        try #"{"pins":[\#(pin)],"version":3}"#.write(to: file, atomically: true, encoding: .utf8)
    }

    private func check(shared: Bool = true, platform: Platform = .ios, from path: String = "") throws {
        try SharedLibraryRequirement.check(
            StudioTestContext(useTestCommons: shared), platform: platform, from: scratch.url.appending(path: path)
        )
    }

    func testAnOldReleaseInAnXcodeProjectIsRefused() throws {
        try resolve("0.7.0", at: "App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        XCTAssertThrowsError(try check()) { error in
            XCTAssertTrue("\(error)".contains("resolves 0.7.0"), "\(error)")
        }
        XCTAssertThrowsError(try check(from: "UITests/Support"))
        XCTAssertNoThrow(try check(shared: false))
        XCTAssertNoThrow(try check(platform: .android))
    }

    func testARecentReleaseOrNoResolvedFilePasses() throws {
        XCTAssertNoThrow(try check())
        try resolve("0.11.0")
        XCTAssertNoThrow(try check())
    }

    /// Two projects side by side: which one the test belongs to is unknown.
    func testOneRecentPinAmongSeveralPasses() throws {
        try resolve("0.7.0", at: "Old.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        try resolve("0.12.1")
        XCTAssertNoThrow(try check())
    }
}
