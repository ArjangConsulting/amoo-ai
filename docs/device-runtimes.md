# Device runtimes

`amoo env up` starts amoo on a simulator or emulator and returns its `runtime_id`, device and
companion port. `amoo env down --runtime-id <id>` stops it. Runtime IDs are optional routing and ownership
credentials for later commands, supplied through `--runtime-id` or `AMOO_RUNTIME_ID`. An id given with
`--runtime-id` that is unknown or expired is an error, and so is a stale `AMOO_RUNTIME_ID` from the
environment (runtimes expire after an idle hour): the call stops with "run `amoo env up` again, or unset
`AMOO_RUNTIME_ID`" instead of proceeding against whatever device is booted. An explicit `--runtime-id`
wins over `AMOO_RUNTIME_ID`. `amoo env up` and the interactive device picker tolerate a stale id, since
they create the replacement and only use the id to tell the caller's own devices from other sessions'.

Global flags belong after the subcommand: `amoo device --json --runtime-id <id> <tool>`. A word or flag
placed before the subcommand (`amoo --json device …`) is a usage error (exit 64), never an interactive
session on an arbitrary device.

A runtime record tracks a companion's lifecycle. Device access coordination is separate: a kernel
lock prevents simultaneous sessions from controlling the same device and is released automatically
when its process exits or crashes. The in-process `DeviceAccessRegistry` also guards asynchronous
session setup and cleanup. Even `env down --force` respects an active device access lock.

An owner's own calls (`device`, `flow`, `probe`) take no access lock, so they may overlap; the lock
guards devices that have no runtime. `env down` stops a live runtime only when it is given that
runtime's ID (`--runtime-id` or `AMOO_RUNTIME_ID`) or `--force`; an expired runtime may be stopped by
anyone, with `--device`. `--force` also removes the record when the companion could not be stopped.

Installed means that the companion app is installed on the device. Installation alone says nothing
about whether it is running. `env list` and `doctor` probe the companion API and check process identity;
neither a tracking file nor a listening TCP port alone establishes that amoo is running.

| State | Meaning |
| --- | --- |
| `starting` | Startup is in progress and the companion API is not ready yet. |
| `running` | The tracked companion process is alive and its API responds. |
| `unresponsive` | The process remains alive but its API does not respond after startup. |
| `stale` | The process exited, its PID belongs to another process, or an expired record has no responsive companion. |
| `stopped` | The companion was stopped; its runtime record is removed after successful cleanup. |

Read-only diagnostics include stale records without removing them or stopping processes (the one
exception is the one-time migration of previous records, below). Starting a
new runtime retires expired records under the device access lock. Cleanup verifies process identity
before sending signals, so a stale PID cannot terminate an unrelated process. Stopping by device
also finds orphaned companion processes when their runtime record is missing.

## An Android device adb cannot reach

Cleanup inside an Android device runs only while adb lists it as `device`. When adb reports it
`offline`, `unauthorized` or does not list it at all, `env down` skips that step and lists it in
`skipped`, each entry with its `step` and `reason`. Without a shutdown the command then fails and
names the one that recovers the device:

```bash
amoo env down --device emulator-5554 --shutdown --force --json
```

This works with or without a runtime record. With no record, `--shutdown` needs `--force`, since no
runtime booted the device; without it the shutdown is skipped and reported. The shutdown asks the
emulator console to exit, then stops the emulator's own process if the console does not answer, and
succeeds only once the process has exited and adb no longer lists the serial. Shutting the emulator
down also ends the companion inside it.

`env up --avd <name> --cold-boot` never stops an emulator itself: one that amoo did not boot may
belong to another session. When an emulator of that AVD is still running, whatever adb reports, it
refuses and names the `env down` command above. `amoo doctor` reports every device adb lists in
another state as an issue, in `unavailable_devices`, with its recovery.

Several `env up` calls can start at once. Choosing a device (including booting an AVD and finding
which emulator it became) and recording the runtime happen under one host-wide lock per platform, and
choosing and recording a companion port under another, so each call gets its own device and port; a
call waits for the one ahead of it, at most 5 minutes (30 with a [host device limit](#host-device-limit)).

Present an owned runtime's ID to `env up` to reuse its reachable companion. Starting without its
credential refuses a device already reserved by another runtime. Unresponsive runtimes must be
stopped before restarting; this avoids leaving duplicate companion processes.

Runtime records are private JSON files under `~/.amoo/runtimes`, overridden by `AMOO_RUNTIME_DIR`.
Setting `AMOO_RUNTIME_DIR` isolates the store: the previous lease directory is neither read nor
migrated unless `AMOO_LEASE_DIR` is also set.
Owner labels can come from `AMOO_RUNTIME_OWNER`. On upgrade, the store migrates previous records,
including expired ones, preserving the device, companion PID, port, dates, boot ownership and app.
Old IDs remain readable for cleanup and are normalized to runtime IDs. Migration defers while an
older session owns the device and continues to report its record. The access lock remains in the
previous shared location so sessions started before an upgrade still block concurrent control.

Init manifests write schema version 2. Reading version 1 converts its saved credentials and process
fields; subsequent writes use only the runtime vocabulary. `init down` can therefore still clean up
companions started before the upgrade.

## Host device limit

`AMOO_MAX_DEVICES=<n>` caps how many simulators and emulators are up on the Mac, to protect its memory.
`env up` refuses to boot a device past it; reusing a running device is never refused. Unset or empty
means no limit, and `env up` then counts nothing. A value that is not a positive whole number fails
every `env up`. The limit belongs to the machine and binds only sessions that export it, so set it in
`~/.zshenv`, not in a project.

**What counts**: every running device, whoever started it and whichever runtime directory it is in.

- Simulators that are booted or booting, in the default device set and in the `testing` set where
  `xcodebuild test` keeps its parallel clones.
- Emulators whose process runs or that adb lists in any state: an offline one still holds its memory.
- Not counted: physical devices, the simulators of Xcode Previews and Swift Playgrounds, and other load
  such as a Gradle build. Leave headroom for those.

**What is refused**: only boots by `env up`, and so by `amoo init`. A refusal boots nothing, records no
runtime, exits 5 and names what is up with the commands that free a slot. `--json` adds `capacity`:

```json
{"ok": false, "platform": "android", "error": "3 simulators/emulators are up and the host limit is 3 …",
 "capacity": {"limit": 3, "up": 3, "requested": 1, "devices": [
   {"platform": "android", "id": "emulator-5554", "name": "Pixel_9_API_35", "state": "offline"},
   {"platform": "ios", "id": "<udid>", "name": "iPhone 17e", "state": "Booted",
    "runtime_id": "runtime-1a2b3c4d", "owner": "suite-a"},
   {"platform": "ios", "id": "<udid>", "name": "Clone 1 of iPhone 17e", "state": "Booted", "set": "testing"}]}}
```

An emulator's `state` is adb's, or `unlisted` when only its process is running. `runtime_id` and `owner`
come from the caller's runtime directory, so a device another directory controls shows none. A device
that is already coming up (an offline emulator of the requested AVD, a simulator still booting) takes no
further slot and is not refused.

These boot a device without checking the limit, though the count sees what they booted:

- the `device_boot` tool
- starting a session (chat, the REPL, Studio) on a shut-down simulator or a stopped AVD, named or
  chosen in the interactive picker
- `amoo companion … --platform android --device <AVD name>`
- starting an iOS companion on a simulator that is shut down, since `xcodebuild` boots its destination:
  `amoo companion start --device <udid>`, and `env up --runtime-id <id>` recovering a runtime whose
  simulator was shut down
- starting a device in Studio

**Boots are serial under a limit.** `env up` takes a host-wide lock
(`~/.amoo/runtimes/.allocate-capacity.lock`, whatever `AMOO_RUNTIME_DIR` says) before it counts and
keeps it until its device has booted and is recorded, so two calls cannot both take the last slot. The
next boot waits up to 30 minutes, says so on stderr, and exits 1 if the wait runs out. A simulator that
has never booted boots twice with `--disable-password-autofill`, which is the longest hold at the default
timeouts, about 21 minutes. `--ready-timeout` above 300 lengthens each iOS boot attempt but not the wait of
the calls behind it, so they can time out; retry them once that boot has finished.

`amoo doctor` reports the same count in `capacity` and as `Devices up: 3 of 3 (AMOO_MAX_DEVICES)`. Being
at the limit is a note; being over it, or an invalid value, is an issue.

## Run screenshots

Each runtime has a run: `env up` reports its `run_id` and `run_dir`, `$TMPDIR/amoo-screenshots/<run_id>/`,
a folder only your user can read. Every `amoo device` call on the runtime belongs to that run, so
`amoo usage report --run-id <run_id>` and `get_run_telemetry` cover all of them; an exported
`AMOO_RUN_ID` still names another run. An in-place recovery keeps the run.

Calls save the screen to `run_dir`, as `<time>-<tool>-<moment>-<id>.png` files that sort in the order
they were taken, by the runtime's `env up --screenshots` mode, else the project's
[`screenshots.capture`](credentials.md#screenshot-defaults), else `failures`:

| Mode | Saves |
| --- | --- |
| `off` | Nothing. |
| `failures` | The screen a failed action or assertion left, as `failure_screenshot` in its result and a `Screenshot:` line. Not after a call refused before it reached the device, nor one the device or companion could not answer. |
| `actions` | Also the screen before every action that can change it (taps, gestures, text, keys, launches, orientation), so a run can be walked back step by step. Each adds one capture, about 0.1 to 0.3 s. |

Captures are one frame at one pixel per point and the project's `scale`, never inline, and a capture
that fails or takes over 3 s is skipped without failing its call. The run's ledger entry for each
call lists its screenshots. `amoo shots montage <run_dir>` lays them out as one contact sheet.
`take_screenshot` without `output` saves to `run_dir` too. A Mac runtime saves none: its capture is
the whole desktop. `env up` removes run folders untouched for 7 days, except those of live runtimes.

`amoo flow` on a runtime joins its run (`run_id` in `report.json`) and takes the same mode, or its own
`--screenshots`. A flow names its files by step: `NN-<step>-failure.png`, and with `actions`
`NN-<step>-before.png` for each action, in `--output-dir` or, without one, in `run_dir`. Each step's
record in `report.json` names them in `failure_screenshot` and `before_screenshot`.
