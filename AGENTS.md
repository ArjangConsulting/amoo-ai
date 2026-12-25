# amoo

AI-driven mobile testing framework: drivers and libraries for automating tests on iOS and Android
simulators/emulators and real devices. AI agents drive it through the CLI (`amoo env up`,
`amoo device --runtime-id <id> --json <tool>`, `amoo flow`); there is no MCP server. See `Instruction.md` for the original vision and `Architecture.md` for the
module map, protocol hierarchy, and companion-app design.

This file is the shared instruction set for any coding agent. Tool-specific notes live alongside
it (`CLAUDE.md` for Claude Code); everything here applies regardless of which agent is running.

## Tech Stack

- **Primary language**: Swift (Swift tools 6.2, macOS 15+). Other languages where appropriate.
- **Communication**: gRPC (language-agnostic) between host drivers and the on-device companions.
- **AI integration**: the CLI plus the plugin's agents and skills (`plugins/amoo`); `skills/` holds contributor skills.
- **Platforms**: iOS (simulators + devices), Android (emulators + devices), at feature parity.

## Build & Test

```bash
swift build
# XCTest, ~1500 case executions across ~15 bundles; a clean run is ~1–2 min
swift test
# swiftformat --lint  +  swiftlint --strict   (both, they enforce different rules)
make lint
# swiftformat, run twice (not idempotent here — see scripts/ci/format.sh)
make format
# format + lint + test — the pre-commit gate
make check
# swift test without the generator bundle / only the generator bundle (Swift and Kotlin compile checks)
make test-fast
make test-codegen
# warnings are errors, deprecations stay warnings (CI's coverage job sets this)
AMOO_STRICT_BUILD=1 swift build --build-tests
# rebuild .build/release/amoo (what an installed agent pinned to a checkout runs); prints `amoo version`
make release-local
```

Every code contribution must pass `make lint` before it is committed or submitted for review. Run
it **after the final code edit**, even when formatting already ran — SwiftFormat and SwiftLint
enforce different rules. Do not defer lint cleanup to CI or a release-prep pass.

The companion apps are **not** covered by `swift build` — they build through Xcode and Gradle.
Starting a device (`env up`, `flow`, `device`, `start_session`) **never builds a companion**: it
installs the newest existing build and only warns when that build is older than its sources (see
[`docs/companion-startup.md`](docs/companion-startup.md)). So whoever changes `CompanionApps/`,
`Protos/` or the shared sources `project.yml` compiles must rebuild the companion before committing,
or every other session runs the old one. `make debug-local` / `make release-local` also build both
companions. Verify them after changing anything under `CompanionApps/`:

```bash
# xcodegen + xcodebuild build-for-testing
make companion-ios-build
# gradle assembleDebug assembleAndroidTest
make companion-android-build
# both; what other sessions' `env up` installs (`amoo companion build --platform <p>` does one)
make companion-build
```

### Verifying the Linux build locally

CI's Linux job runs in `swift:6.4-noble`. After any change to platform-conditional code (`ProcessRunner`,
`#if os`/`canImport`), run `make verify-linux` before pushing; details in [`docs/verify-linux.md`](docs/verify-linux.md).

### Test conventions and mechanics

- Most tests are **XCTest** (`final class X: XCTestCase`); some existing targets use Swift Testing.
  Match the surrounding target and file instead of migrating unrelated tests.
- Logic is deliberately split across `Foo.swift` + `Foo+Feature.swift` extension files to satisfy
  the `file_length` lint rule (`SessionPlanCompiler` → `.swift` / `+Semantics` / `+Inspection` /
  `+Translation`; `DriverToolExecutor` → `ToolExecutor.swift` + `ToolExecutor+*.swift`; likewise
  `AmooToolsTests+*`). **When hunting for behavior, grep the whole `Foo*` set, not just `Foo.swift`.**
- `swift test --filter` on a class defined via `extension AmooToolsTests { … }` needs the fully
  qualified `BundleName.ClassName/testMethodName`, e.g.
  `swift test --filter 'AmooToolsTests.AmooToolsTests/testSessionTimeContextSurvivesEndSessionRecompile'`.
  The bare class name matches nothing.
- Scratch files and directories come from `TemporaryDirectory` in
  [SwiftTestCommons](https://github.com/maniramezan/SwiftTestCommons). In `CLITests`, use
  `makeScratchDirectory()` / `makeTemporaryDirectory()` (removed on teardown); elsewhere,
  `let scratch = try TemporaryDirectory(); defer { try? scratch.remove() }`. When the code under test
  must create a path itself, pass a child such as `scratch.url.appending(path: "store")`.
- Poll with `waitUntil(timeout:pollInterval:operation:matching:)` instead of
  `for … where … { Task.sleep }` loops; it uses a monotonic deadline and reports the last value.
- `.proto` files in `Protos/` are the shared companion-service contract. The host-side Swift is
  **generated and committed** in `Sources/Protos/Generated` — normal builds do not run the
  `GRPCProtobufGenerator` plugin, because it makes SwiftPM compile `protoc` from C++ source
  (3–6 min per clean build). After editing a `.proto`, run `make protos` and commit the result;
  `make protos-check` (CI's Linux job) fails on stale output. The plugin only runs under
  `AMOO_REGENERATE_PROTOS=1` (see `Package.swift`).

### Lint: recurring fixes

`swiftlint --strict` rejects patterns that come up often here:

| Rule | Fix |
| --- | --- |
| `blanket_disable_command` | A file-wide `// swiftlint:disable <rule>` needs a matching `// swiftlint:enable <rule>` at EOF. Test files with many inline fixtures use `// swiftlint:disable multiline_arguments` … `// swiftlint:enable multiline_arguments` bracketing the whole body (see `GenerateCommandTests.swift`). |
| `multiline_arguments` | A multi-line call must be all-on-one-line or strictly one-argument-per-line — no mixing. SwiftFormat will re-wrap into the mixed form, so bracket the file with the disable/enable pair instead. |
| `prefer_self_in_static_references` | Inside a type's own body, refer to it as `Self`, not by name. |
| `optional_data_string_conversion` | `String(bytes: data, encoding: .utf8)`, not `String(decoding: data, as: UTF8.self)`. |
| `cyclomatic_complexity` / `function_body_length` | For an inherently long linear switch (arg parsing, a tool dispatch), add `// swiftlint:disable:next <rule>` with a one-line reason rather than splitting it artificially. |
| `no_trailing_comment` (custom) | Never end a line of code with a comment. Put it on its own line above the code. This applies to Kotlin, Python and shell too, which lint does not check. |

SwiftFormat is not idempotent on this codebase — `make format` runs it twice; do the same if you
run `swiftformat` directly on specific files.

## `amoo init` (guided multi-device setup)

Code is `Sources/CLI/Init*.swift` and `AgentInstallWizard.swift`; tests are `Tests/CLITests/Init*Tests.swift`.
It reuses `runEnvUp`/`runEnvDown`; never duplicate runtime, port or companion logic there. It never asks for
an app artifact path, never prompts under `--json`/`--non-interactive`/no TTY, and writes locations only,
never device or runtime ids. Full contract: [`docs/init.md`](docs/init.md#contributor-notes).

## Terminal UX (SwiftyTerminal)

Colors, prompts (text, secret, yes/no, single key, radio/checkbox menus), spinners, progress, step
lists, live command output, tables/alerts and the REPL line editor come from
[SwiftyTerminal](https://github.com/maniramezan/SwiftyTerminal) (`SwiftyTerminal`,
`SwiftyTerminalLineEditor`), shared with ShipIt. Add terminal UX there, not in `Sources/CLI`. It is
pinned to a released minor version (`.upToNextMinor`), so a change there needs a SwiftyTerminal release; to try one
first, resolve it from a local checkout with
`swift package config set-mirror --original https://github.com/maniramezan/SwiftyTerminal.git --mirror <path>`.

## Recording → plan → generated-test pipeline

The code-generation path (a flow, or an older recorded `report.json` → `amoo generate plan` →
`plan.json` → `amoo generate test` → an XCUITest/Espresso file) is mapped in
**[`docs/codegen-pipeline.md`](docs/codegen-pipeline.md)** — read it before changing
`SessionPlanCompiler`, the emitters, or `ToolExecutor` recording.
App-owned generated-test context (base class, helpers, id catalog) is in
[`docs/test-context.md`](docs/test-context.md).

Fidelity rules that span those stages (details in the pipeline doc): selector fields `id` /
`label` / `contains_text` are **all-must-match** constraints, with `parent_id` scoping applied first
(host-side, from the view hierarchy) and `index` / `first` last; an observation (`find_elements`
printing `selected`) never becomes an assertion — only `assert_selected` does; an explicit assertion
is never rewritten into a weaker one (emitters throw, warnings carry a `category`); and generated
XCUITest members are `@MainActor` one by one, not the class, which would break `MainActor`-default
targets. `element_label` on a gesture is a constraint, so compiler-added
naming hints go in `name_hint`.

## Distributable plugin (`plugins/amoo`)

`plugins/amoo/agents/*.md` is the canonical source for the `amoo` and `device-verifier` subagents and keeps
only `name` and `description` in its frontmatter; `make plugin` regenerates the committed
`com.github.copilot/agents/*` and `AmooPluginTests` fails on stale files. Never add a `hooks/` folder to
`plugins/amoo` (Gemini reads `hooks/hooks.json` there). `plugins/amoo-live` is a separate Claude Code-only mod;
run `make mod-check` after editing it. Load `driving-amoo` for main-context device work and delegate bounded
checks to the `amoo` subagent (`amoo-debug` is a subagent name, not a skill). Layout, marketplaces and
delegation rules: [`docs/plugin-distribution.md`](docs/plugin-distribution.md), [`docs/amoo-live.md`](docs/amoo-live.md).

## External Dependencies

`amoo preflight --platform ios|android` checks these; device-only tooling reports `WARN`
rather than `FAIL`, so simulator-only setups still pass.

| Tool | Install | Needed for |
| --- | --- | --- |
| `protoc` | `brew install protobuf` | `make protos` (regenerating `Sources/Protos/Generated`) and the iOS companion's `generate-protos.sh`. **Not** needed for `swift build` / `swift test`. |
| **JDK 17–26** | `brew install --cask temurin@21` | Android companion. The range is the intersection of what the pinned AGP and Gradle accept (versions in `CompanionApps/Android/build.gradle.kts` and `gradle/wrapper/gradle-wrapper.properties`). A JDK outside it fails partway through the build with errors naming neither Java nor the JDK. `make companion-android-build` and `amoo companion` resolve a supported JDK themselves (`scripts/android-jdk.sh` / `Sources/CLI/AndroidJDK.swift`); `JAVA_HOME` only needs setting for a non-standard install location. Do **not** commit `gradle/gradle-daemon-jvm.properties` — it pins and silently downloads one JDK, overriding that resolution. |
| Device Hub | Xcode 27+, plus macOS Accessibility for the app amoo runs in | **`set_posture` on a foldable iOS simulator only** (`Sources/IOSDriver/DeviceHubSupport.swift`; the button pressing is the `MobileDeviceHub` kit). `AMOO_DEVICE_HUB_PATH` picks a copy when several are installed. |
| `iproxy` | `brew install libimobiledevice` | **Physical iOS devices only.** USB tunnel to the companion (`devicectl` has no port forwarding, unlike `adb forward`). Ships in `libusbmuxd`, pulled in as a dependency of `libimobiledevice`. |
| `kotlinc` | `brew install kotlin` | **Optional, test-only.** Real-compiles generated Espresso code, standalone and KotlinTestCommons modes, in `GeneratedCodeCompileTests`. Missing → those tests `XCTSkip`. Also needs a resolved Espresso/JUnit/Hamcrest classpath from `Tooling/espresso-classpath/resolve.sh` (runs `gradle`, network on first run, then caches to `$TMPDIR/amoo-espresso-classpath`). The Swift-side `swiftc -typecheck` check needs only Xcode. |

### Android build stack

AGP 9 / Gradle 9 with AGP's built-in Kotlin (no `org.jetbrains.kotlin.android` plugin, no `android.newDsl` /
`android.builtInKotlin` shims). Read [`docs/android-build.md`](docs/android-build.md) before editing
`CompanionApps/Android/*.gradle.kts`.

## Gotchas

- **Never run a formatter over vendored SPM checkouts.** They live under gitignored
  `build/SourcePackages/checkouts/`, so reformatting them is invisible to git but silently corrupts
  the dependency — this previously stripped `: Sendable` conformances out of `grpc-swift-2` and
  broke the iOS companion build with errors that appeared to originate in the dependency.
  `.swiftformat` excludes these paths; keep it that way. Recover with `git checkout -- .` inside the
  affected checkout.
- `report.json` date handling lives in **one** place — `SessionReport.makeJSONEncoder()` /
  `makeJSONDecoder()` (ISO-8601 *with* fractional seconds). Any offline reader/writer of a report
  must use them, or sub-second timestamp precision is lost and the retry-collapse heuristic
  silently changes its output.

## Conventions

- Follow Swift modern APIs (`async/await`, `@Observable`); **but** tests stay on XCTest.
- gRPC proto files define the shared companion interface contract.
- Keep platform-specific code isolated behind the shared protocols (`Architecture.md`).
- Document public APIs.
- Structured logging: `AmooLogger.forType(Type.self)` from the `AmooLogging` target (OSLog on Apple
  platforms, swift-log on Linux; the API mirrors SwiftCommons' `Logger.forType`, which is not used
  here because it is OSLog-only and its `StringParsable` conformances make `Int.init` ambiguous);
  log before and after async operations and on every error with feature/action/state context via
  `error(_:error:context:)`; never log user data.
- Telemetry is OpenTelemetry: instrument with swift-distributed-tracing (`import Tracing`,
  `withSpan`), put attribute keys in `TelemetryAttribute`, keep span names low-cardinality and never
  record arguments or UI values. The `AmooTelemetry` target owns the tracer and OTLP exporters; the
  OTLP types in `Sources/OTLP/Generated` come from the vendored `Protos/OTLP` via `make protos`.
  See `docs/telemetry.md`.

## Versioning

Bare SemVer, no `v` prefix, anywhere (tags, releases, version strings, SwiftPM pins). Trunk-based
until 1.0 — commit straight to `main`, no feature branches. Confirm any new convention (tag
notation, first version number, branch/commit naming) before creating it.
