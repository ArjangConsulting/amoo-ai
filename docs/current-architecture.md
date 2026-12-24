# Current runtime architecture

This is the implemented module map. `Architecture.md` preserves the broader design and roadmap;
it is not a support certification. `Package.swift` is the source of truth for dependency edges.

```mermaid
flowchart TD
  AI[AI agent or script] --> CLI[CLI: env, device, flow, generate]
  CLI --> Tools[AmooTools: tool catalog and executor]
  Tools --> Sessions[TestSession: recording, persistence]
  Tools --> Drivers[IOSDriver / AndroidDriver]
  Drivers --> Protocol[CompanionProtocol: live gRPC client]
  Protocol --> Companion[iOS XCUITest / Android UIAutomator companions]
  Drivers --> Host[ProcessRunner: simctl, devicectl, adb]
  Sessions --> Reports[report.json]
  Reports --> Compiler[SessionCompiler]
  Compiler --> Plan[StudioProtocol plan types]
  Plan --> Generator[TestCodeGenerator: XCUITest / Espresso]
```

`AmooCore` owns platform-neutral capabilities, selectors, geometry and observations. `Protos`
defines the shared wire contract. Host tools own installation, booting and USB forwarding;
companions own UI access and gestures. `GRPCService` exposes the service adapter. `AuditEngine`
evaluates explicit screen evidence; `WebInspector` handles inspectable WebViews.

`SessionCompiler` is independent of the tool executor. `AmooTools` re-exports it for existing
source clients, while the CLI imports it directly. The plan model currently remains in `StudioProtocol`;
extracting a separate plan model would be a later public API migration.

## Driver contracts

`cli-wrappers` runs platform commands. The `mobile-kits` libraries own reusable device
operations, including Device Hub selection and hinge verification. Drivers translate
platform results into `AmooCore` types. `AmooTools` turns those types into structured
outcomes and recovery instructions. The CLI renders the result.

Foldable drivers implement `DeviceConfigurator.setPosture(_:timeout:)` and return
a verified `PostureChange`. A `nil` timeout selects the driver's default budget.
Drivers without hinge control inherit the unsupported capability response.

Every successful change includes a `PostureObservation`. Its known posture must agree with
the requested and returned values. `PostureDiagnostics` holds backend details such as
Device Hub activity and candidate applications. `DeviceCapabilities` supplies the platform
support shared by discovery and assertion reporting. Hardware availability is checked at runtime.

A driver reads the posture before changing it: a device already there is not touched and
returns `changed: false` with that read.

Use `OperationBudget` across dispatch and verification. Bound reads with
`OperationDeadline.read` and pass the remaining budget to the mutation's transport.
Keep ownership until the mutation returns. Every change that does not end in the requested
posture throws `PostureChangeFailure` with the last observation. `acted` is `false` when nothing
was sent: the budget ran out first (`expiredBeforeChange`) or the control refused (`changeRefused`).
It is `true` once a command may have reached the device, including one that timed out. Distinguish a
known different state (`postureNotReached`) from an unreadable state (`postureUnknown`). A
`DeadlineExceeded` that reaches the tool layer belongs to the caller's own deadline and is reported
as `deadline_exceeded`.

Each driver's tests cover the same four cases: a success carries the read that verified it, an
expired budget sends nothing, a cancelled change sends nothing, and a device that never settles
ends at the budget with `acted: true`.

## Flow variables

`FlowVariableText` (StudioProtocol) is the one `${name}` scanner for calls, validation, execution and
generation; `FlowVariableResolver` (CLI) adds a run's environment lookup. Runs recursively expand
variables and insert environment values literally. Generation uses only file variables and preserves
unresolved references. A called flow expands its defaults in its own scope and leaves passed values
for the caller to resolve.

## Ownership and concurrency

Each `amoo device` call is one process; `amoo env up` leases the device and keeps its companion
running between calls. A device queue serializes device operations; independent device keys can execute concurrently. Lifecycle setup
uses `DeviceAccessRegistry` for process-local ownership and kernel-backed `DeviceAccessLock`
for exclusive control across Amoo processes. `DeviceRuntimeStore` separately tracks companion
lifecycle and saved runtime credentials. See [Device runtimes](device-runtimes.md).

A screen observation derives its context, element list and change token from one scoped hierarchy
RPC. Subsequent calls observe fresh state. Tokens are not snapshot handles: UI changes can still
occur between target resolution and gesture dispatch. Callers should use semantic selectors and
explicit postconditions. The companion refuses ambiguous direct tap/text matches.

Session actions normalize coordinate units to points before recording. Reports redact known secrets
and snapshot codegen intent, including supplied app-owned context JSON. A timer persists pending
history after five seconds and shutdown drains pending writes. The file store uses atomic report
replacement and restrictive artifact permissions. It returns recording health and logs persistence failures without exposing
raw OS errors or user data. Current batching reduces write frequency but still rewrites history;
it is not an append-only journal. Session listing reads lightweight summary indexes with fallback for legacy or stale indexes.
At most 32 successfully persisted closed sessions retain live driver/history objects; older reports
load on demand. Disk artifacts have no automatic deletion policy.

## Validation boundaries

Unit tests exercise contract mapping, routing, compiler semantics, cancellation and redaction.
Companion builds are separate from `swift build`. Strict smoke CI exercises fixture launch,
hierarchy queries, navigation and text entry on simulators/emulators. Physical qualification is
opt-in on dedicated hardware. See [support matrix](support-matrix.md) for configuration and gaps.

Coverage gates currently enforce root 67%, AmooCore 70%, the combined driver/protocol group 74%,
and CLI 45%. The coverage script also prints individual module coverage. These are configured
floors, not a measurement of the current checkout, and there is no automatic one-percent
change-versus-base gate. Raise the floors only from a reproducible covered run.
