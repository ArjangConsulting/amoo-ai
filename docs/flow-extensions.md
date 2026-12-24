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
failure; after a non-zero exit the message quotes the end of stderr (2000 characters at most), with secret
values masked. Each call may take 60 seconds, or the step's `timeout_ms` (or `timeoutMs`) plus 10 seconds when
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
| `describe` | Once per run, before anything else, for each extension the flow declares or a step uses | — | `description` and `steps`: what the extension is for and the steps it offers; see [Describing steps](#describing-steps). A flow step it does not list, or a reply without the required fields, fails the run before any step runs. `amoo flow check` and [`amoo generate plan`](#generated-tests-emit) can call it too, outside a run. |
| `flow_start` | Once per run, before the first step | `vars`: the flow's variables | `ok`; with `false`, `message` says why. `false` fails the run before any step runs. See below. |
| `step` | For each of its steps | `step: {tool, name?, number, arguments}`; `tool` is the part after the dot | `ok`, `message` (the step's line in the output), `result` (any JSON, saved in `report.json`; amoo reads [some keys](#a-steps-result) of an object) |
| `flow_end` | After the last step, or when the run's extensions did not all start, for each one that answered `flow_start` | `verdict`: the run's verdict, `pass`, `fail` or `unknown`; `passed`: `true` only for `pass`; `apps_launched`: how many apps the run launched (`device_launch_app`, `start_session`); `app_terminated`: whether amoo ended every app the run launched first, so `false` with `apps_launched: 0` means there was nothing to end | `ok`, optional `message` and `result.failure_kind`. See below. |

An app the run launched keeps running after the last step, and keeps calling with whatever the
extension set up for the run, such as a mock-server session `flow_end` is about to release. A flow that
sets `"terminate_app_at_end": true` has amoo end every app it launched (`device_launch_app`,
`start_session`) after the last step, including when a step failed and stopped the run, and only then
call `flow_end`, with `app_terminated: true` when each of them ended.

When an extension does not start (it is missing, `describe` does not offer a step, or `flow_start`
fails or replies `ok: false`), the run fails with `verdict_reason: "extension_not_started"` and no step
runs. `report.json` then has one `teardown` entry, `{extension, ok: false, message}`, naming that
extension; `message` is what amoo printed and contains the extension's own `message`. Every extension
that answered `flow_start`, one that replied `ok: false` included, still gets `flow_end`, but what it
says there is not kept.

`flow_end`'s reply never changes the run's result: it was decided before `flow_end` and sent as
`verdict` and `passed`. A `message` with `ok: true` is printed as a note (`• flow_end <prefix>: …`). `ok: false`, or an
extension that fails to answer, is printed as a teardown warning (`⚠ flow_end <prefix> teardown warning: …`).
Both go in `report.json` under `teardown` as `{extension, ok, message}`, plus `failure_kind` when the
reply's `result` object has one (`{"ok": false, "message": "…", "result": {"failure_kind": "session_not_released"}}`),
so a script can tell what kind of cleanup failed without parsing `message`. Secret values are masked in both, as in a step's result. A check that should fail the
run belongs in a step before the end, such as `<prefix>.assert_request`, where it is an ordinary
failed step.

When SIGTERM or SIGINT [ends the run](device-tools.md#interrupting-a-flow), amoo kills the extension's
`step` in flight, so its reply and any new `state` are lost, lets a `flow_start` in flight answer for up
to 3 seconds, and calls `flow_end` with `verdict: "unknown"` (`fail` after an earlier failed step). The
`flow_end` calls then have until 6 seconds after the signal, all together, instead of 60 seconds each.
Each call runs in a process group of its own, so a signal to amoo's group, such as Ctrl-C, does not reach
the extension.

`amoo flow --devices` runs one flow per device, so each device gets its own `run.id`, `flow_start` and
`flow_end`: an extension that opens a resource per run (a mock-server session) keeps parallel devices apart.

### Describing steps

`describe` answers with a catalog that people and tools can read:

```json
{
  "protocol": 1,
  "description": "Drives the Example mock server: picks canned responses and checks the requests the app sent.",
  "steps": [
    { "name": "select_variant",
      "description": "Serves a named canned response for one endpoint until the run ends." },
    { "name": "assert_request",
      "description": "Checks the requests an endpoint received: how many, in which order, with which headers.",
      "check": { "kind": "exact_count", "argument": "times" },
      "needs_settle_when": ["distinct", "increasing"] },
    { "name": "assert_no_errors",
      "description": "Fails when the mock server rejected any request since the last mark.",
      "check": { "kind": "absence" } }
  ]
}
```

| Field | Required | Meaning |
| --- | --- | --- |
| `description` | yes | What the extension is for. |
| `steps` | yes | Every step it offers, as objects. May be empty. |
| `steps[].name` | yes | The step's name, the part after the dot. Each step has its own. |
| `steps[].description` | yes | What the step does, for whoever writes a flow. amoo prints it where it lists the steps an extension offers. |
| `steps[].check` | no | The step asserts something that more activity could turn from pass to fail. `kind` is `exact_count` or `absence`. |
| `steps[].check.argument` | for `exact_count` | The top-level argument that holds the count. When it is a whole number (digits only, with no sign: `0` included, or a string that is one once `${name}` resolves), the step asserts exactly that many. With any other value, or without it, that call is no such check. |
| `steps[].needs_settle_when` | no | Names of top-level arguments. When the flow gives any of them a value other than JSON `false` or `null`, the step's result can depend on activity that is still going on. |

`check` and `needs_settle_when` have one use today: they say whether a flow's `wait` before the step matters
to a [generated test](#generated-tests-emit). amoo decides that from them and the step's arguments alone; the
names of steps and arguments mean nothing to it.

- A property or `check.kind` amoo does not know is ignored, so an extension may declare more than the amoo
  that runs it reads. A known property never changes shape or meaning.
- A property that starts with `x_` is the extension's own; amoo will never define one.
- A known property with the wrong shape, a step that is only a name, a second step with the same name, and a
  missing or empty `description` make the reply invalid. The error names the place (`steps[1].check.argument`), never the value.
- `kind`, `argument` and the names in `needs_settle_when` are lowercase ASCII letters, digits and `_`, starting
  with a letter, as step names are.
- Descriptions are static text, not built from configuration: amoo masks only the values it knows are secret
  (the flow's secret variables and overrides).

`"codegen": {"declared_checks": true}` in `amoo capabilities` reports an amoo that reads these properties. An older one
uses only `name`, and still needs nothing else to run the steps.

### A step's result

`report.json` keeps a step's `result` as the extension wrote it, with secret values masked. When it is an object and `ok` is not
`true`, amoo reads these keys, each a string, as it does from its own tools:

| Key | Meaning | Effect |
| --- | --- | --- |
| `failure_kind` | What kind of failure this is, such as `request_missing`. A stable snake_case name for scripts to match; wording for people goes in `message`. | The run's `verdict_reason`, and the reason in the `Verdict:` line, when this step decides the verdict. |
| `code` | The error's own code, such as `no_such_endpoint`. | The same, when there is no `failure_kind`. |
| `failure_class` | `precondition`: the failed check was of the setup, so the app was never judged. amoo reads no other value. | The step fails as `(precondition)` and stops the run whatever `on_error` or `--continue-on-error` say. An `optional` step stays optional. |
| `verdict` | `unknown`: the step could not tell. amoo reads no other value, and reads this one whatever `ok` says; send it with `ok: false`. | The run stops as UNKNOWN (exit 4) unless an earlier step failed; `failure_kind` or `code` is its reason. |

```json
{ "protocol": 1, "ok": false, "message": "GET /v1/me was never requested",
  "result": { "failure_kind": "request_missing", "code": "no_match", "requests": 0 } }
```

These names are part of protocol 1. Every other key is the extension's own. An extension that exits
non-zero or does not reply with JSON leaves no `result`: to report a failure, exit 0 with `ok: false`.
amoo reads them from `step` replies only, except `failure_kind`, which it also keeps from a
[`flow_end`](#verbs) reply without letting it decide anything.

## Generated tests: `emit`

A generated test has no `wait` steps. When a flow pauses before an extension's step, with no step driving the
app between them, `amoo generate plan` runs that extension's `describe` and records a warning, which
`generate test` prints, when the step [declares](#describing-steps) that the pause matters:

| Declared | Warning category |
| --- | --- |
| `check` of kind `exact_count`, and the argument is a whole number | `exact_count_wait_dropped` |
| `check` of kind `absence` | `wait_before_absence_dropped` |
| `needs_settle_when`, and one of its arguments is given | `wait_before_absence_dropped` |

A step gets one warning, the first that applies, also when it has a `repeat`: the warning names that, and is
about every run. If the extension is not installed, fails, answers with an
invalid description or does not offer the step, `generate plan` writes no plan, says what to fix and exits 65.
It does the same when the count of an `exact_count` check comes from a `${name}` that the flow's `vars` do not
set, such as one from the environment: plan generation does not read the environment, so it cannot tell whether
the count is a whole number. A flow with no pause before an extension's step never runs the extension here.

`amoo generate plan --from-flow` keeps an extension step in the plan as written: its tool stays
`prefix.step`, and its arguments are kept as the flow's JSON (`${name}` references to the flow's
`vars` resolved). The plan also lists the extensions the flow declared and, when it uses any, keeps
the flow's `vars` as written. `amoo generate test` then asks each extension for its code, which amoo
places and indents:

| Request field | Value |
| --- | --- |
| `protocol`, `verb` | `1`, `"emit"`; `protocols` lists `[1, 2]`, the versions `emit` reads a reply in |
| `framework` | `xcuitest`, `espresso` or `compose` |
| `platform` | `ios`, `macos` or `android` |
| `phase` | `setup` and `teardown` once per extension, then `step` for each of its steps in order |
| `test_context` | the app's [test context](test-context.md), or `null`; an app whose base class already opens what the extension would (a mock session in `appFactory`) can emit nothing for setup |
| `vars` | the flow's `vars` as written, then `amoo generate test --var name=value` overrides: what `flow_start` got from `amoo flow`, so an extension finds its config the same way at both. `{}` for a plan compiled from a report |
| `step` | for `step` only: `{tool, arguments}`, `tool` without the prefix; see [Variables as code](#variables-as-code-protocol-2) |
| `var_expressions` | the test context's [`varExpressions`](test-context.md#flow-variables-as-expressions): flow variable name to the code that holds it. `{}` when none. A mapped name is absent from `vars` |

The reply needs `protocol: 1` and may carry:

| Field | Placement |
| --- | --- |
| `imports` | Module (Swift) or fully qualified (Kotlin) imports, deduplicated. |
| `members` | Declarations on the test class, from any phase's reply; a member several replies declare alike (a property each step stores into) is declared once, on an amoo whose `amoo capabilities` reports `codegen.member_dedupe: true`. XCUITest: the class is not main-actor isolated (its members are, one by one), so amoo writes `@MainActor` on each `func`, `var`, `let` or `subscript` at the member's top level, as the class used to imply, unless it already states an isolation (`@MainActor`, another global actor, `nonisolated`, `@concurrent`). Nested types are left as written. |
| `lines` | The phase's statements. XCUITest: `setup` before `app.launch()` in `setUp`, `teardown` after the failure attachments in `tearDown`. Espresso and Compose: an `@Before` and an `@After` method. `step`: where the step was in the flow; see [Steps before the launch](#steps-before-the-launch). |
| `requires` | `"throws"` and/or `"async"`: what the test function needs. `async` makes an XCUITest method `async throws`; it is refused for setup or teardown in XCTest's synchronous lifecycle and for Kotlin, whose JUnit tests cannot suspend. |

| `launch_environment` | Protocol 2, `setup` only: launch environment key to the code for its value. See below. |

A reply with nothing but `protocol` emits nothing. `ok: false` with a `message` means the extension
cannot express that part in this framework: generation stops and names it, as it does for a step
with no equivalent, unless `--allow-incomplete` is passed, which puts a failing statement there (for a refused
`setup` or `teardown`, in that method). With `--out`, the generated file's
[provenance sidecar](codegen-pipeline.md) then lists each one under `refused_steps`.
A missing extension, a non-zero exit or a reply that is not JSON stops generation. In the `message` and in the
stderr a failure quotes, amoo masks every `--var` value and each flow variable whose name reads as a secret.

### Optional steps

A step with `"optional": true` needs nothing from the extension: amoo puts the emitted `step` lines in a block
whose failure does not fail the test (with `await` when the lines await). `emit` can write its ordinary code,
including failing assertions. When those lines declare a local that a later step's lines use, the block would
hide it, so amoo leaves the step required and `generate test` says so; keep such a value in a member.

### Variables as code (protocol 2)

When the test context maps a flow variable in `varExpressions`, the generated test reads it from code
the app's harness provides, so the extension must not quote its literal. A `step` request then differs
in three ways:

- `step.arguments` keeps each string that refers to a mapped variable as written (`"${account_email}"`),
  with other variables filled in; strings that refer to none are as before.
- `step.expressions` maps a [JSON Pointer](https://www.rfc-editor.org/rfc/rfc6901) into `arguments`
  (`/claims/sub`) to the code for that whole value in the request's `framework`. Paste it unquoted in
  place of the value; never parse `${…}` yourself.
- `step.expression_forms` maps the same pointers to `whole` (the value is one reference: the code is the
  bare expression, `account.email`) or `interpolated` (text around references: the code is a complete
  string literal, Swift `"Bearer \(account.email)"`, Kotlin `"Bearer ${account.email}"`, its text
  already escaped).

Every expression is a `String` in the generated language; a slot that needs another type (a count, a
typed JSON value) is the extension's to wrap or refuse with `ok: false`. A mapped variable in an object
key stops generation. A step whose request carried `expressions` and whose reply says `protocol: 1` is
counted as a refusal, since a version-1 extension would have written the reference as text. Without
`varExpressions`, requests carry no `expressions` and a version-1 reply works as before.

### Steps before the launch

A step written before the flow's first `device_launch_app` or `start_session` (preparing a fixture or a
server response the app reads at startup) runs before the launch in the generated test too, after every
extension's `setup` lines:

- XCUITest: in `setUp`, right before `app.launch()`. Under `synchronousLifecycle` that is
  `setUpWithError`, so code that needs `async` is refused.
- Espresso and Compose: in the test method, before `ActivityScenario.launch` or the context's
  `launchWrapper`.

A step from a called flow counts where the call expands. A local such a step declares (`let mark = …`,
`val mark = …`) lives where its code lands: a later step can use it in Espresso and Compose while the
test method stays whole, but not in XCUITest, where it is in `setUp`, nor once `codeStyle.maxBodyLines`
moves the later step into a step function. Generation stops there, naming both steps; an extension
that needs a value across the launch keeps it in a member. Generation stops, naming the step, when a
built-in step comes before the launch, or when the test context's harness launches the app
(`harnessLaunchesApp`) before any generated code runs. On XCUITest, a harness that calls a method of
its own right before its launch can name it in the context's
[`preLaunchHook`](test-context.md#the-pre-launch-hook); the steps, after every extension's setup lines,
then go in an override of it. `amoo capabilities` reports
`"codegen": {"pre_launch_steps": true}` on an amoo that places these steps; an older one moved them
after the launch.

### Launch environment from setup (protocol 2)

A `setup` reply may carry `launch_environment`, `{KEY: code}`, for a key whose value only exists once
its setup ran (a mock session's URL). amoo sets it where the test configures its launch, after every
extension's setup lines: in XCUITest inside `setUp`, before `app.launch()`, where setup's locals are in
scope; in Espresso and Compose as an extra of the launch in the test body, after the `@Before` setup,
where only members are. A key the flow's own launch sets wins, as at run time. The same key from two
extensions stops generation, and so does a context that leaves no place for it: an XCUITest harness
that launches the app (`harnessLaunchesApp`), which builds it before the generated `setUp` runs, or a
Kotlin `launchWrapper` without `{{extras}}`.
