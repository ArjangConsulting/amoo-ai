extension DeviceTools {
    /// `get_posture`, kept apart from ``definitions`` so that enum stays under the length limit.
    static let getPosture = ToolDefinition(
        name: "get_posture",
        title: "Get Posture",
        description: "Read a foldable device's hinge posture (closed, half_opened, opened) from the host,"
            + " without a companion. When the source cannot tell postures apart, posture is \"unknown\""
            + " and candidates lists what it could be: an iOS foldable reports closed, or half_opened"
            + " or opened without telling which. A device with one display fails with"
            + " unsupported_capability.",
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
                "source": .init(type: "string", description: "devicectl_displays or android_device_state"),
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
}
