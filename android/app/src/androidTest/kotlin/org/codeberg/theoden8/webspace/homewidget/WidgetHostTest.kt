package org.codeberg.theoden8.webspace.homewidget

import android.appwidget.AppWidgetHost
import android.appwidget.AppWidgetHostView
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import android.util.TypedValue
import android.view.View
import android.view.ViewGroup
import android.widget.AbsListView
import android.widget.FrameLayout
import org.junit.runners.JUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.codeberg.theoden8.webspace.R
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * The webspace widget in a real AppWidgetHost, the launcher's side that
 * Robolectric lacks: the host fetches a list's items from the widget's service
 * and keeps them by the list's intent after the list leaves the screen, so a
 * folder opened soon after another can show what the host kept (HSW-002).
 */
@RunWith(JUnit4::class)
class WidgetHostTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val manager = AppWidgetManager.getInstance(context)
    private val host = AppWidgetHost(context, HOST_ID)
    private var id = AppWidgetManager.INVALID_APPWIDGET_ID
    private var activity: WidgetHostActivity? = null
    private lateinit var view: AppWidgetHostView

    @Before
    fun place() {
        val fixture = instrumentation.context.assets.open("home_widget_snapshot.json").bufferedReader().use { it.readText() }
        HomeWidgetStore.write(context, fixture, emptyMap())
        val granted = shell("appwidget grantbind --package ${context.packageName} --user 0")
        host.deleteHost()
        host.startListening()
        id = host.allocateAppWidgetId()
        val provider = ComponentName(context, WebspaceWidget::class.java)
        assertTrue("the test may bind the widget (grantbind said: $granted)", manager.bindAppWidgetIdIfAllowed(id, provider))
        manager.updateAppWidgetOptions(id, Bundle().apply {
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, WIDTH_DP)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, WIDTH_DP)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, HEIGHT_DP)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, HEIGHT_DP)
        })
        val shown = instrumentation.startActivitySync(
            Intent().setComponent(ComponentName(context, WidgetHostActivity::class.java)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as WidgetHostActivity
        activity = shown
        instrumentation.runOnMainSync {
            view = host.createView(shown, id, manager.getAppWidgetInfo(id))
            shown.root.addView(view, FrameLayout.LayoutParams(px(WIDTH_DP), px(HEIGHT_DP)))
        }
        draw()
        awaitNames(R.id.w_grid, listOf("All", "Social"))
    }

    @After
    fun remove() {
        activity?.let { shown -> instrumentation.runOnMainSync { shown.finish() } }
        host.deleteAppWidgetId(id)
        host.stopListening()
        host.deleteHost()
    }

    @Test
    fun aFolderOpenedSoonAfterAnotherShowsItsOwnSites() {
        open("w-social")
        awaitNames(R.id.w_sites, listOf("Mastodon"))
        open(null)
        awaitNames(R.id.w_grid, listOf("All", "Social"))
        open("__all_webspace__")
        awaitNames(R.id.w_sites, ALL)
        open(null)
        open("w-social")
        awaitNames(R.id.w_sites, listOf("Mastodon"))
    }

    @Test
    fun aLayoutChangeShowsTheOtherFilledGridInPlace() {
        var before: ViewGroup? = null
        instrumentation.runOnMainSync { before = view.findViewById<View>(R.id.w_grid).parent as ViewGroup }
        WidgetPrefs(context, id).layout = WidgetLayout.list
        draw()
        awaitNames(R.id.w_grid_rows, listOf("All", "Social"))
        instrumentation.runOnMainSync {
            val rows = view.findViewById<View>(R.id.w_grid_rows)
            assertTrue("the host swapped the grids in place, so their parent's transition ran", rows.parent === before)
            assertTrue("that parent animates layout changes", before!!.layoutTransition != null)
            assertEquals(View.VISIBLE, rows.visibility)
            assertEquals(View.INVISIBLE, view.findViewById<View>(R.id.w_grid).visibility)
        }
    }

    @Test
    fun aFolderOpenedAgainAfterItsSitesChangeShowsTheNewSites() {
        open("w-social")
        awaitNames(R.id.w_sites, listOf("Mastodon"))
        open(null)
        val fixture = instrumentation.context.assets.open("home_widget_snapshot.json").bufferedReader().use { it.readText() }
        val changed = org.json.JSONObject(fixture).apply {
            val spaces = getJSONArray("webspaces")
            for (i in 0 until spaces.length()) {
                val space = spaces.getJSONObject(i)
                if (space.getString("id") == "w-social") space.put("sites", org.json.JSONArray(listOf(siteOf(fixture, "DuckDuckGo"))))
            }
        }
        HomeWidgetStore.write(context, changed.toString(), emptyMap())
        open("w-social")
        awaitNames(R.id.w_sites, listOf("DuckDuckGo"))
    }

    private fun siteOf(fixture: String, name: String): String {
        val sites = org.json.JSONObject(fixture).getJSONArray("sites")
        for (i in 0 until sites.length()) {
            val site = sites.getJSONObject(i)
            if (site.getString("name") == name) return site.getString("id")
        }
        error("no site named $name in the fixture")
    }

    private fun open(space: String?) {
        WidgetPrefs(context, id).opened = space
        draw()
    }

    private fun draw() = WebspaceWidget().draw(context, id, HomeWidgetStore.read(context))

    private fun awaitNames(list: Int, expected: List<String>) {
        val until = SystemClock.uptimeMillis() + WAIT_MS
        var shown: List<String>? = null
        while (SystemClock.uptimeMillis() < until) {
            instrumentation.waitForIdleSync()
            instrumentation.runOnMainSync { shown = namesIn(list) }
            if (shown == expected) return
            SystemClock.sleep(100)
        }
        assertEquals("the host shows these in ${context.resources.getResourceEntryName(list)}", expected, shown)
    }

    private fun namesIn(list: Int): List<String>? {
        val grid = view.findViewById<AbsListView>(list) ?: return null
        val adapter = grid.adapter ?: return null
        return (0 until adapter.count).map { position ->
            val item = adapter.getView(position, null, grid)
            describe(item) ?: "?"
        }
    }

    private fun describe(v: View): String? {
        v.findViewById<View>(R.id.i_root)?.contentDescription?.let { return it.toString() }
        if (v is ViewGroup) for (i in 0 until v.childCount) describe(v.getChildAt(i))?.let { return it }
        return v.contentDescription?.toString()
    }

    private fun px(dp: Int) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, dp.toFloat(), context.resources.displayMetrics).toInt()

    private fun shell(command: String): String =
        android.os.ParcelFileDescriptor.AutoCloseInputStream(instrumentation.uiAutomation.executeShellCommand(command))
            .bufferedReader().use { it.readText() }

    companion object {
        private const val HOST_ID = 4711
        private const val WIDTH_DP = 330
        private const val HEIGHT_DP = 420
        private const val WAIT_MS = 15_000L
        private val ALL = listOf("Mastodon", "DuckDuckGo", "Secret")
    }
}
