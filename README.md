# codeScenarioKit

Test your macOS or iOS app's screens by writing the steps in a JSON file instead of Swift test code.

For example, "tap this button, type this text, check this message appears". codeScenarioKit launches your app, performs each step using Apple's UI testing framework (XCUITest), and writes an HTML report of what passed or failed.

- Add a new test by adding a JSON file. No new Swift code needed.
- Works with any app: you set up one UI test target and give your buttons and fields an ID.

## Products

- `ScenarioCore`: scenario model, variables, validation, custom-action wire format. Foundation only.
- `ScenarioReport`: `steps.json` models, `report.html`, `compare.html`.
- `ScenarioRunner`: the XCTest runner. Link it into a UI test target only, never into the app.
- `ScenarioHooks`: app side of custom actions (`register`, `startIfRequested`). Real code only in Debug or with `SCENARIO_HOOKS`; otherwise no-ops.
- `ui-scenario`: command line. Builds a copy of the app and runs scenarios (`run`, `validate`, `inspect`, `actions`).

## What an app provides

- `codeScenarios/config.json` (and `config.ios.json`): scheme, UI test target, platform, build settings, optional `customActions`.
- Mac apps run with their own bundle id, signing and entitlements by default, so push, iCloud and a backend that knows the id keep working; the copy shares preferences with an installed app, so quit it first. Set `"sandboxed": true` to isolate the run: `buildSettings` must then give `PRODUCT_BUNDLE_IDENTIFIER` ending in `.scenario`, and that id's saved preferences are deleted before each run. iOS runs in the simulator and ignores `sandboxed`.
- `codeScenarios/scenarios/**/*.scenario.json`.
- Optional: `codeScenarios/fragments/<name>.fragment.json`, reusable step lists (see Fragments).
- A UI test target that links `ScenarioRunner`.
- `accessibilityIdentifier("feature.element")` on the screens under test.
- Optional: handlers registered with `ScenarioHooks.register(name)` and `ScenarioHooks.startIfRequested()` at launch.

## Use

```
swift run --package-path <path to this package> ui-scenario run --tag smoke
```

Exit 0 = pass, 65 = fail. Reports go to `build/ui-reports/<scenario>-<time>/`.

`run` options:

- `<scenario file>` or `--tag <tag>`: one scenario, or every scenario with the tag. `--platform macos|ios` narrows `--tag`.
- `--no-build`: reuse the build in `build/ui-scenario`. Use when only the scenario changed.
- `--compare <git ref>`: also run on that ref and write `compare.html`.
- `--keep <n>`: keep the newest n report folders (default 10).
- `--configuration`, `--destination`, video flag.

Environment:

- `SCENARIO_SHOTS=0`: no picture for passing steps. Faster. Failed steps and `screenshot` steps still get one.
- `SCENARIO_*` variables are passed to the test run. A scenario reads them with `${ENV:SCENARIO_X}`.

## Actions

- Interact: `tap`, `type`, `paste` (iOS only), `key`, `longPress`, `rightClick` (macOS only), `doubleTap`, `hover` (macOS only), `dragAndDrop`.
- Move: `scroll`, `scrollTo`, `back` (iOS; on macOS it only waits for the element).
- Control: `wait`, `pause`, `relaunch`, `custom`, `screenshot`, `include`.
- Assert: `assertExists`, `assertNotExists`, `assertText`, `assertNotText`, `assertTextContains`, `assertEnabled`, `assertDisabled`, `assertCount`, `assertValue`, `assertFocused`.

A scenario must end with an assert step, or a `custom` step with `expect`.

## Custom actions

A custom action runs your own app code from a scenario. Use it for set-up or checks the screen cannot do, such as switching a setting or reading saved state.

1. Register a handler in the app, then start listening at launch:

```swift
import ScenarioCore
import ScenarioHooks

ScenarioHooks.register("module.set") { args in
    // read args, change app state
    return .object(["on": .bool(true)])
}
ScenarioHooks.startIfRequested()
```

2. Declare it in `codeScenarios/config.json` (optional, lets `validate` check names and args):

```json
"customActions": [
  { "name": "module.set", "summary": "Switch a module", "args": { "module": "string", "on": "bool" }, "returns": "object" }
]
```

3. Call it from a scenario:

```json
{ "action": "custom", "name": "module.set", "args": { "module": "search", "on": true }, "expect": { "on": true } }
```

- `args` types: `string`, `number`, `bool`, `object`, `array`, `any`. A name ending in `?` is optional.
- `expect`: checked against the handler's result. For objects, only the keys you list must match. Without `expect`, the step passes when the handler succeeds.
- A thrown error fails the step with that message.
- Handlers run off the main thread.
- Hooks work only in Debug builds or with `SCENARIO_HOOKS`, and listen on loopback only.
- Not available when the scenario drives another app with `bundleId`.
- `ui-scenario actions` lists the actions your config declares.

Built in: `scenario.fakeCamera`, with optional `path` to an image file (no path clears it). Your capture code must return `ScenarioHooks.fakeCameraImage` when it is not nil.

## Fragments

- An `include` step with `name` is replaced by the steps in `codeScenarios/fragments/<name>.fragment.json` when the scenario loads.
- Fragment steps use the scenario's `${vars}`.
- No selector on `include`. Name is letters, digits, `-_.` only. Cycles are an error. Max nesting depth 3.
- `unless` on `include` skips the whole fragment when it holds, checked once at its first step, e.g. `{ "action": "include", "name": "login", "unless": { "action": "assertExists", "label": "Contacts" } }` signs in only when signed out. Fragment steps keep their own `unless`.
