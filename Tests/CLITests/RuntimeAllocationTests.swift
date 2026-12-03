@testable import CLI
import Foundation
import XCTest

/// Two `env up` started together each checked what was free and took it a moment later, so both took
/// the same port, or the same emulator a just-booted AVD came up as.
final class RuntimeAllocationTests: XCTestCase {
    func testRuntimesReservingAtOnceGetDistinctRecordedPorts() async throws {
        let store = try DeviceRuntimeStore(directory: makeScratchDirectory().url)
        let first = try store.start(platform: .ios, deviceID: "SIM-A", owner: "a")
        let second = try store.start(platform: .ios, deviceID: "SIM-B", owner: "b")
        async let reservedA = reservingCompanionPort(EnvUpOptions(platform: .ios), runtime: first, store: store)
        async let reservedB = reservingCompanionPort(EnvUpOptions(platform: .ios), runtime: second, store: store)
        let (a, b) = try await (reservedA, reservedB)

        let ports = try [XCTUnwrap(a.port), XCTUnwrap(b.port)]
        XCTAssertNotEqual(ports[0], ports[1])
        XCTAssertEqual(store.runtime(id: first.id)?.port, ports[0], "recorded, so a later env up skips it")
        XCTAssertEqual(store.runtime(id: second.id)?.port, ports[1])
    }

    func testAnExplicitPortIsKeptWithoutTheLock() async throws {
        let store = try DeviceRuntimeStore(directory: makeScratchDirectory().url)
        let runtime = try store.start(platform: .ios, deviceID: "SIM-A", owner: "a")
        let held = try await RuntimeAllocationLock.acquire("port", in: store.directory)
        defer { held.release() }

        let reserved = try await reservingCompanionPort(
            EnvUpOptions(platform: .ios, port: 22150), runtime: runtime, store: store
        )

        XCTAssertEqual(reserved.port, 22150)
    }

    func testASecondCallerWaitsForTheLockAndTimesOut() async throws {
        let directory = try makeScratchDirectory().url
        let held = try await RuntimeAllocationLock.acquire("android-device", in: directory)
        do {
            _ = try await RuntimeAllocationLock.acquire("android-device", in: directory, timeout: .milliseconds(300))
            XCTFail("took a lock another caller holds")
        } catch {
            XCTAssertTrue("\(error)".contains("Timed out"), "\(error)")
        }
        held.release()
        let next = try await RuntimeAllocationLock.acquire("android-device", in: directory, timeout: .seconds(2))
        next.release()
    }
}
