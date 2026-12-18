# AI-driven verification

Amoo uses one typed tool catalog for CLI argument validation, CLI tool help, and machine-readable
schema queries. Discover once per binary/runtime, then query individual
contracts as needed:

```sh
amoo capabilities --command device --platform ios
amoo capabilities --tool find_elements
amoo capabilities --runtime-id <runtime>
```

`amoo device get_capabilities` answers the same queries as a tool call, with optional `tool` and `platform`.
Discovery does not boot, install, launch, or acquire a device. It reports the binary version,
binary identity, invocation options, assertion support, and an optional runtime identity. CLI
runtime state is labeled `state_source=stored`; use `device_health` or scoped doctor for live health.
Platform defaults describe the standard provider. A managed session reports its actual inspector
configuration and active catalog availability; custom providers default to unknown support. Conditional support requires the
applicable property on the matched element. Unsupported native state, missing elements, and
observed assertion mismatches have distinct result fields.

## Structured invocation

Pass arguments as `key=value` argv without a shell, or save them as JSON:

```json
{"label":"Account settings","limit":12,"response_mode":"compact"}
```

```sh
amoo device --runtime-id <runtime> --json find_elements --arguments-json @arguments.json
amoo device --runtime-id <runtime> find_elements 'label=Account settings'
```

`--arguments-json` accepts an object or `@path`, up to 64 KiB. Arrays/objects retain their JSON
representation for existing structured tools such as `run_steps`. Duplicate argument keys across
invocation sources, nulls, unknown keys, invalid values and missing required arguments are rejected.
Machine errors identify `argument`, give an `example`, and report `dispatch_status=not_dispatched`.
All batch steps are validated before the first mutation. Runtime ownership remains mandatory.

A gesture's `dispatch_status` says whether it reached the device: `completed`, `not_dispatched` (a
failure before anything was sent, such as `tap_element` failing to read its target, so a retry is
safe) or `unknown` (the gesture may have landed; inspect the screen before retrying). `tap_element`,
`set_text` and `fill_field` retry a read that raced a hierarchy still changing (Android's
"Accessibility hierarchy changed during capture") until their `timeout_ms`, 5 seconds by default.
`set_text` / `fill_field` with `timeout_ms` also wait that long for the field to appear; a miss is
`element_not_found` (`failure_kind: selector_miss`), a hidden or disabled field is
`element_not_actionable`, and both are `not_dispatched`. A failure after the write began stays
`unknown`. A `swipe_in_direction` whose `element_id` / `element_label` matched nothing is
`element_not_found` and `not_dispatched` too; it never falls back to swiping the screen's centre. It
keeps looking for its element for `timeout_ms` (2 seconds by default) before failing, since a tree can
show only the application element for a moment after a system sheet closes.

`timeout_ms` bounds only the selector look, including the retries after a raced read. The hittable,
effect and expectation checks have their own budgets, and a failure is followed by reads that explain
it, so a step can take longer. An `optional` flow step skips that follow-up, so it fails at about its
`timeout_ms`; its result says `"failure_follow_up": "skipped"`. The results of `tap_element`, `set_text`, `fill_field`,
`swipe_in_direction`, `dismiss_keyboard` and `assert_selected` carry `stage_ms`, the milliseconds per
stage: `prepare`, `run`, `system_dialog` (after a failure, returned or thrown, looking for a system
dialog to answer and, when `dismissed_dialog` says one was, running again), `diagnostics` and `total`.
`run` is split further:

- `tap_element`: `resolve`, `gesture` and `checks`; `gesture` includes the pre-tap read an
  `expect_*` takes. `system_dialog_precheck`, part of `resolve`, is the time spent looking for, and
  answering, a system dialog in front before the tap, with `dismiss_system_dialogs` on. When its deadline cuts the step off before the gesture (`deadline_exceeded`,
  `not_dispatched`), `stage_ms` keeps `resolve` and adds `read_in_flight`, how long the read the
  deadline cut off had run, and the result carries `resolve_reads` (reads that completed) and
  `deadline_stage` (`resolve`, `hittable_check` or `settle`).
- `set_text` / `fill_field`: `resolve` (finding the field, of which `field_wait` is spent on reads
  that found no visible, enabled field yet and `capture_retry` on reads that raced a changing tree),
  `write` and `verify` (reading the value back, up to 3 seconds).
- `dismiss_keyboard`: `find`, `gesture` and `confirm` (reading the keyboard until it is hidden, up to
  2 seconds for its hide animation). A keyboard still up after that is a failure with
  `dispatch_status: completed`, `keyboard_visible: true` and `keyboard_checks`. With
  `method=return`, `return_method` says whether the keyboard's own return key was tapped
  (`keyboard_key`) or, with no such key found, a hardware Return was sent (`hardware_return`), which
  can leave a SwiftUI search keyboard up. With `hardware_return`, `return_key_candidates` lists what a
  read of the screen held that looked like a return key (`id`, `label`, `type`, `visible`), and how
  many elements it read.
A `response_mode=compact` success leaves it out. With a runtime, a failed action or assertion also
carries `failure_screenshot`, the screen it left, saved in the run's folder
([run screenshots](device-runtimes.md#run-screenshots)).

`amoo device --help` renders tool signatures from the installed tool definitions rather than a
second hand-maintained argument list. `--runtime-id` and `AMOO_RUNTIME_ID` are the supported CLI
ownership credentials. The historical `--lease` spelling is rejected.

## Startup and recovery

`start_session.startup` separates installation, launch receipt, semantic readiness and rendered
readiness. `device_launch_app.launch` returns the same launch receipt, and `env up.app` retains it.
Receipts contain the app identity, `fresh_process`, environment delivery mechanism and key names,
and `arguments_delivery` with `argument_count`; they do not expose environment or argument values. Standard iOS launches replace the running process and
deliver process environment. Configured Android launches force-stop before starting and deliver
Intent extras, including argument-only launches. App support is required to consume those extras.
Unknown providers report null fresh-process status and unknown delivery. Host delivery does not
establish that the app consumed a flag or reached a business postcondition.

A hierarchy containing only its root remains semantically empty. Startup reports unverified
semantic readiness after its bounded wait; rendered readiness stays unverified until appropriate
evidence is inspected. Empty observations and selector misses include foreground/target identity,
bounded recovery guidance, and, for a scoped miss, at most twelve available controls. They leave
navigation status unassessed. A content error can coexist with functioning navigation.

An explicitly owned stale or unresponsive CLI runtime can recover in place:

```sh
amoo env up --platform ios --runtime-id <runtime> --json
amoo env up --platform ios --runtime-id <runtime> --app <App.app> --app-id <id> --json
```

Recovery preserves the runtime ID, endpoint, device and app data, and reports `recovered` and
`recovery_ms`. Only the verified companion belonging to that runtime is stopped. Active device
locks and other owners still prevent recovery. Failed stop/start/preparation retains ownership
for diagnosis or retry. A runtime the companion cannot recover from is released with `amoo env down` and
leased again with `amoo env up`.

## Required coverage

Required coverage lives in a session, and only a long-lived process such as `amoo studio serve`
holds one. `amoo device` and `amoo flow` run one call per process and take no session, so they
accept neither `session_id` nor `check_id`; there, an assertion's own result (`passed`,
`failure_kind`) is its verdict.

Declare every required check at managed startup:

```json
{"app_id":"com.example.app","platform":"ios","checks":["content","navigation","checked"]}
```

Attach `check_id` to an explicit assertion. Successful dispatch, observations and screenshots do
not complete a check. A native property unsupported by the provider/element yields blocked
coverage; an observed property mismatch yields failed coverage. Unattempted checks remain untested.
Each check retains an outcome, reason, and reference to its recorded action evidence. The ledger,
assertion payloads and metrics persist in `report.json`; ordinary app reinstall does not reset them.

`get_verification_report` returns compact coverage and measured costs, including after session
closure. `end_session` also returns the derived verification status when checks were declared.

| Overall status | Rule |
| --- | --- |
| `fail` | An observed required assertion failed |
| `pass` | Every required check passed |
| `partial` | Some required checks completed and coverage remains missing |
| `blocked` | No required check completed, including an empty requested set |

The compact external `AgentRunReport` remains version 2. Passed/failed assertions populate
`coverage.evaluated`; blocked/untested checks populate `coverage.notEvaluated` with reasons.
`validate-report` compares against the caller's original IDs and rejects an inconsistent overall
status, including partial coverage submitted as pass or blocked. `done` is reserved for observations
without required verification checks. Sealed evidence binds content and scope; a report validator
cannot independently establish the meaning of arbitrary images or agent-authored evidence.

## Compact execution and measurements

`find_elements` remains paginated and bounded. `response_mode=compact` removes duplicated human
text and redundant `bounds`/`semantics` objects, retaining identity, state, values, hit points and
pagination. Explicit assertion proof fields remain identical in full and compact modes. A
successful compact `tap_element` also omits fields that hold their default: a missing
`postcondition_verified` or `hittability_checked` means `false`, a missing `visual_change` means
`unverified`, a missing `target_state` means unavailable and a missing `element_label` means empty.
The session report still records every field.

`run_steps` keeps its twenty-step limit. A batch of only assertions and screenshots runs every step
by default, so one failed check does not hide the others; a batch with any action stops at its first
failure, since later steps would act on the wrong screen. `continue_on_error` overrides either
default, never converts an error into success, and is echoed in the result. Its default
`result_mode=compact` includes assertion proof, error classifications, screenshot paths and
dimensions. `result_mode=full` retains full structured results and content.
Batch results distinguish attempted, successful, failed and unattempted operations.

Screenshots are always saved to a file (`output`, or a temporary file reported as `saved_path`, even
when the image is also returned) and return no inline image unless `return_image=true` or the
project's [`screenshots`](credentials.md#screenshot-defaults) defaults say so; a project `scale`
shrinks the default capture further. They default to one image pixel per point (iOS) or
density-independent pixel (Android), scaled on the device; `scale` (a fraction of native pixels,
`1` for native) overrides it. Results report actual decoded dimensions, `image_scale`, saved paths,
byte counts and scaling status (`applied_on_device`, `applied`, `not_requested`, `unavailable`).
Unavailable scaling keeps the original image and says so. Screen tokens support semantic change assertions; hierarchy deltas
are not advertised. Pixel review and model choice remain agent guidance.

Metrics count serialized tool result payload bytes (text, structured content and base64 for
inline images). `clientCalls` counts external calls; `operations` counts executed device
operations, including individual batch steps. Raw inline image bytes and saved image bytes are
separate, and image dimensions are measured per capture. Setup and app recovery operations use
monotonic milliseconds. A verification-report response contains metrics through preceding calls;
the next snapshot includes that report call. These are host measurements, not model-token estimates.

Legacy key=value invocations, full responses and stop-on-error batches remain supported. Validation
now rejects ignored arguments; migrate callers to the discovered schema. Existing session reports
without coverage/metrics still decode. New launch-reporting and inspector-provider protocols have
defaults for custom drivers, which report unknown guarantees rather than assuming support.

## Regression evidence

`VerificationReliabilityTests` exercises multiword selectors, recovery diagnostics, unsupported
checked state, independent navigation after a content failure, coverage persistence, and equivalent
full/compact assertions. `StructuredVerificationTests` covers CLI JSON/argv selectors and validation
before device access. `DeviceRuntimeRecoveryTests` covers reinstall/recovery with stable identity,
active ownership locks and failed cleanup. `AgentReportValidationTests` rejects partial pass claims.
The simulator/ADB launch tests check fresh-process command ordering and environment propagation;
`ScreenshotScalerTests` verifies a saved 200×100 image becomes 100×50 without inline image output.

The paired verification fixture measures full sequential calls versus compact queries plus batching
on the same binary and deterministic driver. It is not a replay of a live application run. Both
execute four device operations and complete two of three required checks: content fails, navigation
passes, and checked state remains blocked. The test prints exact payload bytes, external call counts,
setup/recovery timings and coverage for review. No model-token savings are inferred.

The measured fixture on the implementation build produced the following result payloads:

| Measure | Full sequential | Compact query + batch |
| --- | ---: | ---: |
| Result payload bytes | 29,235 | 12,934 |
| Client calls including startup | 5 | 3 |
| Device operations | 4 | 4 |
| Completed required checks | 2/3 | 2/3 |
| Scenario result | fail | fail |

Payload bytes fell 55.76%, with equivalent assertions. A separate continuation regression increased
completed coverage from 1/3 to 2/3 after a content failure; the remaining unsupported check stayed
blocked and the overall observed failure remained fail. Injected setup/recovery clocks measured
0 ms; these fixtures establish instrumentation and correctness, not real-device speedups.
