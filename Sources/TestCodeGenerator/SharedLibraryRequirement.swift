import AmooCore
import Foundation
import StudioProtocol

/// Refuses a test that uses SwiftTestCommons when the project resolves a release too old to compile it.
enum SharedLibraryRequirement {
    static let minimum = [0, 11, 0]

    private struct Resolved: Decodable {
        let pins: [ResolvedPin]
    }

    private struct ResolvedPin: Decodable {
        let identity: String
        let state: ResolvedState
    }

    private struct ResolvedState: Decodable {
        let version: String?
    }

    /// Reads the `Package.resolved` files of the nearest directory, from `start` up to the repository
    /// root, that has any. Nothing is refused unless every pinned version there is too old.
    static func check(_ context: StudioTestContext, platform: Platform, from start: URL) throws {
        guard platform != .android, context.useTestCommons else { return }
        var directory = start.standardizedFileURL
        while true {
            let found = resolvedFiles(in: directory)
            if !found.isEmpty {
                let pins = found.compactMap { file in pinnedVersion(in: file).map { (file: file, version: $0) } }
                if let old = pins.first, pins.allSatisfy({ isOlder($0.version) }) {
                    throw RepositoryTestProfile.ProfileError(
                        "useTestCommons needs SwiftTestCommons \(minimum.map(String.init).joined(separator: "."))"
                            + " or later, but \(old.file.path) resolves \(old.version). Upgrade the package, or"
                            + " turn useTestCommons off and remove SwiftTestCommonsXCUI from imports."
                    )
                }
                return
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path || RepositoryTestProfile.isRepositoryBoundary(directory) {
                return
            }
            directory = parent
        }
    }

    private static func resolvedFiles(in directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let candidates = names.sorted().compactMap { name -> String? in
            if name == "Package.resolved" {
                return name
            }
            if name.hasSuffix(".xcodeproj") {
                return "\(name)/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
            }
            return name.hasSuffix(".xcworkspace") ? "\(name)/xcshareddata/swiftpm/Package.resolved" : nil
        }
        return candidates.map { directory.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func pinnedVersion(in file: URL) -> String? {
        guard let data = try? Data(contentsOf: file),
              let resolved = try? JSONDecoder().decode(Resolved.self, from: data) else { return nil }
        // The identity is the repository's name in lower case, or a registry's hyphenated form of it.
        return resolved.pins.first { $0.identity.replacingOccurrences(of: "-", with: "") == "swifttestcommons" }?
            .state.version
    }

    private static func isOlder(_ version: String) -> Bool {
        let parts = version.prefix { $0 != "-" && $0 != "+" }.split(separator: ".").compactMap { Int($0) }
        return parts.count == minimum.count && parts.lexicographicallyPrecedes(minimum)
    }
}
