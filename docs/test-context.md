# App-owned test context

`amoo generate test` emits a standalone XCUITest / Espresso file. By default that file subclasses
`XCTestCase`, constructs a bare `XCUIApplication()`, and drives every element through a
`descendants(matching:)` query. A host app usually wants generated tests to fit an existing test
target instead — its own base class, its launch/assertion helpers, its identifier catalog.

A **test context** is a small, checked-in JSON file that carries exactly that. Generation never
guesses any of it: a helper is used only when an operation explicitly names it, and a selector is
rewritten only when the recorded accessibility id is listed in `selectorExpressions`.

## Supplying it

| Path | How |
| --- | --- |
| At plan time | `amoo generate plan --from-flow flow.amoo.json --context test-context.json --out out/` |
| At recompile time | `amoo generate plan --report report.json --context test-context.json --out out/` |
| At generate time | `amoo generate test --plan plan.json --context test-context.json` |

The plan's embedded `testContext` is what `amoo generate test` reads; a `--context` flag on that
command still overrides it.

### Checking what generation will use

`amoo generate context` prints, for each platform, the context `generate test` would use: its source
(`--context`, the plan's embedded copy, or the `amoo.md` files found upward), the file that set each
key, and the bindings that are unset or empty (`selectorExpressions`, `waitBindings`,
`assertionBindings`, `timeoutExpressions`, `helpers`). An empty binding is not an error, but
generation then falls back to raw-string selectors and private wait helpers. With `--plan`, it also
lists the keys where the plan's embedded context differs from the `amoo.md` files now, since a plan
written before the context changed keeps its old values. It also lists problems generation would
refuse, such as a malformed `selectorExpressions` pattern. `--json` prints JSON; `--strict` exits 1
on an empty binding, a stale plan or a problem.

```bash
amoo generate context --platform ios --plan out/plan.json
```

## Schema

```jsonc
{
  // Modules to `import` at the top of the generated file. Helper-level imports are merged in.
  "imports": ["AppTestSupport"],

  // Base class for the generated XCTestCase. Default: "XCTestCase".
  "baseClass": "AppUITestCase",

  // Expression that CONSTRUCTS the app under test. Default: "XCUIApplication()".
  // The emitter still calls `app.launch()` itself unless `harnessLaunchesApp` is true.
  "appFactory": "makeApp()",

  // true when the base class or app factory already launches the app, so the generated
  // setUp must not launch it a second time. Declared, never inferred from `baseClass`.
  // With `factoryOverride`, the flow's launch arguments and environment are applied in the
  // generated `makeApplication()` override instead, since the harness launches what it returns.
  "harnessLaunchesApp": true,

  // The method the harness calls right before it launches the app: "NAME() throws" or
  // "NAME() async throws", no parameters, as the base class declares it (@MainActor). Read only with
  // harnessLaunchesApp, and only when a flow runs extension steps before its first launch: amoo then
  // overrides it, calling super, then the extensions' setup lines, then those steps, and leaves them
  // out of setUp. XCUITest only.
  "preLaunchHook": "prepareLaunch() throws",

  // Recorded launch-environment key -> the makeApplication() expression to use when the flow
  // launched with it, instead of factoryOverride. The chosen factory owns that key, so the
  // generated override does not assign it again.
  "factoryOverrides": { "APP_MOCK_SERVER_URL": "XCUIApplication().withMockServer()" },

  // true to override the base class's synchronous setUpWithError (and tearDownWithError, unless
  // `harnessOwnsApp`, whose harness attaches its own failure diagnostics) instead of XCTest's async
  // setUp() / tearDown(), the default. Declare it when the harness's async
  // UI-test teardown traps.
  "synchronousLifecycle": true,

  // Reusable helpers. A helper is emitted ONLY for an operation whose planner explicitly
  // bound it (or whose call shape `amoo generate test` could match to it). `{{arg}}`
  // placeholders are filled from the operation's arguments and string-literal escaped.
  "helpers": [
    { "name": "signIn",
      "callTemplate": "signIn(email: {{email}}, password: {{password}})",
      "imports": ["SignInKit"] }        // optional; omit when the helper needs no module
  ],

  // Recorded accessibility id  ->  a repository-owned identifier expression. When an
  // operation's selector id matches a key here, the generated lookup uses the expression
  // instead of a raw string literal.
  "selectorExpressions": {
    "app.task_list.row.chore": "AppUIAutomationID.task.chore",
    // A key with {{name}} placeholders is a pattern for a family of ids. It must match the whole
    // id; each placeholder captures one or more characters and is pasted into the expression as a
    // string literal: "app.row.milk" -> AppUIAutomationID.row("milk"). An exact key always wins.
    // When several patterns match, the one with the most literal text wins, and a tie stops
    // generation (add an exact key). Two placeholders need literal text between them, and every
    // placeholder in the key must appear in the expression, and the other way round.
    "app.row.{{key}}": "AppUIAutomationID.row({{key}})"
  },

  // Compose exports apply the same map to test tags: a recorded tag listed here is emitted as
  // `hasTestTag(<expression>)` (add the catalog's import to `imports`); unmapped tags stay literals.
  // The Views Espresso emitter does not use it, since its ids resolve by resource entry name.
  // Optional lookup template for mapped ids. Default keeps the standalone XCUITest shape:
  //   "app.descendants(matching: .any)[{{id}}]"
  // A selector with `first` (a tap's `expect_id` adds it) appends `.firstMatch` to the template's
  // element; an `index` cannot be taken from an element, so it is refused for a mapped id.
  // `{{elementType}}` is the `XCUIElement.ElementType` a typed lookup checks (`.button`, see
  // `codeStyle.typedLookups`), else `.any`; a template without it is never typed.
  "idLookupTemplate": "app.element(id: {{id}})",

  // Launch configuration `start_session` applies when the caller passes no `launch_args` /
  // `environment` of its own (explicit values always win; an explicit `environment` is merged over
  // these keys). `amoo init --save` seeds locale and text-size flags it finds in the UI tests (see
  // "Launch configuration" below). The values are recorded in the session, so the plan's
  // `requirements` and the generated `setUp` replay them.
  "launchArguments": ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"],
  "launchEnvironment": { "OS_ACTIVITY_MODE": "disable" },

  // Studio assertion tool -> call template, replacing the generated check. Placeholders:
  // {{element}}, {{timeout}}, {{value}} / {{contains}} (string literals), {{selected}} for
  // `assert_selected` and {{expected}} for `assert_enabled` (Bool literals). Any other placeholder
  // stops generation, as does a template that drops a recorded expectation: `assert_selected`
  // requires {{selected}}, and `assert_enabled` with `expected: false` requires {{expected}}.
  // `assert_selected_count` cannot be bound here:
  // {{element}} names one element and a count needs a query, so a binding for it is rejected.
  "assertionBindings": { "assert_selected": "expectSelected({{element}}, {{selected}})" },

  // Android only. The generated Kotlin file's `package`, annotations on its class, and a base-class
  // function that launches the app and runs the test body as its trailing lambda (`launchApp { … }`
  // instead of the generated ActivityScenario launch, so the harness's mock/onboarding setup
  // applies). With `harnessOwnsApp`, the base class also provides `composeTestRule`. A Compose test
  // with a `baseClass`, or with a `@RunWith` in `classAnnotations`, gets no
  // `@RunWith(AndroidJUnit4::class)` of its own: JUnit inherits the base class's runner. Without
  // `kotlinPackage`, a test written with `--out` below a Gradle source root
  // (`app/src/androidTest/kotlin/com/example/app`) declares the package of that folder.
  "kotlinPackage": "com.example.app.generated",
  "classAnnotations": ["@MockedUiTest"],
  "launchWrapper": "launchApp",
  // To pass the flow's launch environment to the wrapper, make it a call template with {{extras}}:
  // "launchApp(extras = mapOf({{extras}}))" becomes launchApp(extras = mapOf("KEY" to "value")) { … }.
  // Both the Compose and the Views emitter honour it. A plain name receives nothing, and
  // `generate test` warns with the keys it left out. (An XCUITest harness that launches the app needs
  // factoryOverride for the same reason.)
  // The scope the wrapper gives the test body: the Kotlin type of `this` inside its block, as in
  // `fun launchApp(extras: Map<String, String>, body: LaunchedApp.() -> Unit)` (Kotlin calls it the
  // lambda's receiver), or "none" for a plain `body: () -> Unit` block. Only `codeStyle.maxBodyLines`
  // uses it: the step functions of a split test are declared on that type
  // (`private fun LaunchedApp.signIn()`), so lines moved out of the block keep their `this`; with
  // "none" they are plain functions. Unset under a wrapper, amoo cannot tell which, so a long test
  // stays whole and `generate test` warns.
  "launchWrapperScope": "LaunchedApp",

  // iOS only: "phone" or "pad". The generated test skips itself on the other device class
  // (`import UIKit` plus an `XCTSkipUnless` on the user interface idiom, before the launch), so
  // an iPhone recording does not tap controls an iPad layout does not have. Omit for no guard.
  "requiredIdiom": "phone",

  // Layout for a target whose lint is stricter than the defaults. `maxLineLength` wraps every
  // generated statement longer than it, one argument per line (in Swift, one entry per line of an
  // array or dictionary literal, as in a relaunch's launch configuration), so it fits (Kotlin is otherwise
  // wrapped at 120). `explicitTypes` (iOS) declares each element local as `let x: XCUIElement = …`,
  // for SwiftLint's `explicit_type_interface`. Absent, XCUITest output keeps one statement per line.
  // `maxBodyLines` is the most lines a generated function may have, counted as wrapped: in Swift
  // its body, as SwiftLint's `function_body_length` counts; in Kotlin the whole function, signature
  // and closing brace included and blank or comment lines left out, as detekt's `LongMethod` counts.
  // SwiftLint warns above its value and detekt reports at its threshold, so set it to SwiftLint's
  // `function_body_length` warning value (40 → 40) or to detekt's `LongMethod` threshold − 1
  // (60 → 59). A longer test method splits, and every step function stays within it; a Kotlin test
  // method's launch wrapper and extras count, so even steps that fit one function move into one. Runs of whole steps
  // move, in order, into private step functions of the same class (in Swift, at the top of its
  // `private extension`, which SwiftLint's `type_body_length` does not count), named after the called
  // flow a run lies in, else `steps1()`, `steps2()`, …; each looks up again the elements it uses. A local a
  // flow extension's step declares (`let mark = …`, `val mark = …`) stays in one function with every
  // later step that uses it: a function starts at that step when it would not fit after the steps
  // before it, and splitting resumes after the last use. A span longer than the limit still runs
  // over it; an extension that needs a name across a long stretch keeps it in a member instead
  // (`private var mark: Mark?`, set by the step), which leaves nothing to keep together. Under a
  // Kotlin `launchWrapper`, it needs `launchWrapperScope`.
  // `typedLookups` (iOS, off by default) queries an element by the type the run proved:
  // `app.buttons["save"]` instead of `app.descendants(matching: .any)["save"]`. The proof is the
  // plan step's `toolkit_type`, the exact `XCUIElement.ElementType` the iOS companion reported (a
  // `searchField` or `link`), else an `element_type` that stands for one XCUITest type only
  // (`staticText`, `secureTextField`, `cell`, `scrollView`, `table`, `collectionView`,
  // `navigationBar`, `tabBar`, `slider`, `alert`, `sheet`, `webView`). `button`, `textField`,
  // `switch`, `picker` and `image` each cover several XCUITest types, so without `toolkit_type` they
  // stay untyped, as does a type only the operation implies (a fill with no recorded type), a
  // `parent_id` and a drag's destination. Scoped, labelled and picked lookups are typed too
  // (`row.buttons.matching(identifier:)`), and so is `set_text`'s input search. A mapped id is typed
  // through the default lookup, or through an `idLookupTemplate` that uses `{{elementType}}`. A typed
  // lookup names its element by the type it checks, so an `elementNaming.suffixes` entry for that
  // type (`"link": "Link"`, `"searchField": "SearchField"`) makes the name agree with the query.
  // Record the run with a companion built from this version, which reports `toolkit_type`. A typed
  // lookup fails when the app later changes the element's type, which is why it is opt-in. Android
  // lookups stay untyped: a Compose test tag and an Espresso resource id have no typed form.
  // `maxFileLines` (every platform, off by default) refuses a generated file with more lines, all of
  // them counted after wrapping, as SwiftLint's `file_length` counts: set it to that rule's warning
  // value. Splitting functions does not shorten a file, so generation stops and says to split the flow
  // into shorter ones, or to paste fewer helpers with `useTestCommons` or bindings.
  // `trailingCommas` (iOS, off by default) ends the last entry of an array or dictionary literal that
  // `maxLineLength` wrapped, and of those in the helpers amoo pastes, with a comma, for a SwiftLint `trailing_comma` set to `mandatory_comma:
  // true` (its default rejects the comma). It does nothing without `maxLineLength`, never adds a comma
  // to a function call, and does not apply to Kotlin, whose wrapped calls always have one.
  // `maxIdentifierLength` (every platform, off by default, at least 20) is the most characters of a
  // name amoo makes up: an element local, or a step function `maxBodyLines` splits off. A longer name
  // loses whole words from before its role word (`monthlyNewsletterStatusButton` keeps `Button`), and
  // a number telling two shortened names apart fits within the limit. Set it to the warning value of
  // SwiftLint's `identifier_name` `max_length` (40 by default). Names from this context or an
  // extension stay as written, and so do the class and test names, which come from the test's own
  // name: SwiftLint's `type_name` warns above 40 characters, so keep the test's name short.
  "codeStyle": {
    "maxLineLength": 100, "explicitTypes": true, "maxBodyLines": 40, "typedLookups": true, "maxFileLines": 500,
    "trailingCommas": true, "maxIdentifierLength": 40
  },

  // iOS only. The type word generated element variables end with. `suffixes` replaces the default
  // for a recorded element type (a text field otherwise ends in `Field`, static text in `Label`).
  // With `alwaysSuffix`, a name that no type or id names a role for (one named from its label, such
  // as `instead`) takes the type its lookup queries, else `fallbackSuffix` (default `View`):
  // `insteadView`. A role word in the id path (`row`, `cell`, `tab`) still wins, and a name that
  // already ends in one (`searchButton`, `emailField`) takes no fallback; `suffixes` respells that
  // word for its type without doubling it (`emailField` → `emailTextField`, `wifiToggle` →
  // `wifiSwitch`). Names from a mapped id follow the same rule.
  "elementNaming": {
    "suffixes": { "textField": "TextField", "staticText": "Text", "button": "Button" },
    "alwaysSuffix": true,
    "fallbackSuffix": "View"
  },

  // The repository's own call for `dismiss_keyboard`, in every emitter, instead of the generated one;
  // nothing is pasted for it. `{{method}}` becomes the string literal "hide" or "return" and
  // `{{usingReturnKey}}` false or true. A template with neither stops generation for a step that
  // pressed the return key, and any other placeholder stops it outright.
  "dismissKeyboardHelper": "dismissKeyboard({{method}})"
}
```

Every field is optional; an empty `{}` is valid and behaves like no context at all. Fields added
after a context file was first checked in (`harnessLaunchesApp`, helper `imports`) decode as their
default when absent, so an older file keeps working unchanged.

## Example

A host app with a `AppUITestCase` base class that already launches the app, and an `assertRowVisible`
helper:

```json
{
  "imports": ["AppTestSupport"],
  "baseClass": "AppUITestCase",
  "appFactory": "AppUITestCase.launchedApp()",
  "harnessLaunchesApp": true,
  "helpers": [
    { "name": "assertRowVisible", "callTemplate": "assertRowVisible({{contains_text}})" }
  ],
  "selectorExpressions": {
    "app.task_list.create_button": "AppUIAutomationID.taskList.createButton"
  }
}
```

Generated `setUp` then constructs the app through the factory and does **not** add `app.launch()`;
the create-button tap resolves through `AppUIAutomationID.taskList.createButton`; and any
operation the planner bound to `assertRowVisible` emits that call rather than an inline predicate.

## Optional steps and bound waits

A step the flow marks `"optional": true` does not call `waitBindings` for its waits (`scrollToElement` is still
used): a bound wait fails the test when it times out, and an optional step skips instead. It waits with a plain
condition, for the time the flow states. Bound helpers and `assertionBindings` are called, and a failure they
record does not fail the test. See [optional steps](codegen-pipeline.md#optional-steps).

## Flow variables as expressions

A flow can type a value the test only knows when it runs: a per-run account created by the base
class or by an extension, declared `""` in the flow's `vars` so `amoo flow check` stays quiet.
`varExpressions` maps such a variable to the harness code that holds it:

```json
{ "varExpressions": { "account_email": "account.email", "account_password": "account.password" } }
```

Where a flow argument wrote `${account_email}`, the generated test uses `account.email` instead of the
plan's literal. An argument that is exactly one reference becomes the bare expression; text around a
reference becomes an interpolated string (Swift `"Hello, \(account.email)"`, Kotlin
`"Hello, ${account.email}"`), with the text escaped for the language. Other variables are filled in
from the flow's `vars`, as `generate plan` fills them. A mapped name a flow never defined (one meant to
come from the environment) is allowed too: its "undefined variable" warning no longer stops generation.

Each expression must be a `String` in the generated language; amoo does not check its type, so a
wrong one is a compile error in the generated file. Expressions stand only in text arguments
(`text`, `value`, `expected`, `contains`, `id`, `label`, `contains_text` and their `element_`,
`parent_` and `to_` forms); a mapped variable in `timeout_ms`, `index` or another non-text argument
stops generation. A flow extension's step gets the expression as code through `emit` protocol 2
([`flow-extensions.md`](flow-extensions.md#variables-as-code-protocol-2)). The plan keeps each argument's
written form in `references`
([`codegen-pipeline.md`](codegen-pipeline.md#flow-variable-references-in-a-plan)), so a plan
generated before a variable was mapped still renders it.

## System prompts and dialogs

A flow that asked amoo to answer system prompts (`dismiss_system_dialogs`) generates a test that answers
them too: on iOS a wait helper that answers an Apple password or account prompt ("Save Password?",
"Apple Account Verification") around each wait, on Android a wrapper that presses Wait on another app's "isn't
responding" dialog around each Espresso call (only `pressBack()` in a Compose test). A harness that already answers them binds its own
code in `systemDialogBindings`, and amoo pastes only what is left unbound:

```jsonc
{
  "systemDialogBindings": {
    // iOS. A Bool expression that runs a wait and answers a prompt around it. {{timeout}} and
    // {{condition}} are required; {{condition}} is a whole closure, `{ element.waitForExistence(timeout: $0) }`.
    // Optional: {{lookFirst}}, {{app}}. Bound, nothing is pasted.
    "waitAnsweringSystemPrompt": "waitAnsweringPrompts(timeout: {{timeout}}, lookFirst: {{lookFirst}}) {{condition}}",

    // iOS. A Bool expression: answer a prompt covering the app, return whether one was answered.
    // Optional: {{onlyWhileItsServiceRuns}}, {{app}}. Bound alone, the pasted wait helper calls it.
    "answerSystemPasswordPrompt": "dismissSystemPrompt(onlyWhileItsServiceRuns: {{onlyWhileItsServiceRuns}})",

    // Android. The harness's wrapper around one Espresso call, with the call in a trailing lambda.
    // Bound, nothing is pasted and the test needs no UiAutomator import.
    "answeringSystemDialog": "dialogs.answering { {{step}} }",

    // Android. A Boolean expression that presses Wait. Bound alone, the pasted wrapper calls it.
    "answerSystemDialog": "dialogs.pressWait()"
  }
}
```

A key amoo does not know is an error, so a misspelt binding is not silently ignored. A template that
drops the wait (`{{condition}}` or `{{timeout}}`), an Android wrapper without `{ {{step}} }` at the end,
and an empty template are reported by `amoo generate context` and stop `generate test` for a flow that
asked. A flow that did not ask generates the same test with or without these bindings.

A `waitBindings` wait knows nothing of prompts, so in a test whose flow asked, amoo writes a wait that
answers ahead of each bound call, through `waitAnsweringSystemPrompt` when bound and the pasted helper
otherwise. A harness whose own waits answer prompts instead takes `{{answersSystemPrompts}}` in its
`waitBindings`, `assertionBindings` and `scrollToElement` templates (`true` when the flow asked, `false`
otherwise); a wait template that takes it is called alone.

### Names the shared library also uses

In a test that imports `SwiftTestCommonsXCUI`, give your own helpers names the library does not use.
With the same name, Swift can choose the library's method, for one when yours has one more defaulted
parameter, and the test compiles while your code never runs. An extension member cannot be called by
module name, so `generate test` warns when a `waitBindings` or `assertionBindings` template calls a name
the library declares. A template that means the library's method can ignore the warning.

## Launch configuration

Label-based selectors and selected-state labels depend on the app's language, locale and text
size, so a recording made under another locale generates a test that fails elsewhere. `amoo init
--save` therefore reads the UI tests' own launch sites (`launchArguments = […]`, `+= […]`,
`.append("…")`, `launchEnvironment["K"] = "V"`) and:

- lists every literal launch flag it found, with `file:line`, under *Launch configuration
  (observed)* in `amoo.md`;
- seeds `launchArguments` with the locale and text-size family (`-AppleLanguages`, `-AppleLocale`,
  `-UIPreferredContentSizeCategoryName`, `-AppleTextDirection`) **only** when every literal
  occurrence of a flag agrees on one value; a flag set to different values, or through a variable,
  is listed for review instead of guessed.

`start_session` applies the profile's launch configuration when its own `launch_args` /
`environment` are absent and reports the source (`launch_config_source`: `explicit`, `profile` or
`none`) in its result. Scenario flags (reset state, mock server, onboarding) are never seeded;
pass those at `start_session`.

## Generated isolation

The members that touch the app are each `@MainActor`: `app`, `defaultTimeout`, the helpers, the test
method, the async hooks and a `makeApplication()` override. The class itself is not, so a test target whose default actor isolation is
`MainActor` compiles it too; with no base class it is `nonisolated final class`. See
[the pipeline notes](codegen-pipeline.md#generated-xcuitest-isolation). The setup and teardown work
lives in the main-actor `setUp() async throws` / `tearDown() async throws` hooks, so the class
compiles without isolation warnings under Swift 6, and a custom base class's own `setUpWithError` /
`tearDownWithError` run untouched. `amoo init --save` records the UI-test target's Swift
language mode, whether the discovered base class is isolated and whether its `makeApplication()` is, so a reviewer can see which case
applies.

### A base class with synchronous hooks

Build generated tests with Swift 6.4 (Xcode 27) or later. Its XCTest SDK lets a `@MainActor` subclass
override `setUpWithError()` / `tearDownWithError()` and set `continueAfterFailure` or add attachments
there without isolation diagnostics.

The generated `makeApplication()` override is `@MainActor`, like every member that touches the app:

```swift
@MainActor override func makeApplication() -> XCUIApplication {
    let app = super.makeApplication()
    app.launchEnvironment["UI_TEST_PROFILE"] = "clean-home"
    return app
}
```

**Requirement:** the base class's `makeApplication()` must be main-actor isolated. Mark the hook, or the
class, `@MainActor`. Against a nonisolated hook the override fails to compile with "main actor-isolated
instance method 'makeApplication()' has different actor isolation from nonisolated overridden
declaration". A base that launches from `setUpWithError()` reaches the hook from
`MainActor.assumeIsolated { }` there, or launches from `@MainActor override func setUp() async throws`
instead.

### A `MainActor`-default test target

With `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, declare your own base class `nonisolated class`, as that
setting already requires of any `XCTestCase` subclass. A base imported from another module that is not
declared `nonisolated` is not supported there. In a `nonisolated` base, mark `makeApplication()` and the `app`
it fills `@MainActor`; `nonisolated class` would otherwise make them nonisolated.

## Complete XCUITest example

The minimal context every host app needs — a support module, a base class, an app factory, and
`harnessLaunchesApp` — with no helpers or id catalog yet:

```json
{
  "imports": ["MyUITestSupport"],
  "baseClass": "MyAppUITestCase",
  "appFactory": "makeTestApplication()",
  "harnessLaunchesApp": true,
  "helpers": [],
  "selectorExpressions": {},
  "idLookupTemplate": null
}
```

Supplied at `start_session` (`context_json` above, or `context_path` to a checked-in file), it is
persisted with the session, folded into `plan.json` by `end_session`, and `amoo generate test`
emits (for a one-step `tap app.tab.tasks` / `assert_visible app.tab.tasks` plan):

```swift
import XCTest
import MyUITestSupport

/// Generated by amoo from the test plan "Context Example". Edit freely — this file has no
/// dependency on amoo or the companion apps once generated.
@MainActor
final class ContextExampleTest: MyAppUITestCase {
    private let defaultTimeout: TimeInterval = 5
    private lazy var app = makeTestApplication()

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        // no app.launch() — harnessLaunchesApp is true, so MyAppUITestCase / the factory owns it
    }

    override func tearDown() async throws {
        // failure screenshot + UI-hierarchy attachments …
        try await super.tearDown()
    }

    // waitForExistence / waitForHittability / waitForAbsence / replaceText / pressBack helpers …

    func testContextExample() throws {
        let tasksTab = app.descendants(matching: .any)["app.tab.tasks"]
        waitForHittability(tasksTab, named: "tasksTab", timeout: 5.0)
        tasksTab.tap()

        waitForVisibility(tasksTab, named: "tasksTab", timeout: 5.0)
    }
}
```

The complete, byte-exact output is the checked-in golden
`Tests/TestCodeGeneratorTests/Fixtures/context-example-ios.swift.golden` (input:
`context-example-ios.json`); `GoldenFixtureTests` fails if the emitter drifts from it.

Points the emitter guarantees for this context:

- the members that touch the app are `@MainActor`, and the setup and teardown use the async `setUp()` / `tearDown()` hooks.
- `import MyUITestSupport` is added (helper-level `imports` would be merged in too).
- the class subclasses `MyAppUITestCase`, not `XCTestCase`.
- `harnessLaunchesApp: true` suppresses the emitter's own `app.launch()` — exactly once; omit the
  key and the emitter launches. A flow with an extension step before its first launch is refused
  under it, since the harness launches before any generated code runs, unless the context names the
  harness's `preLaunchHook` (see [steps before the launch](flow-extensions.md#steps-before-the-launch)
  and [the pre-launch hook](#the-pre-launch-hook)).
- the lifecycle overrides always chain to `super`, so the base class's own
  setup/teardown still runs.
- `idLookupTemplate: null` and empty `selectorExpressions` keep the portable
  `app.descendants(matching: .any)[<id>]` lookup for every selector.

`XCUITestContextTests.testDocumentedXCUITestContextSchemaGeneratesTheExpectedScaffold` and
`SessionCodegenContextTests.testStartSessionPersistsTheDocumentedXCUITestContextSchema` lock this
example to the implementation.

## Shared TestCommons helpers

Projects that link the shared helper library opt in with `"useTestCommons": true`. On iOS the
generated test imports `SwiftTestCommonsXCUI` and uses its existence, hittability and absence waits
and its screenshot/hierarchy diagnostics; on Android it imports each KotlinTestCommons helper it calls by name,
with only the imports it uses, sorted, so it passes wildcard-import lint rules (ktlint
`no-wildcard-imports`, detekt `WildcardImport`). Listing the library in `imports` (`"SwiftTestCommonsXCUI"`,
or the Kotlin `io.github.maniramezan.testcommons.compose.*` / `...device.*`) still opts in and keeps that
line and today's output; `amoo generate context` notes that `useTestCommons` can replace it. Direct
emitter callers can use `XCUITestEmitter(useTestCommons: true)`. Generation stays standalone unless a
project opts in.

With the library, the generated test also calls these helpers instead of pasting its own, so it needs
**SwiftTestCommons 0.11.0** and **KotlinTestCommons 0.4.0** or later. Older SwiftTestCommons releases
are not supported: 0.9.0 replaced the functions the earlier output called, and 0.10.0 renamed the
product `TestCommonsXCUI` to `SwiftTestCommonsXCUI`, so generation refuses a context that still imports
the old name. On iOS and macOS, generation also reads the `Package.resolved` nearest the context file
(beside it or in a `.xcodeproj` / `.xcworkspace` there, then in each parent up to the repository root) and
refuses a test that uses the library when it pins an older SwiftTestCommons. A local package, a branch or
revision pin, or no `Package.resolved` is not checked.

| Step | iOS (SwiftTestCommonsXCUI) | Compose (KotlinTestCommons) |
| --- | --- | --- |
| `set_text` on a selector that may also match a non-input | the query's `textInput(timeout:)` | `onTextInputNode(matcher, useUnmergedTree)` |
| `set_text` into a field the run recorded as a plain text field, search field or text view | the field's `replaceText(with:in:timeout:named:)` (it waits for the field and checks the value it ends with) | unchanged |
| `dismiss_keyboard` | `app.dismissKeyboard(by:timeout:)` with `.returnKey()` for `method: return`, else `.hideKey(labels: ["Hide keyboard", "Dismiss keyboard"])` | unchanged (`closeSoftKeyboard()`) |
| `scroll_to_element` on an `id`, no `distance` | `app.scrollToHittable(_:revealing:maxAttempts:in:)` (`.below`, `.above`, `.after(.leftToRight)` for `right`, `.after(.rightToLeft)` for `left`) | unchanged |
| `assert_selected_count` | the query's `waitForSelectedCount(_:timeout:named:)` | `composeTestRule.assertSelectedCount(matcher, expected, timeout, useUnmergedTree)` |

A test with `assert_selected_count` calls each library's count helper, so it needs
**KotlinTestCommons 0.5.0** or later.

The library's `hideKey` looks for those labels among the keyboard's own keys, where the pasted helper
looked anywhere in the app. A `scroll_to_element` on a label, or with a recorded `distance`, keeps the
pasted `scrollToElement`: the library finds the scroll view from the target's identifier and has no
distance cap. A `set_text` into a secure field (the library cannot read its value back) or into a
field whose type the run did not record keeps the pasted `replaceText`; the library call is a member
of the field, so the two can share a test.

Set `TESTCOMMONS_XCUI_MODULE_PATH` to an iOS Simulator build's module directory
when running the generator's shared-helper compilation test. That test checks the
actual generated source with Swift 6 and the simulator SDK.

### Android (KotlinTestCommons)

Android projects that depend on [KotlinTestCommons](https://github.com/maniramezan/KotlinTestCommons)
(`io.github.maniramezan.testcommons`, Maven Central) can opt in the same way, by adding a star import
to the context's `imports`. Direct emitter callers can instead use `EspressoEmitter(useTestCommons: true)`
or `ComposeEspressoEmitter(useTestCommons: true)`. Existing generation stays standalone unless
explicitly opted in. Each emitter has its own marker and artifact:

| Emitter | `imports` entry | `androidTestImplementation` |
| --- | --- | --- |
| `EspressoEmitter` (Views) | `io.github.maniramezan.testcommons.device.*` | `...testcommons:device:<version>` |
| `ComposeEspressoEmitter` | `io.github.maniramezan.testcommons.compose.*` | `...testcommons:compose:<version>` |

Generated code needs KotlinTestCommons 0.2.0 or later: its waits take a `Duration`
(`waitUntilDisplayed(matcher, 5000.milliseconds)`), where 0.1.0 took milliseconds as a `Long`.

```json
{ "imports": ["io.github.maniramezan.testcommons.device.*"] }
```

Views: the pasted `waitUntil*` action, `hasResourceEntryName` and `withIndex` are replaced by imports of
the library's functions of the same names (`waitUntilDisplayed` and `waitUntilNotDisplayed` perform
`onView(isRoot()).perform(...)` themselves), and the launcher-intent boilerplate becomes
`launchTargetApp().use { ... }`.

Compose: the pasted `scrollContainer` / `scrollByViewport` helpers become `composeTestRule.scrollContainer(...)`
and `composeTestRule.scrollByViewport(...)`. Steps that assert the node is displayed afterwards
(`tap_element`, `set_text`, element-scoped swipes, `assert_visible`) wait with
`composeTestRule.waitUntilDisplayed(...)`, and `assert_not_visible` waits with `waitUntilGone(...)`, which
counts a node that exists off screen as gone. Other waits stay presence-based. Two small differences from
the pasted helper: `scrollByViewport` fails when the root has no size instead of assuming 2000 px, and it
does not call `waitForIdle()` itself (semantics queries synchronize on their own).

`GeneratedCodeCompileTests` compile-checks both modes against the artifacts in
`Tooling/espresso-classpath` (needs `kotlinc` and network on first run, as for the standalone output).

## Repository integration profile

`amoo init --save` discovers Swift UI-test and Kotlin/Java instrumentation harness evidence and writes `amoo.md` alongside
`AGENTS.md`. It creates no tests, adapter class, or Generated directory and preserves an existing
platform sections (appending newly discovered platforms). Review and complete uncertain conventions using the listed source files. A fenced
`amoo-context` block holds the export bindings; no separate JSON file is required.

Recording (`start_session`) and CLI plan/test generation discover `amoo.md` from the working
directory. Every `amoo.md` up to the repository root applies and the nearer one wins: objects merge
key by key and arrays (`imports`, `helpers`) are replaced by the nearer file, so a platform
repository inherits the orchestrator's shared bindings and overrides only what it sets. A file with
no block for the requested platform adds nothing. Recording snapshots its bindings into the session. A discovered Swift harness
is marked `targetPlatform: "ios"` so it is not automatically applied to Android recordings or exports. An embedded plan context
wins over automatic discovery; explicit context arguments win over both. `--context` and
`context_path` also accept the Markdown profile. A malformed profile named this way is an error. A
discovered one never blocks a recording: an `amoo.md` with no `amoo-context` fence is prose guidance and
adds no context, and a discovered block that cannot be read is reported in `start_session`'s `warnings`
while the session starts without it.

For a harness that owns and launches its application, add these bindings:

```amoo-context
{
  "imports": ["AppUIIdentifiers"],
  "baseClass": "AppUITestCase",
  "harnessOwnsApp": true,
  "harnessLaunchesApp": true,
  "factoryOverride": "super.makeApplication().usingLanguage(\"en\", locale: \"en_US\")",
  "waitBindings": {
    "waitForHittability": "waitForExistence({{element}})",
    "waitForExistence": "waitForExistence({{element}})",
    "waitForAbsence": "waitForAbsence({{element}})"
  },
  "timeoutExpressions": {"default": "UITestConstants.timeout"},
  "assertionBindings": {},
  "relaunchHelper": "relaunchApplication()",
  "relaunchResetEnvironmentKeys": ["APP_UI_TEST_RESET_STATE"],
  "selectorExpressions": {"app.tab.tasks": "AppUIAutomationID.Tab.tasks"},
  "idLookupTemplate": "app.element(id: {{id}})"
}
```

Use the actual catalog IDs, helper signatures, and timeout constants from the receiving repository.

The keys of `waitBindings` for XCUITest are the waits generation would otherwise paste in:

| Key | Replaces the wait of |
| --- | --- |
| `waitForExistence`, `waitForAbsence` | checks that an element exists or is gone |
| `waitForHittability` | steps that send a gesture |
| `waitForVisibility` | `assert_visible`: a part of the element is on screen, whether or not a tap would reach it |
| `waitForEnabled`, `waitForSelection` | the state check of `assert_enabled` and `assert_selected` |
| `scrollToElement` | `scroll_to_element` |

A wait's template takes `{{element}}`, `{{timeout}}` and `{{answersSystemPrompts}}`; `waitForEnabled` and
`waitForSelection` also take `{{expected}}` (a Bool literal), which a `false` check requires. Any other
placeholder stops generation, as does a `waitForSelectedCount` binding: a count needs its candidates as
a query, which no placeholder carries.

A bound `waitForVisibility` serves `assert_visible`. A context that binds `waitForHittability` and no
`waitForVisibility` uses the hittability helper for `assert_visible` as well. `amoo init` binds the
`waitFor…` helpers when the harness (or an `XCTestCase` extension) declares exactly one method of that name that takes the
element alone, and `amoo init --update` adds one that an existing `amoo.md` lacks. It never binds a helper it did not find.
`harnessOwnsApp` suppresses the property; the base class provides `app`.

### The pre-launch hook

A harness that launches the app in its own `setUp` gives generated code no place before that launch.
For a flow whose extension steps run first (seeding a mock server, say), declare a method the harness
calls between building the app and launching it, and name it in `preLaunchHook`:

```swift
class AppUITestCase: XCTestCase {
    @MainActor var app: XCUIApplication!

    @MainActor func makeApplication() -> XCUIApplication { XCUIApplication() }

    @MainActor func prepareLaunch() throws {}

    override func setUpWithError() throws {
        try super.setUpWithError()
        nonisolated(unsafe) let testCase = self
        try MainActor.assumeIsolated {
            testCase.app = testCase.makeApplication()
            try testCase.prepareLaunch()
            testCase.app.launch()
        }
    }
}
```

With `"preLaunchHook": "prepareLaunch() throws"`, a test whose flow runs extension steps before its
launch gets `@MainActor override func prepareLaunch() throws`, which calls `super` and then runs the
extensions' setup lines and those steps, in flow order; `setUp` then holds neither. The base method
must be `@MainActor`, like `makeApplication()`, or the override does not compile. Async extension
code needs `"prepareLaunch() async throws"` and a base that awaits it. Locals the hook's code declares
stay in it, so generation stops when a step after the launch uses one. `amoo generate context` lists
a malformed value as a problem, and generation refuses it whether or not a flow needs the hook. Tests
without steps before the launch are generated as before. `amoo capabilities` reports
`codegen.pre_launch_hook: true` on a build that reads the key.

`factoryOverride` supplies the expression returned by `@MainActor override func makeApplication()`;
customization runs before the base class launches during setup. Wait bindings replace generated
wait calls and remove their equivalent private implementations. Templates receive Swift expressions
for `{{element}}` and `{{timeout}}`. Timeout keys are recorded milliseconds or `default`.
Assertion bindings are keyed by Studio assertion tool and additionally accept a string-literal
`{{value}}` (or `{{contains}}` for substring expectations). A binding that drops a recorded
expectation is rejected. Only configure bindings whose semantics match the recorded assertion.

Document onboarding, initial reset, language, persistence, and relative date rules in the
profile. Apply the appropriate factory expression and relative catalog mappings for the scenario;
the deterministic compiler cannot infer relative date intent from a literal recorded date.
Adjacent successful `device_terminate_app` / `device_launch_app` calls for the session app,
without launch overrides, compile to `relaunch_application`. Extension steps between them (a
`moq.mark`, say) keep them a pair, and the relaunch is placed at the launch. On iOS and macOS the
terminate stays where it ran as `terminate_application` (`app.terminate()`), so those steps run while
the app is down, in the flow's order. An Android instrumentation test runs inside the app's process
and cannot stop it, so there the terminate folds into the relaunch and the steps run before it. On iOS and macOS, where launching replaces
a running process, a later `device_launch_app` alone does too. On Android it also restarts the app, which
the test cannot do from inside the app's process, so there a launch alone is excluded for review. A relaunch may also repeat the session's
launch arguments and drop environment keys from its launch environment (a second launch without
`APP_RESET_STATE`, to check persistence): it compiles to `relaunch_application` with
`without_environment` naming the dropped keys. Generation emits the context's `relaunchHelper` call,
preserving harness state rules; a relaunch that dropped keys also needs each one listed in
`relaunchResetEnvironmentKeys`, the keys that only reset stored state.

Any other later launch of the session app, with different launch arguments or an environment value
the session did not have (a feature flag switched on, another app language), relaunches with its own
configuration. `relaunch_application` then carries all of it: `launch_args`, one argument per line,
and `environment`, one `KEY=value` per line. The helper takes it through placeholders, each filled
with the relaunch's whole configuration, plus the flow extensions' setup keys
([`launch_environment`](flow-extensions.md#launch-environment-from-setup-protocol-2)), so a mock
session survives the relaunch. In Kotlin a setup key's code is repeated, as in `launchWrapper`; in
Swift its value is read back from `app` (`app.launchEnvironment["KEY"] ?? ""`), since the code may
name a `setUp` local:

| Platform | Placeholder | Becomes |
| --- | --- | --- |
| Android | `{{extras}}` | `"KEY" to "value"` pairs, as in `launchWrapper`: `relaunchApp(extras = mapOf({{extras}}))` |
| iOS, macOS | `{{environment}}` | Swift dictionary entries, `"KEY": "value"`, or `:` when empty, so `[{{environment}}]` is `[:]` |
| iOS, macOS | `{{arguments}}` | Swift string literals separated by commas: `relaunchApplication(arguments: [{{arguments}}])` |

A helper without the placeholder for what the relaunch changes is refused with a message that names
it. An Android relaunch cannot change launch arguments. A helper with placeholders receives the
session's configuration on a plain relaunch too. That configuration includes what the context's
`launchArguments` and `launchEnvironment` gave the first launch, so a language pinned there comes
back on every plain relaunch; when the test sets the language another way, such as through a test
plan, leave it out of the context.

An Android relaunch recreates the Activity but keeps the app's process, since the instrumentation
test runs inside it, while `amoo flow` starts a new process. What the app does once per process (a
request at start-up, state held in memory) is therefore not redone, and a check after the relaunch
that needs it passes in the flow and fails in the generated test. `generate test` warns about every
Android relaunch, one warning each, naming its step and the flow extension steps between it and the
next relaunch, such as a request check
since a mark set before the relaunch.

When the checks after a relaunch do not depend on a new process, accept the warm relaunch in the flow
with the step key `"warm_relaunch_ok": true`, beside `tool` and `arguments`:

```json
{ "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" }, "warm_relaunch_ok": true }
```

`generate test` then does not name that relaunch, and still warns about the others. The key changes no
generated code, `amoo flow` ignores it when it runs, and an iOS or macOS flow may carry it with no
effect. It belongs on a `device_launch_app` after the flow's first launch (for a
terminate/launch pair, on the launch); `amoo flow check` and `generate plan` refuse it on the first
launch or on any other step. The plan keeps it as `warm_relaunch_ok` in the arguments of
`relaunch_application`.

An XCUITest whose class owns and launches `app` (neither `harnessOwnsApp` nor `harnessLaunchesApp`)
needs no helper: without one, it terminates `app`, sets the relaunch's launch arguments and each
environment key on it, sets a key an earlier launch set and this one does not to `nil`, and calls
`app.launch()`. It leaves the flow extensions' setup keys as `setUp` set them. Failed pairs and other app IDs remain excluded for review. Authored plans may also
use `relaunch_application`.

`labelExpressions` maps an exact recorded label to the repository's own lookup, for controls the
repository finds by label through a helper, such as tab-bar buttons whose identifiers never reach the
button: `{"Settings": "app.tabButton(\"Settings\")"}`. It applies to a selector that is that label
alone, unscoped, without an `index`.

`scroll_to_element` exports as a call to a generated `scrollToElement` helper that works as the live
tool does: it drags straight toward an element the hierarchy already holds, otherwise pages 60% of the
screen in the recorded direction, reverses once at the end of the content, and drags slowly with a
hold so the list stops where the finger does. With the keyboard on screen it drags and pages only in
the area above the keyboard, and keeps scrolling past an element the keyboard covers. Bind `scrollToElement` in `waitBindings` to use the
repository's own helper instead; the template receives `{{element}}`, `{{direction}}` (a string
literal), `{{attempts}}` and `{{distance}}` (`nil` when none was recorded).

The helpers a generated XCUITest pastes (`scrollToElement` and its steps, `textInput`,
`replaceText`, `pressBack`, `dismissKeyboard`, the waits, including the TestCommons ones, the
selection and single-match checks, and the helpers that answer a system prompt) go in a
`private extension` of the test class in the same file, so the class body holds only its state,
lifecycle and test method and stays within a type body length limit however many helpers a test
needs. A member the context supplies stays in the class. The helpers pass a strict SwiftLint
configuration: lines of at most 100 characters, function bodies of at most
40 lines, explicit types on locals, and one argument or parameter per line once a list wraps.
`GeneratedHelperLintTests` runs that check when `swiftlint` is installed. The test body meets it as
well when the context sets `codeStyle` to `{ "maxLineLength": 100, "explicitTypes": true }`, and the
whole file then passes `type_body_length` at 150 lines too.

Generated Espresso and Compose tests, helpers and body alike, pass ktlint in its `ktlint_official`
style as generated, with no `ktlint --format` step: imports pruned to those used and sorted, a call
that does not fit 120 columns wrapped one argument per line with trailing commas, a multi-line value
started on the line after its `=`, one parameter per line once a function has two, and a blank line
between members. `GeneratedKotlinLintTests` checks both toolkits, standalone, with KotlinTestCommons
and with a harness context, using the ktlint release `Tooling/ktlint/resolve.sh` pins and the
`.editorconfig` in `Tooling/ktlint/editorconfig` (120 columns, `function-naming` off for test names); it
skips when ktlint cannot be resolved. A class name the plan's name turns into, such as one that starts
with a digit, is not adjusted for ktlint's `class-naming` rule.

Export provenance is stored in a `provenance/` directory beside the input plan, outside the exported
Swift/Kotlin directory. Keep input plans and recordings in tool storage. Compile and run generated
source in the receiving target before treating it as validated.

### Mixed-platform repositories

In an orchestrator's `amoo.md`, a platform block may set `"repo"` to a relative directory such as
`"iOS"`. Discovery then layers that directory's own `amoo.md` over the block, and the CLI looks for the
platform's `.amoo.json` there. `amoo init --repo <dir>` writes it. The path must stay inside the
repository.

A single amoo.md may contain two fenced amoo-context objects, one with targetPlatform ios and one
with targetPlatform android. Multiple blocks must declare distinct platforms. CLI generation selects
using the plan/report platform; a Studio session uses its own platform. Explicit Markdown paths follow the
same selection rules. Single-block legacy JSON and Markdown contexts remain supported; an explicitly
wrong platform is rejected, including inline session context and embedded export context.

Android discovery reads Kotlin and Java instrumentation sources in androidTest/androidInstrumentedTest.
It records Espresso, Compose and UI Automator usage plus source excerpts for imports, inheritance,
rules, lifecycle, helper signatures, IDs and timeouts. A unique locally declared no-argument base
without rule/lifecycle conflicts is recorded with qualified Kotlin constructor syntax. Other base
classes and helper bindings remain evidence for review, avoiding an extra app launch or conflicting
Compose rules. Unit-test sources, generated build trees, dependencies and symlinks are excluded.
Choose --ui-toolkit compose for Compose exports; without it, `generate test` emits Espresso and warns when
the context's templates are Compose code (`composeTestRule`, `onNodeWithTag`, …). Discovery does not run Gradle or modify test targets.
Re-running init, or `amoo init --update`, keeps every value an existing platform section sets, adds discovered
bindings it lacks and appends a missing discovered platform (see [init](init.md#running-init-again-and---update)). Unscoped legacy contexts continue to apply to either platform; reviewed prose-only profiles
are preserved.
