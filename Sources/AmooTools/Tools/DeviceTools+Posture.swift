extension DeviceTools {
    /// `get_posture`, kept apart from ``definitions`` so that enum stays under the length limit.
    static let getPosture = ToolDefinition(
        name: "get_posture",
        title: "Get Posture",
        description: "Read a foldable device's hinge posture (closed, half_opened, opened) from the host,"
            + " without a companion. When the source cannot settle on one posture, posture is \"unknown\""
            + " and candidates lists what it could be. An iOS simulator is read from the hinge state it"
            + " logs; a physical iOS foldable only from its active display, so an active inner display"
            + " rules nothing out. A device with one display fails with unsupported_capability.",
        outputSchema: ToolOutputSchema(
            properties: [
                "posture": .init(
                    type: "string", description: "closed, half_opened, opened, or unknown when the read did"
                        + " not settle on one"
                ),
                "posture_status": .init(type: "string", description: "known or indeterminate"),
                "candidates": .init(
                    type: "array",
                    description: "Every posture the device may be in; one element when known",
                    items: .scalar(type: "string")
                ),
                "reason": .init(
                    type: "string",
                    description: "Why the posture is indeterminate: indistinguishable, transitional,"
                        + " read_failed, unrecognized_state or device_not_resolved"
                ),
                "source": .init(
                    type: "string",
                    description: "simulator_hinge_log (iOS simulator), devicectl_displays (physical iOS foldable)"
                        + " or android_device_state"
                ),
                "active_display_stale": .init(
                    type: "boolean",
                    description: "iOS simulator only: true when devicectl's active display disagrees with the"
                        + " hinge state, which decides. Absent when either named no posture"
                ),
                "evidence": .init(
                    type: "object",
                    description: "What was read, such as each display's activity or the committed state"
                ),
                "settable": .init(type: "boolean", description: "Whether set_posture can change it here"),
                "read_attempts": .init(
                    type: "integer", description: "2 when a transient answer was read again after a second"
                )
            ],
            required: ["posture", "posture_status", "candidates", "source", "evidence", "settable"]
        )
    )

    /// `assert_posture`, beside ``getPosture`` for the same reason.
    static let assertPosture = ToolDefinition(
        name: "assert_posture",
        title: "Assert Posture",
        description: "Check that a foldable device is in one hinge posture (closed, half_opened or opened),"
            + " read from the host as get_posture reads it, without a companion. Passes when the read"
            + " settles on the expected posture. Fails with failure_class precondition when it settles on"
            + " another. When the read cannot tell, the verdict is unknown (exit 4), never a pass or a"
            + " failure, and recovery says how to settle it.",
        properties: [
            "expected": .init(type: "string", description: "closed, half_opened, or opened")
        ],
        required: ["expected"]
    )
}
