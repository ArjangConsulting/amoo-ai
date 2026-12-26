public enum DeviceTools {
    public static let names = definitions.map(\.name)

    public static let definitions: [ToolDefinition] = [
        ToolDefinition(
            name: "device_health",
            description: "Run independent bounded device-transport and companion RPC probes without changing app state."
                +
                " Optional app_id checks foreground identity and semantic readiness;"
                + " render readiness stays unverified.",
            properties: ["app_id": .init(type: "string", description: "Optional expected foreground app identity")]
        ),
        ToolDefinition(
            name: "device_boot",
            description: "Boot the simulator/emulator device. With no device_hint this boots the"
                + " server's bound device; pass device_hint to choose one when several are"
                + " attached (e.g. a physical device plus a simulator).",
            properties: [
                "device_hint": .init(
                    type: "string",
                    description: "UDID/serial, device name, or the class hint 'simulator' / 'device'."
                        + " Resolved through the same selector start_session uses. Requires a server"
                        + " with session management (`amoo studio serve`)."
                ),
                "platform": .init(
                    type: "string",
                    description: "Platform for device_hint resolution: 'ios', 'android' or 'macos'. Defaults to 'ios'."
                )
            ]
        ),
        ToolDefinition(
            name: "device_wake",
            description: "Wake an Android device's screen and report its observed power/lock state."
                + " Does not relaunch the app. A locked display sleeps again after about 10 seconds. Set"
                + " unlock=true to dismiss a swipe keyguard; a PIN, pattern or passphrase is never entered and"
                + " fails with credential_required. Use before visible layout checks when a screenshot"
                + " reports screen_state=off.",
            properties: [
                "unlock": .init(
                    type: "string",
                    description: "'true' to dismiss a keyguard that needs no credential. Defaults to false."
                )
            ]
        ),
        ToolDefinition(
            name: "device_shutdown",
            description: "Shut down the simulator/emulator device the call targets (`--runtime-id`, `--device` or the"
                + " default). Pass device_id to name the device you expect; the call refuses"
                + " when the targeted device is a different one, so it never shuts down the wrong emulator.",
            properties: [
                "device_id": .init(
                    type: "string",
                    description: "Expected UDID or ADB serial of the device to shut down, e.g. emulator-5556"
                )
            ]
        ),
        ToolDefinition(
            name: "device_install_app",
            description: "Install an app on the device from a local path (.app or .apk)",
            properties: [
                "path": .init(type: "string", description: "Local file path to the app bundle (.app) or APK (.apk)"),
                "compile": .init(
                    type: "string",
                    description: "Android only, opt-in: after installing, run `cmd package compile -m <mode> -f`"
                        + " (verify, speed-profile, speed or everything) so the first cold start does not"
                        + " inflate dex on the main thread. Needs app_id; reported as compile {mode, ms}."
                ),
                "app_id": .init(type: "string", description: "The installed package, required with compile.")
            ],
            required: ["path"]
        ),
        ToolDefinition(
            name: "device_launch_app",
            description: "Launch an installed app by its bundle/package ID",
            properties: [
                "app_id": .init(
                    type: "string",
                    description: "The app's bundle identifier (iOS) or package name (Android)"
                ),
                "launch_args": .init(
                    type: "string",
                    description: "Comma-separated arguments passed to the app at launch (e.g. '-uitest,fast')."
                        + " A space does not separate arguments. For an argument"
                        + " that holds a comma, put one argument per line instead."
                ),
                "environment": .init(
                    type: "string",
                    description: "Environment variables for the launched process, as KEY=VALUE"
                        + " pairs separated by commas — 'STAGE=test,VERBOSE=1' sets two. Newlines"
                        + " work as a separator too, for values that contain a comma. Environment"
                        + " is fixed at process start, so this only applies to this launch:"
                        + " relaunch the app to change it."
                ),
                "timeout_ms": .init(
                    type: "string",
                    description: "How long to wait for the app to become frontmost before"
                        + " reporting the launch as failed. Defaults to 5000."
                )
            ],
            required: ["app_id"]
        ),
        ToolDefinition(
            name: "device_terminate_app",
            description: "Force-stop a running app by its bundle/package ID",
            properties: [
                "app_id": .init(type: "string", description: "The app's bundle identifier or package name")
            ],
            required: ["app_id"]
        ),
        ToolDefinition(
            name: "device_uninstall_app",
            description: "Uninstall an app from the device",
            properties: [
                "app_id": .init(type: "string", description: "The app's bundle identifier or package name")
            ],
            required: ["app_id"]
        ),
        pullAppFile,
        ToolDefinition(
            name: "set_permission",
            description: "Grant or revoke an app permission (e.g. camera, location, notifications)",
            properties: [
                "app_id": .init(type: "string", description: "The app's bundle identifier or package name"),
                "permission": .init(type: "string", description: "Permission name (e.g. camera, location, photos)"),
                "granted": .init(
                    type: "string",
                    description: "Whether to grant (true) or revoke (false). Defaults to true."
                )
            ],
            required: ["app_id", "permission"]
        ),
        ToolDefinition(
            name: "set_location",
            description: "Simulate a GPS location on the device",
            properties: [
                "latitude": .init(type: "string", description: "Latitude as a decimal number"),
                "longitude": .init(type: "string", description: "Longitude as a decimal number")
            ],
            required: ["latitude", "longitude"]
        ),
        ToolDefinition(
            name: "clear_location",
            description: "Stop simulating GPS location"
        ),
        ToolDefinition(
            name: "set_appearance",
            description: "Set device appearance to light or dark mode",
            properties: [
                "appearance": .init(type: "string", description: "Appearance mode: light or dark")
            ],
            required: ["appearance"]
        ),
        ToolDefinition(
            name: "press_key",
            title: "Press Key",
            description: "Press one hardware-keyboard key, optionally holding modifiers — for testing"
                + " keyboard navigation and shortcuts that no touch gesture reaches. Goes to the"
                + " frontmost app; use type_text for text entry.",
            properties: [
                "key": .init(
                    type: "string",
                    description: "left_arrow, right_arrow, up_arrow, down_arrow, return, escape, tab,"
                        + " space, delete, home, end, page_up, page_down, or a single character"
                ),
                "modifiers": .init(
                    type: "string",
                    description: "Comma-separated modifiers held during the press: command, shift,"
                        + " option, control"
                )
            ],
            required: ["key"]
        ),
        ToolDefinition(
            name: "set_posture",
            title: "Set Posture",
            description: "Change a foldable's hinge posture and verify it. Supports closed, half_opened, and"
                + " opened. An Android emulator is folded through its console. An iOS simulator is folded by"
                + " pressing Device Hub's fold buttons through macOS Accessibility, which the app amoo runs in"
                + " must be granted: Device Hub is started when it is not running, its selected device changes"
                + " for a few seconds and is put back, and the hinge is read back. A simulator already in the"
                + " posture succeeds with changed=false and is not touched. A press that cannot be read back is"
                + " unknown, never a success. Physical devices cannot be set from the host. Re-query elements"
                + " after the transition; coordinates and visible displays can change.",
            properties: [
                "posture": .init(type: "string", description: "closed, half_opened, or opened"),
                "timeout_ms": .init(
                    type: "integer",
                    description: "Budget for the whole change; default 180000 on an iOS simulator, where the"
                        + " first fold of a new device can take a minute and a half, and 5000 on an Android emulator"
                )
            ],
            required: ["posture"]
        ),
        getPosture,
        assertPosture,
        ToolDefinition(
            name: "set_display_preset",
            title: "Set Display Preset",
            description: "Resize an Android resizable emulator to phone, unfolded, or tablet."
                + " Verifies the preset's advertised dimensions and density. Requires a resizable AVD;"
                + " physical devices, fixed-size emulators, and iOS are unsupported. Re-query elements afterwards.",
            properties: [
                "preset": .init(type: "string", description: "phone, unfolded, or tablet")
            ],
            required: ["preset"]
        ),
        ToolDefinition(
            name: "set_orientation",
            title: "Set Orientation",
            description: "Rotate the device. Named for the device: landscape_left is the device"
                + " turned counter-clockwise. Reports the orientation read back afterwards; an app"
                + " that locks its orientation keeps its layout even though the device turns.",
            properties: [
                "orientation": .init(
                    type: "string",
                    description: "portrait, landscape_left, landscape_right, or portrait_upside_down"
                )
            ],
            required: ["orientation"]
        ),
        ToolDefinition(
            name: "list_devices",
            title: "List Devices",
            description: "Enumerate booted simulators and online Android emulators/devices."
                + " Optionally filter by platform, or set include_offline to also list installed"
                + " simulators/emulators that are not currently booted. Includes advisory lease owner/expiry;"
                + " choose a free device before start_session.",
            properties: [
                "platform": .init(
                    type: "string",
                    description: "Platform filter: 'ios', 'android' or 'macos'."
                        + " Omitted lists iOS and Android; the Mac needs 'macos'."
                ),
                "include_offline": .init(
                    type: "string",
                    description: "'true' to also list not-booted simulators / offline AVDs so a"
                        + " caller can pick one to boot. Defaults to false (running devices only)."
                )
            ],
            outputSchema: ToolOutputSchema(
                properties: [
                    "devices": .init(
                        type: "array",
                        description: "Available devices",
                        items: .object(
                            properties: [
                                "id": .init(type: "string", description: "UDID or ADB serial"),
                                "name": .init(type: "string", description: "Device name"),
                                "platform": .init(type: "string", description: "ios or android"),
                                "os_version": .init(type: "string", description: "OS version when known"),
                                "state": .init(type: "string", description: "Device state, e.g. booted"),
                                "lease": .init(
                                    type: "object",
                                    description: "Owner, runtimeID and expiresAt; omitted when the device is free"
                                )
                            ],
                            required: ["id", "name", "platform", "os_version", "state"]
                        )
                    )
                ],
                required: ["devices"]
            )
        ),
        ToolDefinition(
            name: "list_apps",
            title: "List Apps",
            description: "List apps installed on the device the call targets.",
            properties: [:],
            outputSchema: ToolOutputSchema(
                properties: [
                    "apps": .init(
                        type: "array",
                        description: "Installed apps",
                        items: .object(
                            properties: [
                                "app_id": .init(type: "string", description: "Bundle id or package name"),
                                "name": .init(type: "string", description: "Display name when known"),
                                "version": .init(type: "string", description: "Version string when known")
                            ],
                            required: ["app_id"]
                        )
                    )
                ],
                required: ["apps"]
            )
        )
    ]
}
