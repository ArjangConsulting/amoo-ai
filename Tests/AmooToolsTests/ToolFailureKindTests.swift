import AmooCore
@testable import AmooTools
import Foundation
import XCTest

final class ToolFailureKindTests: XCTestCase {
    func testCapabilitiesListEveryKindOnce() throws {
        let listed = try XCTUnwrap(
            CapabilityDiscovery.query(platform: .ios).objectValue?["failure_kinds"]?.arrayValue
        ).compactMap(\.stringValue)
        let kinds = ToolFailureKind.allCases.map(\.rawValue) + PostureChangeFailure.Kind.allCases.map(\.rawValue)
        XCTAssertEqual(Set(listed), Set(kinds))
        XCTAssertEqual(listed, Set(listed).sorted())
        XCTAssertNil(try CapabilityDiscovery.query(tool: "tap").objectValue?["failure_kinds"])
    }

    /// The list is complete only while no source writes a `failure_kind` some other way.
    func testEveryFailureKindIsWrittenFromTheEnumerations() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        let write = try NSRegularExpression(pattern: #""failure_kind"(\]\s*=(?!=)|\s*:)"#)
        var writes = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in write.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                let start = try XCTUnwrap(Range(match.range, in: source)).upperBound
                let value = source[start...].prefix(80)
                // A tool's result schema describes the key instead of writing a value.
                if value.hasPrefix(" .init(") { continue }
                writes += 1
                XCTAssertTrue(value.contains("ailureKind("), "\(file.lastPathComponent):\(value)")
            }
        }
        XCTAssertGreaterThan(writes, 20)
    }
}
