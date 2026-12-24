# Command Contract Guide

This repo now treats public commands as a release contract.

## What Is Covered

- Device tools are declared in `Sources/AmooTools/Tools/*`.
- The shared command inventory lives in `Sources/CommandContract/CommandCoverageMatrix.swift`.
- Every public tool must have:
  - a coverage-matrix entry
  - a deterministic or AI classification
  - a release tier
  - a fixture screen
  - an expected assertion

## Naming Rules

- Assistant-facing tools use provider-neutral names.
- Tool names must not use the removed `ai_*` prefix.
- Current canonical assistant tools are:
  - `describe_screen`
  - `suggest_test_actions`
  - `analyze_ai_testability`
  - `find_element_by_description`
- Start a runtime with `amoo env up` and call a tool with `amoo device --runtime-id <id> <tool>`.

## JSON Key Convention

- What agents and flows read and write is snake_case: tool names and arguments (`timeout_ms`), tool
  results (`dispatch_status`, `stage_ms`), flow files (`terminate_app_at_end`, `on_error`), the flow
  `report.json` (`format_version`, `elapsed_ms`), `env` / `doctor` JSON and the flow-extension protocol.
- Documents amoo saves through Swift's own coding are camelCase: the session `report.json`, the
  `plan.json` envelope (`formatVersion`, `compiledPlan`) and the test context. A plan's tool
  `arguments` stay snake_case, as does `refused_steps` in a generated test's provenance sidecar.
- A flow-extension step's arguments belong to the extension; snake_case is recommended.
- An unknown flow or step key fails the flow, and an unknown tool argument fails the call; both name
  the snake_case key when a camelCase spelling of one was given.
- The flow `report.json` carries `format_version` (1 today), raised when a key is renamed or removed.
  Its top-level `verdict` (`pass`, `fail`, `unknown`), `verdict_reason`, `message`, `unknown` and
  `not_run`, and the step status `unknown`, were added in place without a version bump, before 1.0. That is
  backward incompatible for a reader that took `failed == 0` as a pass: an UNKNOWN run also has
  `failed: 0`, so read `verdict`.
- `amoo flow --output-dir` writes `report.json` on every exit it can, before step 1 included, where
  `flow`, `platform` and `port` are left out when unknown. A missing one means the process never got to
  write it ([when that is](device-tools.md#reusable-test-flows)).

## Exit Codes

| Code | `amoo device` | `amoo flow` |
| --- | --- | --- |
| 0 | The call passed. | Every step passed (optional failures allowed). |
| 1 | The call failed. | A step failed, including a failed `precondition=true` assertion, or the flow could not run. |
| 3 | Another session controls the device. | |
| 4 | The tool could not tell (`verdict: unknown`); nothing was asserted. | A step could not tell and no step failed. |
| 64 | Usage error. | Usage error. |
| 130, 143 | | SIGINT or SIGTERM [ended the run](device-tools.md#interrupting-a-flow), whatever its verdict. |

A failure outranks an unknown result, in one run and across `--devices`.

`amoo generate test` exits 0 when it generated the test, 65 when it read the plan but refuses to
generate from it, and 64 for any other error. Most often 65 means steps that did not compile, which
`--allow-incomplete` accepts; [the other causes](codegen-pipeline.md#the---allow-incomplete-gate) need
the plan or the test context fixed.

## Blocking vs Informational

- Blocking release coverage is deterministic command behavior on the repo-owned fixture apps.
- AI flows are informational by default and run in the smoke lane.
- Proto-only or unimplemented commands must stay hidden from the public tool catalog until they are supported end-to-end.

## Contributor Checklist

When adding a new public command:

1. Add the tool definition and executor routing.
2. Add a `CommandCoverageMatrix` entry.
3. Add or reuse a fixture screen/assertion path.
4. Add at least one regression or e2e assertion.
5. Check the public schema with `amoo capabilities --tool <tool>`.

## Entry Points

- iOS: `bash scripts/run-e2e-ios.sh`
- Android: `bash scripts/run-e2e-android.sh`
- Both: `bash scripts/run-e2e-all.sh`

## Adding a Device Tool

Touch four files plus tests:

1. **Declare the tool** in the appropriate group under `Sources/AmooTools/Tools/`
   (`DeviceTools`, `ActionTools`, `QueryTools`, `AuditTools`, or `AssistantTools`).
   Set `name`, optional `title`, `description`, `properties`/`required` for inputs,
   and an `outputSchema` for any tool that returns structured content.
2. Add a dispatch case in `Sources/AmooTools/ToolExecutor+Dispatch.swift`. Return
   `.success(prose, structuredContent: try Value(report))` when the tool has a declared output
   schema so callers can validate against it.
3. **Register the contract** in `Sources/CommandContract/CommandCoverageMatrix.swift`
   with the right `channel` (`.tool` for catalog tools, `.cli` for top-level `amoo …`
   commands), `kind`, `releaseTier`, fixture screen, and expected assertion.
4. **Update tests**:
   - Tool name and schema assertions in `Tests/AmooToolsTests/AmooToolsTests.swift`
     (`testToolNamesAreExposed`, `testToolDefinitionsHaveSchemas`).
   - Driver-level execution test in the same file, using `MockDriver` or
     `AuditMockDriver` depending on what the tool touches.
   - Use `scripts/ci/cli-smoke.py` for device-free checks of the packaged binary.

For assistant-facing tools, also add the prose formatter in
`Sources/AmooTools/AssistantReports.swift` alongside the matching `Codable` report
struct so structured content stays in sync with the declared `outputSchema`.
