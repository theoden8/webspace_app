package org.codeberg.theoden8.webspace.homewidget

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProviderInfo
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Looper
import android.util.SizeF
import android.view.View
import android.widget.FrameLayout
import android.widget.GridView
import android.widget.RemoteViews
import androidx.test.core.app.ApplicationProvider
import java.io.File
import java.time.Duration
import kotlin.random.Random
import org.codeberg.theoden8.webspace.R
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAppWidgetManager

/**
 * The actions of formal/home_widgets.tla run against the search widget's own
 * code in seeded orders: the app publishing and drawing later, taps sent and
 * handled later, a resize told later, each grid filled when the launcher
 * gets to it, the widget removed with broadcasts still on their way. Where
 * nothing is in flight the widget shows what it holds (Inv_Settled), and a
 * removed widget keeps no choices (Inv_NoOrphan).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class WidgetScheduleTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val manager = AppWidgetManager.getInstance(context)
    private val fixture = File("../../test/fixtures/home_widget_snapshot.json").readText()

    private enum class Face(val size: SizeF) { small(SizeF(110f, 200f)), large(SizeF(380f, 338f)) }

    private sealed interface Action {
        data class Publish(val withSocial: Boolean) : Action
        data object Refresh : Action
        data class Tap(val intent: Intent, val label: String) : Action
        data class Resize(val face: Face) : Action
        data class Receive(val index: Int) : Action
        data class Fill(val grid: HomeWidgetListService.Shows) : Action
        data object Remove : Action
        data object Settle : Action
    }

    private inner class World(val id: Int) {
        var live = true
        var refresh = false
        var face = Face.large
        val inbox = mutableListOf<Intent>()
        val asked = mutableSetOf<HomeWidgetListService.Shows>()
        var drawn: RemoteViews? = null
        val log = mutableListOf<String>()

        fun enabled(): List<Action> = buildList {
            add(Action.Publish(withSocial = HomeWidgetStore.read(context).space("w-social") == null))
            if (refresh) add(Action.Refresh)
            if (live) {
                val prefs = WidgetPrefs(context, id)
                val shown = WebspaceWidget.openedIn(HomeWidgetStore.read(context), prefs)
                if (shown == null) {
                    for (s in HomeWidgetStore.read(context).spaces) add(Action.Tap(open(s.id), "open ${s.id}"))
                }
                if (shown != null) add(Action.Tap(action(WebspaceWidget.ACTION_BACK), "back"))
                add(Action.Tap(action(WebspaceWidget.ACTION_LAYOUT), "layout"))
                add(Action.Resize(Face.entries.first { it != face }))
                add(Action.Remove)
            }
            inbox.indices.forEach { add(Action.Receive(it)) }
            asked.forEach { add(Action.Fill(it)) }
            if (pending()) add(Action.Settle)
        }

        fun run(a: Action) {
            log += a.toString().take(80)
            when (a) {
                is Action.Publish -> {
                    publish(withSocial = a.withSocial)
                    refresh = true
                }
                Action.Refresh -> {
                    refresh = false
                    WebspaceWidget.refreshAll(context)
                }
                is Action.Tap -> inbox += a.intent
                is Action.Resize -> {
                    face = a.face
                    val options = sized(a.face)
                    manager.updateAppWidgetOptions(id, options)
                    inbox += Intent(AppWidgetManager.ACTION_APPWIDGET_OPTIONS_CHANGED)
                        .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                        .putExtra(AppWidgetManager.EXTRA_APPWIDGET_OPTIONS, options)
                }
                is Action.Receive -> {
                    val m = inbox.removeAt(a.index)
                    if (m.component?.className == WidgetFolderActivity::class.java.name) {
                        WebspaceWidget.tapFolder(context, id, m.getStringExtra(WidgetIntents.EXTRA_SPACE)!!)
                    } else {
                        WebspaceWidget().onReceive(context, m)
                    }
                }
                is Action.Fill -> asked -= a.grid
                Action.Settle -> shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(WebspaceWidget.CLOSE_MS))
                Action.Remove -> {
                    live = false
                    widgetInfos().remove(id)
                    WebspaceWidget().onDeleted(context, intArrayOf(id))
                }
            }
            if (live) {
                val now = lastRemoteViews()
                if (now !== drawn) {
                    drawn = now
                    asked += HomeWidgetListService.Shows.entries
                }
            }
        }

        private fun open(space: String): Intent =
            Intent(WebspaceWidget().folderTap(context, id)).apply { fillIn(Intent().putExtra(WidgetIntents.EXTRA_SPACE, space), 0) }

        private fun action(name: String): Intent =
            Intent(context, WebspaceWidget::class.java).setAction(name).putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)

        private fun lastRemoteViews(): RemoteViews? {
            val info = widgetInfos()[id] ?: return null
            return info.javaClass.getDeclaredField("lastRemoteViews").apply { isAccessible = true }.get(info) as RemoteViews?
        }

        /** A closing card the widget has drawn, its folders still to come. */
        fun pending() = shadowOf(Looper.getMainLooper()).nextScheduledTaskTime != Duration.ZERO

        fun quiet() = !refresh && inbox.isEmpty() && asked.isEmpty() && !pending()

        fun drain() {
            while (!quiet()) {
                when {
                    inbox.isNotEmpty() -> run(Action.Receive(0))
                    refresh -> run(Action.Refresh)
                    pending() -> run(Action.Settle)
                    else -> run(Action.Fill(asked.first()))
                }
            }
        }

        fun check() {
            val where = log.joinToString(" | ")
            if (!live) {
                val left = context.getSharedPreferences("home_widgets", Context.MODE_PRIVATE).all.keys.filter { it.startsWith("$id.") }
                assertEquals("Inv_NoOrphan after: $where", emptyList<String>(), left)
            }
            if (!live || !quiet()) return
            val snapshot = HomeWidgetStore.read(context)
            val prefs = WidgetPrefs(context, id)
            val shown = shownAt(drawn!!, face.size)
            val folders = filled(HomeWidgetListService.Shows.folders)
            assertEquals("Inv_Settled, folders, after: $where", snapshot.spaces.map { it.name }, names(folders))
            val place = WebspaceWidget.placement(context, id, HomeWidgetListService.Shows.folders, snapshot.spaces.size, prefs.layout)
            val visible = shown.findViewById<GridView>(WebspaceWidget.gridOf(HomeWidgetListService.Shows.folders, place.form))
            assertEquals("Inv_Settled, columns, after: $where", place.columns, requestedColumns(visible))
            assertTrue("Inv_Settled, form, after: $where", WidgetForm.entries.all { form ->
                shown.findViewById<View>(WebspaceWidget.gridOf(HomeWidgetListService.Shows.folders, form)).visibility ==
                    (if (form == place.form) View.VISIBLE else View.INVISIBLE)
            })
            assertTrue("Inv_Settled, items, after: $where", (0 until folders.count).all { folders.getViewAt(it)!!.layoutId == layoutOf(place.form) })
            run {
                val opened = WebspaceWidget.openedIn(snapshot, prefs)
                assertEquals("Inv_Settled, page, after: $where", if (opened == null) 0 else 1, openPage(shown))
                assertEquals("Inv_Settled, sites, after: $where", snapshot.sitesOf(opened).takeIf { opened != null }.orEmpty().map { it.name },
                    names(filled(HomeWidgetListService.Shows.sites)))
            }
        }
    }

    @Before
    fun writeSnapshot() {
        HomeWidgetStore.write(context, fixture, emptyMap())
    }

    private fun publish(withSocial: Boolean) {
        val json = JSONObject(fixture)
        if (!withSocial) {
            val all = json.getJSONArray("webspaces")
            for (i in all.length() - 1 downTo 0) if (all.getJSONObject(i).getString("id") == "w-social") all.remove(i)
        }
        HomeWidgetStore.write(context, json.toString(), emptyMap())
    }

    private fun place(): Int {
        val info = AppWidgetProviderInfo().apply { provider = ComponentName(context, WebspaceWidget::class.java) }
        shadowOf(manager).addInstalledProvider(info)
        val id = shadowOf(manager).createWidget(WebspaceWidget::class.java, R.layout.widget_search_folders)
        shadowOf(manager).bindAppWidgetId(id, info.provider)
        manager.updateAppWidgetOptions(id, sized(Face.large))
        return id
    }

    private fun sized(face: Face) = Bundle().apply {
        putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, face.size.width.toInt())
        putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, face.size.width.toInt())
        putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, face.size.height.toInt())
        putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, face.size.height.toInt())
    }

    @Suppress("UNCHECKED_CAST")
    private fun widgetInfos(): MutableMap<Int, Any> =
        ShadowAppWidgetManager::class.java.getDeclaredField("widgetInfos").apply { isAccessible = true }
            .get(shadowOf(manager)) as MutableMap<Int, Any>

    private fun shownAt(views: RemoteViews, size: SizeF): View {
        val pick = RemoteViews::class.java.getDeclaredMethod("getRemoteViewsToApply", Context::class.java, SizeF::class.java)
            .apply { isAccessible = true }
        return (pick.invoke(views, context, size) as RemoteViews).apply(context, FrameLayout(context))
    }

    private fun openPage(face: View): Int = if (face.findViewById<View>(R.id.w_card_box) != null) 1 else 0

    private fun requestedColumns(grid: GridView): Int =
        GridView::class.java.getDeclaredField("mRequestedNumColumns").apply { isAccessible = true }.getInt(grid)

    private fun filled(shows: HomeWidgetListService.Shows): HomeWidgetListService.Factory {
        val snapshot = HomeWidgetStore.read(context)
        val prefs = WidgetPrefs(context, worldId)
        val count = if (shows == HomeWidgetListService.Shows.folders) snapshot.spaces.size else snapshot.sitesOf(WebspaceWidget.openedIn(snapshot, prefs)).size
        val form = WebspaceWidget.placement(context, worldId, shows, count, prefs.layout).form
        return HomeWidgetListService.Factory(context, worldId, shows = shows, form = form, space = prefs.opened).also { it.onDataSetChanged() }
    }

    private fun names(f: HomeWidgetListService.Factory): List<String> = (0 until f.count).map {
        f.getViewAt(it)!!.apply(context, FrameLayout(context)).contentDescription.toString()
    }

    private fun layoutOf(form: WidgetForm) = when (form) {
        WidgetForm.icons -> R.layout.widget_item_folder
        WidgetForm.rows -> R.layout.widget_item_row
    }

    private var worldId = 0

    private fun world(): World {
        worldId = place()
        return World(worldId).also { it.run(Action.Refresh) }
    }

    @Test
    fun aTapThatArrivesAfterTheWidgetIsRemovedKeepsNothing() {
        val w = world()
        w.run(Action.Tap(Intent(context, WebspaceWidget::class.java).setAction(WebspaceWidget.ACTION_LAYOUT)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, w.id), "layout"))
        w.run(Action.Remove)
        w.run(Action.Receive(0))
        w.check()
    }

    @Test
    fun anOpenWebspaceDeletedWhileTheGridsFillFallsBackToTheFolders() {
        val w = world()
        w.drain()
        w.enabled().filterIsInstance<Action.Tap>().first { it.label == "open w-social" }.let(w::run)
        w.run(Action.Receive(0))
        w.run(Action.Publish(withSocial = false))
        w.run(Action.Fill(HomeWidgetListService.Shows.sites))
        w.drain()
        w.check()
    }

    @Test
    fun aResizeLaysTheGridOutForItsNewSize() {
        val w = world()
        w.run(Action.Tap(Intent(context, WebspaceWidget::class.java).setAction(WebspaceWidget.ACTION_LAYOUT)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, w.id), "layout"))
        w.drain()
        assertEquals(WidgetLayout.grid, WidgetPrefs(context, w.id).layout)
        w.run(Action.Resize(Face.small))
        w.drain()
        w.check()
    }

    @Test
    fun everySeededOrderSettlesToWhatTheWidgetHolds() {
        val seeds = System.getenv("WIDGET_SEEDS")?.toIntOrNull() ?: 150
        for (seed in 0 until seeds) {
            HomeWidgetStore.write(context, fixture, emptyMap())
            val w = world()
            val random = Random(seed)
            repeat(14) {
                val choices = w.enabled()
                w.run(choices[random.nextInt(choices.size)])
                w.check()
            }
            w.drain()
            w.check()
        }
    }
}
