# Device tools

What `amoo device <tool>` and `amoo flow` do, tool by tool. Machine-readable discovery, launch
receipts, assertion verdicts and measured execution are in [AI-driven verification](verification.md).

amoo is a CLI. It does not run an AI provider: an agent (or a person, or a script) leases a device and
calls tools, and amoo answers each call with one JSON object.

## What amoo does not do

These are deliberate. Check this list before asking for one of them.

- **Choose between matches.** A selector that matches several elements fails with `ambiguous_selector`
  and lists each candidate's id and tap point. amoo never merges matches or picks the one that looks
  right, even when they share an id, label and frame. Name the one you mean (`id`, `parent_id`,
  `index`, `first=true`), or give the app's controls distinct accessibility ids. The only exception is
  a control and the text inside it that repeats its label, which are one thing on screen and resolve
  to the control.
- **Judge whether a tap did what you meant.** amoo knows where it tapped, not what you intended.
  State the outcome with `expect_id`, `expect_label` or `expect_contains_text` (`expect_absent=true`
  for something that should close). A flow step fails when that outcome doesn't happen.
- **Repeat a gesture that was delivered.** A tap or swipe the device accepted is never sent again,
  including when a system prompt hides its result: `dismiss_system_dialogs` answers the prompt and
  checks the expectation again instead.
- **Wait for animations unasked.** A dialog or sheet that is still animating in can drop a tap.
  Let it settle before tapping it: in a flow, a `wait_for` step with `idle: true`; from `amoo device`,
  `take_screenshot settle_timeout_ms=1500 return_image=false`, which returns once two frames match.
- **Know what a system bar's touch area covers.** iOS's floating bottom toolbar takes touches a little
  above what it draws, and the accessibility tree does not report that area. A row resting just above
  the toolbar can pass `scroll_to_element` and `check_hittable=true` while the tap goes to the
  toolbar. amoo does not guess that area's size. State the outcome with `expect_*` so a swallowed tap
  fails the step, and keep tappable content clear of the bar in the app (a list that stops above the
  toolbar rather than scrolling under it).

## Prerequisites

```bash
amoo env up --platform ios --device <udid> --app-id <bundle-id> --json
amoo device --runtime-id <runtime> --json <tool> key=value ...
amoo env down --runtime-id <runtime> --json
```

`env up` leases a simulator or emulator, starts its companion on a free port, and prints the
`runtime_id`; `--runtime-id` (or `AMOO_RUNTIME_ID`) then supplies the platform, device and port to
`amoo device` and `amoo flow`; a stale `AMOO_RUNTIME_ID` is an error, not a silent fallback to a booted
device, and the flags go after the subcommand. `amoo device` with no tool lists every tool and its arguments, and
`amoo capabilities --tool <tool>` prints one schema. Without `--tool`, its `codegen` object says what
`amoo generate` carries over from a flow (`pre_launch_steps`: extension steps before the first launch
run before it in a generated test; `pre_launch_hook`: the XCUITest context's `preLaunchHook` holds them
under a harness that launches the app; `member_dedupe`: a member several emit replies declare alike is
declared once; `declared_checks`: what an extension's step depends on is read from its
[description](flow-extensions.md#describing-steps)). Its `failure_kinds` lists every `failure_kind` amoo itself writes in a result; a flow
extension's steps can add [their own](flow-extensions.md#a-steps-result). Both companions bind IPv4 loopback; remote network exposure is not a supported deployment mode. Physical devices need USB forwarding; see
[prerequisites](prerequisites.md).

Install the CLI with `brew install arjangconsulting/tap/amoo`; no source checkout is required.

## Adaptive Android emulator controls

Use `device_wake` when a screenshot reports `screen_state=off`. It verifies that the display is
awake and reports `locked` when the keyguard is still present. It does not dismiss the lock screen
or relaunch the app. Android puts a locked display back to sleep after about 10 seconds, so a
`locked` result is not stable: unlock the device (or keep it unlocked) before layout checks.
`device_wake unlock=true` additionally dismisses a swipe (or no-credential) keyguard and verifies the
display is on. When the device is protected by a PIN, pattern or passphrase it fails with
`credential_required`; amoo never types or reads credentials, so ask the person holding the device to
unlock it and retry. This applies to physical devices as much as emulators.
Follow it with an app visibility assertion before evaluating layout.

Android `device_health` independently probes the host ADB transport, an Android shell command,
and companion RPC. `failure_scope=device_execution` identifies an unresponsive guest even when
the ADB server and companion listener respond. Timeout results include these independent probes
when available; app and render readiness remain separate.

`device_shutdown` waits for the emulator process to exit and its ADB serial to disappear. A
shutdown acknowledgement is insufficient. If verification times out, amoo reports failure and
does not claim the AVD is safe to restart. Boot also checks host registrations before launching
another instance of an AVD that is absent from ADB. No AVD data or lock files are deleted.
If the console is unresponsive, shutdown can send SIGTERM to the host PID after rechecking that
it still identifies the selected emulator. It still verifies both process exit and ADB disconnect.

For a snapshot-related emulator failure, stop its runtime, verify `device_shutdown`, then use
`amoo env up --platform android --avd <name> --cold-boot`. This bypasses snapshot loading and
saving while preserving installed apps and their data. The flag rejects already running AVDs,
including one adb reports as offline, and names the command that stops it
([An Android device adb cannot reach](device-runtimes.md#an-android-device-adb-cannot-reach)).

`set_posture posture=closed|half_opened|opened` changes a foldable emulator's hinge posture
and waits for Android's committed device state; it also folds an iOS simulator
([Folding a device](#folding-a-device)). `set_display_preset preset=phone|unfolded|tablet`
changes a resizable emulator's display, verifying the dimensions and density advertised by that
emulator. Both tools are available through `amoo device` and in flows.
Re-query elements after each transition because the layout, active display, and coordinates can change.

These controls use the [Android emulator console commands](https://developer.android.com/blog/posts/emulator-control-for-adaptive-app-development).
They reject physical devices and unsupported emulator configurations. A successful result verifies
device configuration; use app assertions or WebView observations to check playback and document
continuity. Native XCUITest/Espresso export excludes `set_display_preset` with a warning that blocks
complete test generation. Posture steps (`set_posture`, `assert_posture`) are left out of a generated
test without blocking it; see [Posture steps in generated tests](#posture-steps-in-generated-tests).

Android hierarchy captures are serialized within the companion. When a child disappears during a
capture or no window root is available, the companion makes up to three complete capture attempts
with a short backoff for window registration. Exhausted retries remain an error rather than an
empty element list, so absence assertions cannot pass on an incomplete tree.

## Reading a foldable's posture

`get_posture` reads a foldable's hinge posture from the host, with no companion running:

```sh
amoo device --runtime-id <id> --json get_posture
```

Its `structured` result:

```json
{ "posture": "closed", "posture_status": "known", "candidates": ["closed"],
  "source": "simulator_hinge_log", "settable": true, "read_attempts": 1, "active_display_stale": true,
  "evidence": { "hinge_state": "Closed", "hinge_line_time": "2026-12-18 23:47:17.511",
                "hinge_read_window": "2m", "hinge_reads": "1",
                "display_count": "2", "cover_display_active": "false", "inner_display_active": "true" } }
```

It never guesses. When the source cannot settle on one posture, `posture` is `"unknown"`,
`posture_status` is `"indeterminate"`, `candidates` lists every posture still possible and `reason`
says why. That is still a successful read (exit 0); only a device with no posture at all fails, with
`unsupported_capability`.

| Platform | Source | What it can tell |
| --- | --- | --- |
| iOS simulator | SpringBoard's hinge line, `xcrun simctl spawn <udid> log show --predicate 'process == "SpringBoard" AND eventMessage CONTAINS "Sending MagicPose event to client"'` | The last line's `hingeState`: `Closed`, `PartiallyOpen`, `OpenFlat` give `closed`, `half_opened`, `opened`. The last 2 minutes are read first (10 s deadline), then the whole boot (30 s). A line under 1 s old is read once more; two such reads that disagree give all three, `reason: transitional`. No line since boot, a line this build cannot parse, or a failed or timed-out read: all three, `reason: read_failed`. Another `hingeState` value: all three, `reason: unrecognized_state`. `devicectl device info displays` is read too, only to refuse a one-display simulator and as evidence. |
| Physical iOS foldable | `xcrun devicectl device info displays` | Cover display active, inner off: `closed`. Anything else rules nothing out: inner active is `reason: indistinguishable` (a closed device can keep reporting its inner display active), both or neither active is `reason: transitional`. One display: unsupported. Not tested on hardware. |
| Android emulator or device | `adb shell cmd device_state state` | The committed state `CLOSED`, `HALF_OPENED` or `OPENED`. Another committed state on a device that offers fold states: all three, `reason: unrecognized_state`. A device without fold states, or without the `device_state` service: unsupported. |

`devicectl`'s `active` flag names the display of the last layout the device published, and after
some Open to Closed transitions none is published, so a closed simulator can go on reporting its
inner display active until an app comes to the front. On a simulator the hinge line decides and the
display read never overrides it: `active_display_stale` is `true` when the two disagree, `false` when
they agree, and absent when either named no posture (or on Android and physical iOS devices).

A failed or timed-out host read gives all three candidates with `reason: read_failed` and the error
in `evidence.error` (a failed simulator display read is kept as `evidence.displays_error`). `transitional` and `read_failed` are read once more after a second
(`read_attempts: 2`). `reason: device_not_resolved` means no device was named and the host saw none or
several, so it read nothing: pass `--runtime-id`. `settable` is `true` only where `set_posture` works:
an Android emulator, or an iOS simulator while Device Hub can be used ([Folding a device](#folding-a-device)).

`get_posture` is an observation: in a recording or flow it is diagnostic evidence, and test
generation treats it as not applicable rather than as a missing step.

## Requiring a posture

`assert_posture expected=closed|half_opened|opened` checks that a foldable is in one posture, read
as `get_posture` reads it (no companion needed):

```sh
amoo device --runtime-id <id> --json assert_posture expected=closed
```

| Read | Verdict | Exit | `code` / `failure_kind` |
| --- | --- | --- | --- |
| Settles on the expected posture | pass | 0 | |
| Settles on another posture | fail, `failure_class: "precondition"` | 1 | `posture_mismatch` |
| Cannot tell (`posture` would be `unknown`) | unknown | 4 | `posture_unknown` |
| The device has no posture | fail | 1 | `unsupported_capability` / `posture_unsupported` |

`expected` takes exactly one posture. The result carries `expected`, `observed` and every
`get_posture` field (`candidates`, `reason`, `source`, `evidence`, `read_attempts`). An unknown
result never counts as a pass or an app failure; its `recovery` lists what settles it: read the
posture again with `get_posture`, put a `set_posture` step before the assertion, or fold the device
by hand and run again. In a flow, a mismatch stops the run like any failed precondition and an
unknown ends it `UNKNOWN`. `amoo flow check` refuses `"optional": true` on `assert_posture`
(`optional_gate`): an optional gate gates nothing.

## Folding a device

`set_posture posture=closed|half_opened|opened` folds an Android emulator through its console and an iOS
simulator through Xcode's Device Hub, then reads the posture back. Physical devices cannot be folded
from the host: Android reports `unsupported_capability`, and iOS reads the posture and succeeds only if
the device is already there.

```sh
amoo device --runtime-id <id> --json set_posture posture=closed
```

`timeout_ms` bounds the first read, the change and its read-back: 180000 by default on iOS, because the
first fold of a new simulator can take a minute and a half (later ones take seconds), and 5000 on an
Android emulator. On a busy Mac the first iOS read alone can take 30 seconds, so a short `timeout_ms`
usually ends before anything is pressed.
Both platforms read the posture first and leave a device already there alone (`changed: false`). A
failure says in `acted` whether anything was sent to the device: `false` when the budget ran out first
or the emulator console refused (`change_refused`), `true` once a command or press was sent. After one, a
different posture at the deadline is `posture_not_reached` and no readable posture is `posture_unknown`.
Check `get_posture` before retrying.
No press or window read starts after that budget; only cleanup does: an Accessibility call Device Hub has
not answered yet (2 seconds), putting its selection back (about 10 seconds, only when it was changed) and the
screenshot of a failed call (3 seconds). Give the command running amoo a limit above it, such as 240 seconds: killing amoo
mid-fold leaves the device and Device Hub as they were at that moment.

### Folding an iOS simulator

No command-line tool moves the hinge, so amoo presses Device Hub's Closed, Partially Open and Open
buttons through macOS Accessibility. It needs Xcode 27 or later, a desktop session, and Accessibility
granted to the app amoo runs in (System Settings > Privacy & Security > Accessibility).
`amoo preflight --platform ios` reports this as `ios.device-hub-posture`.

- The hinge is read first. A simulator already in the posture is not touched: `changed: false`.
- Device Hub is started when it is not running, and is left running. When it runs with its main window
  closed, a new one is opened behind the front app's window and stays open (`window_reopened: true`).
- Device Hub's selected device changes for a few seconds and is put back, also when the fold fails. When
  that was needed and failed, `selection_restore_failed` is `true` and a warning says so: Device Hub may
  still show this simulator, and the next fold tries again.
- After closing, the inner display can stay active. amoo then presses Partially Open and Closed once
  more. If that does not help, the result is still a success, with `active_display_stale: true` and a
  warning: launch the app under test next, which makes the cover display active.

amoo uses the copy of Device Hub that is running. When none is running it launches the one inside the
Xcode that `xcode-select -p` names, or the only installed copy. When several copies are running, or several
are installed and none is inside that Xcode, it fails with `device_hub_multiple_copies` and lists them in
`device_hub.candidates`. Choose with an environment variable:

```sh
export AMOO_DEVICE_HUB_PATH=/Applications/Xcode.app/Contents/Applications/DeviceHub.app
```

| Outcome | Verdict | Exit | `code` / `failure_kind` |
| --- | --- | --- | --- |
| Already in the posture, or folded and read back | pass | 0 | |
| Folded, but the hinge settled elsewhere | fail, `failure_class: "precondition"` | 1 | `postcondition_failed` / `posture_not_reached` |
| Known to be in another posture, and nothing was pressed | fail, `failure_class: "precondition"` | 1 | `posture_not_controllable` / one of the names below |
| The hinge cannot be read | unknown | 4 | `posture_unknown`; `blocker` names what stopped the press, if anything |
| The device has no posture | fail | 1 | `unsupported_capability` / `posture_unsupported` |

A success carries the `get_posture` fields, `requested`, `observed` and `changed`, and
`method` when the device was moved: `device_hub` for a press, `emulator_console` on Android, where the
result also has the screen state, foreground app and viewport. A failure adds `acted`
and `recovery`, the steps that fix it. When a Device Hub session ran, also one that failed or ended
before a press, both carry a `device_hub` object: `window`, `launched`, `window_reopened`,
`selection_changed`, `selection_restored`, `selection_restore_failed`, `press_attempts`,
`accessibility_retries`, `lock_wait_ms`, `recovery` (on a success: `none`, `reclosed`, `failed` or
`not_attempted`) and `app_version`, each present when known. `selection_restored: false` alone needs no
attention: nothing was selected before, or someone picked another device meanwhile.

| `failure_kind` | Cause |
| --- | --- |
| `change_refused` | The Android emulator console answered `KO`. |
| `posture_not_reached` | With `acted: false`, the time budget ran out before anything was sent; with `acted: true`, the hinge settled elsewhere. |
| `accessibility_not_granted` | The app amoo runs in may not use Accessibility. |
| `desktop_session_missing` | amoo runs outside the Mac's desktop session, for example over ssh. |
| `unsupported_host` | The host is not a Mac. |
| `device_hub_not_running` | Device Hub is not installed or did not start. |
| `device_hub_multiple_copies` | Several copies are running or installed and amoo cannot tell which to use, or another copy than the chosen one is running. |
| `device_hub_invalid_copy` | `AMOO_DEVICE_HUB_PATH` cannot be used. |
| `device_hub_busy` | Another process is pressing its buttons. |
| `device_hub_device_not_shown` | Device Hub does not list the simulator, or its main window was closed and a new one could not be opened. |
| `device_hub_name_ambiguous` | Two simulators share the name, so the wrong one could be folded. |
| `device_hub_controls_missing` | Device Hub shows no fold buttons for the device. |
| `device_hub_selection_changed` | Someone selected another device meanwhile. |
| `device_hub_timeout` | The time budget ran out, or Device Hub kept not answering. |
| `device_hub_accessibility_error` | Device Hub answered an Accessibility call with an unexpected error. |

### Posture steps in generated tests

A generated XCUITest or Espresso test can neither fold a device nor read its hinge, so the compiler
leaves `set_posture` and `assert_posture` out of the plan with a `device_state_untranslatable`
warning (kind `notApplicable`), and `amoo generate test` prints that the test cannot be accurately
translated to code. Generation is not blocked; run the generated test with the device already in that
posture.

## Reusable test flows

Keep deterministic smoke tests in a checked-in `*.amoo.json` file and run the whole sequence over
one companion connection:

```bash
amoo flow Examples/sign-in.amoo.json
```

`amoo flow check <file> [--var name=value]... [--json]` lists every problem a run would refuse the
flow for or fail a step on, without a device or runtime: unknown flow and step keys, unknown tools,
arguments a tool does not take, values or combinations of arguments it rejects (the tool's own checks, with
the run's message), and `${name}` references that neither `vars`,
`--var` nor the environment define (`${device}`, `${output_dir}` and `${evidence_dir}` count as defined; a run sets the last two from
`--output-dir`, and the flow's `vars` or `--var` may point `${evidence_dir}` elsewhere). It asks each
extension the flow uses which steps it offers, as a run does; since an extension may also set
variables, an undefined `${name}` in a flow that uses one is only a warning. It exits 0 with no
problem and 1 with any; `--json` prints `{"ok", "flow", "findings": [{"severity", "code", "step",
"tool", "key", "message"}], "expanded"}`. A run makes the same check before step 1 and runs nothing while it
finds a problem.

`expanded` is the flow a run sees, for tools that read flow files but should not expand `call` steps
themselves: `{"platform", "extensions", "vars", "steps", "groups"}`. `"extensions"` lists the
extension prefixes a run starts: those this flow and every flow it calls declare or use. Each step is numbered (`"step"`) as findings
count them and keeps its keys as written in its own file, with the call's `with` values filled in.
A step from a called flow also has `"group"` (the call path, as `report.json` names it, such as
`checkout/sign-in`) and `"groups"` (indexes into `"groups"`, outermost first). Each group has
`"index"`, `"name"`, `"path"`, `"flow"` (relative to the top-level flow), `"with"`, `"defaults"` (the
called flow's `vars` the call did not pass) and `"parent"`. `"vars"` is the flow's own `vars` and the
`--var` names. Values are masked as `"<redacted>"` when they came from `--var`, or when their name reads
as a secret (`password`, `token`, `secret`, `api_key`, `credential`, `authorization`); this applies to
`"with"` and `"defaults"` too. Environment values are never included. `expanded` is missing when the file is not
a flow or a call cannot be expanded. `amoo capabilities --tool wait|wait_for|screenshot|call` describes the flow-only steps.

Each step names a normal device tool. `${name}` in an argument value (anywhere in the string)
uses `--var name=value` over the flow's `"vars"` and falls back to the environment for missing names.
At step execution, an extension can override a value. Keep credentials in the environment.
For example, with `--output-dir run` and `"vars": {"evidence_dir": "${output_dir}/images"}`,
`${evidence_dir}` resolves to `run/images`. Both validation and execution follow that reference.
Passing `--var evidence_dir=shots` overrides the entire expression. A run never prints those values: every `--var` value, every
environment value a step reads, and every flow var whose name reads as a secret (`password`, `token`,
`secret`, …) shows as `<redacted>` in the step results, `report.json` and anything the executor records. `amoo generate plan --from-flow` resolves only `"vars"`;
any other `${name}` stays in the plan as written, and `amoo generate test` refuses that plan rather
than type the placeholder. Argument values may be JSON strings, numbers or booleans.
The runner stops at the first failed action or assertion and prints the verified result for every
completed step; a step (or the whole flow) with `"on_error": "continue"`, or `--continue-on-error`,
keeps going and the exit code is still 1 if anything failed. `--continue-on-error` overrides step
and flow settings, with two exceptions that stop the run whatever `on_error` or `--continue-on-error`
say, because every later step would report on the wrong screen or on a device in an unknown state:

- A failed assertion called with `precondition=true` (a setup check). Its result carries
  `"failure_class": "precondition"`, its line reads `✗ 3. assert_visible (precondition): …`, and the run
  fails (exit 1).
- A step whose tool could not tell whether its condition held: its result has `"verdict": "unknown"`
  and the line starts with `?`, followed by the result's `recovery` suggestions. Nothing was asserted,
  so the step takes no failure screenshot and the run is UNKNOWN (exit 4), unless an earlier step
  failed under `continue`: a definite failure outranks an unknown step, which is still counted. An
  unknown step stops the run even when it is `optional`.

The steps after a stop are counted as `not run`. Every run ends with one line:

```
Verdict: UNKNOWN (posture_unknown): 2 passed, 0 failed, 1 unknown, 5 not run
```

The reason in parentheses is the deciding step's `failure_kind` (or error `code`); a pass has none.
Exit codes: 0 pass, 1 fail, 4 unknown, 64 usage. Treat exit 4 as "not evaluated": report what the
recovery lines ask for, and never retry it into a pass or report it as an app failure. `report.json`
carries the same verdict as `verdict`, `verdict_reason`, `unknown` and `not_run`, and an unknown
step's `status` is `unknown`; these keys were added without changing `format_version`, so read
`verdict` rather than `failed == 0`, which an unknown run also satisfies.

With `--output-dir`, a run that ends before its first step writes `report.json` too, with
`verdict: "fail"`, `failed: 1`, `stopped: true`, an empty `steps`, and `not_run` counting the flow's
steps (0 when the flow could not be read). Its `verdict_reason` says what kind of end it was, and `message`
why, in the words the output has; a run whose steps ran has no `message` unless
[a signal ended it](#interrupting-a-flow):

| `verdict_reason` | Exit | The run |
| --- | --- | --- |
| `flow_refused` | 1 | The check before step 1 found a problem in the flow. |
| `flow_refused` | 64 | The command line was wrong, or the flow has no steps or an unknown platform. |
| `flow_error` | 1 | The flow file could not be read, or the runtime, port, device lock or companion client failed. |
| `extension_not_started` | 1 | A flow extension is missing or did not start; `teardown` also has [its message](flow-extensions.md#verbs). |
| `interrupted` | 130, 143 | SIGINT or SIGTERM came before step 1. Here `verdict` is `unknown` and `failed` is 0. |

Keys the run never settled are left out: `platform` when the flow could not be read, `port` before a
port was chosen, `flow` when a command-line error left the flow file unclear. With `--devices` each
device's report is in `<output-dir>/<device>/`, and `<output-dir>` itself has one only when the
`--devices` list is malformed.

`report.json` from an earlier run in the same directory is removed when a run starts. So no
`report.json` after `amoo flow --output-dir` means that amoo could not write one:

- the process crashed, or was killed by SIGKILL or by a repeated SIGINT or SIGTERM;
- the directory cannot be created or written: the output says `Report not written: …`;
- the command line gave `--output-dir` no value;
- `--help` was asked for, which runs nothing.

#### Interrupting a flow

SIGTERM (a CI job limit, a caller's deadline) and SIGINT (Ctrl-C) end `amoo flow` in order, with or
without `--output-dir`:

1. The step in flight is cancelled and no other step starts. It is reported with the status `unknown` and
   `failure_kind: "interrupted"`, because it may have acted; the steps after it count as not run.
2. With `"terminate_app_at_end": true`, every app the run launched ends, one whose launch was cut off
   included.
3. Every extension that answered `flow_start` gets `flow_end` with `verdict: "unknown"`. A `flow_start` in
   flight may first finish.
4. Recordings, one still starting included, are saved while the apps and extensions end. Then
   `report.json` is written, with `message: "Interrupted by SIGTERM."` (or `SIGINT`) and `stopped: true`.
5. amoo exits 143 for SIGTERM or 130 for SIGINT, whatever the verdict and with `--devices` too.

The verdict is `unknown` with `verdict_reason: "interrupted"`, except that an earlier failed step keeps it
at `fail` with its own reason, and a signal that comes after the last step leaves it as the steps decided.

A device or extension that does not answer cannot hold this up: app ends are given up on 3 seconds after
the signal, extensions after 6 (shared among those left) and recordings after 7, and the process exits
after 9 whatever is still running, so allow about 10 seconds between SIGTERM and SIGKILL. The same signal
again (a second Ctrl-C, a second SIGTERM) exits at once, without the rest of the cleanup. The other one,
such as a SIGTERM after a Ctrl-C, does not: the cleanup goes on within the same limits, and the exit code
and report stay those of the first signal. Exiting at once and after 9 seconds both kill the extension,
`adb` and `simctl` processes the run started first, and say on stderr when `report.json` was not written. A
signal repeated within half a second counts once, since `timeout` and some wrappers deliver theirs twice.

The runtime from `amoo env up` and its companion are processes of their own and stay up; run
`amoo env down` as after any other flow. A device lock the flow took itself is released.

A step with `"optional": true` is
reported when it fails but never stops the flow or fails the run; use it only for a step whose outcome
does not matter to the check, never to make a failing check pass on some devices. Since nothing acts
on its failure, an optional step that fails returns when its own work ends, at about its `timeout_ms`:
it answers no system dialog to run again and makes no reads to explain the miss (no
`available_controls`), and its result says `"failure_follow_up": "skipped"`. A generated test
skips or tolerates the step the same way ([details](codegen-pipeline.md#optional-steps)). `"warm_relaunch_ok": true` on a `device_launch_app` after the first
launch accepts that a generated Android test keeps the app's process there, and silences that
`generate test` warning ([details](test-context.md)); a run ignores it, and `amoo flow check` refuses it
on any other step (`misplaced_step_key`). `"repeat": N` runs a step N times. `scroll_to_element`, `tap_element`
and `screenshot` steps already wait for the screen to settle, so a `wait_for` with `idle` after them only
adds calls; a `tap_element` whose next step is an assertion or `wait_for` skips its own after-tap read.
See [`Examples/sign-in.amoo.json`](../Examples/sign-in.amoo.json) for the format. A tool named
`prefix.step` is run by an outside `amoo-ext-<prefix>` program, such as a mock-server bridge; see
[Flow extensions](flow-extensions.md).

Flow-only steps cover what used to need a shell loop:

| Step | Arguments | Does |
| --- | --- | --- |
| `wait` | `duration_ms` or `seconds` | Pauses. A generated test has no such pause; before an `assert_absent`, or an extension's step that [declares](flow-extensions.md#describing-steps) that the pause matters, `generate plan` records a warning that `generate test` prints. |
| `wait_for` | `id`/`label`/`contains_text`, `timeout_ms` (default 10000) | Waits for the element (an `assert_visible` with a timeout). |
| `wait_for` | `idle: true`, `stable_ms` (500), `timeout_ms` | Waits until the screen stops changing — first frame after a launch, end of a rotation, a dialog still animating in (the system can drop a tap made during that animation). |
| `screenshot` | `name` (optional) | Saves `<--output-dir>/NN-<name>.png`, numbered by step. |
| `call` | `flow` (path relative to this file), `with` (optional object) | Runs another flow file's steps here. |

`call` reuses a flow, such as a sign-in, from other flows:

```json
{ "tool": "call", "arguments": { "flow": "lib/sign-in.amoo.json", "with": { "email": "${account_email}" } } }
```

The called file is an ordinary flow that also runs on its own. Inside it, `${name}` comes from `with`,
then its own `vars` (its parameters' defaults), then the built-ins (`${device}`, `${output_dir}`, `${evidence_dir}`),
extension variables and the environment. It never reads the calling flow's `vars` or `--var`: a name
only the caller defines is an error that says to pass it in `with`, and a `with` key the called flow
does not use is an error listing the names it accepts. A `with` value may itself use the caller's
`${name}`s. The call is expanded when the flow loads, so steps keep flat numbers; the output names the
called flow (`✓ 4. sign-in › tap_element: …`) and `report.json` records it as the step's `group`
(`checkout/sign-in` when nested). `on_error` on the call applies to the called steps that set none,
`repeat` runs the whole called flow again, and `optional` is refused: mark the steps inside instead.
Only the called flow's `vars`, `steps` and `extensions` are used; its platform must match. Calls nest
eight deep, and a cycle is an error. For `generate plan --from-flow`, the app launch must stay at the
top level of the flow, since the plan reads its launch configuration from that step.

Every failed step (not an `optional` one) also saves the screen as it left it, as
`<--output-dir>/NN-<step>-failure.png`, and `report.json` names it in the step's `failure_screenshot`.
Without `--output-dir` it goes to the runtime's `run_dir`, or with no runtime to the system temporary
folder under `amoo-flow-failures/`, and the run's output prints the path either way. `--screenshots
actions` (or the runtime's `env up --screenshots actions`) also saves each action's starting screen as
`NN-<step>-before.png`, named in `before_screenshot`; `--screenshots off` saves neither. See
[run screenshots](device-runtimes.md#run-screenshots). The screen's element tree is
saved beside it as `NN-<step>-failure.tree.txt`, with the flow's secret values masked. Like the screenshot,
it can hold what was typed or shown, so treat the folder accordingly.

A step that acts on or checks one element (`tap_element`, `set_text`, `assert_visible`, …) also
records the type its selector resolved to as `element_type` (`button`, `textField`, …; for
`set_text` and `fill_field`, the text input chosen). A passing `assert_absent` resolved no element, so
it records none. Every
step with a selector records it as written, as `selector`. `amoo generate plan --from-flow f.amoo.json
--types-from <run>/report.json` names the generated variables from those types, and refuses a report
whose steps' tools or selectors differ from the flow's.

One flow can run on several devices at once: `amoo flow f.amoo.json --devices UDID1:22111,UDID2:22112
--output-dir out/` runs them in parallel, writes screenshots to `out/<device>/`, and ends with a
`PASS`, `FAIL` or `UNKNOWN` line per device (`${device}` is available as a variable). It exits 1 if
any device failed, else 4 if any device was unknown, else 0. An iOS entry without
`:port` uses the port derived from its UDID. Flow-only steps are dropped (or, for `wait_for` on an
element, turned into `assert_visible`) by `generate plan --from-flow`.

### Running several companions

`amoo companion start --detach` registers each process, so `amoo companion list` shows pid, platform,
port, state, device and app, and `amoo companion stop --port N` / `--device UDID` / `--all` stops
exactly those (never `pkill`, which also stops other sessions' companions). A process that restarts
its runner now reclaims the port the old runner app left bound instead of failing with "owned by
another companion process".

### Tap safety and scrolling

`tap_element` reads the hierarchy before tapping and refuses a target that another control (a
keyboard key, a sheet) is painted over, that a clipping container (a tab pill, a scroll view) cuts
off, or whose tap point is off-screen. The check is on by default but best effort: it gives up after
`hittable_timeout_ms` (1500) and taps unchecked, so a very dense screen never slows every call.
`check_hittable=true` makes it required; `false` skips it. It always reports
`foreground_changed` when the tap left the app (Siri, a system sheet), and compares the screen before
and after the tap — within `effect_timeout_ms` (1500), `check_effect=false` to skip — so a tap that
left the semantic snapshot unchanged reports `semantic_change=false` and `observable_change=false`.
After the tap it re-reads the hierarchy until it differs (compared by the companion's content digest)
and takes `target_state` from that same read, so a changed screen costs no extra snapshot. A tap that
changes nothing visible waits out the 800ms settle window; pass `expect_id`, `expect_label` or
`expect_contains_text` (`expect_absent=true` to wait for it to go away, `expect_timeout_ms`, default
5000) and the call instead waits on the device for exactly that element and returns as soon as it
shows (or, with `expect_absent`, is gone), reporting `expected_effect_met` and `expectation_status`.
A met expectation confirms the tap: the result reads "confirmed by its expectation", with
`confirmed_by: "expectation"`, `postcondition_verified: true` and `outcome_status:
"target_state_confirmed"`.
With `expect_absent`, the element is read before the tap; if it was already gone the status is
`already_satisfied` and `expected_effect_met` is omitted, because waiting proves nothing. A generated
test does check after the tap, so `generate plan` warns when no earlier step showed the element. In a flow,
a missed or unreadable expectation fails the step. A companion that does not
advertise `query.waitForElement.absent` is polled from the host instead. `check_effect` is skipped when an expectation is given.
Pixel changes and app postconditions remain unverified; unchanged semantics do not prove identical screenshots.
Occlusion is first inferred from accessibility frames and traversal order, which cannot see paint
order: a SwiftUI `.overlay` can come before the list it floats over in the accessibility tree, so the
rows read as covering it. A covered or clipped block found that way is put to the companion's
`HitTest` RPC (XCUITest `isHittable` on iOS) before the tap is refused. When the device finds the
target on top, the tap proceeds and the result carries `hit_test: "hittable"` and a note naming the
dismissed blocker. When it agrees, the refusal says so. When no hit test is available (Android, a
companion that predates the RPC) or it cannot resolve the element, the refusal says the target "may
not receive" the tap. If it is drawn on top, retry with `check_hittable=false` and assert the
intended outcome. An off-screen tap point is plain geometry and is refused without a hit test.
`tap_element`, `set_text`, `fill_field` and `scroll_to_element` find their element best by id (the
accessibility identifier on iOS, a test tag or resource id on Android). A step that finds it by
`label`, `contains_text` or `description`, or a coordinate `tap`, succeeds with a warning and a
`selector_advice` field: `use_id` with `element_id` when the matched element has an id the step
could use, `add_id` when it has none, `screen_point` for a coordinate tap. Assertions and waits on
text carry none, since the text is what they check. `amoo generate test` warns the same way, naming
each step that finds its element by text (labels the context maps through `labelExpressions` aside).

`scroll`'s direction names where to scroll (`down` reveals content below; `swipe_in_direction`
names the finger's direction instead). A `swipe_in_direction` that records `distance`, `duration_ms` or
`from_x`/`from_y` exports them: from the element's centre, else the screen's (or that point), the
finger travels `distance` (points on iOS, dp on Android; 300 when left out) over `duration_ms` (400
when left out). XCUITest calls a pasted `swipe(from:by:milliseconds:)` helper on
`press(forDuration:thenDragTo:withVelocity:thenHoldForDuration:)`, Espresso a `swipeBy` action that
injects the touches (its own swipers have fixed durations), and Compose
`performTouchInput { swipe(start, end, durationMillis) }`. Android exports refuse `from_x`/`from_y`,
naming them, since density and window insets move a screen point; a step without any of these keeps
the toolkit's own `swipeUp()` and the like. The live swipe is the same one: the host sends the
step's own `distance` (converted to pixels with the display density on Android) and `duration_ms`,
and 0 for one left out, which the companion fills with 300 or 400. With both left out, the iOS
companion runs XCUITest's own directional swipe, as the exported test does.

A `distance` in points or dp travels a different share of a list on each screen size. For a gesture
whose travel should follow the element, such as pull to refresh or a carousel page, pass
`distance_fraction` instead: a share, more than 0 and at most 1, of the element's height (`up`,
`down`) or width (`left`, `right`). The swipe is centred on the element, so both ends stay inside it:
`distance_fraction: 0.7` down runs from 15% to 85% of its height. It needs `element_id` (or
`element_label`) and takes neither `distance` nor `from_x`/`from_y`; `duration_ms` still applies
(400 when left out). Live, the host finds the element and drags between those two points, reporting
`distance` (the travel in the unit `distance` takes: points on iOS, dp on Android, named in `unit`)
with `from` and `to` in screen frame units. A scroll view's frame can run under the navigation bar and tab bar
(a SwiftUI `List` or `ScrollView` usually does), so a large fraction can start on a bar, or above the
navigation bar where the status bar sits, and move nothing. On iOS the swipe is then refused before
anything is sent (`failure_kind: "start_covered"`), naming the bar and giving the largest fraction
that starts clear of it in `suggested_distance_fraction`. A generated test takes the same shares of
the frame, so record the fraction the live run accepted. Android hierarchies say nothing about paint
order, so there the start is not checked. The export does the same: XCUITest swipes from
the element's normalized point by `frame.height * fraction`, Compose
`performTouchInput { swipe(start = percentOffset(…), end = percentOffset(…), durationMillis) }`, and
Espresso a pasted `swipeAcross` action over shares of the view's bounds. A macOS export refuses it,
since a Mac replays the swipe as a wheel scroll.

`scroll_to_element` scrolls until a target is on screen: a
match whose frame lies wholly past the screen's edge is off screen whatever the platform's visible
flag says. With the keyboard up, its drags stay inside the scroll area above it; right after a text
step it waits up to 2.5 s for a keyboard that is still sliding in, and a drag that moves nothing
reads the area again before taking it for the end of the content. `max_attempts` bounds scrolls
that do not bring a known target closer (at most 50 in all). It fails with `target_covered` when
the target stays covered at its tap point (by a bar or the keyboard) and `not_reached` when it never
comes on screen, each with the screen, the scroll area and the target's frame; every result reports
`content_moved`, the median distance the moving content travelled. It exports
(a swipe-until-hittable loop in XCUITest, `scrollTo()` in Espresso, and in Compose `performScrollToNode` on the scroll container, which reaches an item a lazy list has not composed yet, retried until the step's `timeout_ms` because a list may compose the item only after an async state change);
`dismiss_keyboard` only taps an unambiguous, visible, enabled button labeled `Hide keyboard` or
`Dismiss keyboard`, then verifies that the keyboard disappeared. Without a dedicated dismissal
control it fails without acting. It never sends Return or Escape, taps a generic Done button, or
swipes, since those can submit a form or close a sheet. Use `tap_element` with an explicit app
control when you intend that action. A generated test does the same: XCUITest emits a `dismissKeyboard()`
helper, and Espresso and Compose call `closeSoftKeyboard()`; with `method=return` it presses the keyboard's
return key on iOS and sends the focused field's IME action on Android. Deadlines are 12s per call; set `AMOO_RPC_TIMEOUT_SECONDS` (1–600) when a very
large accessibility tree needs longer.

`tap_element` taps the element's hit point. When that point is on a control inside the element, a switch in
a row for example, the control takes the tap, and the result names it in `nested_control_at_tap_point` with a
warning. Give `position_x` and `position_y`, each from 0 to 1 across the element's frame, to tap elsewhere in
it. Generated XCUITest taps the same position; Android test generation refuses such a step, since its tests
tap the centre. The warning needs a tree with nesting, which Android's flat inspection does not report.

### Launch arguments and environment

`device_launch_app` takes `launch_args` (comma-separated) and `environment` (`KEY=VALUE` pairs). On the
command line, `--arg` and `--env` can be repeated instead:

```sh
amoo device --runtime-id <id> --json device_launch_app app_id=com.example.app --arg -uitest --arg fast --env STAGE=test
```

A comma always separates two launch arguments, also inside one `--arg`, and empty arguments are dropped. Use an
environment variable for a value that contains a comma. A space never separates them: `-key value` is two arguments,
`-key,value`. An argument that starts like a flag and contains a space is passed as is, with a warning.

- **iOS and macOS**: the app reads them from its process arguments and environment.
- **Android**: an app has neither, so they arrive as string extras of the launch intent. The app is force-stopped
  first. Each environment variable is an extra under its own key. One launch argument is the extra `arg`; two or
  more are one extra `args` that holds a JSON array of strings:

```kotlin
val arguments: List<String> = intent.getStringExtra("args")
    ?.let { json -> JSONArray(json).let { array -> List(array.length()) { array.getString(it) } } }
    ?: listOfNotNull(intent.getStringExtra("arg"))
```

`args` is a string, not a string array, so `getStringArrayExtra("args")` returns `null`.

### Background and foreground

`press_home` sends the app to the background; `activate_application` brings it back in the same
process, where `device_launch_app` would restart it:

```json
{ "tool": "press_home" },
{ "tool": "wait", "arguments": { "duration_ms": "1000" } },
{ "tool": "activate_application" }
```

`app_id` defaults to the app the flow, session or runtime launched last. In a
flow that is the last app a step before it launched, otherwise the last one `amoo device
device_launch_app` launched on the flow's runtime. With neither, the step fails as `invalid_argument`
before anything is sent, and `amoo flow check` reports it; the check knows the runtime only from
`AMOO_RUNTIME_ID`. An app that is not running
is refused as `app_not_running` instead of being started, and one whose state the device does not know as
`app_state_unknown`; when the state cannot be read at all (adb lost the device, say), the step fails with
that error. The call returns once the app is frontmost, or
fails after `timeout_ms` (5000 by default).

- **Android**: resumes the app's task as its launcher icon does, without a force-stop or clearing the
  task. A result `warnings` entry says when Android did not report resuming the task, in which case the
  launcher screen may have opened on top. `press_home` returns before Android's `ProcessLifecycleOwner`
  reports the background, 700 ms after the last pause, so wait a second between the two when the app's own
  background or foreground work matters.
- **iOS**: launches the bundle through `simctl` (`devicectl` on a physical device) without its
  terminate option, which brings a running app forward.
- **macOS**: not available, like `press_home`.

### Drag and drop, and pinch

`drag` presses its source, holds there (`hold_ms`, default 800 — above the ~500ms both iOS and
Android wait before lifting an item for drag-and-drop), moves onto its target over `duration_ms`
(default 1000), dwells briefly, and releases. Name the source by `id` / `label` / `contains_text`
(with `parent_id`, `index` / `first`) and the target by the same keys prefixed `to_`; it refuses a
covered or off-screen source the way `tap_element` does. `from_x`/`from_y` and `to_x`/`to_y` drive a
coordinate end instead.

`pinch` takes `scale` (above 1 zooms in, below 1 zooms out) and an element, a point (`x`/`y`), or
neither for the screen centre. Both companions synthesize the two finger paths directly, fitted
inside the screen, so an extreme scale is clamped rather than sent off-screen. The fitting lives in
`AmooCore/PinchGesture.swift` (mirrored by the Android companion's `PinchGesture.kt`).

Both export only when every end was an element: XCUITest `press(forDuration:thenDragTo:…)` and
`pinch(withScale:velocity:)`, Compose `performTouchInput`, and for Espresso two small `ViewAction`s
(`dragOnto`, `pinch`) emitted into the test, which inject touches through `UiController`. A
coordinate end is excluded from the plan with a reason saying what to record instead. A drop or
zoom is an outcome, so assert it afterwards.

## Reviewing screenshots

`amoo flow ... --output-dir shots/` (or `take_screenshot output=`) leaves a folder of PNGs. Two
offline commands turn it into something reviewable, with no extra tooling:

```bash
amoo shots montage shots/ --columns 4          # one captioned contact sheet: shots/contact-sheet.png
amoo shots diff baseline/ shots/ --out diffs/  # per-file same / CHANGED / MISSING / SIZE / NEW, exit 1 on any change
```

`diff` counts a pixel as changed when any colour channel moves by more than `--tolerance` (8), and
fails a file when more than `--threshold` (0.1%) of its pixels changed; `--out` writes a red overlay
of each failing file. Both need CoreGraphics, so they run on macOS only.

## Files from the app's storage

`device_pull_app_file` copies a file the app wrote into its own storage to the host: a network
capture from an in-app recorder, a log, a database. It is evidence, so it never becomes a step in a
generated test.

```json
{ "tool": "device_pull_app_file",
  "arguments": { "app_id": "com.example.app", "path": "Documents/session.har", "timeout_ms": "10000" } }
```

`path` is relative to the container's root. An absolute path or one that leaves the container with
`..` is refused. Directories are not copied.

| Device | `container: data` (default) | `container: external` |
| --- | --- | --- |
| iOS simulator | the data container (`Documents`, `Library`, `tmp`), from the host, any build | — |
| iOS device | the data container through `devicectl device copy from`, development-signed builds only (App Store and TestFlight builds fail with a message saying so) | — |
| Android | `/data/data/<package>` through `run-as`, debuggable builds only | `/sdcard/Android/data/<package>` through `adb pull`, any build |

`output` is the local file to write. In a flow it defaults to the run's `--output-dir` under the
file's own name, and a relative `output` is placed there. Outside a flow it is relative to the
current directory. An older copy is replaced. The result, which a flow keeps in `report.json`, holds
`device_path`, `output` and `bytes`.

A missing file fails the step with `file_not_found` and the path it resolved to. An app that
writes the file asynchronously gets `timeout_ms`, which polls until the file appears. A container
the host cannot read (a release build on Android, an App Store build on a device, an app that is
not installed) fails at once with `file_unreadable` and the reason.

## Generating tests from a flow

Author the sequence as a flow, then compile and generate:

```bash
amoo generate plan --from-flow Examples/sign-in.amoo.json --test-name SignIn --out out/
amoo generate test --plan out/plan.json --out out/
```

The test is named after the flow's file (`sign-in.amoo.json` generates `SignInTest`) unless
`--test-name` names it. The class gets a `Test` suffix unless the name already ends in `Test` or
`Tests` (`--test-name SignInTest` generates `SignInTest`, not `SignInTestTest`). A tap's `expect_id` / `expect_label` compiles to the assertion that follows it. To make the generated
file fit a host test target (its base class, launch and assertion helpers, identifier catalog), pass
an app-owned test context with `--context`; see [`docs/test-context.md`](test-context.md). A recorded
`report.json` from an earlier release still recompiles with `amoo generate plan --report`.

## Efficient and reliable clients

### Reducing calls without weakening verification

Load `plugins/amoo/skills/driving-amoo/SKILL.md` first and its references only when needed.
Contributor skills are not required to operate the device.

`describe_screen` derives context, actionable elements, and `screen_token` from a single hierarchy
observation. Tokens detect changes in labels, values, geometry, visibility, and tree order within
companion hierarchy limits. They are change hints, not durable selectors or proof of readiness.
Use explicit assertions as postconditions. Mutations reject ambiguous matches; refine with IDs
and `parent_id`, or, when several elements are truly indistinguishable (iPadOS 27's top tab bar
exposes each tab twice), pick one with `index` (0-based, in the device's order) or `first: true` on
`find_elements`, `tap_element` and the `assert_*` tools. A recorded pick becomes
`.element(boundBy:)` / `.firstMatch` in the generated XCUITest (with no pick, an id query ends in `.element`, which fails on duplicates, and a label or text query is checked by a generated `requireSingleMatch` that counts a control and its own label text as one element; either way the test fails where the flow reports `ambiguous_selector`), a `withIndex(...)` matcher in
Espresso, and `onAllNodes(...)[n]` in Compose (`set_text` / `fill_field` take no pick yet). `find_elements` also prints each element's current `value` (never for secure fields,
and never written to the session report) and, for a whole-screen listing, hides repeated-label static
text and scroll bars unless `include_noise=true`. A timeout can occur after a device action started: inspect before retrying.
`set_text` / `fill_field` wait up to `timeout_ms` (default 5000) for their field to appear visible and enabled; see
[verification](verification.md) for their failure codes and the `stage_ms` timings.

#### Selector constraints

`id`, `label` and `contains_text` are **constraints, and all of them must match**. `assert_visible
id=day.30 contains_text="Range end"` passes only for an element that has that identifier *and* a
label containing the text; a correct identifier with the wrong text fails. `parent_id` scopes the
search to that element's descendants before any constraint applies, and `index` / `first` pick among
the survivors afterwards. `parent_id` is an identifier: on iOS the accessibility identifier, never the
label. A parent that matches nothing finds nothing, so `assert_absent` under such a parent fails with
`parent_not_found` instead of passing. `description` / `field_description` are natural-language guesses, not
constraints, so combining one with an exact field is rejected with `invalid_argument` rather than
ignored. For `swipe_in_direction`, `element_id` and `element_label` follow the same rule. (Before,
the host used the first of `id`, `label`, `contains_text` and dropped the rest, so such a call
passed on the identifier alone; the companions have always matched every field they were sent.)
`parent_id` was likewise a no-op on a real device: the request carried the parent, but neither
companion read it, so a day "under" a button that had no children still matched. The host now
applies the scope itself from the companion's view hierarchy — the parent must resolve to exactly
one element (several is `ambiguous_selector`, none matches nothing), only its descendants are
candidates, and if the hierarchy cannot be read the call fails with `scope_unavailable` instead of
quietly running unscoped.

Android reports resource IDs as the app spells them and uses the content description as an ID
when the node has no resource ID. When both a resource ID and a content-description alias match
the same selector, amoo prefers the resource ID. Multiple matching resource IDs still require a
more specific selector or an explicit pick.

The same constraints reach `report.json`, `plan.json` and every emitter: XCUITest chains
`.matching(identifier:)` and `NSPredicate` filters, Espresso uses `allOf(…)` with
`isDescendantOfA(…)`, and Compose joins matchers with `and` and `hasAnyAncestor(…)`.

#### Asserting visibility

`assert_visible` passes when a part of the element is on screen: its frame, cut to the containers
around it, has a size and overlaps the app's. It does not ask whether a tap would reach the element,
so a plain container that nothing taps passes, and so does an element that something covers. A
missing, zero-sized, off-screen or scrolled-out element fails. The generated check means the same:
`waitForVisibility(element, …)` in XCUITest, `isDisplayed()` in Espresso and `assertIsDisplayed()` in
Compose. The steps that tap or drag an element still wait for it to be hittable in XCUITest.

#### Asserting enabled or disabled

`assert_enabled` (`expected=true|false`, default `true`, plus the usual selector, `timeout_ms`,
`parent_id`, `index`/`first`) polls until a visible element is enabled, or with `expected=false`
disabled (a submit button while a form shows an error). A missing element fails both, and
`expected=false` needs `id`, `label` or `contains_text`: a `description` search skips disabled
elements. A generated test polls too, up to the step's `timeout_ms`: `expected=false` becomes
`waitForEnabled(element, expected: false, …)` in XCUITest, and a wait for the state followed by
`check(matches(not(isEnabled())))` in Espresso and `assertIsNotEnabled()` in Compose.

The generated XCUITest and Compose checks deliberately ask only that the control exists and has that
state, not that it is on screen. Scrolling to a control is a step the test must state: put a
`scroll_to_element` before the assertion when the control starts off screen, as a tap would need too.
In Espresso the wait itself looks for a displayed view.

#### Asserting selection

`assert_selected` (`id`/`label`/`contains_text`/`description`, `expected=true|false`, default
`true`, `timeout_ms`, `parent_id`, `index`/`first`) polls until an **existing** element's selected
state equals `expected`. An absent element fails even for `expected=false`; the failure reports
`selector`, `expected`, `observed` (`selected`, `unselected`, `not_found`) and
`resolution_failed`. Duplicate matches are `ambiguous_selector`, as for every other assertion. A
device that reports no selected state returns `selected_state_unsupported`; visibility, enabled
state and `assert_value` are never substituted (they cannot see the selected trait). The result's
`decided_by` says what was read: `selected`, the node's selected flag, or on Android
`checked_with_selection_state`. Compose reports `semantics { selected = true }` on an element that is
not a tab (an icon button, a chip) as checkable and checked with the state description "Selected"
("Not selected" when off), leaving the selected flag false; the generated Compose check reads the
`Selected` semantics, so the live check reads that pair as selection too. `assert_checked` on such a
node fails with `checked_reports_selection`, as the generated `isOn()` check would: it has no
toggleable state.
The description is in the device's language or the app's own: the Android companion reads Compose's
`selected` and `not_selected` strings from the app in every locale it ships (once per app) and marks a
node whose description matches with the attribute `composeSelection` (`selected` / `not_selected`),
so any language is recognised. With a companion that does not send the mark, only the English pair is.

#### Counting selected elements

`assert_selected_count` (`expected=<N>`, an integer of 0 or more, required; `id`/`label`/`contains_text`
and/or `parent_id`, at least one of them; `timeout_ms`, default 5000, which you can raise or lower)
asserts how many of a set of elements are selected, for example "no day in this grid is selected":
`assert_selected_count parent_id=calendar.grid expected=0`. `parent_id` may be the only selector,
and every descendant of that one element is then a candidate. `description`, `index` and `first` are
refused, since a guess or a pick has no meaning for a count.

Like a hand-written UI test that waits for visibility before it checks anything, the tool first waits,
within `timeout_ms`, for its scope to be present: at least one element must match the selector
inside `parent_id`. A scope that never appears fails, even for `expected=0`, with
`failure_kind: selector_miss`, `observed: no_candidates` and a `scope_status` of `parent_not_found`
or `no_candidates`; an unloaded screen is never read as "nothing is selected". Once candidates are
present it polls (every 200 ms, to the same deadline) until the count equals `expected`, then fails
with `assertion_mismatch`.

Elements are counted as the device reports them. Nothing is merged or de-duplicated, so a control the
system exposes twice counts twice; name the selectable items with a selector or `parent_id`. A
`parent_id` matching several elements is `ambiguous_selector` and one that cannot be resolved because
the hierarchy is unreadable is `scope_unavailable`, as for every scoped query. Selection is read as
`assert_selected` reads it (including Compose's checked-with-selection-state reading). If any
candidate reports no selected state the call fails with `selected_state_unsupported`: an unreported
state is never counted as unselected, so narrow the selector to elements that report one.

The result carries `expected`, `observed_count`, `candidates`, `decided_by`, `selected` (at most 12
elements, `id` and `label` only), `selected_truncated`, `selector` and `timeout_ms`. It accepts
`precondition` like every assertion. In a generated test it keeps the same two steps, a wait for the
first candidate and then a wait for the count, with the recorded `timeout_ms`; see
[the codegen pipeline](codegen-pipeline.md#counting-selected-elements-in-generated-tests). An Espresso
Views test can express only `expected=0`, so generation stops for a larger count there; assert each
element with `assert_selected` instead.

`find_elements` prints each element's selected state, but that is an observation: it is never
compiled into an assertion. Structured rows carry `selected: true` or `selected: false` (both kept in
the default compact rows), and the key is absent only when the platform did not report the state, so
"not selected" and "not reported" are never alike. Each text line ends its identity and value with
`selected` or `not selected` the same way, and shows nothing for an unreported state. The text kept
for the session report and the code generators never includes it. When a recorded observation read a selected state, the plan carries a
`selected_state_not_asserted` warning naming the action and the state, so the gap is visible.

`find_elements` and `list_apps` default to 50 results;
use `limit` and `next_offset` while `has_more` is true. Offsets query live state, so keep the screen
stable while paging and restart if it changes. Hierarchy output defaults to 200 nodes with an
explicit truncation marker. Truncated output cannot establish absence. Prefer `get_screen_context`
and scoped queries over screenshots. `take_screenshot` saves to `saved_path` (or `output`) without an
inline image by default, at one pixel per point/dp; pass `return_image=true` only when the model must
see pixels, since an inline image is re-read on every later turn. A project's
[`screenshots`](credentials.md#screenshot-defaults) defaults in `amoo.config.json` (set by `amoo init`)
can shrink that size or turn inline images on; a call's own `scale`/`return_image` wins. Use available local tools such as Python/ffmpeg for pixel diffs,
bounds or centroids, and view only a small crop when visual interpretation is necessary. To look at one
control, pass its `id`, `label` or `contains_text` (with `parent_id`, `index` or `first` as for a tap):
the saved image is cut to that element plus `padding` points (default 8), and `crop_origin_points`
maps a position in the crop back to gesture points. For a transient state, batch the action and an immediate
`take_screenshot` with `settle_timeout_ms=0` in one `amoo flow`. Set `check_effect=false` on
a triggering `tap_element` to skip its post-tap hierarchy reads. For tighter timing, use a
coordinate `tap` from freshly queried geometry to avoid its foreground-app observation too.
Capture before asserting the eventual outcome, and use a cold fixture when cached data would
skip loading. Batching removes client round trips; device and recording latency still apply,
so it does not guarantee capture within a subsecond window. Reusable deterministic action
sequences can use `amoo flow` to avoid a model round trip per action. Keep focused inspections
within 20 actions where practical without dropping the assertions the task needs.

Calls serialize per device: a lease taken by `amoo env up` holds an OS file lock, so a second process
cannot drive the same device, and a call that times out may still finish on the device.
Required hittability inspection must succeed before a tap; best-effort taps report
`hittability_checked=false` when inspection was unavailable (omitted under `response_mode=compact`,
where a missing field means `false`).

Known entered secrets and sensitive launch metadata are redacted in tool results. Screenshots can still contain sensitive pixels: choose
appropriate fixture data. Do not put secrets in test names or app-owned context files.

Audit results describe the inspected screen and include per-rule evidence coverage. No findings
is not a whole-app security certification; deep-link validation requires scenario evidence.

For a short known sequence, use `amoo flow`: its steps run in order on the device, and
`amoo flow check` validates every step before a run. Use normal discovery calls to decide the
sequence first. Completed actions are not rolled back.

### Testing a release executable

Run `python3 scripts/ci/cli-smoke.py /absolute/path/to/amoo [--arch arm64|x86_64]` before distributing a
build. It runs `version`, the tool listing, a schema lookup and a device-free flow on the exact binary,
so a crash only the release compiler produces fails before a user's first call.

### Android accessibility state and diagnostics

`assert_checked` reads native checkable/checked state. `assert_state_description` compares native
stateDescription with exactly one of `expected` or `contains`; empty expected text remains valid.
These properties are independent of selected state and editable value. Missing provider support
returns `state_property_unsupported`.

`check_accessibility` runs the checks the project opted in to in `amoo.config.json` (via `amoo init`),
once at default display settings and again in each opted-in configuration (dark mode, largest text,
increased contrast), then restores every setting. It fails unless every check the platform can run
passed; `exclude_checks` / `exclude_elements` with `exclude_reason` leave false positives out of one
call. See [accessibility checks](accessibility-checks.md).

`audit_accessibility_native` supports Google ATF on Android and Apple native audits on iOS, with
explicit per-category coverage and optional `output` PNG highlights. Its reply names up to five
issues (category, label, id, frame); `structuredContent.issues` keeps every one. By default it reports
findings without failing; `fail_on_issues=true` makes it an assertion that fails unless the audit
ran and found no issues, which is how a flow step fails on an accessibility regression. `test_talkback` observes
keyboard focus traversal and actual synthesis requests; `assert_talkback_speech` additionally requires
one JSON speech expectation per move. Both restore original service/TTS settings. TalkBack capture
is silent and does not verify audible output or touch gestures. See
[provider requirements and limits](accessibility-and-voiceover.md#android-native-and-talkback-providers).

### System dialogs in front of the app

When an element step fails while a dialog holds the screen (Android's "<app> isn't responding", an iOS
alert or sheet such as "Save Password?"), the failure names it: `blocking_dialog` holds its title,
buttons and `system`. On iOS an app's own alert looks the same as Apple's sheets, so only a known Apple
prompt title (Save Password, Update Password, Sign In to Apple Account, Apple Account Verification,
Apple Account Required) has `system: true`; any other
alert is reported as "a dialog in front" and is never answered. `dismiss_system_dialogs=true` on the
step, or `"dismiss_system_dialogs": true` at the top of a flow for every step, lets amoo press a system
dialog's harmless button (Wait, Not Now, Cancel) and run the step once more; the result carries
`dismissed_dialog`. This covers a step that failed before anything was sent too, such as a
`tap_element` whose selector matched nothing behind the sheet or a swipe the companion could not
send. Before each press amoo reads the dialog again and presses only a visible, enabled button
inside it; a dialog that closed meanwhile is not pressed and the step goes ahead. The press is checked: a sheet still sliding in can drop it, so amoo presses once more if the
dialog stays. A gesture that already landed is never sent again, so `tap_element` also answers a system
dialog it finds in front before it taps: a tap above a half sheet such as "Save Password?" is absorbed
by the sheet's backdrop yet reports `completed`. On iOS it looks in the hierarchy of the hittable check
and, since that read does not show a sheet Safari's view service draws over an intact app, in that
process too while it runs in the foreground or background (one state query when it does not). That
process in the foreground with no sheet readable yet is about to show one, so the check reads it again
for up to two seconds, until the sheet shows (answered before the tap) or the process leaves the
foreground (the tap goes ahead); `waited_for_sheet_ms` says how long. On Android it uses the app in
front. It looks for the target again for up to two seconds after the
answer, and reports `dismissed_dialog_when: before_gesture` (`after_gesture` when an expectation
answered one, `before_and_after_gesture` when both did, `after_failure` when a failed step was run
again). Every tap the check runs for carries `system_dialog_precheck`: its `result` (`answered`,
`refused`, `none_found`, `left_alone`, `already_closed` when the dialog left before amoo pressed anything, or `skipped_no_hierarchy` for an iOS tap with no hierarchy read,
as with `check_hittable=false` and `check_effect=false`), where it `looked_in` (`hierarchy`,
`springboard`, `host`, `foreground`), the sheet host's `host_state` and, when it was read, `host_elements` (how many elements
its last read returned), with its time in `stage_ms.system_dialog_precheck`; `springboard_read_ms` is the time of a SpringBoard read, when one ran.

A gesture that names no element (`tap`, `double_tap`, `long_press`, `swipe`, `swipe_in_direction`,
`scroll`, `drag`, `pinch`) lands wherever it is sent and fails nowhere, so the same look runs before it
is sent: a pull to refresh under "Save Password?" would land on the sheet and leave it in front for
the next step. A gesture that starts inside the dialog is aimed at it and left alone. One answered
first is reported as for a tap (`dismissed_dialog_when: before_gesture`); a dialog that stays after its
presses refuses the gesture with `system_dialog_in_front`. An answered sheet still takes touches
while it animates away, and the companion skips XCTest's wait for the app to go idle before a
gesture, so the gesture first waits until the sheet's host has left the foreground (up to two
seconds) and the screen has stopped moving: `settle_ms`. A sheet can also arrive after the look, so
it runs again after the gesture (`system_dialog_precheck.after_gesture`). One found then is answered.
A swipe, scroll, drag or pinch then fails with `system_dialog_after_gesture`
(`dispatch_status: dispatched`): it may have landed on the sheet, and it is never sent twice, so run
the step again. A tap still passes, since a tap on a sign-in button is what raises "Save Password?".
The result carries the look's `system_dialog_precheck`, with its time in `ms` (about 200 ms on an iOS
simulator with nothing in front). A generated XCUITest answers a prompt before
each such gesture too; a generated Android test already retries each Espresso gesture past one, and
Compose input reaches the app under a dialog.
A dialog that stays in front after both presses, or that
amoo could not press, refuses the tap with `system_dialog_in_front` and `not_dispatched` rather than
sending it onto the dialog. A step that taps part of the dialog itself (Not Now, Save, a field inside
it, an `aerr_*` button) or scopes its selector to another app is left alone. Apple prompts are recognised by their English title, so an app's own alert
titled like one ("Update Password?") is answered too; pass `dismiss_system_dialogs=false` on that step
to keep a flow-wide default from answering it. When a `tap_element`'s
expectation is not met because a prompt came up over the result ("Save Password?" after a sign-in),
amoo answers the prompt and checks the expectation again for up to 5 seconds. It never presses Save,
Allow, OK or Close app, and never answers the target app's own "isn't responding", which is judged by a distinctive part of its package id in the title: that hang
is a finding.

iOS draws "Save Password?" and "Update Password?" in Safari's view service
(`com.apple.SafariViewService`), over the app, not in SpringBoard. The app's tree usually shows the
sheet through a link the system keeps between the two processes. When that link drops (after the app
was deactivated and reactivated, for example), the sheet stays on screen while the app's tree holds
only the application element. A step that finds no dialog in the app's tree then reads the
sheet's host process, so `blocking_dialog` still names the sheet and `dismiss_system_dialogs` still
answers it with Not Now. A miss whose screen read finds only the application element also says so
(`only_root_element: true`).

iOS services post some alerts through SpringBoard (`com.apple.springboard`), over whatever app is in
front: "Apple Account Verification" (Not Now, Settings) is one, and so is a permission alert. The app's
tree never shows them, so a step that finds no dialog there reads SpringBoard as well. An Apple Account
prompt is answered with Not Now, never Settings; a permission alert is named in the failure and left
for the flow to answer.

A simulator where a UI test once typed into a password field offers the sheet after every later
sign-in. Answering it is the default, and a test generated from a flow that sets
`dismiss_system_dialogs` answers it the same way (see
[the pipeline notes](codegen-pipeline.md#system-prompts-in-generated-tests)). A team that wants the prompt never to come up can opt in with
`amoo env up --platform ios --disable-password-autofill`, which turns password AutoFill off before
booting the simulator, through the `allowPasswordAutoFill` restriction in the simulator's user
settings. Its outcome is reported as `password_autofill` on the device: `disabled`, `already_off`,
`left_on` or `unsupported`. That changes the device from what users have, so it fits runs that do
not test sign-in behaviour. iOS reads the setting only at boot, so a simulator that is already
running is left on (`left_on`, and a top-level `warnings` entry says why and names the
`simctl shutdown` to run first), and one that has never
booted is booted once to create its settings. The setting stays on the simulator. The key is iOS's
own rather than a documented interface; `unsupported` means this iOS version has no such restriction
and nothing was changed.

`device_health [app_id=...]` independently probes device transport and companion RPC under bounded
deadlines. Optional app checks report foreground identity and semantic readiness separately from
render readiness. Transport failures remain environment failures, not app assertion failures.

## Capture and run reliability

`device_install_app` validates the artifact before installing: the app identifier and executable for
`.app` bundles, archive signatures for APK/IPA files. An invalid artifact fails before device work.
Concurrent builds can continue after the snapshot is complete.

Screenshots report `capture_suspect` for nearly black, white, transparent or uniform frames, plus
`capture_analysis`, `screen_state`, `foreground_app_id` and native `viewport` dimensions. This is
an advisory image-quality check, not an app-failure verdict. `screen_state` is `on`, `locked` or `off` on
Android, where anything but `on` (`unknown` included, a read that failed) adds a warning. iOS and macOS
offer no way to read it, so there it is `unsupported` and says nothing about the image. Unsupported decoding reports
`analysis_unavailable` and omits `capture_suspect`. On Android, posture and display operations return the same
device context; verified posture alone does not establish an unlocked screen or app readiness.

Action responses and recorded diagnostic evidence carry `outcome_status`: `dispatched`,
`target_state_confirmed`, `target_state_mismatch` or `inconclusive`. Tap dispatch and semantic
change do not establish the requested app outcome. Missing selectors include bounded, ranked
accessible candidates with roles, preserving parent scope and the original assertion constraints.

Use one caller UUID as `run_id` across all attempts, or set `AMOO_RUN_ID` across CLI processes.
`amoo usage report` aggregates every tool request,
including validation failures, recovery and unfinished calls; persistent tool telemetry lives under
the session root's `runs/` directory. Counts cover instrumented device-tool requests, not shell commands.
Text payload bytes exclude image blocks; wire response bytes include base64 and JSON overhead.
Inline image bytes/pixels and saved evidence bytes/pixels are separate. `model_token_usage=null`
means no model-provider token usage is available; none is inferred from bytes or pixels.

Delegated checks default to `output=<path> return_image=false`, with selected thumbnails or
`amoo shots montage` contact sheets returned for review. Pause playback through the app when
stable content is needed, and replay recorded navigation flows for repeatable setup.

### Clean verification starts and setup failures

Installing over an existing app preserves its data. To start clean, `device_uninstall_app` before
`device_install_app`; this clears app-local data, but iOS Keychain and remote account state can survive.

`amoo env list --json` shows each runtime's owner, `expires_at` and `expired`. Listings are advisory;
`env up` checks ownership again.

A runtime holds its device for the `env up --ttl <minutes>` lease (60 by default). Every `device` or
`flow` call on the runtime renews it by that same lease; `env up --runtime-id <id> --ttl <minutes>`
sets a new one.

Explicit assertions accept `precondition=true` to mark a setup assertion. A failed one is still a
failure (exit 1), labelled `"failure_class": "precondition"` so a caller can tell the app was never
judged, and in a flow it stops the run whatever `on_error` says. A passing setup assertion alone does
not show the behavior under test, so a later behavior assertion supplies that verdict.

`amoo device` exits 0 when the call passed, 1 when it failed, 3 when another session controls the
device, 4 when the tool could not tell (`"verdict": "unknown"` in the result; `--json` prints
`"verdict"` beside `"ok"`), and 64 on a usage error.



`tap_element` includes bounded `target_state` observations (selected, checked, state_description,
value) after dispatch with effect checks enabled. Missing or ambiguous targets return null.
Observations do not create assertions; follow the tap with an explicit assertion when proof is
required. Set check_effect=false to omit this read for latency-sensitive captures.
