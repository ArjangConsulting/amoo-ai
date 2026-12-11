extension ActionTools {
    static let swipeInDirection = ToolDefinition(
        name: "swipe_in_direction",
        description: "Swipe in a direction from screen center or a specific element. To bring an"
            + " element on screen, use scroll_to_element with its id instead; a swipe's distance is for"
            + " gestures whose travel matters, such as pull to refresh or dismissing a sheet. This is the"
            + " canonical workflow for a swipe on one row of a list with per-row actions (e.g."
            + " SwiftUI List .swipeActions): call find_elements for the target row, then call"
            + " this tool with that row's element_id (preferred) or element_label. The companion"
            + " fails rather than guessing when the id/label does not uniquely identify one"
            + " element, and the recorded step keeps the row's identity, so generated code emits"
            + " an element-scoped gesture (e.g. groceriesTaskRow.swipeLeft()). Only when the"
            + " row has no stable id or label, fall back to the coordinate `swipe` tool with the"
            + " point-space coordinates from find_elements — the recorder then binds that gesture"
            + " to the resolved element. Never read coordinates off a screenshot. To aim at a"
            + " point without computing an end point, pass from_x/from_y: the swipe starts there"
            + " and travels distance in direction.",
        properties: [
            "direction": .init(type: "string", description: "Swipe direction: up, down, left, or right"),
            "distance": .init(
                type: "string",
                description: "Finger travel in points (dp on Android). Defaults to 300. With neither distance"
                    + " nor duration_ms, iOS runs XCUITest's own swipe, as the generated test does."
            ),
            "distance_fraction": .init(
                type: "string",
                description: "Finger travel as a share (more than 0, at most 1) of the element's height for up"
                    + " and down, or its width for left and right, centred on the element: 0.7 down runs from"
                    + " 15% to 85% of its height. Use it for pull to refresh or a carousel, so the step travels"
                    + " the same share of the element on any screen. Needs element_id or element_label; not"
                    + " with distance or from_x/from_y."
            ),
            "duration_ms": .init(
                type: "string",
                description: "Swipe duration in milliseconds. Defaults to 400, which a scroll view treats as a"
                    + " fling and carries to the end of a long list; use 1500 or more for a controlled drag."
            ),
            "element_id": .init(
                type: "string",
                description: "Accessibility ID of element to swipe on. Omit for screen-center swipe."
            ),
            "element_label": .init(type: "string", description: "Accessibility label of element to swipe on."),
            "from_x": .init(
                type: "string",
                description: "Optional start X, e.g. a cell's hitPoint from find_elements. Requires"
                    + " from_y; cannot be combined with element_id or element_label."
            ),
            "from_y": .init(type: "string", description: "Optional start Y. Requires from_x."),
            "timeout_ms": .init(
                type: "string",
                description: "How long to keep looking for element_id/element_label before failing with"
                    + " element_not_found; nothing is swiped until it is found. Defaults to 2000."
            ),
            "unit": .init(
                type: "string",
                description: "Coordinate space for from_x/from_y: points (default), pixels, or"
                    + " normalized. distance is always in points."
            )
        ],
        required: ["direction"]
    )
}
