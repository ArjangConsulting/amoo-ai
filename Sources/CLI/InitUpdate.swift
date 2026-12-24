import AmooCore
import AmooLogging
import Foundation
import StudioProtocol
import SwiftyTerminal

private let logger = AmooLogger.forType(InitUpdateSession.self)

/// One pass over the files `amoo init` manages: what it changed, what it left alone, and how it settles a
/// value that differs from what init would write now. Nothing that differs is replaced without a yes.
final class InitUpdateSession {
    /// Reports the outcome without writing any file.
    let dryRun: Bool
    /// Asks about differing values; nil keeps every one of them.
    private var prompter: (any Prompting)?
    private(set) var notes: [String] = []

    init(dryRun: Bool = false, prompter: (any Prompting)? = nil) {
        self.dryRun = dryRun
        self.prompter = dryRun ? nil : prompter
    }

    func note(_ text: String) {
        if !notes.contains(text) {
            notes.append(text)
        }
    }

    func write(_ text: String, to file: URL) throws {
        guard !dryRun else { return }
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    /// Whether to replace `current` with `proposed`. A headless run, a no, and end of input all keep it.
    func shouldReplace(_ name: String, in file: String, current: String, proposed: String) -> Bool {
        if let prompter {
            let answer = prompter.confirm(
                "\(file): \(name) is \(current). Replace it with \(proposed)?",
                default: false
            )
            if answer == nil {
                self.prompter = nil
            }
            if answer == true {
                note("\(file): changed \(name) from \(current) to \(proposed).")
                return true
            }
        }
        note("\(file): kept \(name) as \(current); init would write \(proposed).")
        return false
    }
}

/// A text file read with `\n` line endings and written back with the ones it had.
struct InitTextFile {
    let text: String
    private let usesCRLF: Bool

    init(_ url: URL) throws {
        let raw = try String(contentsOf: url, encoding: .utf8)
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        // A file that mixes both endings is left as it is: they could not be put back.
        usesCRLF = normalized != raw && normalized.replacingOccurrences(of: "\n", with: "\r\n") == raw
        text = usesCRLF ? normalized : raw
    }

    func restoringLineEndings(_ updated: String) -> String {
        usesCRLF ? updated.replacingOccurrences(of: "\n", with: "\r\n") : updated
    }
}

/// `--update` works on what init already wrote, so setup inputs do not combine with it.
func validateInitUpdate(_ request: InitRequest) throws {
    guard request.update else { return }
    var allowed = InitRequest()
    allowed.update = true
    allowed.json = request.json
    allowed.dryRun = request.dryRun
    allowed.nonInteractive = request.nonInteractive
    allowed.assumeYes = request.assumeYes
    allowed.agentsFile = request.agentsFile
    allowed.skills = request.skills == false ? false : nil
    guard request == allowed else {
        throw EnvCommandParseError.usage(
            "--update refreshes the files init already wrote and takes only --agents-file, --dry-run, --json, "
                + "--non-interactive, --yes and --no-skills. Run `amoo init` to change the setup."
        )
    }
}

/// `amoo init --update`: refreshes `AGENTS.md`, `amoo.md` and the installed AI client files from the setup
/// recorded in `AGENTS.md`. It never touches a device.
func runInitUpdate(
    _ request: InitRequest,
    interactive: Bool,
    agentsFile: String,
    runtime: InitRuntime
) -> CLIResult {
    guard let saved = readInitLocations(agentsFile: agentsFile) else {
        return InitRefusal(
            message: "Nothing to update: \(agentsFile) has no `amoo init` section. "
                + "Run `amoo init` to set this project up first.",
            code: 1,
            json: request.json
        ).result
    }
    logger.info("Updating init files", context: "feature=init action=update dryRun=\(request.dryRun)")
    let root = URL(fileURLWithPath: agentsFile).deletingLastPathComponent()
    let session = InitUpdateSession(
        dryRun: request.dryRun,
        prompter: interactive && !request.assumeYes ? runtime.prompter : nil
    )
    do {
        for location in [saved] + saved.additionalLocations {
            try updateInitProfile(location, root: root, session: session)
        }
        try saveInitLocations(saved, agentsFile: agentsFile, session: session)
    } catch {
        logger.error("Init update failed", error: error, context: "feature=init action=update")
        let message = "Could not update the project setup: \(error)"
        return CLIResult(
            output: request.json
                ? renderJSON(InitManifest(ok: false, results: [], error: message, notes: session.notes))
                : (session.notes + [message]).joined(separator: "\n"),
            exitCode: 1
        )
    }
    logger.info("Updated init files", context: "feature=init action=update notes=\(session.notes.count)")
    if request.json {
        return CLIResult(
            output: renderJSON(InitManifest(ok: true, results: [], notes: session.notes)),
            exitCode: 0
        )
    }
    var lines = session.notes.isEmpty ? ["Project setup is already up to date."] : session.notes
    if request.dryRun {
        lines.insert("Dry run: nothing was written.", at: 0)
    }
    let result = CLIResult(output: lines.joined(separator: "\n"), exitCode: 0)
    guard request.skills != false else { return result }
    var options = AgentInstallOptions(target: root.path)
    options.scopeGiven = true
    let status = runtime.agentStatus(options.root)
    guard status.found || status.error != nil else { return result }
    let choice = existingSkillsChoice(
        status, options: options, interactive: interactive && !request.dryRun, runtime: runtime
    )
    return withSkills(result, choice, runtime: runtime)
}

private func updateInitProfile(_ location: InitSavedLocations, root: URL, session: InitUpdateSession) throws {
    var directory = root
    if let repo = location.repoPath {
        guard RepositoryTestProfile.isContainedRelativePath(repo) else {
            session.note("AGENTS.md: Repo `\(repo)` is not a path inside this repository; its amoo.md was skipped.")
            return
        }
        directory = root.appendingPathComponent(repo, isDirectory: true).standardizedFileURL
    } else if let platform = location.platform,
              let declared = try? RepositoryTestProfile.repositoryDirectory(for: platform, from: root) {
        directory = declared
    }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue
    else {
        session.note("\(directory.path) does not exist; its amoo.md was skipped.")
        return
    }
    try saveInitTestProfile(at: directory, platform: location.platform, session: session)
    if let repo = location.repoPath, let platform = location.platform,
       let diagnostic = try recordInitRepo(at: root, platform: platform, repo: repo, session: session) {
        session.note(diagnostic)
    }
}

/// Records a finished setup in `AGENTS.md` and `amoo.md`: locations only, never device or runtime ids.
func saveInitSetup(_ plan: InitPlan, agentsFile: String, session: InitUpdateSession) throws {
    let environment = plan.options.environment
    let root = URL(fileURLWithPath: agentsFile).deletingLastPathComponent()
    let repo = plan.options.repo
    try saveInitLocations(
        InitSavedLocations(
            platform: environment.platform,
            repoPath: repo,
            appPath: environment.appPath,
            appID: environment.appID,
            manifestDirectory: plan.options.out.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path },
            framework: plan.options.framework
        ),
        agentsFile: agentsFile,
        session: session
    )
    let directory = repo.map { initRepoDirectory($0, agentsFile: agentsFile) } ?? root
    try saveInitTestProfile(at: directory, platform: environment.platform, session: session)
    if let repo, let diagnostic = try recordInitRepo(
        at: root, platform: environment.platform, repo: repo, session: session
    ) {
        session.note(diagnostic)
    }
}

func addingInitNotes(_ notes: [String], to json: String) -> String {
    guard !notes.isEmpty, var manifest = try? JSONDecoder().decode(InitManifest.self, from: Data(json.utf8))
    else { return json }
    manifest.notes = notes
    return renderJSON(manifest)
}
