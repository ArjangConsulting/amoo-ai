package com.amoo.companion.server

import android.graphics.RectF
import android.os.SystemClock
import com.google.protobuf.CodedOutputStream
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import com.amoo.companion.bridge.Direction
import com.amoo.companion.bridge.ElementSnapshot
import com.amoo.companion.bridge.UIAutomatorBridge
import com.amoo.companion.handlers.AccessibilityHandler
import com.amoo.companion.handlers.GestureHandler
import com.amoo.companion.handlers.SwipeOutcome
import com.amoo.companion.handlers.TextHandler
import com.amoo.companion.handlers.TouchHandler
import amoo.v1.ActionResponse
import amoo.v1.CapabilitiesRequest
import amoo.v1.CapabilitiesResponse
import amoo.v1.CapabilityDescriptor
import amoo.v1.CapabilityTier
import amoo.v1.ClearTextRequest
import amoo.v1.CompanionServiceGrpcKt
import amoo.v1.CurrentAppResponse
import amoo.v1.Direction as ProtoDirection
import amoo.v1.DragRequest
import amoo.v1.Empty
import amoo.v1.EndSessionRequest
import amoo.v1.EndSessionResponse
import amoo.v1.FindByDescriptionRequest
import amoo.v1.FindElementsRequest
import amoo.v1.FindElementsResponse
import amoo.v1.InteractableElementsResponse
import amoo.v1.KeyboardVisibleResponse
import amoo.v1.LongPressRequest
import amoo.v1.PinchRequest
import amoo.v1.ScreenContextRequest
import amoo.v1.ScreenContextResponse
import amoo.v1.ScreenInfoResponse
import amoo.v1.ScreenshotRequest
import amoo.v1.ScreenshotResponse
import amoo.v1.ScrollRequest
import amoo.v1.SetTargetAppRequest
import amoo.v1.StartSessionRequest
import amoo.v1.StartSessionResponse
import amoo.v1.SwipeDirectionRequest
import amoo.v1.SwipeRequest
import amoo.v1.TapElementRequest
import amoo.v1.TapRequest
import amoo.v1.TypeTextRequest
import amoo.v1.SetTextRequest
import amoo.v1.ViewHierarchyRequest
import amoo.v1.ViewHierarchyResponse
import amoo.v1.WaitCondition
import amoo.v1.WaitForElementRequest
import amoo.v1.WaitForElementResponse
import amoo.v1.ElementInfo
import amoo.v1.Rect
import amoo.v1.ViewNode

class CompanionServiceImpl(
    private val touch: TouchHandler,
    private val gesture: GestureHandler,
    private val text: TextHandler,
    private val accessibility: AccessibilityHandler
) : CompanionServiceGrpcKt.CompanionServiceCoroutineImplBase() {

    private companion object {
        /**
         * Hold applied at the drag origin when the caller doesn't specify one. Matches the
         * Android long-press threshold, so an unqualified drag picks the target up rather
         * than degrading into a swipe.
         */
        const val DEFAULT_DRAG_HOLD_MS = 500

        /** Gap between accessibility reads while waiting for an element; the read itself dominates. */
        const val ELEMENT_POLL_INTERVAL_MS = 50L
    }

    private var sessionId: String? = null
    private val bridge = UIAutomatorBridge()

    override suspend fun startSession(request: StartSessionRequest): StartSessionResponse {
        val id = request.requestedSessionId.takeUnless { it.isBlank() } ?: java.util.UUID.randomUUID().toString()
        sessionId = id
        return StartSessionResponse.newBuilder().setSessionId(id).build()
    }

    override suspend fun getCapabilities(request: CapabilitiesRequest): CapabilitiesResponse {
        request
        val capabilities = listOf(
            capability("accessibility.nativeAudit", CapabilityTier.CAPABILITY_TIER_OPTIONAL),
            capability("accessibility.provider.androidATF.v1", CapabilityTier.CAPABILITY_TIER_OPTIONAL),
            capability("accessibility.talkBackTraversal", CapabilityTier.CAPABILITY_TIER_OPTIONAL),
            capability("accessibility.talkBackRecovery", CapabilityTier.CAPABILITY_TIER_OPTIONAL),
            capability("accessibility.talkBackSpeech", CapabilityTier.CAPABILITY_TIER_OPTIONAL),
            capability("protocol.amoo.v1", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("action.tap", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("action.doubleTap", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("action.longPress", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("action.swipe", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("action.scroll", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("action.swipeInDirection", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("action.drag", CapabilityTier.CAPABILITY_TIER_OPTIONAL),
            capability("action.pinch", CapabilityTier.CAPABILITY_TIER_OPTIONAL),
            capability("action.typeText", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("action.clearText", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("action.setText", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("action.tapElement", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("action.pressBack", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("action.pressHome", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("query.findElements", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("query.getViewHierarchy", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("query.waitForElement.absent", CapabilityTier.CAPABILITY_TIER_OPTIONAL),
            capability("query.isKeyboardVisible", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("capture.screenshot", CapabilityTier.CAPABILITY_TIER_REQUIRED),
            capability("ai.screenContext", CapabilityTier.CAPABILITY_TIER_OPTIONAL),
            capability("ai.findByDescription", CapabilityTier.CAPABILITY_TIER_OPTIONAL),
            capability("ai.interactableElements", CapabilityTier.CAPABILITY_TIER_OPTIONAL),
        )

        return CapabilitiesResponse.newBuilder()
            .addAllCapabilities(capabilities)
            .build()
    }

    override suspend fun endSession(request: EndSessionRequest): EndSessionResponse {
        request
        sessionId = null
        return EndSessionResponse.newBuilder().setEnded(true).build()
    }

    override suspend fun tap(request: TapRequest): ActionResponse {
        return withForeground(actionResponse(touch.tap(request.point.x.toInt(), request.point.y.toInt()), "tap failed"))
    }

    override suspend fun doubleTap(request: TapRequest): ActionResponse {
        return actionResponse(touch.doubleTap(request.point.x.toInt(), request.point.y.toInt()), "double tap failed")
    }

    override suspend fun longPress(request: LongPressRequest): ActionResponse {
        return actionResponse(
            touch.longPress(
                request.point.x.toInt(),
                request.point.y.toInt(),
                request.duration.milliseconds
            ),
            "long press failed"
        )
    }

    override suspend fun tapElement(request: TapElementRequest): ActionResponse {
        val id = request.selector.id.takeUnless { it.isBlank() }
        val label = request.selector.label.takeUnless { it.isBlank() }
        // containsText used to be folded into `label`, which matches exactly — so tapping by a
        // substring silently required the whole string, while find_elements with the same selector
        // matched as a substring. Kept separate so both agree.
        val containsText = request.selector.containsText.takeUnless { it.isBlank() }
        val appId = request.appId.takeUnless { it.isBlank() }
        return actionResponse(touch.tapElement(id, label, containsText, appId), "element not found")
    }

    override suspend fun swipe(request: SwipeRequest): ActionResponse {
        return actionResponse(
            gesture.swipe(
                request.from.x.toInt(),
                request.from.y.toInt(),
                request.to.x.toInt(),
                request.to.y.toInt(),
                request.duration.milliseconds
            ),
            "swipe failed"
        )
    }

    override suspend fun drag(request: DragRequest): ActionResponse {
        // hold_duration is a message field, so an explicit zero (caller wants no dwell)
        // is distinguishable from an omitted field (caller has no opinion).
        val holdMs = if (request.hasHoldDuration()) {
            request.holdDuration.milliseconds
        } else {
            DEFAULT_DRAG_HOLD_MS
        }
        return actionResponse(
            gesture.drag(
                request.from.x.toInt(),
                request.from.y.toInt(),
                request.to.x.toInt(),
                request.to.y.toInt(),
                request.duration.milliseconds,
                holdMs
            ),
            "drag failed"
        )
    }

    override suspend fun pinch(request: PinchRequest): ActionResponse {
        val bounds = if (request.hasBounds()) {
            RectF(
                request.bounds.x.toFloat(),
                request.bounds.y.toFloat(),
                (request.bounds.x + request.bounds.width).toFloat(),
                (request.bounds.y + request.bounds.height).toFloat()
            )
        } else {
            null
        }
        val failure = gesture.pinch(
            request.center.x.toFloat(),
            request.center.y.toFloat(),
            request.scale,
            request.velocity,
            bounds
        )
        return actionResponse(failure == null, failure ?: "")
    }

    override suspend fun scroll(request: ScrollRequest): ActionResponse {
        return actionResponse(
            gesture.scroll(request.direction.coreDirection(), request.distance.toInt()),
            "scroll failed"
        )
    }

    override suspend fun swipeInDirection(request: SwipeDirectionRequest): ActionResponse {
        val direction = request.direction.coreDirection()
        val distance = if (request.distance > 0) request.distance.toInt() else 300
        val durationMs = if (request.durationMs > 0) request.durationMs else 400
        val selector = request.selector.takeIf { request.hasSelector() }
        val outcome = gesture.swipeInDirection(
            direction,
            distance,
            durationMs,
            selector?.id?.takeUnless { it.isBlank() },
            selector?.label?.takeUnless { it.isBlank() },
            selector?.containsText?.takeUnless { it.isBlank() }
        )
        // The host reads this exact message as "nothing was sent", as from the iOS companion.
        return when (outcome) {
            SwipeOutcome.SENT -> success("ok")
            SwipeOutcome.NOT_SENT -> actionResponse(false, "swipeInDirection failed")
            SwipeOutcome.ELEMENT_NOT_FOUND -> actionResponse(false, "Element not found for swipe")
        }
    }

    override suspend fun typeText(request: TypeTextRequest): ActionResponse {
        text.typeText(request.text)
        return success("typed text")
    }

    override suspend fun clearText(request: ClearTextRequest): ActionResponse {
        request
        text.clearText()
        return success("cleared text")
    }

    override suspend fun setText(request: SetTextRequest): ActionResponse {
        val selector = request.selector
        return actionResponse(
            text.setText(
                selector.id.takeUnless { it.isBlank() },
                selector.label.takeUnless { it.isBlank() },
                selector.containsText.takeUnless { it.isBlank() },
                request.text
            ),
            "text field not found or value was not accepted"
        )
    }

    override suspend fun pressBack(request: Empty): ActionResponse {
        request
        return withForeground(actionResponse(touchBack(), "back navigation failed"))
    }

    override suspend fun pressHome(request: Empty): ActionResponse {
        request
        return actionResponse(pressHomeInternal(), "home navigation failed")
    }

    override suspend fun inspectAccessibility(
        request: amoo.v1.AccessibilityInspectionRequest
    ): amoo.v1.AccessibilityInspectionResponse {
        val grpcContext = io.grpc.Context.current()
        return kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            accessibility.inspectAccessibility(request) { grpcContext.isCancelled }
        }
    }

    override suspend fun getViewHierarchy(request: ViewHierarchyRequest): ViewHierarchyResponse {
        val root = hierarchyRoot(request)
        return ViewHierarchyResponse.newBuilder().setRoot(root).setDigest(digest(root)).build()
    }

    /** SHA-256 of the deterministically serialized tree, so equal hierarchies always hash equal. */
    private fun digest(root: ViewNode): String {
        val buffer = ByteArrayOutputStream()
        val output = CodedOutputStream.newInstance(buffer)
        output.useDeterministicSerialization()
        root.writeTo(output)
        output.flush()
        return MessageDigest.getInstance("SHA-256")
            .digest(buffer.toByteArray())
            .joinToString("") { "%02x".format(it) }
    }

    private fun hierarchyRoot(request: ViewHierarchyRequest): ViewNode {
        val appId = request.appId.takeUnless { it.isBlank() }
        val elements = accessibility.getAllElements(appId)
        val references = elements.map { it.reference }.toSet()
        val childrenByParent = elements.groupBy { it.parentReference }
        fun subtree(element: ElementSnapshot): ViewNode = element.toViewNode().toBuilder()
            .addAllChildren(childrenByParent[element.reference].orEmpty().map { subtree(it) })
            .build()
        val children = elements.filter { it.parentReference !in references }.map { subtree(it) }
        return ViewNode.newBuilder()
            .setId("android-root")
            .setLabel(bridge.currentPackageName())
            .setType("other")
            .setIsEnabled(true)
            .setIsVisible(true)
            .addAllChildren(children)
            .build()
    }

    override suspend fun findElements(request: FindElementsRequest): FindElementsResponse {
        val selector = request.selector
        val matches = accessibility.findElements(
            selector.id.takeUnless { it.isBlank() },
            selector.label.takeUnless { it.isBlank() },
            selector.containsText.takeUnless { it.isBlank() },
            request.appId.takeUnless { it.isBlank() },
            selector.labeledOnly
        )
        return FindElementsResponse.newBuilder()
            .addAllElements(matches.map { it.toElementInfo() })
            .build()
    }

    override suspend fun waitForElement(request: WaitForElementRequest): WaitForElementResponse {
        val selector = request.selector
        val timeoutMs = request.timeout.milliseconds.takeIf { it > 0 } ?: 3_000
        val deadline = SystemClock.elapsedRealtime() + timeoutMs
        val wantPresent = request.condition != WaitCondition.WAIT_CONDITION_ABSENT

        while (SystemClock.elapsedRealtime() < deadline) {
            val matches = accessibility.findElements(
                selector.id.takeUnless { it.isBlank() },
                selector.label.takeUnless { it.isBlank() },
                selector.containsText.takeUnless { it.isBlank() }
            )
            if (matches.isNotEmpty() == wantPresent) {
                return WaitForElementResponse.newBuilder().setFound(true).build()
            }
            SystemClock.sleep(ELEMENT_POLL_INTERVAL_MS)
        }

        return WaitForElementResponse.newBuilder().setFound(false).build()
    }

    override suspend fun isKeyboardVisible(request: Empty): KeyboardVisibleResponse {
        request
        return KeyboardVisibleResponse.newBuilder()
            .setVisible(accessibility.isKeyboardVisible())
            .build()
    }

    override suspend fun getCurrentApp(request: Empty): CurrentAppResponse {
        request
        val builder = CurrentAppResponse.newBuilder()
            .setBundleId(accessibility.currentPackageName())
        accessibility.targetPackageNameBinding()?.let { builder.setTargetBundleId(it) }
        return builder.build()
    }

    override suspend fun setTargetApp(request: SetTargetAppRequest): ActionResponse {
        accessibility.setTargetPackageName(request.bundleId.takeUnless { it.isEmpty() })
        return ActionResponse.newBuilder().setSuccess(true).build()
    }

    override suspend fun getScreenInfo(request: Empty): ScreenInfoResponse {
        request
        // UIAutomator gestures and screenshots already operate in raw device pixels, unlike
        // iOS's points-vs-Retina-pixels split, so points and pixels are the same here.
        val width = accessibility.screenWidth().toDouble()
        val height = accessibility.screenHeight().toDouble()
        return ScreenInfoResponse.newBuilder()
            .setWidthPoints(width)
            .setHeightPoints(height)
            .setWidthPixels(width)
            .setHeightPixels(height)
            .setScale(1.0)
            .build()
    }

    override suspend fun getScreenContext(request: ScreenContextRequest): ScreenContextResponse {
        request
        val interactables = accessibility.getInteractableElements()
        val headline = accessibility.getAllElements()
            .mapNotNull { it.label.takeUnless(String::isBlank) }
            .firstOrNull()
            ?: "Android fixture screen"
        return ScreenContextResponse.newBuilder()
            .setSummary("$headline with ${interactables.size} interactable elements")
            .build()
    }

    override suspend fun findByDescription(request: FindByDescriptionRequest): FindElementsResponse {
        val matches = accessibility.findByDescription(request.description)
        return FindElementsResponse.newBuilder()
            .addAllElements(matches.map { it.toElementInfo() })
            .build()
    }

    override suspend fun getInteractableElements(request: Empty): InteractableElementsResponse {
        request
        return InteractableElementsResponse.newBuilder()
            .addAllElements(accessibility.getInteractableElements().map { it.toElementInfo() })
            .build()
    }

    override suspend fun takeScreenshot(request: ScreenshotRequest): ScreenshotResponse {
        val jpeg = request.format == "jpeg" || request.format == "jpg"
        val quality = if (request.quality > 0.0 && request.quality <= 1.0) request.quality else 0.8
        val capture = accessibility.captureScreen(request.scale, request.pointResolution, if (jpeg) quality else null)
        // Gestures take raw pixels on Android, so points and pixels are the same here.
        val width = capture.widthPixels.toDouble()
        val height = capture.heightPixels.toDouble()
        val screen = ScreenInfoResponse.newBuilder()
            .setWidthPoints(width)
            .setHeightPoints(height)
            .setWidthPixels(width)
            .setHeightPixels(height)
            .setScale(1.0)
            .build()
        return ScreenshotResponse.newBuilder()
            .setData(com.google.protobuf.ByteString.copyFrom(capture.data))
            .setFormat(capture.format)
            .setAppliedScale(capture.appliedScale)
            .setDensity(capture.density)
            .setScreen(screen)
            .build()
    }

    private fun touchBack(): Boolean {
        return bridge.pressBack()
    }

    private fun pressHomeInternal(): Boolean {
        return bridge.pressHome()
    }

    private fun capability(key: String, tier: CapabilityTier): CapabilityDescriptor {
        return CapabilityDescriptor.newBuilder()
            .setKey(key)
            .setTier(tier)
            .setSupported(true)
            .build()
    }

    private fun success(message: String): ActionResponse {
        return ActionResponse.newBuilder().setSuccess(true).setMessage(message).build()
    }

    /**
     * Adds the foreground package read right after a successful action, the same value
     * [getCurrentApp] reports, so the host can skip its own current-app call.
     */
    private fun withForeground(response: ActionResponse): ActionResponse {
        if (!response.success) return response
        val foreground = runCatching { accessibility.currentPackageName() }.getOrNull() ?: return response
        return response.toBuilder().setForegroundPackage(foreground).build()
    }

    private fun actionResponse(success: Boolean, failureMessage: String): ActionResponse {
        return if (success) {
            success("ok")
        } else {
            ActionResponse.newBuilder().setSuccess(false).setMessage(failureMessage).build()
        }
    }
}

private fun ProtoDirection.coreDirection(): Direction {
    return when (this) {
        ProtoDirection.DIRECTION_UP -> Direction.UP
        ProtoDirection.DIRECTION_DOWN -> Direction.DOWN
        ProtoDirection.DIRECTION_LEFT -> Direction.LEFT
        ProtoDirection.DIRECTION_RIGHT -> Direction.RIGHT
        else -> Direction.DOWN
    }
}

private fun ElementSnapshot.toElementInfo(): ElementInfo {
    val rect = Rect.newBuilder()
        .setX(frame.x.toDouble())
        .setY(frame.y.toDouble())
        .setWidth(frame.width.toDouble())
        .setHeight(frame.height.toDouble())
        .build()

    return ElementInfo.newBuilder()
        .setId(id)
        .setLabel(label)
        .setValue(value)
        .setType(type)
        .setFrame(rect)
        .setIsEnabled(isEnabled)
        .setIsVisible(isVisible)
        .setIsSecureTextEntry(isSecureTextEntry)
        .setIsSelected(isSelected)
        .setSemantics(amoo.v1.ElementSemantics.newBuilder()
            .setReference(reference)
            .setParentReference(parentReference)
            .setHierarchyPath(hierarchyPath)
            .apply { this@toElementInfo.visibleFrame?.let {
                setVisibleFrame(Rect.newBuilder()
                    .setX(it.x.toDouble()).setY(it.y.toDouble())
                    .setWidth(it.width.toDouble()).setHeight(it.height.toDouble()).build())
            } }
            .putAllAttributes(attributes)
            .apply {
                attributes["checkable"]?.let { setIsCheckable(it.toBoolean()) }
                attributes["checked"]?.let { setIsChecked(it.toBoolean()) }
                attributes["stateDescription"]?.let { setStateDescription(it) }
            }
            .build())
        .apply { this@toElementInfo.placeholder?.let { setPlaceholder(it) } }
        .build()
}

private fun ElementSnapshot.toViewNode(): ViewNode {
    val rect = Rect.newBuilder()
        .setX(frame.x.toDouble())
        .setY(frame.y.toDouble())
        .setWidth(frame.width.toDouble())
        .setHeight(frame.height.toDouble())
        .build()

    return ViewNode.newBuilder()
        .setId(id)
        .setLabel(label)
        .setType(type)
        .setValue(value)
        .setFrame(rect)
        .setIsEnabled(isEnabled)
        .setIsVisible(isVisible)
        .setIsSecureTextEntry(isSecureTextEntry)
        .setIsSelected(isSelected)
        .setSemantics(amoo.v1.ElementSemantics.newBuilder()
            .setReference(reference)
            .setParentReference(parentReference)
            .setHierarchyPath(hierarchyPath)
            .apply { this@toViewNode.visibleFrame?.let {
                setVisibleFrame(Rect.newBuilder()
                    .setX(it.x.toDouble()).setY(it.y.toDouble())
                    .setWidth(it.width.toDouble()).setHeight(it.height.toDouble()).build())
            } }
            .putAllAttributes(attributes)
            .apply {
                attributes["checkable"]?.let { setIsCheckable(it.toBoolean()) }
                attributes["checked"]?.let { setIsChecked(it.toBoolean()) }
                attributes["stateDescription"]?.let { setStateDescription(it) }
            }
            .build())
        .apply { this@toViewNode.placeholder?.let { setPlaceholder(it) } }
        .build()
}
