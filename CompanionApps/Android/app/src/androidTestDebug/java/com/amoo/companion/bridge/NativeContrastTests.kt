package com.amoo.companion.bridge

import amoo.v1.AccessibilityInspectionRequest
import amoo.v1.AccessibilityInspectionResponse
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.SystemClock
import android.widget.TextView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import com.amoo.companion.MainActivity
import com.amoo.companion.R
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
class NativeContrastTests {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val appId = instrumentation.targetContext.packageName
    private val bridge = UIAutomatorBridge()
    private val inspector = NativeAccessibilityInspector(bridge)

    @Test
    fun cleanStatusHasARecordedRatio() = launch("audit-clean").use { scenario ->
        val report = audit(scenario)
        val status = measurement(report, "fixture_audit_status")
        assertTrue("Status text contrast must be at least 4.5:1: $status", status.getDouble("ratio") >= 4.5)
        assertTrue(report.issuesList.none { it.element.id.endsWith(":id/fixture_audit_status") })
    }

    @Test
    fun seededLowContrastRemainsAProviderFinding() = launch("audit").use { scenario ->
        val report = audit(scenario)
        val lowContrast = measurement(report, "fixture_audit_contrast")
        assertEquals(1.01, lowContrast.getDouble("ratio"), 0.02)
        assertTrue(report.issuesList.any {
            it.element.id.endsWith(":id/fixture_audit_contrast") && it.element.semantics.attributesMap["resultType"] == "WARNING"
        })
    }

    @Test
    fun uniformScreenshotRegionRemainsUnassessed() = launch("audit-clean").use { scenario ->
        scenario.onActivity {
            it.findViewById<TextView>(R.id.fixture_audit_contrast).setTextColor(Color.WHITE)
        }
        val report = audit(scenario)
        assertTrue(measurements(report).none { it.getString("element_id").endsWith(":id/fixture_audit_contrast") })
        assertTrue(report.notEvaluatedReasonsMap.containsKey("contrast"))
    }

    private fun launch(route: String): ActivityScenario<MainActivity> =
        ActivityScenario.launch(Intent(Intent.ACTION_VIEW, Uri.parse("amoo://$route"), instrumentation.targetContext, MainActivity::class.java))

    private fun audit(scenario: ActivityScenario<MainActivity>): AccessibilityInspectionResponse {
        awaitOnScreen(scenario)
        val report = inspector.audit(
            AccessibilityInspectionRequest.newBuilder().setAppId(appId).addCategories("contrast").build()
        )
        assertTrue(report.error, report.error.isEmpty())
        return report
    }

    /**
     * Waits until the fixture is what the audit will read and photograph. Idle sync alone was not
     * enough: on CI the activity's window was not yet in the accessibility window list ("Target app
     * accessibility root unavailable"), and on a local emulator the screenshot still showed the
     * previous screen or the text before its color change. So this waits for the app's root to be
     * readable, then for two frames drawn after that, then for the screen to settle.
     */
    private fun awaitOnScreen(scenario: ActivityScenario<MainActivity>) {
        instrumentation.waitForIdleSync()
        val deadline = SystemClock.uptimeMillis() + 10_000
        while (runCatching { bridge.withAppAccessibilityRoot(appId) { } }.isFailure) {
            assertTrue("The fixture's window never reached the accessibility window list", SystemClock.uptimeMillis() < deadline)
            SystemClock.sleep(100)
        }
        repeat(2) {
            val drawn = CountDownLatch(1)
            scenario.onActivity { activity ->
                activity.window.decorView.apply {
                    postOnAnimation { drawn.countDown() }
                    invalidate()
                }
            }
            assertTrue("The fixture did not draw a frame", drawn.await(5, TimeUnit.SECONDS))
        }
        UiDevice.getInstance(instrumentation).waitForIdle()
    }

    private fun measurement(report: AccessibilityInspectionResponse, resourceName: String): JSONObject =
        measurements(report).single { it.getString("element_id").endsWith(":id/$resourceName") }

    private fun measurements(report: AccessibilityInspectionResponse): List<JSONObject> {
        val samples = JSONArray(report.getProvenanceOrThrow("contrast_measurements_json"))
        return (0 until samples.length()).map(samples::getJSONObject)
    }
}
