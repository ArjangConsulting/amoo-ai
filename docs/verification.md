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

`--arguments-json` accepts an object or `@path`, up to 64 KiB. Array and object values keep their
JSON representation. Duplicate argument keys across invocation sources, nulls, unknown keys, invalid
values and missing required arguments are rejected. Machine errors identify `argument`, give an
`example`, and report `dispatch_status=not_dispatched`. Runtime ownership remains mandatory.

A gesture's `dispatch_status` says whether it reached the device: `completed`, `not_dispatched` (a
failure before anything was sent, such as `tap_element` failing to read its target, so a retry is
safe) or `unknown` (the gesture may have landed; inspect the screen before retrying). `tap_element`,
`set_text` and `fill_field` retry a read that raced a hierarchy still changing (Android's
"Accessibility hierarchy changed during capture") until their `timeout_ms`, 5 seconds by default.
`set_text` / `fill_field` also wait that long for the field to appear, so a fill right after a launch
does not race the first frame; a miss is
`element_not_found` (`failure_kind: selector_miss`), a hidden or disabled field is
`element_not_actionable`, and both are `not_dispatched`. A failure after the write began stays
`unknown`. When the capture that explains a selector miss holds a visible element the selector matches,
`selector_hint` says the element appeared after the lookup and suggests a longer `timeout_ms` or a
`wait_for`. A `swipe_in_direction` whose `element_id` / `element_label` matched nothing is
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
Intent extras, including argument-only launches. Environment entries are string extras under their own
keys. One launch argument is the string extra `arg`; several are one string extra `args` holding a JSON
array, read with `org.json.JSONArray(intent.getStringExtra("args"))`; see
[launch arguments](device-tools.md#launch-arguments-and-environment). App support is required to consume those extras.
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

## Assertion verdicts

An explicit assertion's own result is its verdict: `passed`, and on a failure `failure_kind`, which
tells an observed mismatch (`assertion_mismatch`) from a property the provider or element does not
expose (`unsupported_property`) and a read that failed (`observation_failed`). Successful dispatch,
observations and screenshots prove nothing about the app's state.

A call has one of three verdicts. It passed (exit 0), it failed (exit 1), or the tool could not tell
whether its condition held: then the result carries `"verdict": "unknown"`, `amoo device` exits 4 and
a flow stops there with an UNKNOWN verdict. Unknown means not evaluated: report what the result's
`recovery` asks for, never retry it into a pass and never report it as an app failure. A failed
assertion called with `precondition=true` is a failure with `"failure_class": "precondition"`: the
setup it checks did not hold, so the app was never judged, and a flow stops on it whatever `on_error`
says. Exit codes and the flow's `Verdict:` line: [device tools](device-tools.md#reusable-test-flows).

## Agent run reports

The compact external `AgentRunReport` remains version 2. Passed/failed assertions populate
`coverage.evaluated`; blocked/untested checks populate `coverage.notEvaluated` with reasons.
`validate-report` compares against the caller's original IDs and rejects an inconsistent overall
status, including partial coverage submitted as pass or blocked. `done` is reserved for observations
without required verification checks. Sealed evidence binds content and scope; a report validator
cannot independently establish the meaning of arbitrary images or agent-authored evidence.

An agent reviews the evidence it captured for a check before reporting it as not evaluated. The optional
`findings` (absent when there were none, so version 2 reports without it stay valid) list friction amoo
itself caused: at most 16 entries with exactly `tool`, `problem` and `workaround`, each at most 400
characters, `tool` and `problem` not blank. They never affect status, verdict or coverage.

## Compact execution and measurements

`find_elements` remains paginated and bounded. `response_mode=compact` removes duplicated human
text and redundant `bounds`/`semantics` objects, retaining identity, state, values, hit points and
pagination. Explicit assertion proof fields remain identical in full and compact modes. A
successful compact `tap_element` also omits fields that hold their default: a missing
`postcondition_verified` or `hittability_checked` means `false`, a missing `visual_change` means
`unverified`, a missing `target_state` means unavailable and a missing `element_label` means empty.
The session report still records every field.

Screenshots are always saved to a file (`output`, or a temporary file reported as `saved_path`, even
when the image is also returned) and return no inline image unless `return_image=true` or the
project's [`screenshots`](credentials.md#screenshot-defaults) defaults say so; a project `scale`
shrinks the default capture further. They default to one image pixel per point (iOS) or
density-independent pixel (Android), scaled on the device; `scale` (a fraction of native pixels,
`1` for native) overrides it. Results report actual decoded dimensions, `image_scale`, saved paths,
byte counts and scaling status (`applied_on_device`, `applied`, `not_requested`, `unavailable`).
Unavailable scaling keeps the original image and says so. Screen tokens support semantic change assertions; hierarchy deltas
are not advertised. Pixel review and model choice remain agent guidance.

A session's metrics (`verificationMetrics` in `get_session_report` and `report.json`) count
serialized tool result payload bytes (text, structured content and base64 for inline images).
`clientCalls` counts external calls; `operations` counts executed device operations. Raw inline
image bytes and saved image bytes are separate, and image dimensions are measured per capture.
Setup and app recovery operations use monotonic milliseconds. A report contains metrics through the
preceding calls; the next snapshot includes the call that read it. These are host measurements, not
model-token estimates.

Key=value invocations and full responses remain supported. Validation rejects ignored arguments;
migrate callers to the discovered schema. Existing session reports without metrics still decode.
New launch-reporting and inspector-provider protocols have defaults for custom drivers, which report
unknown guarantees rather than assuming support.

## Regression evidence

`VerificationReliabilityTests` exercises multiword selectors, recovery diagnostics, metrics
persistence, and equivalent full/compact assertions. `StructuredVerificationTests` covers CLI
JSON/argv selectors and validation before device access. `DeviceRuntimeRecoveryTests` covers reinstall/recovery with stable identity,
active ownership locks and failed cleanup. `AgentReportValidationTests` rejects partial pass claims.
The simulator/ADB launch tests check fresh-process command ordering and environment propagation;
`ScreenshotScalerTests` verifies a saved 200×100 image becomes 100×50 without inline image output.
