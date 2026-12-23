import AmooCore
import Foundation
@testable import IOSDriver
import ProcessRunner
import TestCommons
import XCTest

/// Copying a file out of an app on a physical device, through `devicectl device copy from`.
final class PhysicalDeviceAppFileTests: XCTestCase {
    func testCopiesTheNamedFileFromTheAppsDataContainer() async throws {
        let devicectl = MockDeviceCtlRunner()
        let request = try request()
        await devicectl.setCommandAnswer { arguments in
            XCTAssertEqual(arguments, [
                "device", "copy", "from", "--device", "phone",
                "--domain-type", "appDataContainer", "--domain-identifier", "com.example.app",
                "--source", "Documents/session.har", "--destination", request.destination.path
            ])
            try Data("12345".utf8).write(to: request.destination)
            return ProcessResult(exitCode: 0, stdout: "", stderr: "")
        }
        let driver = IOSDriver.physicalDevice(
            companion: MockCompanionClient(),
            devicectl: devicectl,
            deviceID: "phone"
        )

        let file = try await driver.pullAppFile(request)

        XCTAssertEqual(file.bytes, 5)
        XCTAssertEqual(file.localPath, request.destination.path)
        XCTAssertEqual(file.devicePath, "com.example.app data:Documents/session.har")
    }

    /// devicectl's failure is told apart the same way whether it is returned or thrown.
    func testAFailedCopySaysWhetherTheFileIsMissingOrUnreadable() async throws {
        let answers: [@Sendable ([String]) throws -> ProcessResult] = [
            { _ in ProcessResult(exitCode: 1, stdout: "", stderr: "No such file or directory") },
            { _ in throw ProcessRunnerError.nonZeroExit(command: "devicectl", exitCode: 1, stderr: "Access denied") }
        ]
        var errors: [AppFileError] = []
        for answer in answers {
            let devicectl = MockDeviceCtlRunner()
            await devicectl.setCommandAnswer(answer)
            do {
                _ = try await PhysicalDeviceHostBackend(devicectl: devicectl)
                    .pullAppFile(device: "phone", request: request())
                XCTFail("The copy failed")
            } catch let error as AppFileError {
                errors.append(error)
            }
        }

        XCTAssertEqual(errors.count, 2)
        guard case .notFound("com.example.app data:Documents/session.har") = errors.first, case let .unreadable(
            _,
            reason
        ) = errors.last else {
            return XCTFail("\(errors)")
        }
        XCTAssertTrue(reason.hasSuffix("devicectl said: Access denied"), reason)
    }

    func testExternalStorageIsRefusedBeforeDevicectlRuns() async throws {
        let devicectl = MockDeviceCtlRunner()
        await devicectl.setCommandAnswer { _ in
            XCTFail("Nothing should be copied")
            return ProcessResult(exitCode: 0, stdout: "", stderr: "")
        }
        do {
            _ = try await PhysicalDeviceHostBackend(devicectl: devicectl)
                .pullAppFile(device: "phone", request: request(container: .external))
            XCTFail("iOS apps have no external storage")
        } catch let AmooError.unsupportedCapability(key, _) {
            XCTAssertEqual(key, "app.files.external")
        }
    }

    private func request(container: AppStorageContainer = .data) throws -> AppFileRequest {
        let scratch = try TemporaryDirectory()
        addTeardownBlock { try? scratch.remove() }
        return try AppFileRequest(
            appID: "com.example.app",
            container: container,
            path: "Documents/session.har",
            destination: scratch.url.appending(path: "session.har")
        )
    }
}
