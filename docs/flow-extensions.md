# Flow extensions

A flow step whose tool is `prefix.step` is run by an outside program, `amoo-ext-<prefix>`, instead of by
amoo. `moq.select_variant` is the step `select_variant` of `amoo-ext-moq`. amoo knows nothing about what an
extension does: it describes it, starts it for the run, hands it its steps, and ends it. That lets a flow
drive a mock server, a feature-flag service or a backend fixture between device steps, over the same
companion connection, without amoo depending on any of them.

```json
{ "platform": "ios", "steps": [
  { "tool": "start_session", "arguments": { "app_id": "com.example.app" } },
  { "tool": "moq.select_variant", "arguments": { "endpoint": "GET /v1/me", "variant": "server-error" } },
  { "tool": "tap_element", "arguments": { "id": "profile.refresh" } },
  { "tool": "moq.assert_request", "arguments": {
      "endpoint": "GET /v1/me", "times": 1, "headers": { "authorization": { "scheme": "Bearer" } } } } ] }
```

An extension a flow needs only for its launch environment (a mock-server session, with the app then
checked through its own UI) has no step to name. List it at the top of the flow, and it is started and
ended like one a step uses:

```json
{ "platform": "ios", "extensions": ["moq"], "steps": [ … ] }
```

Prefixes and step names are lowercase ASCII letters, digits and `_`, starting with a letter. Built-in tools
never contain a dot, so they cannot collide. Arguments of an extension step may be JSON objects and arrays
as well as strings, numbers and booleans; `${name}` resolves in every string inside them. Built-in tools
still take scalar arguments only.

## Finding the program

amoo looks for an executable named `amoo-ext-<prefix>` in each directory of `AMOO_EXTENSION_PATH`
(colon-separated), then of `PATH`. Point `AMOO_EXTENSION_PATH` at a local build to use it without
installing it. A flow that uses a missing extension fails before its first step.

## Protocol (version 1)

amoo runs `amoo-ext-<prefix> <verb>` with one JSON object on stdin and reads one JSON object from stdout.
stderr is free for the extension's own logging. A non-zero exit, or stdout that is not a JSON object, is a
failure. Each call may take 60 seconds, or the step's `timeout_ms` (or `timeoutMs`) plus 10 seconds when
that is longer.

A step's arguments belong to the extension, and amoo passes them through as written. amoo's own JSON
(flow keys, tool arguments, results, `report.json`) is snake_case, so snake_case step arguments keep a
flow in one style; an extension that maps them to a camelCase service does so inside itself.

Every request has:

| Field | Value |
| --- | --- |
| `protocol` | `1` |
| `protocols` | every version amoo reads a reply in: `[1]` |
| `verb` | the verb, also passed as the first argument |
| `run` | `{id, flow, output_dir, platform, device_id}` for this flow run on one device (absent fields are omitted) |
| `state` | the last `state` this extension replied with in this run, or `null` |

Every reply has `protocol`, one of the request's `protocols`; a reply in another version is rejected.
An extension that speaks several versions answers in the highest one listed. Any reply may also carry:

| Field | Effect |
| --- | --- |
| `state` | Any JSON. Replaces the state amoo sends back on the next call, unread. An extension keeps its per-run data here (a session id, marks) instead of running as a background process. |
| `launch_environment` | Object of strings. Merged into the `environment` of every later `start_session` and `device_launch_app` step, after the step's `${name}` references resolve; a key the step sets itself wins. |
| `vars` | Object of strings. Available to later steps as `${name}`, replacing a flow variable of the same name. |

### Verbs

| Verb | When | Request adds | Reply adds |
| --- | --- | --- | --- |
| `describe` | Once per run, before anything else, for each extension the flow declares or a step uses | — | `steps`: the step names it offers (strings, or `{name}` objects). A flow step it does not list fails the run before any step runs. |
| `flow_start` | Once per run, before the first step | `vars`: the flow's variables | `ok`. `false` fails the run before any step runs. |
| `step` | For each of its steps | `step: {tool, name?, number, arguments}`; `tool` is the part after the dot | `ok`, `message` (the step's line in the output), `result` (any JSON, saved in `report.json`) |
| `flow_end` | After the last step, whenever `flow_start` succeeded | `passed`: whether the run passed; `apps_launched`: how many apps the run launched (`device_launch_app`, `start_session`); `app_terminated`: whether amoo ended every app the run launched first, so `false` with `apps_launched: 0` means there was nothing to end | `ok`, optional `message`. See below. |

An app the run launched keeps running after the last step, and keeps calling with whatever the
extension set up for the run, such as a mock-server session `flow_end` is about to release. A flow that
sets `"terminate_app_at_end": true` has amoo end every app it launched (`device_launch_app`,
`start_session`) after the last step, including when a step failed and stopped the run, and only then
call `flow_end`, with `app_terminated: true` when each of them ended.

`flow_end`'s reply never changes the run's result: it was decided before `flow_end` and sent as
`passed`. A `message` with `ok: true` is printed as a note (`• flow_end <prefix>: …`). `ok: false`, or an
extension that fails to answer, is printed as a teardown warning (`⚠ flow_end <prefix> teardown warning: …`).
Both go in `report.json` under `teardown` as `{extension, ok, message}`. A check that should fail the
run belongs in a step before the end, such as `<prefix>.assert_request`, where it is an ordinary
failed step.

`amoo flow --devices` runs one flow per device, so each device gets its own `run.id`, `flow_start` and
`flow_end`: an extension that opens a resource per run (a mock-server session) keeps parallel devices apart.

## Generated tests: `emit`

`amoo generate plan --from-flow` keeps an extension step in the plan as written: its tool stays
`prefix.step`, and its arguments are kept as the flow's JSON (`${name}` references to the flow's
`vars` resolved). The plan also lists the extensions the flow declared and, when it uses any, keeps
the flow's `vars` as written. `amoo generate test` then asks each extension for its code, which amoo
places and indents:

| Request field | Value |
| --- | --- |
| `protocol`, `verb` | `1`, `"emit"` |
| `framework` | `xcuitest`, `espresso` or `compose` |
| `platform` | `ios`, `macos` or `android` |
| `phase` | `setup` and `teardown` once per extension, then `step` for each of its steps in order |
| `test_context` | the app's [test context](test-context.md), or `null`; an app whose base class already opens what the extension would (a mock session in `appFactory`) can emit nothing for setup |
| `vars` | the flow's `vars` as written, then `amoo generate test --var name=value` overrides: what `flow_start` got from `amoo flow`, so an extension finds its config the same way at both. `{}` for a plan compiled from a report |
| `step` | for `step` only: `{tool, arguments}`, `tool` without the prefix |

The reply needs `protocol: 1` and may carry:

| Field | Placement |
| --- | --- |
| `imports` | Module (Swift) or fully qualified (Kotlin) imports, deduplicated. |
| `members` | Declarations on the test class. XCUITest: the class is not main-actor isolated (its members are, one by one), so amoo writes `@MainActor` on each `func`, `var`, `let` or `subscript` at the member's top level, as the class used to imply, unless it already states an isolation (`@MainActor`, another global actor, `nonisolated`, `@concurrent`). Nested types are left as written. |
| `lines` | The phase's statements. XCUITest: `setup` before `app.launch()` in `setUp`, `teardown` after the failure attachments in `tearDown`. Espresso and Compose: an `@Before` and an `@After` method. `step`: where the step was in the flow. |
| `requires` | `"throws"` and/or `"async"`: what the test function needs. `async` makes an XCUITest method `async throws`; it is refused for setup or teardown in XCTest's synchronous lifecycle and for Kotlin, whose JUnit tests cannot suspend. |

A reply with nothing but `protocol` emits nothing. `ok: false` with a `message` means the extension
cannot express that part in this framework: generation stops and names it, as it does for a step
with no equivalent, unless `--allow-incomplete` is passed, which puts a failing statement there (for a refused
`setup` or `teardown`, in that method).
A missing extension, a non-zero exit or a reply that is not JSON stops generation.
