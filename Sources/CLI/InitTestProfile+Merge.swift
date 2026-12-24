import AmooCore
import Foundation
import StudioProtocol

/// Values that describe the discovered base class. They say nothing about another one.
private let harnessKeys: Set<String> = [
    "harnessOwnsApp", "harnessLaunchesApp", "factoryOverride", "waitBindings", "relaunchHelper", "timeoutExpressions"
]

/// Adds what discovery found and the `amoo-context` blocks of `file` lack. Everything a block already says
/// stays, unknown keys included; a value discovery disagrees with is replaced only when the session agrees.
///
/// - Parameters:
///   - platform: limits the update to that platform's block; nil updates every block.
///   - found: the bindings discovered per platform, only for platforms with test sources.
func mergeInitTestProfile(
    _ file: URL,
    platform: Platform?,
    found: [Platform: StudioTestContext],
    session: InitUpdateSession
) throws {
    let source = try InitTextFile(file)
    var text = source.text
    var updates: [(range: Range<String.Index>, json: String)] = []
    var cursor = text.startIndex
    while let start = text.range(of: RepositoryTestProfile.contextFence, range: cursor ..< text.endIndex),
          let end = text.range(of: "```", range: start.upperBound ..< text.endIndex) {
        cursor = end.upperBound
        let range = start.upperBound ..< end.lowerBound
        let json = String(text[range])
        guard let own = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { continue }
        let declared = (own["targetPlatform"] as? String).flatMap(Platform.init(rawValue:))
        if declared == nil, found.count > 1 {
            session.note("amoo.md: left the bindings alone; one block without targetPlatform covers both platforms.")
            continue
        }
        guard let target = declared ?? found.keys.first, platform == nil || platform == target,
              let context = found[target] else { continue }
        let layered = try RepositoryTestProfile.discover(from: file.deletingLastPathComponent(), platform: target)
        var merge = try InitContextMerge(
            own: own,
            effective: layered.map(jsonObject) ?? [:],
            found: jsonObject(context),
            platform: target,
            session: session
        )
        if merge.run() {
            try updates.append((range, contextJSON(merge.own, like: json)))
        }
    }
    guard !updates.isEmpty else { return }
    for update in updates.reversed() {
        text.replaceSubrange(update.range, with: update.json + "\n")
    }
    try session.write(source.restoringLineEndings(text), to: file)
}

private func jsonObject(_ context: StudioTestContext) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(context)) as? [String: Any] ?? [:]
}

/// The layout init writes, escaping `/` only where `original` does.
private func contextJSON(_ object: [String: Any], like original: String) throws -> String {
    var options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys]
    if !original.contains(#"\/"#) {
        options.insert(.withoutEscapingSlashes)
    }
    let data = try JSONSerialization.data(withJSONObject: object, options: options)
    guard let json = String(bytes: data, encoding: .utf8) else {
        throw CocoaError(.fileWriteInapplicableStringEncoding)
    }
    return json
}

private func compactJSON(_ value: Any) -> String {
    let data = try? JSONSerialization.data(
        withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]
    )
    return data.flatMap { String(bytes: $0, encoding: .utf8) } ?? "\(value)"
}

/// Merges discovered bindings into one block's raw JSON.
private struct InitContextMerge {
    private(set) var own: [String: Any]
    /// What applies at this directory, outer `amoo.md` files included: a value set there is not missing here.
    let effective: [String: Any]
    let found: [String: Any]
    let platform: Platform
    let session: InitUpdateSession
    private var changed = false

    init(
        own: [String: Any],
        effective: [String: Any],
        found: [String: Any],
        platform: Platform,
        session: InitUpdateSession
    ) {
        self.own = own
        self.effective = effective
        self.found = found
        self.platform = platform
        self.session = session
    }

    /// Returns whether `own` changed.
    mutating func run() -> Bool {
        let skipped = settleBaseClass() ? [] : harnessKeys
        for (key, value) in found.sorted(by: { $0.key < $1.key })
            where !skipped.contains(key) && !["baseClass", "targetPlatform"].contains(key) && isMeaningful(value) {
            if let entries = value as? [String: Any] {
                for (entry, expression) in entries.sorted(by: { $0.key < $1.key }) {
                    settle([key, entry], found: expression)
                }
            } else if !isStartingPoint(key) {
                settle([key], found: value)
            }
        }
        return changed
    }

    /// Whether the block's base class is the discovered one, so what was found on it applies.
    private mutating func settleBaseClass() -> Bool {
        guard let base = found["baseClass"] else { return true }
        guard let current = value(at: ["baseClass"]) else {
            // Init writes `false` for a harness it has not found; with no base class it records no choice.
            for key in ["harnessOwnsApp", "harnessLaunchesApp"] where own[key] as? Bool == false {
                own[key] = nil
            }
            settle(["baseClass"], found: base)
            return true
        }
        guard compactJSON(current) != compactJSON(base) else { return true }
        settle(["baseClass"], found: base)
        return own["baseClass"].map(compactJSON) == compactJSON(base)
    }

    /// `factoryOverride` and `imports` are written for the project to customize, so theirs is never a difference.
    private func isStartingPoint(_ key: String) -> Bool {
        ["factoryOverride", "imports"].contains(key) && value(at: [key]).map(isMeaningful) == true
    }

    private mutating func settle(_ path: [String], found: Any) {
        let name = "\(platform.rawValue) \(path.joined(separator: "."))"
        if let current = value(at: path) {
            let was = compactJSON(current)
            let now = compactJSON(found)
            guard was != now, session.shouldReplace(name, in: "amoo.md", current: was, proposed: now) else { return }
        } else {
            session.note("amoo.md: added \(name) = \(compactJSON(found)).")
        }
        changed = true
        if path.count == 2 {
            var entries = own[path[0]] as? [String: Any] ?? [:]
            entries[path[1]] = found
            own[path[0]] = entries
        } else {
            own[path[0]] = found
        }
    }

    /// The block's own value, else the one an outer `amoo.md` sets.
    private func value(at path: [String]) -> Any? {
        func lookup(_ object: [String: Any]) -> Any? {
            let value = path.count == 2 ? (object[path[0]] as? [String: Any])?[path[1]] : object[path[0]]
            return value is NSNull ? nil : value
        }
        return lookup(own) ?? lookup(effective).flatMap { isMeaningful($0) ? $0 : nil }
    }

    private func isMeaningful(_ value: Any) -> Bool {
        !["false", "null", "[]", "{}", "\"\""].contains(compactJSON(value))
    }
}
