package com.amoo.companion.handlers

import android.graphics.RectF
import com.amoo.companion.bridge.Direction
import com.amoo.companion.bridge.UIAutomatorBridge

class GestureHandler(private val bridge: UIAutomatorBridge) {

    fun swipe(fromX: Int, fromY: Int, toX: Int, toY: Int, durationMs: Int): Boolean {
        val steps = (durationMs / 5).coerceAtLeast(1)
        return bridge.swipe(fromX, fromY, toX, toY, steps)
    }

    fun drag(fromX: Int, fromY: Int, toX: Int, toY: Int, durationMs: Int, holdMs: Int): Boolean {
        return bridge.drag(fromX, fromY, toX, toY, durationMs, holdMs)
    }

    /** Returns a failure message, or null once the pinch was delivered. */
    fun pinch(centerX: Float, centerY: Float, scale: Float, velocity: Float, bounds: RectF?): String? {
        return bridge.pinch(centerX, centerY, scale, velocity, bounds)
    }

    fun scroll(direction: Direction, distance: Int): Boolean {
        return bridge.scroll(direction, distance)
    }

    /**
     * Swipes from the centre of the first element matching [resourceId], [text] and [containsText]
     * (matched as `find_elements` matches them), or from the screen's centre when none is given.
     * A selector that matches nothing sends nothing: swiping the screen's centre instead can act
     * on an unrelated row while reporting success.
     */
    fun swipeInDirection(
        direction: Direction,
        distance: Int,
        durationMs: Int,
        resourceId: String?,
        text: String?,
        containsText: String?
    ): SwipeOutcome {
        if (resourceId == null && text == null && containsText == null) {
            return sent(bridge.swipeInDirection(direction, distance, durationMs))
        }
        val target = bridge.findElements(resourceId, text, containsText, labeledOnly = true)
            .firstOrNull { it.frame.width > 0 && it.frame.height > 0 }
            ?: return SwipeOutcome.ELEMENT_NOT_FOUND
        val fromX = target.frame.x + target.frame.width / 2
        val fromY = target.frame.y + target.frame.height / 2
        return sent(bridge.swipeInDirection(direction, distance, durationMs, fromX, fromY))
    }

    private fun sent(delivered: Boolean): SwipeOutcome =
        if (delivered) SwipeOutcome.SENT else SwipeOutcome.NOT_SENT
}

/** What a directional swipe did. */
enum class SwipeOutcome {
    SENT,
    NOT_SENT,
    ELEMENT_NOT_FOUND
}
