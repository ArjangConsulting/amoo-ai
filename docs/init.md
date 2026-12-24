# Repository and device initialization

`amoo init` prepares controlled simulators/emulators, reusing `env up` for device selection and runtime startup,
free-port choice and companion lifecycle. **No app build is required for setup.** It never asks for
an artifact path or scans Xcode DerivedData. Explicit `--app` input optionally installs an existing
artifact. Init does not build the product or provide a recording transport (see [Recording](#recording)).

## Guided (a person, in a terminal)

```sh
amoo init
```

It asks only for what you did not pass as flags, defaulting from what it can see:

1. **Platform** — iOS simulator or Android emulator.
2. **Framework** — native, React Native, Flutter or Kotlin Multiplatform guidance.
3. **Devices** — use ↑/↓ to move, Space to toggle devices, and Enter to continue.
   No devices are selected by default; select at least one before continuing. Press `a` to select or
   clear all. Redirected input uses `1,3`, `1-2`, or `all`. Devices reserved by other sessions are hidden.
4. **Where the manifest is written**. Device reservations use the label `amoo-init`; pass
   `--owner <label>` to customize it.
5. **AI clients** — offers to set up the amoo subagents and skills (see below).

After you confirm the plan, it asks two **screenshot** questions, starting from the project's current
choice: the size (standard 1 pixel per point, half, or quarter) and whether agents get the image
inline or only the saved file's path. A changed answer is written to
[`amoo.config.json`](credentials.md#screenshot-defaults) as project defaults; an unchanged one writes
nothing. `--screenshot-scale <0..1>` and `--screenshot-inline` / `--screenshot-path-only` answer them,
headless too (`--yes` alone keeps the current choice). The managed `AGENTS.md` block records the
result in a `Screenshots:` line.

It then asks which **accessibility checks** `check_accessibility` runs on each screen and which
configurations (dark mode, largest text, increased contrast) to repeat them in. Nothing is pre-selected;
declining in a project that never opted in writes nothing. `--accessibility-checks <list|all|none>` and
`--accessibility-configurations <list|all|none>` answer headless. The choice lives in `amoo.config.json`,
and the `AGENTS.md` block gets an `Accessibility:` line telling agents to run the checks. See
[accessibility checks](accessibility-checks.md).

When `--app` is explicitly supplied, it also asks for the app ID if omitted, defaulting from the
iOS app's `Info.plist`. When an app ID is supplied or collected, it asks whether to launch the app.
Without an app, setup skips installation and launch. Saved artifact paths are never selected
automatically.

Then it validates, prints the plan with the **equivalent non-interactive command**, asks
about AI clients, saving the setup locations in `AGENTS.md` and `Set up N device(s) now?`,
then whether agents will need to sign in to the app. Yes runs the `amoo credentials add` conversation
(see [Signing in](credentials.md)) with the app ID filled in; no, a cancel or a failure never stops
device setup and ends with "Add a sign-in account any time with `amoo credentials add`". It then
runs and prints the next commands. EOF at any prompt cancels without touching a device. Headless
init (and `--yes`) never asks about sign-in.

## Headless (agents, CI)

`--json`, `--non-interactive`, or no terminal means **no prompts**. `--platform` and `--device`
(repeatable) are required. `--app-id` is also required when passing `--app` or `--launch`. Every
missing input is reported at once, along with available devices:

```sh
amoo init --platform ios --device PHONE_UDID --device TABLET_UDID --json
# Optionally install an explicitly supplied artifact during setup:
amoo init --platform ios --app /absolute/path/ExampleApp.app --app-id com.example.app \
  --device PHONE_UDID --device TABLET_UDID --launch --owner agent \
  --out /tmp/example-environments.json --json
amoo init --platform ios --app ... --app-id ... --device ... --dry-run --json   # validate only
amoo init device --manifest /tmp/example-environments.json --device PHONE_UDID --json current_app
amoo init device --manifest /tmp/example-environments.json --device TABLET_UDID \
  device_launch_app app_id=com.example.app --arg -UITest --arg fast
amoo init down --manifest /tmp/example-environments.json --json
```

Android uses the same interface with running emulator serials and an optional absolute APK path.

## Running init again, and `--update`

```sh
amoo init --update              # refresh the files; no setup questions, no device
amoo init --update --dry-run    # say what would change
```

`amoo init` can be run again on a project that is already set up. It repeats device setup and, with saving
on, updates the files it manages. `--update` does only the second part, from the setup recorded in
`AGENTS.md`. Without that `## amoo init` block it fails and points to `amoo init`. Both follow the same rules:

| File | What an update does |
| --- | --- |
| `AGENTS.md` | Works only between the markers. Restores missing lines, and refreshes the Sign-in, Screenshots and Accessibility lines, which repeat `amoo.config.json`. Lines you added stay, below init's own. A value you do not pass again (`--framework`, `--app-id`, …) keeps what is recorded; one you do pass replaces it. |
| `amoo.md` | Adds bindings found in the tests now that a platform's `amoo-context` block, and any outer `amoo.md`, does not set, and a section for a platform that has none. Unknown keys and the prose outside the block stay as they are. A block that gains something is written back as sorted, indented JSON. |
| AI client files | As in setup: one question in a terminal, a `run amoo agent update` hint otherwise. `--no-skills` skips them. |

A value that is there but differs from what init would write now (a wait bound to another helper, a reworded
line) is yours until you say otherwise. In a terminal init shows both values and asks, with "keep" as the
default. With `--json`, `--non-interactive`, `--yes` or no terminal it keeps yours and reports the difference.
`imports` and `factoryOverride` are meant to be customized, so a value there is never questioned. When your
`baseClass` is not the discovered one, nothing found on the discovered class (waits, timeouts, harness flags)
is added. A binding you deleted is missing, so it is added again if the tests still have it.

`--update` exits 0 when it keeps differing values. It takes `--agents-file`, `--dry-run`, `--json`,
`--non-interactive`, `--yes` and `--no-skills`, and refuses setup flags. With `--json`, both print the usual
document; its optional `notes` array lists each thing added, changed or kept (`results` is empty for `--update`).
`amoo.config.json` and `.gitignore` are not part of `--update`.

## Validation, runtimes and partial failure

Starting setup reserves each selected device exclusively for amoo and starts the companion helper
app. Other amoo sessions cannot reserve the same device and interfere with your tests. The final
confirmation asks whether to start this setup now; reservation is a required part of setup.
The devices stay reserved after `init` exits. Run `amoo init down` when finished to stop the
companions and free the devices for another session.

Before anything is controlled, init checks that each device is an available simulator/emulator. If an
artifact is supplied, it also checks that the app exists with the right extension and that its own
bundle id matches `--app-id`. An artifact problem stops the run (it would doom every device).
A problem with one device — unknown, or controlled by
another session — is recorded and reported as that device's failed result while the others proceed;
if *every* device is unusable nothing starts. `env up` re-checks each runtime atomically, so init never
bypasses another session's runtime. Setup is sequential so companion builds serialize and port
allocation sees earlier runtimes. Physical devices are unsupported, as in `env up`. When an artifact
is supplied, its digest is computed once and shared with every `env up`.

## Output

Version-1 JSON: `ok`, `results[]`, optional `error` and `notes[]` (what saving the project setup wrote or kept). Each result uses the env schema: `device`
(id/name/os), `runtime_id`, `platform`, `port`, `companion_pid`, `log`, `app`
(id/path/sha256/installed/launched), version/commit and `error`. Exit 1 means at least one device
failed, including one that `AMOO_MAX_DEVICES` refused to boot (`env up`'s exit 5), whose result carries
[`capacity`](device-runtimes.md#host-device-limit); successes stay controlled until `init down`. `--out`
rewrites the file **after every device**, so an interrupted run still records the runtimes it started. The
file is created `0600` (atomically) and holds runtime ids: keep it private. Runtime TTL and ownership checks still apply; neither `init device` nor
`init down` forces another session's runtime.

## Remembered locations (`AGENTS.md`)

With consent (`--save` headless, a prompt in a terminal, `--no-save` to skip), init records the
platform, **manifest directory**, and any explicitly supplied **app artifact** and **app id** in a
managed block of `./AGENTS.md` (`--agents-file` to choose another). Without an app, the block is:

```markdown
<!-- amoo:init:start -->
## amoo init
- Platform: `ios`
- Manifests: `.` (device connection credentials; never commit `.amoo.json`)
- Sign-in: no `amoo.config.json`; signed-in flows report `blocked: no credentials` until a person runs `amoo credentials add`.
<!-- amoo:init:end -->
```

The **Sign-in** line reflects the repository's [`amoo.config.json`](credentials.md) when the block
is written: absent (as above), invalid (with a pointer to `amoo config validate`), or present, in
which case it tells agents to pass `credential=<profile>#<field>` and never a password. Only a person
adds accounts, through the guided question or `amoo credentials add`; headless init never writes
`amoo.config.json`. The interactive summary ends with the same status, listing the declared profile
names and the command to add more.

Only text between the markers is rewritten, and your edits there are kept (see
[Running init again](#running-init-again-and---update)). Device ids and runtime ids are never saved. The block
records setup locations for agents; saved app artifacts are not automatically installed.
Guided setup defaults to `.amoo.json` in the current project. Both platforms share this file.
If the manifest already exists, guided setup asks for confirmation before collecting setup inputs.
Declining or pressing Enter cancels without changing the file or touching devices. Selecting a
different existing manifest also requires confirmation before setup.
Repeated setup preserves existing reservation details for other devices. Successful `init down`
clears the file after releasing its reservations. Explicit `--out` paths are still supported.

## Recording

Drive each prepared device with `amoo device --runtime-id <id>` and save reusable steps as a flow.
Run it with `amoo flow <file.amoo.json> --runtime-id <id>`; once it passes,
`amoo generate plan --from-flow <file.amoo.json>` and `amoo generate test` turn it into a test.

## AI client setup (skills and subagents)

`amoo init` checks existing repository installs before asking about AI clients (skip with
`--no-skills`). A current install prints `AI clients: already up to date (amoo X)` and asks nothing.
Outdated or missing files get one `Update N files?` confirmation, using the installed clients and
preserving local edits. Headless init prints a `run amoo agent update` hint and changes no client
files. Explicit `--skills` or `--client` keeps the normal install flow.

The same picker is available on its own as `amoo agent install`:

1. **Where?** This repository (commit the files for your team) or your home directory (every project).
   Passing `--target` or `--user` answers this. If that scope already has an install, the status is
   printed (drift points to `amoo agent update`) and you are asked whether to install for additional
   AI clients; declining exits without a picker.
2. **Which AI clients?** Claude Code, Cursor, Codex, GitHub Copilot, Gemini CLI, OpenCode. Clients
   whose config directory exists under `~` (for example `~/.claude`) are marked *detected* and
   preselected; with none detected, all are preselected. Choose several with `1,3`, `1-2` or `all`.
3. The exact files are listed (`would install` / `unchanged` / `skipped (differs; use --force)`) and you
   confirm before anything is written. Existing differing files require `--force` for install.

Installs record per-file hashes in `.amoo-install.json` at the scope root. Commit this stamp with
project agent files. `amoo agent status` checks the current directory and home installs by default;
use `--target <repo>`, `--user`, or `--client` to narrow it. It exits 1 for any missing, outdated,
edited, or unrecorded file, and supports `--json` for CI. `current` means the installed bytes match
the bundled version. `outdated` means the file still matches its install hash; `edited` means it
changed locally; differing files without a hash are `unrecorded`.

`amoo agent update` refreshes outdated and missing files. When the running amoo is the same release
as the recorded one it keeps the recorded binary path (so a debug build does not repoint a Homebrew
install); after an upgrade, or if the recorded binary is gone, it pins the running one, and `--binary`
always wins. It preserves edits and unrecorded files unless `--force` is given, and still exits 0 when
it keeps them (run `amoo agent status` to see what remains). A terminal asks once before overwriting
unrecorded files. `--agent` limits `status` and `update` to those subagents. An unreadable
`.amoo-install.json` (merge conflict, newer schema) fails with a message; `amoo agent update --force`
or `install --force` discards and rewrites it. Use `--dry-run` to preview and `--non-interactive` to suppress
questions. The older `check-install.py` helper still works; status provides the richer drift report.

Passing `--client` (or `--json`, `--non-interactive`, or running without a terminal) skips every
question, so existing scripts keep their behaviour. Headless `amoo init --client claude,codex`
installs into the current repository after the devices are ready; headless init without `--client`
installs nothing. `--json` and skills cannot be combined in `init` (one JSON document per call): run
`amoo agent install --json` separately.

## Orchestrator / multi-repo layouts

Run `amoo init`, `amoo agent install`, and `amoo env up` from the orchestrator root when iOS and
Android live in submodules such as `iOS/` and `Android/`. Agent files belong in the repository that
drives the device. Running init in a submodule would also dirty that submodule's `.gitignore` with
the private runtime manifest entry.

Keep one `amoo.md` at the orchestrator root with separate `amoo-context` blocks declaring
`"targetPlatform": "ios"` and `"targetPlatform": "android"`. Discovered target paths stay relative
to that file, for example `iOS/NovaUITests` and `Android/app`. Profile lookup from a submodule walks
past its `.git` file to the orchestrator, then stops at the first `.git` directory (or a linked
worktree's `.git` file) so a profile above the repository cannot leak in.

A platform repository may keep its own `amoo.md` and `amoo.config.json`. They layer over the
orchestrator's the way a nested `AGENTS.md` does: both apply and the inner file wins on any
conflict. Objects merge key by key, arrays are replaced, and credential profiles merge by name. See
[`test-context.md`](test-context.md) and [`credentials.md`](credentials.md).

Start a separate runtime per platform with `amoo env up --platform ios` and
`amoo env up --platform android` from the orchestrator root. Pass the corresponding `--runtime-id`
to `amoo device` and `amoo flow`.
Generated tests need explicit destinations: use `generate test --out iOS/<UITests>` or
`generate test --out Android/app/src/androidTest/...`; generation does not discover host targets.

Headless init handles one platform per run; the guided **Both** choice handles both. Android app ID
and Gradle discovery are not implemented, so pass `--app-id` when starting the Android runtime.

Pass `--repo <dir>` with `--platform` to name the platform's repository below the root, for example
`amoo init --platform ios --device <udid> --repo iOS --save`. Run it once per platform. A React Native
app uses `ios/` and `android/` the same way, with one git repository. Init then:

- writes the platform's `amoo.md` (harness discovery scans only that repository) and its default
  manifest, `<dir>/.amoo.json`, inside it;
- records `Repo: <dir>` in the root `AGENTS.md` block and `"repo": "<dir>"` in a `targetPlatform`
  block of the root `amoo.md`, creating the file or appending the block. It never rewrites a reviewed
  block; if the platform already has one without `repo`, or the file has an unscoped block, init prints
  the line to add;
- lets discovery from the root layer `<dir>/amoo.md` over the root block, so a session started at the
  root sees the same context as one started inside the platform repository;
- lets `amoo init down` and `amoo init device` find the manifests without `--manifest`: they use
  `./.amoo.json` and the `.amoo.json` of each repository `amoo.md` names. `down` reports all of them.

`--repo` must be a relative path that stays inside the repository, and the directory must exist.
`repo` in `amoo.md` is held to the same rule. Swift harness source
scanning skips dependency directories and symlinks and is bounded to 16 directory levels, 50,000
entries, 2,000 Swift files, 2 MB per file, and 32 MB total. A limit adds a review diagnostic to
`amoo.md`. Upstream follow-up: add these traversal budgets to `mobile-kits`' public
`UITestHarnessInspector.index` API; amoo currently builds a bounded declaration index itself.

## Related

`amoo init repo …` is an alias for `amoo agent install …`.
The documented `device_launch_app --arg` is accepted and covered by parser tests. The Homebrew 0.2.1
crash is written up in [homebrew-0.2.1-crash.md](homebrew-0.2.1-crash.md).

The interactive platform picker offers **iOS**, **Android**, and **Both**. Both prepares
simulators and emulators without requiring app artifacts, validates the devices before setup, and
writes one shared connection file. The managed AGENTS.md block remembers locations for both platforms,
and later single-platform runs preserve the other platform’s locations.
The framework picker provides testing guidance for native apps, React Native, Flutter,
and Kotlin Multiplatform. React Native debug builds may require Metro to be started separately.
Terminal prompts use icons and color; `NO_COLOR` or `TERM=dumb` disables color.

With saved repository setup (`--save` or the guided save choice), init also discovers Swift UI-test and Kotlin/Java instrumentation
harness evidence into `amoo.md` alongside `AGENTS.md`. It does not generate tests or alter targets.
Existing profile sections and reviewed bindings are preserved; missing bindings and newly discovered platform sections are added. Review uncertain target, catalog,
launch, and helper conventions before export; see [repository test context](test-context.md).
Recording and export consume its fenced context automatically from the repository working directory.

Guided setup defaults device connection files to `.amoo.json` in the current project. These
contain reservation tokens used to access and release devices, and are private local state;
init adds `/.amoo.json` to the project’s `.gitignore` so Git does not include them. `--out` can override
the location. AI-client installation during init is repository-local. Commit `amoo.md` and the
managed `AGENTS.md` guidance after reviewing the discovered conventions; do not commit connection files.

## What init captures for recording and export

`--save` (or the guided save choice) writes `amoo.md` from what the repository already says, so a
later recording does not depend on an agent re-deriving it. Besides the harness bindings (base
class, id catalog, waits, timeouts) it records:

| Captured | Where | Why it matters later |
| --- | --- | --- |
| **Launch configuration** — the language, locale and text-size flags (`-AppleLanguages`, `-AppleLocale`, `-UIPreferredContentSizeCategoryName`, `-AppleTextDirection`) the existing UI tests launch with, found in `launchArguments = […]`, `+= […]`, `.append(…)` and `launchEnvironment[…] =` sites | *Launch configuration (observed)* in `amoo.md`, with `file:line`; the flags every literal occurrence agrees on are seeded into the bindings' `launchArguments` | Label selectors and selected-state labels depend on them. `start_session` applies the seeded flags when the caller passes no `launch_args`, reports `launch_config_source`, and the plan's `requirements` replays them in `setUp`. |
| Flags that disagree or are computed (`[Self.sizeFlag, size]`) and environment switches (`OS_ACTIVITY_MODE`) | Listed, **never seeded** | Scenario and CI switches are the caller's to pass. |
| **Concurrency** — `SWIFT_VERSION`, `SWIFT_STRICT_CONCURRENCY`, `SWIFT_DEFAULT_ACTOR_ISOLATION` (Xcode project or `Package.swift`) and whether the harness base class and its `makeApplication()` are `@MainActor` | *Concurrency* in `amoo.md` | The members of generated tests that touch the app are always `@MainActor`, a `makeApplication()` override included (a hook that is not main-actor isolated is listed for review), with setup/teardown in the async `setUp()` / `tearDown()` hooks unless the context declares `synchronousLifecycle`. This shows which case you are in. |
| **App identifiers** — `PRODUCT_BUNDLE_IDENTIFIER` of non-test targets | *App identifiers* in `amoo.md` | The `app_id` for `start_session`. |

Discovery reads checked-in sources and project files only (never build output), seeds a flag only
when the evidence is unambiguous, and leaves everything else as reviewable evidence. Review the
seeded `launchArguments` before relying on them; edit the `amoo-context` block to change them.

## Profile and JSON behavior

The framework choice is retained in the managed AGENTS.md block. Headless callers can supply
`--framework native|react-native|flutter|kmp`; dry-run JSON and its equivalent command include it.
This is project guidance, not permission to start Metro, build an app, or install a saved artifact.

CLI generation and Studio recording share the `amoo.md` profile loader. Discovery walks upward from
the process working directory and selects the nearest profile, respecting its target platform.
For another repository, explicitly pass `--context /repo/amoo.md` to generation or
`context_path=/repo/amoo.md` to a Studio session. Explicit context overrides discovery;
`generate test` retains context already embedded in a plan. Markdown profiles support LF and CRLF.
Discovery inspects Swift UI tests and Kotlin/Java instrumentation sources under androidTest and
androidInstrumentedTest, excluding build outputs and dependencies. Android evidence includes framework,
base-class, rule, launch, helper, identifier and timeout declarations. A unique no-argument base without
lifecycle/rule conflicts can be bound automatically; uncertain bindings remain for review.
Mixed repositories get separate amoo-context blocks tagged targetPlatform ios/android. CLI and Studio
select the matching block, including explicit profile paths, and reject ambiguous or mismatched contexts.

Usage errors and manifest-read failures honor `--json` with a single version-1 error document.
If saving repository guidance fails, setup returns nonzero and JSON retains the started runtimes
alongside the save error. A requested manifest is checked for writability before starting runtimes; if a later
write fails, setup stops acquiring further devices and returns the credentials needed for cleanup.

See [Device runtimes](device-runtimes.md) for lifecycle states, device access coordination and saved-state migration.

## Contributor notes

Code: `Sources/CLI/Init*.swift` — `InitCommand.swift` (manifest, `runInit`, `init down|device`),
`InitCommand+Run.swift` (flow: collect → validate → confirm → run), `InitWizard.swift` (flags, prompts,
plan), `InitDiscovery.swift` (devices, bundle id), `InitSavedLocations.swift` (the `AGENTS.md` block),
`AgentInstallWizard.swift` (guided `amoo agent install`, also the AI-client step of init). Prompts come
from SwiftyTerminal's `Prompting`/`Prompter` (see "Terminal UX" below). Tests: `Tests/CLITests/Init*Tests.swift` (`InitTestCase` holds the fakes). Docs: `docs/init.md`.
It reuses `runEnvUp`/`runEnvDown`; never duplicate runtime, port or companion logic there.

- `amoo init` never asks for an app artifact path or scans for builds. Artifacts are optional and
  only used with explicit `--app`. `--json`/`--non-interactive`/no TTY never prompts and requires
  `--platform --device`; `--app-id` is also required with `--app` or `--launch`.
- The AI-client step (`amoo agent install` guided; `amoo init --client`/`--no-skills`) reuses
  `runAgentInstall`; with `--client`, `--json`, `--non-interactive` or no TTY it never prompts.
- An existing file changes only through `InitUpdateSession` (`InitUpdate.swift`), shared by a repeated init and
  `--update`: it holds the notes, the dry run, and the one question asked before a differing value is replaced.
  `InitSavedLocations+Merge.swift` merges the `AGENTS.md` block and `InitTestProfile+Merge.swift` the
  `amoo-context` blocks. Never replace a differing value without asking the session.
- It writes a managed `## amoo init` block (between `amoo:init` HTML-comment markers) with the
  platform, manifest directory and any explicitly supplied app artifact/id — **locations only,
  never device or runtime ids**. Saved app paths are not automatically selected on later runs.
