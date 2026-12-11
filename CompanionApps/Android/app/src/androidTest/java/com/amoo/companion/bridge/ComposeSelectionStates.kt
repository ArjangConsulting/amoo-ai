package com.amoo.companion.bridge

import android.content.Context
import android.content.res.Configuration
import android.util.Log
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

/**
 * The state descriptions Compose gives a selectable element that is not a tab, in every language an
 * app ships, so a node's description says whether it reports selection in any device language.
 *
 * Compose reports `semantics { selected = true }` on such an element as checkable and checked, with its
 * `selected` string ("Selected", "Ausgewählt", "選択済み") as the state description, and `not_selected`
 * when off. Both strings come from the app's own merged resources, so they are read from the app in
 * each of its locales: that covers the device language and a per-app language alike, and an app that
 * overrides either string, which Compose then shows too.
 */
object ComposeSelectionStates {
    private const val LOG_TAG = "AmooComposeSelection"

    /** Resource name of each string, and the selection it means. */
    private val names = mapOf("selected" to true, "not_selected" to false)

    private val cache = ConcurrentHashMap<String, Map<String, Boolean>>()

    /** The selection `stateDescription` means in [packageName], or null when it is neither string. */
    fun selection(context: Context, packageName: String, stateDescription: String): Boolean? {
        if (packageName.isEmpty() || stateDescription.isEmpty()) return null
        return cache.getOrPut(packageName) { load(context, packageName) }[normalized(stateDescription)]
    }

    private fun normalized(text: String): String = text.trim().lowercase(Locale.ROOT)

    private fun load(context: Context, packageName: String): Map<String, Boolean> {
        val started = System.nanoTime()
        val app = runCatching { context.createPackageContext(packageName, 0) }.getOrElse { error ->
            Log.w(LOG_TAG, "compose_selection_states package=$packageName unavailable=package_not_visible", error)
            return emptyMap()
        }
        val ids = names.mapNotNull { (name, selected) ->
            app.resources.getIdentifier(name, "string", packageName).takeIf { it != 0 }?.let { it to selected }
        }
        if (ids.isEmpty()) {
            Log.i(LOG_TAG, "compose_selection_states package=$packageName unavailable=strings_not_found")
            return emptyMap()
        }
        val states = mutableMapOf<String, Boolean>()
        val tags = app.resources.assets.locales.toList() + ""
        for (tag in tags) {
            val configuration = Configuration(app.resources.configuration).apply {
                setLocale(Locale.forLanguageTag(tag))
            }
            val localized = runCatching { app.createConfigurationContext(configuration).resources }.getOrNull()
                ?: continue
            for ((id, selected) in ids) {
                runCatching { localized.getString(id) }.getOrNull()?.let { states[normalized(it)] = selected }
            }
        }
        val elapsedMs = (System.nanoTime() - started) / 1_000_000
        Log.i(
            LOG_TAG,
            "compose_selection_states package=$packageName locales=${tags.size} strings=${states.size} ms=$elapsedMs"
        )
        return states
    }
}
