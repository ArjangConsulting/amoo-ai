import Foundation
import StudioProtocol

/// The lines of a managed `## amoo init` block that init owns, each with a key that finds the same line in
/// another version of the block. A line without a key is the project's own.
private func keyedInitBlockLines(_ block: String) -> [(key: String?, text: String)] {
    let locations = ["Platform", "Repo", "Framework", "App artifact", "App ID", "Manifests"]
    let fixed = [
        "## amoo init": "title", "### iOS": "iOS heading", "### Android": "Android heading",
        "Written by `amoo init`": "introduction", "- Before recording or export,": "review line",
        "- Sign-in:": "Sign-in", "- Screenshots:": "Screenshots", "- Accessibility:": "Accessibility",
        "- Prepare devices:": "Prepare devices"
    ]
    var platform = ""
    var seen = Set<String>()
    return block.components(separatedBy: "\n").map { line in
        var key = fixed.first { line.hasPrefix($0.key) }?.value
        if let label = locations.first(where: { line.hasPrefix("- \($0):") }), let value = backtickedValue(line) {
            if label == "Platform" {
                platform = value
            }
            key = "\(platform) \(label)"
        }
        // Only the first of two equal keys is init's; a second one was added by hand.
        return (key.flatMap { seen.insert($0).inserted ? $0 : nil }, line)
    }
}

private func backtickedValue(_ line: String) -> String? {
    let parts = line.split(separator: "`", omittingEmptySubsequences: false)
    return parts.count >= 3 ? String(parts[1]) : nil
}

/// Whether amoo wrote `line`, whatever state it described. These lines only repeat `amoo.config.json`, so
/// init may refresh them; one with any other wording was edited by hand.
private func isInitStatusLine(_ line: String) -> Bool {
    let mark = "\u{0}"
    let checks = AccessibilityCheckPolicy(checks: AccessibilityCheckPolicy.Check.allCases, configurations: [])
    let shapes = [
        InitSignInStatus.missing.agentsLine(relativeTo: ""),
        InitSignInStatus.invalid(path: mark, problem: "").agentsLine(relativeTo: ""),
        InitSignInStatus.configured(path: mark, profiles: []).agentsLine(relativeTo: ""),
        screenshotsAgentsLine(.standard)
            .replacingOccurrences(of: describeScreenshotPolicy(.standard), with: mark),
        accessibilityAgentsLine(.configured(checks))?
            .replacingOccurrences(of: describeAccessibilityPolicy(checks), with: mark)
    ]
    return shapes.compactMap(\.self).contains { shape in
        let ends = shape.components(separatedBy: mark)
        guard ends.count == 2 else { return line == shape }
        return line.count >= ends[0].count + ends[1].count && line.hasPrefix(ends[0]) && line.hasSuffix(ends[1])
    }
}

/// `rendered` with everything the project changed in `existing` kept: its own lines, and init's lines whose
/// wording differs unless the session agrees to replace them. Location values that this run supplied
/// (`rendered` has another value than `existing`) are taken as given and noted.
struct InitBlockMerge {
    /// The directory that relative locations start from.
    let base: String
    let file: String
    let session: InitUpdateSession

    func merge(existing: String, rendered: String) -> String {
        let old = keyedInitBlockLines(existing)
        var known = Dictionary(uniqueKeysWithValues: old.compactMap { line in line.key.map { ($0, line.text) } })
        var lines: [String] = []
        for (key, text) in keyedInitBlockLines(rendered) {
            guard let key else {
                lines.append(text)
                continue
            }
            guard let current = known.removeValue(forKey: key) else {
                if !key.hasSuffix("heading") {
                    session.note("\(file): added \"\(text)\".")
                }
                lines.append(text)
                continue
            }
            lines.append(mergeLine(key, current: current, rendered: text))
        }
        var own: [String] = []
        for (key, text) in old {
            if let key {
                guard known[key] != nil else { continue }
                if isInitStatusLine(text) {
                    session.note("\(file): removed \"\(text)\", which amoo.config.json no longer sets.")
                    continue
                }
            }
            // Blank lines count only between the project's own lines.
            if !text.isEmpty || own.last?.isEmpty == false {
                own.append(text)
            }
        }
        while own.last?.isEmpty == true {
            own.removeLast()
        }
        return (lines + (own.isEmpty ? [] : [""] + own)).joined(separator: "\n")
    }

    private func mergeLine(_ key: String, current: String, rendered: String) -> String {
        guard current != rendered else { return current }
        if isInitStatusLine(current) {
            session.note("\(file): refreshed the \(key) line from amoo.config.json.")
            return rendered
        }
        var proposed = rendered
        let isPath = key.hasSuffix("App artifact") || key.hasSuffix("Manifests")
        let isLocation = isPath || ["Platform", "Repo", "Framework", "App ID"].contains { key.hasSuffix(" \($0)") }
        if isLocation, let was = backtickedValue(current), let now = backtickedValue(rendered) {
            let same = was == now || isPath
                && absoluteInitPath(was, workingDirectory: base) == absoluteInitPath(now, workingDirectory: base)
            guard same else {
                session.note("\(file): changed \"\(current)\" to \"\(rendered)\".")
                return rendered
            }
            // The same place may be spelled another way; the project's spelling stays.
            proposed = rendered.replacingOccurrences(of: "`\(now)`", with: "`\(was)`")
            guard current != proposed else { return current }
        }
        let name = "the \(key.trimmingCharacters(in: .whitespaces))"
        return session.shouldReplace(name, in: file, current: "\"\(current)\"", proposed: "\"\(proposed)\"")
            ? proposed : current
    }
}
