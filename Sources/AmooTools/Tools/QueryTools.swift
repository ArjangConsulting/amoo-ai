public enum QueryTools {
    public static let names = definitions.map(\.name)

    public static let definitions: [ToolDefinition] = [
        ToolDefinition(
            name: "find_elements",
            description: "Find UI elements matching a selector. Returns matching element IDs and labels,"
                + " each with its centre in points and, for non-secure fields, its current value. With no"
                + " selector, returns everything on screen,"
                + " including unlabeled elements listed as [unlabeled] with their type and frame —"
                + " that is how an icon-only button with no accessibility label is found.",
            properties: [
                "id": .init(type: "string", description: "Accessibility identifier to match"),
                "label": .init(type: "string", description: "Accessibility label to match"),
                "contains_text": .init(type: "string", description: "Partial text match"),
                "description": .init(type: "string", description: "Natural language description for AI matching"),
                "limit": .init(type: "integer", description: "Maximum matches to return, 1–2000; default 50"),
                "offset": .init(type: "integer", description: "Skip this many matches; default 0"),
                "include_noise": .init(
                    type: "string",
                    description: "Set true to also list elements an unfiltered listing hides by default:"
                        + " static text that only repeats its parent control's label, and scroll bars."
                        + " Only the no-selector listing is filtered, and never when index/first is given;"
                        + " the reply says how many were hidden."
                ),
                "labeled_only": .init(
                    type: "string",
                    description: "Set true to list only elements that have an identifier or label."
                        + " Default false: unlabeled elements are listed too, since a control with"
                        + " no label is reachable by tapping its reported centre. No effect when a"
                        + " selector is given — unlabeled elements match no selector."
                ),
                "scope": .init(
                    type: "string",
                    description: "Which process to query: 'app' (default, the app under test) or"
                        + " 'system' for system UI — permission alerts, Sign in with Apple — which"
                        + " runs outside the app and is invisible to an app-scoped query. Pass"
                        + " bundle_id instead to name a process explicitly."
                ),
                "bundle_id": .init(
                    type: "string",
                    description: "Explicit bundle/package id to query, overriding scope."
                )
            ]
        ),
        ToolDefinition(
            name: "get_view_hierarchy",
            description: "Get the full UI view hierarchy tree of the current foreground screen.",
            properties: [
                "scope": .init(
                    type: "string",
                    description: "Which process to query: 'app' (default, the app under test) or"
                        + " 'system' for system UI — permission alerts, Sign in with Apple — which"
                        + " runs outside the app and is invisible to an app-scoped query. Pass"
                        + " bundle_id instead to name a process explicitly."
                ),
                "bundle_id": .init(
                    type: "string",
                    description: "Explicit bundle/package id to query, overriding scope."
                ),
                "format": .init(
                    type: "string",
                    description: "'full' (default) returns the complete tree. 'summary' returns"
                        + " only node/interactable counts, cheaper in tokens when you don't need"
                        + " the tree content itself — prefer find_elements or describe_screen for"
                        + " a specific question instead of a summary of everything."
                )
            ]
        ),
        ToolDefinition(
            name: "get_screen_context",
            description: "Get a compact semantic summary and screen token; empty trees include recovery diagnostics.",
            outputSchema: ToolOutputSchema(
                properties: [
                    "screen_summary": .init(type: "string", description: "Semantic screen summary"),
                    "screen_token": .init(type: "string", description: "Semantic snapshot identity"),
                    "element_count": .init(type: "integer", description: "Nodes including the root"),
                    "semantic_readiness": .init(type: "string", description: "empty or queryable")
                ],
                required: ["screen_summary", "screen_token", "element_count", "semantic_readiness"]
            )
        ),
        ToolDefinition(
            name: "record_video",
            description: "Record the device screen natively for duration_seconds, then save it to output (an .mp4)."
                + " iOS simulators use simctl io recordVideo, Android uses screenrecord; macOS is unsupported."
                + " The call blocks for the duration; to record while driving the app, use start_recording"
                + " and stop_recording. recorded_seconds is the clip's real length: the encoder starts about"
                + " a second after the call does.",
            properties: [
                "duration_seconds": .init(
                    type: "number",
                    description: "Seconds to record, 1 to 60. Defaults to 5."
                ),
                "output": .init(
                    type: "string",
                    description: "File path to save the video to (~ is expanded). Must not exist yet."
                )
            ],
            required: ["output"]
        ),
        ToolDefinition(
            name: "start_recording",
            description: "Start a native screen recording that keeps running across calls until stop_recording."
                + " Drive the app in between, then stop_recording saves it to output. Stops by itself after"
                + " max_seconds. One recording per device; `amoo env down` stops one left running.",
            properties: [
                "output": .init(
                    type: "string",
                    description: "File path to save the video to (~ is expanded). Must not exist yet."
                ),
                "max_seconds": .init(
                    type: "number",
                    description: "Safety limit, 1 to 600 seconds (Android: 180, screenrecord's own limit)."
                        + " Defaults to 300 (Android: 180)."
                )
            ],
            required: ["output"]
        ),
        ToolDefinition(
            name: "stop_recording",
            description: "Stop the recording start_recording began and save it. Reports saved_path, byte_count,"
                + " recorded_seconds and stopped_by (stop_recording, or max_seconds when it had already ended).",
            properties: [:]
        ),
        ToolDefinition(
            name: "take_screenshot",
            description: "Capture a screenshot of the current screen and save it to a file (saved_path)."
                + " By default no image is returned: read the file only when you need pixels."
                + " Images default to one pixel per point (iOS) or dp (Android)."
                + " For a question about one control, pass id, label or contains_text to crop to it.",
            properties: [
                "id": .init(type: "string", description: "Crop to the element with this accessibility identifier"),
                "label": .init(type: "string", description: "Crop to the element with this exact label"),
                "contains_text": .init(type: "string", description: "Crop to the element containing this text"),
                "parent_id": .init(type: "string", description: "Only match the crop element inside this ancestor"),
                "index": .init(type: "string", description: "0-based pick among several crop matches"),
                "first": .init(type: "string", description: "true to take the first of several crop matches"),
                "padding": .init(
                    type: "string",
                    description: "Margin kept around the cropped element, in points (iOS) or dp (Android)."
                        + " Defaults to 8."
                ),
                "format": .init(
                    type: "string",
                    description: "Image format: png or jpeg. Defaults to png. Best-effort —"
                        + " some drivers always capture png; check the format field in the result."
                ),
                "output": .init(
                    type: "string",
                    description: "File path to save to (~ is expanded). Defaults to a temporary file,"
                        + " reported as saved_path."
                ),
                "return_image": .init(
                    type: "boolean",
                    description: "Also return the image inline; default false unless the project's"
                        + " amoo.config.json screenshots.return_image says so. The file is saved either way."
                        + " Inline images cost image tokens on this and every later turn."
                ),
                "scale": .init(
                    type: "number",
                    description: "Fraction of native pixels per side in (0, 1]; keeps the aspect ratio."
                        + " Omitted: 1 / screen density (402x874 on a 3x iPhone), scaled on the device,"
                        + " times the project's amoo.config.json screenshots.scale."
                        + " 1 keeps native pixels."
                ),
                "settle_timeout_ms": .init(
                    type: "string",
                    description: "Wait up to this long for two consecutive identical frames before"
                        + " returning, so a capture right after a tap does not catch a sheet"
                        + " mid-dismiss or a page mid-transition. Defaults to 1500; 0 captures"
                        + " immediately. Check settled in the result."
                )
            ],
            outputSchema: ToolOutputSchema(
                properties: [
                    "byte_count": .init(type: "integer", description: "Size of the captured image in bytes"),
                    "original_byte_count": .init(type: "integer", description: "Size before downscaling"),
                    "image_scale": .init(
                        type: "number",
                        description: "Fraction of native pixels per side in the returned image"
                    ),
                    "scaling_status": .init(
                        type: "string",
                        description: "applied_on_device, applied, not_requested or unavailable"
                    ),
                    "scale_audit": .init(
                        type: "string",
                        description: "ok, mismatch or unchecked: whether the image is the size the reported scale"
                            + " implies. On mismatch, scale and the width/height fields use the measured image"
                    ),
                    "screen_state": .init(
                        type: "string",
                        description: "on, locked or off; unknown when reading it failed; unsupported where amoo cannot"
                            + " read it (iOS, macOS)"
                    ),
                    "width_pixels": .init(type: "number", description: "Returned image width"),
                    "height_pixels": .init(type: "number", description: "Returned image height"),
                    "width_points": .init(type: "number", description: "Screen width in gesture points"),
                    "height_points": .init(type: "number", description: "Screen height in gesture points"),
                    "scale": .init(type: "number", description: "Returned image pixels per gesture point"),

                    "format": .init(type: "string", description: "Image format actually captured: png or jpeg"),
                    "saved_path": .init(
                        type: "string",
                        description: "Absolute path written to (output, or a temporary file by default)"
                    ),
                    "settled": .init(
                        type: "boolean",
                        description: "Whether two consecutive frames matched before settle_timeout_ms;"
                            + " omitted when settle_timeout_ms=0"
                    ),
                    "settle_frames": .init(type: "integer", description: "Frames captured while settling"),
                    "crop_element": .init(type: "string", description: "Id or label of the element cropped to"),
                    "crop_origin_points": .init(
                        type: "object",
                        description: "Top-left of the crop in gesture points; add image coordinates divided by scale"
                    ),
                    "crop_pixels": .init(
                        type: "object",
                        description: "The crop's x, y, width and height in the uncropped image's pixels"
                    )
                ],
                required: ["byte_count", "format"]
            )
        ),
        ToolDefinition(
            name: "is_keyboard_visible",
            description: "Check whether the on-screen keyboard is currently visible"
        ),
        ToolDefinition(
            name: "current_app",
            title: "Current App",
            description: "Bundle ID of the frontmost app — i.e. where a tap would land right now —"
                + " plus the app bound as the target. Cheaper than a screenshot for confirming"
                + " which app is in front before acting.",
            properties: [:],
            required: [],
            outputSchema: ToolOutputSchema(
                properties: [
                    "bundle_id": .init(type: "string", description: "Frontmost app, empty if unknown"),
                    "target_bundle_id": .init(type: "string", description: "Bound app under test, empty if unbound")
                ],
                required: ["bundle_id", "target_bundle_id"]
            )
        ),
        ToolDefinition(
            name: "set_target_app",
            title: "Set Target App",
            description: "Bind the app under test for subsequent commands. Pass an empty bundle_id"
                + " to unbind and follow whatever is frontmost.",
            properties: [
                "bundle_id": .init(
                    type: "string",
                    description: "Bundle identifier of the app to drive; empty unbinds."
                )
            ],
            required: []
        )
    ]
}
