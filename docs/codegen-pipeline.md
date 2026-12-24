# Recording → plan → generated test

How a driven session becomes a standalone XCUITest / Espresso file. Read this before touching
`SessionPlanCompiler`, the emitters, or session recording in `ToolExecutor`. The logic is spread
across several modules and two tool vocabularies, and the
connections are not obvious from any single file.

## Data flow

```mermaid
flowchart TD
    A["Recorded tool calls\n(tap_element, find_elements, assert_absent, …)\nwith session_id"] --> B
    B["DriverToolExecutor.execute\n→ recordIfNeeded"] -->|"one SessionAction per call\n(control-plane calls skipped)"| C
    C["TestSession.actions\n(+ FileSessionStore → report.json)"] --> D
    D["SessionPlanCompiler.compile(report:)"] --> E["CompileSessionToPlanResult"]
    E --> F["StudioAuthoredTest\n(compiledPlan.toolOperations + steps + warnings)\n= plan.json"]
    E --> G["CompiledSessionFlow\n= flow.json (replay via `amoo flow`)"]
    F --> H["GenerateCommand.runGenerateTestCommand\n(--plan, --context, --test-name, --allow-incomplete)"]
    H --> I["StudioCodeEmitting\n(XCUITestEmitter [ios | macos] / EspressoEmitter / ComposeEspressoEmitter)"]
    I --> J["StudioTestExportResult\n= a .swift / .kt file"]
```

Entry points for compiling and exporting tests:

- `amoo generate plan --report report.json [--context …] --out dir/` — step D only
  (`Sources/CLI/GeneratePlanCommand.swift`). `--from-flow flow.amoo.json` replaces `--report` to
  author a plan by hand: the flow is turned into the report a recording of it would have produced
  (a `device_launch_app` step supplies the app id and launch configuration) and compiled the same way.
  Since that first launch is not a step, the plan records where it stood: `preLaunchOperations` counts
  the leading `toolOperations` the flow ran before it (absent when the flow launched first, as in
  every older plan). Only flow-extension steps may run there; the emitters place their code before
  the launch and refuse a built-in step there, or a context whose harness launches the app, unless
  an XCUITest context names the harness's `preLaunchHook`, whose override then holds them
  (`XCUITestEmitter+PreLaunchHook.swift`). `amoo capabilities` reports
  `codegen.pre_launch_steps: true` and `codegen.pre_launch_hook: true` on a build that does this.
  `--types-from <run>/report.json` adds the element types a run of that flow recorded
  (`FlowRecordedTypes.swift`), matched by flat step number; a step whose tool or written `selector`
  differs from the flow's refuses the report.
- `amoo generate test --plan plan.json [--context …]` — steps H–I
  (`Sources/CLI/GenerateCommand.swift`).
- The session-backed executor used by Studio runs step D at `end_session`, writing `plan.json` and
  `flow.json` through `SessionArtifactWriter`. `compile_session_to_plan` previews the same compilation
  while the session is still open. Lifecycle calls stay out of the application steps.

## Who owns what

| Stage | Module / file | Notes |
| --- | --- | --- |
| Record a tool call as a `SessionAction` | `AmooTools` — `ToolExecutor.recordIfNeeded` | Skips `controlPlaneTools`. Assigns `SessionAction.Intent` (`testStep` / `assertion` / `diagnostic` / `failedProbe` / `recovery`). Redacts secret args. Persists versioned diagnostic evidence for audits and traversal; speech retention is opt-in. |
| Session state + persistence | `TestSession` — `TestSession`, `SessionManager`, `SessionStore`, `SessionReport` | `report.json` date handling: `SessionReport.makeJSONEncoder()/makeJSONDecoder()` **only**. |
| Compile a report into a plan | `SessionCompiler` — `SessionPlanCompiler` (`+Semantics`, `+Inspection`, `+Translation`) | Deterministic, no LLM. |
| Plan / context / warning types | `StudioProtocol` — `StudioChatService.swift` (`StudioAuthoredTest`, `StudioTestContext`, `StudioToolOperation`, `StudioCompiledPlan`, `StudioPlanWarning`), `StudioTool.swift`, `StudioCodeExport.swift` | The wire format for `plan.json`. |
| Emit source | `TestCodeGenerator` — `XCUITestEmitter`, `EspressoEmitter`, `ComposeEspressoEmitter`, `TestCodeEmitter.swift` (shared naming), `HelperBinder` | `AmooTools` does **not** depend on this module. |
| CLI agent guidance | `plugins/amoo/skills/driving-amoo/SKILL.md` | Covers authoring flows and exporting native tests. |

## Two tool vocabularies — do not conflate

- **Device-tool vocabulary** (what agents, flows, and tool schemas name):
  `assert_absent`, `start_session`, `end_session`, `swipe_in_direction`, `tap_element`, …
  Defined in `Sources/AmooTools/Tools/*.swift`, dispatched in `ToolExecutor+Dispatch.swift`.
- **Compiled-plan vocabulary** (`StudioTool`, what `plan.json` / emitters / `StudioAutomationService`
  use): `assert_not_visible`, `assert_enabled`, `tap_element`, …
  `SessionPlanCompiler.translate` maps device-tool names onto these (`assert_absent` → `assert_not_visible`).

So `assert_not_visible` in an emitter or fixture is correct; agent-facing text must say
`assert_absent`. Adding a tool means updating both sides plus every `switch StudioTool` (no
`default:` — the compiler enforces exhaustiveness).

## Background and foreground

`press_home` compiles to `XCUIDevice.shared.press(.home)` on iOS and to a pasted `pressHome()` helper
on Android. The helper opens the home screen, waits up to 5 seconds until no Activity of the app is
resumed, paused or started, and then 1 more second, because `ProcessLifecycleOwner` reports the
background 700 ms after the last pause. Neither Android helper uses UiAutomator, so the test runs while
a companion holds the device's UiAutomation. The system-dialog helpers do use it: stop the companion
before running a test that has them. `activate_application`
brings the app back without relaunching it: `app.activate()` in an XCUITest, a pasted
`activateApplication()` helper on Android. That one moves the app's most recent task to the front (or
sends the launcher's intent when no task is left), waits for a resumed Activity, and fails if the first
to resume is not the one the test left on top, unless that one has finished or was destroyed.
The live tool of the same name compiles to it from a flow or a recording. The operation takes
no arguments and always means the app under test: the step's `app_id` and `timeout_ms` are left out,
and a step that activated another app, or named one when the recording does not say which app is under
test, is excluded with a warning. `device_launch_app` never compiles to
it, because a live launch always restarts the app. How the live tool works is in
[`device-tools.md`](device-tools.md#background-and-foreground).

## Control-plane calls never become test steps

amoo's own lifecycle tools (`start_session`, `end_session`, `compile_session_to_plan`,
`list_sessions`, `get_session_report`) are not application actions:

1. `ToolExecutor.recordIfNeeded` (`ToolExecutor.controlPlaneTools`) — never written to history.
2. `SessionPlanCompiler.process` (`SessionPlanCompiler.controlPlaneTools`) — backstop for older
   recordings / hand-edited reports: classified `.notApplicable`, **not** `.excluded`, so a stray
   one cannot trip the incomplete-plan gate or produce a trailing `XCTFail`.

A recorded `compile_session_to_plan` still carries a useful `test_name` / `test_description`;
`SessionPlanCompiler.compile` recovers those when the report itself lacks them.

## A tap's expectation is its postcondition

`tap_element` with `expect_id` / `expect_label` / `expect_contains_text` waits on the device for that
element, so `SessionPlanCompiler.tapPostcondition` compiles it as a second operation after the tap:
`assert_visible`, or `assert_absent` with `expect_absent=true`, carrying `expect_timeout_ms` as
`timeout_ms`. The assertion carries `first=true`: the device took any matching element as the
expectation met (or none left as absent), so the generated lookup takes the first match instead of
needing exactly one, which failed where the flow passed when iOS reported an alert's button twice.
That applies only to the derived check; the tap's own target, and an explicit `assert_visible`, stay
as strict as written. The assertion-quality review counts it, so a flow that ends on such a tap gets
no "final mutation has no following semantic assertion" warning.

When the next step uses the same element (the same `id` / `label` / `contains_text`, with no `index` or
`parent_id`), the emitters merge the check into it (`ExpectationMerging`), so the test waits once and
declares one local. The next step's own lookup is the one kept, so it still fails on several matches
unless it recorded `first`. Its wait takes the expectation's timeout and needs a visible element, also in
a check that alone needs the element only to exist (`assert_text`, `assert_value`). The plan keeps both
operations. Not merged: an authored `assert_visible`, a step with a bound helper or `assertionBindings`
entry, an expectation with an uncompiled action after it, `scroll_to_element`, `drag`, and a state check
(`assert_selected`, `assert_enabled`, …) whose timeout differs from the expectation's, or any state check in Espresso, which
waits for the view and its state in one call.

## `assert_visible` reads geometry, not hittability

Live, the iOS companion takes XCTest's `visibleFrame` (the element's frame cut to each container's, up
to its window) and requires it to have a size and overlap the app's frame. Hittability is a different
question: XCUITest reports a plain container (`.accessibilityElement(children: .contain)`) and a covered
element as not hittable, though both are visible live. So `assert_visible`, and a tap's expectation
merged into a presence check, become `waitForVisibility`, a helper pasted only when used, in
SwiftTestCommonsXCUI mode too. It walks `app.snapshot()` and cuts the frames itself, since `visibleFrame` is
not public. An element the app's snapshot leaves out has to be hittable. On macOS the companion compares
the element's own frame with the display showing the app's window, and so does the helper. Gestures keep
`waitForHittability`, so an `assert_visible` before a tap on the same element leaves two waits.

A context that binds `waitForHittability` and no `waitForVisibility` in `waitBindings` keeps that binding for
`assert_visible` too; to give the assertion a wait of its own, bind `waitForVisibility`. On Android nothing
differs: the companion reads `isVisibleToUser`, and `isDisplayed()` / `assertIsDisplayed()` ask for a
visible part of the view as well.

## `set_text` resolves its field as the live tool does

Live, `set_text` / `fill_field` take the one text input among several matches when no pick was recorded
(`resolveTextInput`): a SwiftUI search bar's magnifier image carries the field's id. A generated XCUITest
does the same through its `textInput(_:timeout:)` helper (text, secure, search and text-view fields), and
stays strict otherwise. A selector an earlier step already resolved reuses that step's variable. Espresso's
`textInput(matcher)` takes the one `EditText`, and Compose's `textInputNode(...)` the one node with
`hasSetTextAction()`; both count after the step's wait, so they see the screen the step acts on.

On iOS, live typing and a generated test's `typeText` go through the field's on-screen keyboard. Under
a non-Latin app language, a field that asks for no keyboard type opens that language's keyboard, and
Latin text typed into it lands nothing or drops letters. An email or URL keyboard is always Latin; any
other field that takes Latin input, such as a password `SecureField`, needs an ASCII-capable keyboard
(`.keyboardType(.asciiCapable)` in SwiftUI, `keyboardType = .asciiCapable` in UIKit). That is the app's
fix: the generator types what the step recorded and does not change the field's keyboard.

## Compose test tags and the merged tree

Compose never merges a test tag into a parent that merges its children's semantics (`clickable`,
a `Button`), so a tag on such a child exists only in the unmerged tree, where UIAutomator, and so a
flow, finds it. The merged tree still holds what the parent shows, such as its children's text, which
a text check or a tag-plus-label matcher on a tagged parent needs. `ComposeEspressoEmitter` therefore
looks for a node named by a tag (`id` or `parent_id`) in both trees: it waits until either has a
match (`anyTaggedNode(M)`), then acts on the merged node when there is one and on the unmerged one
otherwise (`taggedNode(M)`, `taggedNodes(M)[i]` for a pick); `assert_not_visible` waits until neither has
one (`noTaggedNode(M)`). Those are generated helpers (`ComposeNodeHelpers`), pasted only when used, so
each step passes its matcher once. KotlinTestCommons' `waitUntilDisplayed` / `waitUntilGone` search one
tree, so tagged steps use the same helpers in that mode too. Steps without a tag stay in the merged tree. Waits stay on one line, because
`KotlinSourceFinishing.withoutRepeatedWaits` reads them line by line.

## Called flows in a plan

A flow's `call` steps are expanded before compiling, so `toolOperations` stay flat. The plan keeps each
call in `compiledPlan.groups`: its `id` (`group-1`, … in run order), the called file's `name` and
`flow` path, the call's `with` as written (`arguments`), the called flow's unpassed `vars`
(`defaults`), the inclusive `firstAction`/`lastAction` range of `step-<n>` operations it produced (a
call that produced none has `lastAction == firstAction - 1`, before the next action), and `parent` for
a nested call. A repeated call is one group per repetition. Emitters ignore groups today and emit the
expanded steps, as an older amoo reading the plan does.

## Flow variable references in a plan

`generate plan --from-flow` fills `${name}` from the flow's `vars`, as today, so every operation's
`arguments` hold values. An operation whose flow arguments held a reference also carries
`references`: those arguments as written, keyed as `arguments` is (`{"value": "${account_email}"}`;
an extension step's `arguments_json` as written). An argument a later compiler pass rewrote keeps no
reference. A name the flow does not define stays as `${name}` in `arguments` with today's `redacted`
warning. Plans without references omit the key, and an older amoo ignores it and emits the values.

## System prompts in generated tests

`AmooCore.ApplePromptPolicy` supplies the host identifiers, title prefixes and ordered
button labels to both the live driver tools and the XCUITest emitter. Generated tests
embed those values and run independently. Account titles match only in SpringBoard.
An app-owned alert titled "Apple Account Verification" stays open. Password titles
match in the app or Safari view service. Before each press, amoo reads the dialog's
hierarchy again and presses only a visible, enabled button inside the same dialog. When the
dialog closed meanwhile, nothing is pressed and the step goes on; when it cannot be read, a tap
or gesture is refused. A generated XCUITest presses only an enabled button and waits for one still
sliding in to become hittable. The live tap report includes
`system_dialog_precheck.springboard_read_ms` when it queries SpringBoard.

A flow that sets `dismiss_system_dialogs` (at the top, or on any step) records
`dismissSystemDialogs: true` in the plan. The generated iOS test then answers an Apple password
prompt the way amoo does: a private `answerSystemPasswordPrompt()` looks for a sheet or alert titled
like "Save Password?" in the app and in Safari's view service (`com.apple.SafariViewService`, which
draws it), or like "Apple Account Verification" in SpringBoard, and presses Not Now or Cancel, never
Save or Settings; a permission alert is never answered. It presses once more if the prompt stays (a
prompt still sliding in can drop a press). Each answer is an `XCTContext` activity named "Answered
"<title>" with <button>", with a screenshot of the prompt kept in the results, so a passing run shows
it met one. The `waitForExistence` / `waitForHittability` / `waitForVisibility` / `waitForAbsence` helpers give their
condition up to two seconds, answer a prompt covering the app and wait again, so an answered prompt
costs about two seconds, not the whole timeout; without one they wait out the rest and look for a
prompt once more if that fails, as amoo answers a prompt behind a failed step and runs it again.
A hittability wait first looks for a prompt in SpringBoard and, while Safari's view service runs, in
that service and the app, since XCTest raises "Failed to determine hittability" for
an element under the sheet instead of timing out. With
SwiftTestCommonsXCUI helpers, a wait that answers comes first. Titles are matched in English, as amoo
matches them, so a simulator in another language never answers the prompt. A test whose flow did not ask is unchanged, and waits bound to the app's own helpers
(`waitBindings`) are the app's to handle; when every wait is bound, nothing calls the prompt helpers,
so they are not pasted. A bound helper is removed with its own doc comment and the blank line after
it, nothing else.

On Android, amoo answers only another app's "isn't responding" dialog, pressing Wait, and the
generated test does the same. That dialog takes window focus from the app, so every Espresso call
fails with `RootViewWithoutFocusException` after about 10 seconds until it is answered, while Compose
queries and actions are not affected (measured on an API 35 emulator). Each Espresso call is wrapped
on its own in `answeringSystemDialog { ... }`: the waits, the actions and `pressBack()` in a Views test,
and only `pressBack()` in a Compose test. The wrapper presses Wait and runs that call once more only
when it failed for want of focus. Espresso sends nothing before it has focus, so the retry never
repeats an action; a whole step is never wrapped, because an earlier call in it may already have
landed. It never presses Close app, never answers a crash dialog, and leaves the app under test's
own dialog alone (named by its label or package in the title), as amoo does. The private helper is
pasted into the test in both modes and needs
`androidTestImplementation("androidx.test.uiautomator:uiautomator:<version>")`; KotlinTestCommons'
`device` module carries the same `answeringSystemDialog`. Extension code and context helper calls are
the app's to handle. A test whose flow did not ask, or a Compose test without a back press, is
unchanged.

## Diagnostic audit and speech evidence

`audit_app`, `audit_security`, `audit_accessibility`, `audit_accessibility_native` and
`test_voiceover`, `analyze_ai_testability`, `highlight_a11y_issues` and `suggest_test_actions` are observations. Recording marks them diagnostic, including execution failures,
and preserves versioned structured `diagnosticEvidence` on the action. Speech is omitted by default;
`record_speech=true` explicitly retains it with session secret redaction. Compilation classifies these
names as `notApplicable` even in older reports, before inspection-to-assertion heuristics. They do
not create assertions or excluded steps. Review their coverage/verdict/cleanup in the source report.

The exception is `audit_accessibility_native` called with `fail_on_issues=true`. That call fails
unless the audit ran and found no issues, records with intent `assertion` (even when it failed), and
compiles to an `excluded` warning: generated tests do not reproduce the audit yet, so it cannot
disappear as an observation.

`assert_accessibility_journey` is an authored assertion, not an observation. Its structured
checkpoint evidence is retained with the action; speech remains opt-in. Compilation produces
an `excluded` warning even for a failed journey, so unsupported export cannot silently remove
an assertion. The native journey lifetime is not yet reproduced by the generated-test emitters.
See [authored accessibility journeys](accessibility-journeys.md).

## Where variable names are decided

Three cooperating layers — a change in the wrong one is silently overridden:

1. **Compiler, semantic hints** (`SessionPlanCompiler+Semantics.swift`) — writes naming-only args
   onto operations, never touching the selector or step text:
   - `attachRecordedTargetType` — carries the type the run resolved a step's target to (the
     action's `targetElementType`, recorded for single-target tools) onto it as `element_type`.
   - `attachObservedLabel` — carries a `find_elements` label onto an id-only selector as `name_hint`.
   - `attachGestureTargetLabel` — carries a row label onto an element-scoped
     `swipe_in_direction` / `scroll` as `name_hint`. (Not `element_label`: that is a selector
     constraint and, next to `element_id`, must match too.)
   - `annotatePresetOptionTaps` — a bare-label tap in a create → choose → confirm flow gets
     `name_hint = "<label> preset option"` so a picker option (`laundryPresetOption`) does not
     collide with the catalog row of the same name (`laundryTaskRow`).
2. **Emitter, name derivation** (`TestCodeEmitter.swift` — `TestIdentifierNaming.elementVariableBase`):
   label / role / container tokens from the label and the accessibility-id path; opaque tokens
   (UUIDs, hashes, numeric ids) are dropped, never used in an identifier. With no label, a last
   segment ending in a role word names the element with the words before it
   (`app.toolbar.search_button` → `searchButton`, not `toolbarButton`). `name_hint` wins over the
   raw label. An id mapped through `selectorExpressions` is named from its expression instead
   (`MappedSelectorNaming.swift`): the accessor's last member, each argument value without its label,
   any label or text the query also matches on,
   then a type suffix from the recorded `element_type`, a role-named namespace (`AppID.Tab.tasks` →
   `tasksTab`), the lookup's typed query, or `View`. `AppID.card("featured.1440")` → `cardFeatured1440View`.
   With no recorded type, a step implies one for its own lookup (`set_text` a text field, a secure one
   for a credential); a name already ending in a role word takes no fallback suffix. Names hold ASCII
   letters and digits only (`TestIdentifierNaming+Words.swift`): accents fold (`Café` → `cafe`), `ß`,
   `æ`, `ø` and the like are spelled out, and a label in another script names nothing, so the id's
   words name the element. A test name in such a script gives `GeneratedTest`.
3. **Emitter, collision resolution** (`LocalNameAllocator`) — appends a deterministic numeric
   suffix only when two genuinely distinct selectors still derive the same base. It also shortens a
   name over `codeStyle.maxIdentifierLength`, so every allocator is made with the test's context.

## Generated-test context

`StudioTestContext` (in the plan's `testContext`, or via `--context`, or via a Studio
session's `context_path` / `context_json`) supplies the host app's base class, app
factory, launch behavior, imports, reusable helpers, and id catalog. Generation never guesses:
a helper is emitted only for an operation whose planner bound it; a selector is rewritten only for
an id listed in `selectorExpressions`. Full schema: [`test-context.md`](test-context.md).

## Flow extension steps

A flow step named `prefix.step` belongs to an outside `amoo-ext-<prefix>` program
([flow extensions](flow-extensions.md)). The compiler keeps it as an operation with that tool and an
`arguments_json` argument, never excluding it. When a `wait` precedes the step, `generate plan` runs
the extension's `describe` (`Sources/CLI/DroppedWaits.swift`) and refuses the plan if it cannot. `generate test`
calls the extension's `emit` verb (`Sources/CLI/GenerateExtensionCode.swift`), replaces each such operation with an `extension_code`
operation carrying its lines, and attaches imports, members, setup, teardown and `requires` as
`StudioAuthoredTest.extensionCode`. Each emitter's `statement` prints `extension_code` lines as they are;
XCUITest places setup and teardown in its lifecycle overrides, and the Kotlin emitters add `@Before` /
`@After` through `KotlinSourceFinishing.applyingExtensionCode`.

## Optional steps

`amoo flow` tries a step with `"optional": true`, reports its failure whatever the cause, and goes on. The
generated test does the same. `GeneratePlanCommand` passes the flagged steps to the compiler, which writes
`"optional": true` on the operation (`StudioToolOperation.optional`, left out when the step is required) and on
the step in `flow.json`. The emitters put the operation in a call of a pasted `optionalStep` helper
(`OptionalSteps`, `XCUITestEmitter+OptionalSteps`, `KotlinOptionalStep`):

```swift
optionalStep("tap_element promo.close") {
    let close = app.buttons["promo.close"]
    guard close.wait(for: \.isHittable, toEqual: true, timeout: 3.0) else { return }
    close.tap()
}
```

| Step | In the generated test |
| --- | --- |
| Gesture or text entry | Waits for the element as long as the flow states; when it does not come, the rest of the block is skipped. |
| `wait_for`, `assert_visible` | Waits as long as the flow states; the outcome decides nothing. |
| `assert_absent` | Waits as long as the flow states; an element that stays is recorded without failing the test. |
| Any other assertion | Skipped when the element is absent. On a present element it is made, and a failure is recorded without failing the test. |
| No element (`press_back`, a screen swipe, a relaunch), a bound helper, extension code | Run; a failure is recorded without failing the test. |
| An action that fails on a present element | The same: recorded, not fatal. |

XCUITest records such a failure as an expected one (`XCTExpectFailure`, not strict). The helper turns
`continueAfterFailure` on while the step runs, since with it off XCTest ends the test at an expected failure
too and reports it passed with the later steps never run. An element that never came, or a label or text
that matches several elements, which live refuses too, leaves only the step's activity in the results.
Kotlin runs the statement a required step gets, catches what it throws and writes it to logcat under
`OptionalStep`.

A required step is never weakened by an optional neighbour: a block's locals and waits are not reused after
it, a required tap's `expect_*` is not merged into an optional step, and a Compose `scroll` does not look for an
optional step's element. An optional tap's own `expect_*` goes in the tap's block, so a skipped tap skips it.
Optional steps prove nothing to the [assertion-quality review](#assertion-quality-review).

What stays required, and says so:

- The flow's first launch, which the test cannot do without: an `approximate` plan warning.
- A relaunch with only one of its two steps (terminate and launch) optional: an `approximate` plan warning.
- An extension step whose code declares a local a later step uses, which the block would hide: a
  `generate test` warning.
- A step with no plan equivalent, or one its extension refuses, still blocks generation, and with
  `--allow-incomplete` gets a failing statement, as a required one does.

## The `--allow-incomplete` gate

`amoo generate test` refuses to emit when `compiledPlan` has `excluded` warnings (a recorded step
with no `StudioTool` equivalent — usually a raw coordinate tap on an unidentified element). Fixing
the recording (add an accessibility id, drive through an addressable ancestor, re-record) is the
intended response. `--allow-incomplete` emits anyway and inserts a failing statement (`XCTFail`, or
`org.junit.Assert.fail` in Espresso and Compose) where the missing application step ran: before the
first operation compiled from a later action, read from the operations' `step-<index>` ids
(`UncompiledSteps`) — never for a lifecycle call (those are `.notApplicable`, see above).

The refusal exits **65** and writes no file, so a script can tell a plan that needs
`--allow-incomplete` or a better recording from a usage error (64). An extension that answers `emit`
with `ok: false` exits 65 the same way. With the flag both are generated, and the exit code is 0
although the test fails where the step is missing. The flag does not lift the other causes of exit 65,
where nothing can stand in for the missing part: a redacted or undefined value in the plan, and
extension code amoo cannot place (a mapped variable in an object key, or a launch environment key that
two extensions set or the harness leaves no place for).

## Tests that lock this down

- `Tests/AmooToolsTests/SessionPlanCompilerTests.swift`, `SessionPlanCompilerSemanticsTests.swift`,
  `SessionPlanCompilerRetryTests.swift` — compiler behavior.
- `Tests/AmooToolsTests/SessionCodegenContextTests.swift` — session/compile-time context.
- `Tests/TestCodeGeneratorTests/*` — emitter output, naming, golden fixtures, real compilation.
- `Tests/IntegrationTests/IOSSessionCodegenRegressionTests.swift` — the full record → compile →
  generate acceptance scenario, end to end.
- `Tests/CLITests/GenerateCommandTests.swift`, `GeneratePlanCommandTests.swift` — the CLI surface.

## Plan warning categories

Every `compiledPlan.warnings` entry keeps its `kind` and adds an optional `category`, the action
index, and the `selector` / `state` involved, so a reviewer can tell what a recording's behavioral
checks became:

| `category` | `kind` | Meaning |
| --- | --- | --- |
| `inspection_omitted` | `notApplicable` | An inspection was left out on purpose; nothing was authored. |
| `observation_approximated` | `approximate` | A `find_elements` observation became an `assert_visible` nobody authored. |
| `selected_state_not_asserted` | `approximate` | An observation read `selected=…` but only `assert_selected` asserts it. |
| `assertion_preserved` | `preserved` | An authored `assert_selected` or `assert_selected_count` (or multi-constraint assertion) reached the plan intact. |
| `assertion_weakened` | `approximate` | An authored assertion used a `description` and was mapped to a `contains_text` guess. |
| `assertion_unsupported` | `excluded` | An authored assertion has no plan equivalent; **blocks generation**. |
| `action_excluded` | `excluded` | A required action has no plan equivalent; blocks generation. |
| `selector_constraint_discarded` | `approximate` | A recorded selector field is not part of the compiled selector. |
| `device_state_untranslatable` | `notApplicable` | A step sets or checks host device state no generated test can reproduce (`set_posture`, `assert_posture`); left out, `generate test` warns that the test cannot be accurately translated to code, and generation is **not** blocked. |
| `wait_before_absence_dropped` | `notApplicable` | A flow paused with `wait` before an `assert_absent` or an `assert_selected_count` of `0`, with no step driving the app between them. The plan holds no waits, so the generated check passes as soon as the element is absent and misses one that would appear during the pause; `generate test` repeats the warning, naming the wait and the check by flow step. The same before a flow extension's step that [declares](flow-extensions.md#describing-steps) an `absence` check, or that is given an argument it lists in `needs_settle_when`. |
| `exact_count_wait_dropped` | `notApplicable` | The same pause before an extension's step that [declares](flow-extensions.md#describing-steps) an `exact_count` check, when the argument it names is a whole number, `0` included (`generate plan` refuses the flow when a `${name}` its `vars` do not set decides that). It was there for one more beyond that count, which the generated check can miss; `generate test` repeats the warning. |
| `expect_absent_never_shown` | `approximate` | A tap's `expect_absent` names an element no earlier step showed. The check is kept, but the flow may have passed without looking after the tap; see [Assertion-quality review](#assertion-quality-review). |

`assert_selected_count` reaches the plan as itself, with an `assertion_preserved` warning stating
`expected selected_count=N`; an unreadable `expected`, or a `description`, `index` or `first`, is
`assertion_unsupported`.

An explicit assertion is never rewritten into a weaker one: `assert_selected` with an unreadable
`expected` is `assertion_unsupported`, an emitter that cannot express an assertion throws instead
of substituting visibility, and `assertionBindings` / helpers that drop the expectation are rejected.
The one exception is `assert_posture`: no generated test can read a hinge, so it is left out as
`device_state_untranslatable` rather than blocking generation, and the flow keeps the check.
`kind: preserved` is informational and is listed only for assertions a reviewer checks coverage
against (selected state, combined selector constraints).

## Counting selected elements in generated tests

`assert_selected_count` is not one check but two, as it is live: wait until the scope shows at least
one candidate, then wait until exactly `expected` of them are selected. No candidates never passes,
even for `expected=0`. The candidates are every element matching each given `id` / `label` /
`contains_text`, below `parent_id` when given; `parent_id` may stand alone. Nothing narrows them to
one element.

- **XCUITest**: the candidates are an `XCUIElementQuery` local named `<base>Elements`
  (`app.descendants(matching: .any)["calendar.grid"].descendants(matching: .any)`, then a
  `.matching(...)` per constraint), followed by `waitForExistence(<query>.firstMatch, …)` and
  `waitForSelectedCount(<query>, expected:, named:, timeout:)` (the query's
  `waitForSelectedCount(_:timeout:named:)` with the library). With SwiftTestCommonsXCUI the count is the
  library's function; otherwise a private helper with the same signature is pasted. Mapped ids go
  through `selectorExpressions` as elsewhere. An `assertionBindings` entry for the tool is refused,
  since a binding names one element.
- **Compose**: a presence wait on the candidates matcher, then `assertSelectedCount(matcher,
  expected = N, timeoutMillis = …L)` (a pasted helper) or, with KotlinTestCommons,
  `composeTestRule.assertSelectedCount(matcher, expected = N, timeout = ….milliseconds)`. A tagged
  matcher passes `useUnmergedTree = inUnmergedTreeOnly(matcher)`, the tree its other steps use. Both
  read `SemanticsProperties.Selected`, as `assert_selected` does.
- **Espresso Views**: `expected=0` only, as `waitUntilDisplayed(candidates)` then
  `waitUntilNotDisplayed(allOf(candidates, isSelected()))`. A larger count throws
  `unsupportedAssertion`: a `ViewGroup` passes `setSelected` on to its children, and the accessibility
  tree the flow counted omits views that are not important for accessibility, so the two counts differ.

A context helper bound to the tool must take `{{expected}}`. `amoo capabilities` reports
`codegen.selected_count: true` on a build that generates the count.

## macOS target

`XCUITestEmitter(target: .macos)` is registered for `Platform.macos` (`CLIApp.makeCodeEmitters()`),
so `amoo generate test` on a macOS plan emits pointer and scroll-wheel input instead of touch; the
mapping and its fidelity rules are in [`macos.md`](macos.md#generating-a-test). Two rules to keep:
a step with no Mac equivalent (`pinch`, `press_back`, `press_home`, `requiredIdiom`) throws
`unsupportedOnTarget` rather than being dropped, and `SessionPlanCompiler` does not rewrite a Mac's
raw `swipe` (a mouse drag) into `swipe_in_direction` (a wheel scroll).
`XCUITestMacCodegenTests` compiles the output against the macOS SDK.

## Generated XCUITest isolation

`XCUIApplication` and `XCUIElement` are main-actor isolated, so everything in the generated class
that touches them is `@MainActor`: `app`, `defaultTimeout`, every helper, the test method and the
async `setUp` / `tearDown`. Otherwise a Swift 6 UI-test target rejects `private lazy var app =
XCUIApplication()` ("main actor-isolated default value in a nonisolated context") and the
`\.isHittable` / `\.isSelected` key paths.

The annotation is on each member, not on the class. XCTest declares `XCTestCase`'s initializers
nonisolated; in a test target whose default actor isolation is `MainActor`
(`SWIFT_DEFAULT_ACTOR_ISOLATION`), a class-level `@MainActor` makes the inherited `init()`,
`init(invocation:)` and `init(selector:)` main-actor isolated, and Swift rejects each as "has different
actor isolation from nonisolated overridden declaration", with or without a base class. So the class
carries no annotation, `nonisolated final class` when it subclasses `XCTestCase` directly (that
setting would otherwise make it main-actor), and a custom base class's own isolation carries over.
A `makeApplication()` override is `@MainActor` too: under a `nonisolated` base, an unannotated
override of a `@MainActor` hook would be nonisolated, and `super.makeApplication()` is then an error. So
the base's hook must be main-actor isolated. Run-time isolation is the same as with a class-level annotation. One exception keeps the
class-level `@MainActor`: a generated class that owns `app` under `synchronousLifecycle`, whose
synchronous hooks touch `app`. Flow-extension `members` get `@MainActor` on each top-level
declaration, as the class used to imply, unless they state their own isolation.

XCTest's synchronous `setUpWithError` / `tearDownWithError` are
nonisolated, and an override inherits the isolation of what it overrides, so a generated override
that touches `app` draws "main actor-isolated property 'app' can not be referenced from a
nonisolated context" under Swift 6; wrapping it in `MainActor.assumeIsolated` is rejected as
"sending 'self' risks causing data races". So the setup and teardown work lives in XCTest's
main-actor `setUp() async throws` / `tearDown() async throws`, for a plain `XCTestCase` and a custom
`baseClass` alike, and a base class's own `setUpWithError` / `tearDownWithError` run untouched. Only
a context that declares `synchronousLifecycle` gets the synchronous pair. No `@unchecked Sendable`,
no `nonisolated(unsafe)`, no concurrency-checking opt-outs. `SwiftConcurrencyCompileTests` compiles the output to SIL (region
isolation is diagnosed there, so `-typecheck` is not enough) under `-swift-version 6` and
`-strict-concurrency=complete` (set
`AMOO_COMPILE_DEVELOPER_DIR` to repeat it with another Xcode) and proves the two original errors
come back when the isolation is removed. It also compiles the output with
`-default-isolation MainActor` and proves a class-level `@MainActor` fails there.

## Assertion-quality review

Compilation preserves advisory warnings for visible-copy selectors, absence assertions
without a prior positive assertion on the same target, and a final mutation without
subsequent verification. Review these alongside incomplete-plan warnings. They are
heuristics, not proof that a test is incorrect, and do not block legitimate guest-state
or other initial absence assertions. Retain the source report and plan with finalized
tests so their action indexes remain traceable.

A tap's `expect_absent` on an element no earlier step showed is flagged too (`expect_absent_never_shown`). Live, an element missing
before the tap is `already_satisfied` and is not looked at again; the generated absence check runs after
the tap, so it fails if the tap brings the element up. The check itself is kept as authored. An assertion
or gesture on the element, an earlier tap's `expect_*` for it, or a recorded observation counts as shown,
under every id, label and `contains_text` the step gave, until a step proves it gone or the app is
launched or terminated. An expected `contains_text` is met by any shown label that contains it.

A visible-copy warning marks a compiled step that acts on an element (`tap_element`, `set_text`,
`fill_field`, `scroll_to_element`, `swipe_in_direction`, `drag` on either end, `pinch`) found by
`label` or `contains_text` with no id. A label the test context maps through `labelExpressions`
does not count. `generate test`'s "step(s) find their element by text" warning reads the same rule
(`StudioToolOperation.textSelector`), so it never names a step the plan did not flag.

Exports written with `--out` include a `<generated-file>.provenance.json` sidecar.
It retains the effective plan after context/helper binding and name collision resolution,
including warnings, plus the source plan path. When `--allow-incomplete` let through parts a flow
extension refused, `refused_steps` lists them: `step` (`<prefix>.<tool>`, `<prefix> setup` or
`<prefix> teardown`), the extension's `message`, and for a step the plan operation's `id`. Keep the sidecar with
the input plan in tool storage; it is written under `provenance/` beside that plan.
