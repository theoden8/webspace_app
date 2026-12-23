package org.codeberg.theoden8.webspace.homewidget

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProviderInfo
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Looper
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.RadioButton
import android.widget.TextView
import androidx.test.core.app.ApplicationProvider
import java.io.File
import java.time.Duration
import org.codeberg.theoden8.webspace.R
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * The widget screens and providers run in Android's own framework code, on
 * the snapshot the Dart engine builds (HSW-008's fixture): each screen opens,
 * a pick is saved where the widget reads it, and a tap sends the link its
 * row names. What only a launcher decides (the cells a widget takes, how it
 * looks beside the icons) is the emulator tier's.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class WidgetScreensTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val manager = AppWidgetManager.getInstance(context)

    @Before
    fun writeSnapshot() {
        HomeWidgetStore.write(context, File("../../test/fixtures/home_widget_snapshot.json").readText(), emptyMap())
    }

    /** A widget of [kind] placed on the home screen, as a launcher binds one. */
    private fun place(layout: Int): Int {
        val info = AppWidgetProviderInfo().apply { provider = ComponentName(context, WebspaceWidget::class.java) }
        shadowOf(manager).addInstalledProvider(info)
        val id = shadowOf(manager).createWidget(WebspaceWidget::class.java, layout)
        shadowOf(manager).bindAppWidgetId(id, info.provider)
        return id
    }

    private fun shown(id: Int, face: WebspaceFace): View {
        val snapshot = HomeWidgetStore.read(context)
        val prefs = WidgetPrefs(context, id)
        return WebspaceWidget().face(context, id, snapshot, prefs, WidgetLook.of(context, prefs.style, snapshot), face)
            .apply(context, android.widget.FrameLayout(context))
    }

    private fun folderLabel(id: Int): String = shown(id, WebspaceFace.folder).findViewById<TextView>(R.id.w_label).text.toString()

    private fun widgetIntent(cls: Class<out Activity>, id: Int) =
        Intent(context, cls).putExtra(WidgetIntents.EXTRA_ID, id)

    private fun views(root: View): List<View> =
        if (root is ViewGroup) listOf(root) + (0 until root.childCount).flatMap { views(root.getChildAt(it)) } else listOf(root)

    private fun Activity.root(): View = window.decorView

    private fun Activity.textView(text: String): TextView =
        views(root()).filterIsInstance<TextView>().first { it.text.toString() == text }

    private fun Activity.started(): Intent = shadowOf(this).nextStartedActivity

    private fun searchFor(q: String): Activity {
        val activity = Robolectric.buildActivity(WidgetSearchActivity::class.java, widgetIntent(WidgetSearchActivity::class.java, 0)).setup().get()
        val field = views(activity.root()).filterIsInstance<EditText>().single()
        field.setText(q)
        field.onEditorAction(EditorInfo.IME_ACTION_GO)
        return activity
    }

    @Test
    fun theSearchScreenOpensWithTheKeyboardsField() {
        val activity = Robolectric.buildActivity(WidgetSearchActivity::class.java, widgetIntent(WidgetSearchActivity::class.java, 0)).setup().get()
        assertFalse(activity.isFinishing)
        assertTrue("the field has focus", views(activity.root()).filterIsInstance<EditText>().single().hasFocus())
        activity.textView(context.getString(R.string.home_widget_your_sites))
    }

    @Test
    fun enterOpensTheFirstMatchingSite() {
        val activity = searchFor("duck")
        assertEquals("webspace://site?id=s-ddg", activity.started().dataString)
        assertTrue(activity.isFinishing)
    }

    @Test
    fun enterHandsWhatNoSiteMatchesToTheAppToOpenOrSearch() {
        val activity = searchFor("example.org/x")
        assertEquals("webspace://search?q=example.org%2Fx", activity.started().dataString)
    }

    @Test
    fun theEnterKeyOfAHardwareKeyboardDoesTheSame() {
        val activity = Robolectric.buildActivity(WidgetSearchActivity::class.java, widgetIntent(WidgetSearchActivity::class.java, 0)).setup().get()
        val field = views(activity.root()).filterIsInstance<EditText>().single()
        field.setText("mast")
        field.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER))
        assertEquals("webspace://site?id=s-mastodon", activity.started().dataString)
    }

    @Test
    fun aWebspacePickedOnTheConfigureScreenIsTheOneTheTileShows() {
        val id = place(R.layout.widget_folder_tile)
        val intent = Intent(AppWidgetManager.ACTION_APPWIDGET_CONFIGURE)
            .setClass(context, WidgetConfigureActivity::class.java)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
        val activity = Robolectric.buildActivity(WidgetConfigureActivity::class.java, intent).setup().get()
        assertFalse("its own widget is not refused", activity.isFinishing)

        views(activity.root()).filterIsInstance<RadioButton>().first { it.text == "Social" }.performClick()
        assertEquals("w-social", WidgetPrefs(context, id).space)

        activity.textView(context.getString(R.string.home_widget_config_done)).performClick()
        assertEquals(Activity.RESULT_OK, shadowOf(activity).resultCode)
        assertEquals(id, shadowOf(activity).resultIntent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, -1))
        assertNotNull("Done redraws the widget it configured", shadowOf(manager).getViewFor(id))
        assertEquals("Social", folderLabel(id))
    }

    @Test
    fun aPickOnOneQuestionLeavesTheOthersAlone() {
        val id = place(R.layout.widget_search_bar)
        val intent = Intent(AppWidgetManager.ACTION_APPWIDGET_CONFIGURE)
            .setClass(context, WidgetConfigureActivity::class.java)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
        val activity = Robolectric.buildActivity(WidgetConfigureActivity::class.java, intent).setup().get()
        views(activity.root()).filterIsInstance<RadioButton>().first { it.text == "Mastodon" }.performClick()
        assertEquals("s-mastodon", WidgetPrefs(context, id).searchSite)
        assertEquals("the colours still follow the app", WidgetStyle.app, WidgetPrefs(context, id).style)
        views(activity.root()).filterIsInstance<RadioButton>().first { it.text == context.getString(R.string.home_widget_style_dark) }.performClick()
        assertEquals("s-mastodon", WidgetPrefs(context, id).searchSite)
        assertEquals(WidgetStyle.dark, WidgetPrefs(context, id).style)
    }

    @Test
    fun aWidgetIdThatIsNotOursIsRefused() {
        val intent = Intent(AppWidgetManager.ACTION_APPWIDGET_CONFIGURE)
            .setClass(context, WidgetConfigureActivity::class.java)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, 4242)
        val activity = Robolectric.buildActivity(WidgetConfigureActivity::class.java, intent).setup().get()
        assertTrue(activity.isFinishing)
        assertEquals(Activity.RESULT_CANCELED, shadowOf(activity).resultCode)
    }

    @Test
    fun theFolderPanelOpensItsWebspaceAndATapOpensTheSite() {
        val id = place(R.layout.widget_folder_tile)
        WidgetPrefs(context, id).space = "w-social"
        val activity = Robolectric.buildActivity(WidgetFolderActivity::class.java, widgetIntent(WidgetFolderActivity::class.java, id)).setup().get()
        val dims = (activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_DIM_BEHIND) != 0
        assertTrue("the home screen shows through, dimmed, not black", !dims || activity.window.attributes.dimAmount < 0.6f)
        val cells = views(activity.root()).filter { it.contentDescription != null && it.isClickable }
        assertTrue("Social holds Mastodon", cells.any { it.contentDescription == "Mastodon" })
        assertFalse("and not DuckDuckGo", cells.any { it.contentDescription == "DuckDuckGo" })
        cells.first { it.contentDescription == "Mastodon" }.performClick()
        assertEquals("webspace://site?id=s-mastodon", activity.started().dataString)
    }

    @Test
    fun theFolderPanelSearchesInPlace() {
        val id = place(R.layout.widget_folder_tile)
        WidgetPrefs(context, id).space = "w-social"
        val activity = Robolectric.buildActivity(WidgetFolderActivity::class.java, widgetIntent(WidgetFolderActivity::class.java, id)).setup().get()
        val field = views(activity.root()).filterIsInstance<EditText>().single()
        field.setText("duck")
        val texts = views(activity.root()).filterIsInstance<TextView>().map { it.text.toString() }
        assertTrue("a site outside the folder matches too", texts.any { it == "DuckDuckGo" })
        assertFalse("the folder's grid gives way to the results", views(activity.root()).any { it.contentDescription == "Mastodon" && it.isClickable })
        field.onEditorAction(EditorInfo.IME_ACTION_GO)
        assertEquals("webspace://site?id=s-ddg", activity.started().dataString)
        assertTrue(activity.isFinishing)

        val again = Robolectric.buildActivity(WidgetFolderActivity::class.java, widgetIntent(WidgetFolderActivity::class.java, id)).setup().get()
        val emptied = views(again.root()).filterIsInstance<EditText>().single()
        emptied.setText("x")
        emptied.setText("")
        assertTrue("an emptied field shows the folder again", views(again.root()).any { it.contentDescription == "Mastodon" && it.isClickable })
    }

    @Test
    fun aWebspacePickedInTheFolderPanelStaysOnTheTile() {
        val id = place(R.layout.widget_folder_tile)
        WidgetPrefs(context, id).space = "w-social"
        val activity = Robolectric.buildActivity(WidgetFolderActivity::class.java, widgetIntent(WidgetFolderActivity::class.java, id)).setup().get()
        views(activity.root()).filterIsInstance<TextView>().first { it.text.toString() == "All" && it.isClickable }.performClick()
        assertEquals("__all_webspace__", WidgetPrefs(context, id).space)
        assertEquals("All", folderLabel(id))
    }

    @Test
    fun aDeletedWebspaceFallsBackToAll() {
        val tile = place(R.layout.widget_folder_tile)
        WidgetPrefs(context, tile).space = "w-gone"
        WebspaceWidget.refreshAll(context)
        assertNotNull(shadowOf(manager).getViewFor(tile))
        assertEquals("All", folderLabel(tile))
    }

    @Test
    fun theWidgetIsAFolderABarOrABarOverFoldersBySize() {
        // Android's widget sizing table: a portrait cell is about 57dp wide
        // and 102dp tall, two rows about 220dp; a landscape row about 51dp.
        assertEquals(WebspaceFace.folder, WebspaceFace.of(widthDp = 57f, heightDp = 102f))
        assertEquals(WebspaceFace.folder, WebspaceFace.of(widthDp = 57f, heightDp = 220f))
        assertEquals(WebspaceFace.bar, WebspaceFace.of(widthDp = 276f, heightDp = 102f))
        assertEquals(WebspaceFace.bar, WebspaceFace.of(widthDp = 276f, heightDp = 51f))
        assertEquals(WebspaceFace.barAndFolders, WebspaceFace.of(widthDp = 276f, heightDp = 220f))
        assertEquals(WebspaceFace.barAndFolders, WebspaceFace.of(widthDp = 276f, heightDp = 338f))
        assertEquals("a size below every face is still drawn", WebspaceFace.folder, WebspaceFace.of(widthDp = 0f, heightDp = 0f))
    }

    private fun measured(view: View, widthPx: Int, heightSpec: Int): View {
        view.measure(View.MeasureSpec.makeMeasureSpec(widthPx, View.MeasureSpec.EXACTLY), heightSpec)
        view.layout(0, 0, view.measuredWidth, view.measuredHeight)
        return view
    }

    private fun folders(id: Int): HomeWidgetListService.Factory = grid(id, HomeWidgetListService.Shows.folders)

    private fun sites(id: Int): HomeWidgetListService.Factory = grid(id, HomeWidgetListService.Shows.sites)

    private fun grid(id: Int, shows: HomeWidgetListService.Shows): HomeWidgetListService.Factory {
        val snapshot = HomeWidgetStore.read(context)
        val prefs = WidgetPrefs(context, id)
        val count = if (shows == HomeWidgetListService.Shows.folders) snapshot.spaces.size else snapshot.sitesOf(WebspaceWidget.openedIn(snapshot, prefs)).size
        val form = WebspaceWidget.placement(context, id, shows, count, prefs.layout).form
        return HomeWidgetListService.Factory(context, id, shows = shows, form = form, space = prefs.opened).also { it.onDataSetChanged() }
    }

    private fun page(id: Int): Int {
        val snapshot = HomeWidgetStore.read(context)
        val prefs = WidgetPrefs(context, id)
        val face = WebspaceWidget().face(context, id, snapshot, prefs, WidgetLook.of(context, prefs.style, snapshot), WebspaceFace.barAndFolders)
        return if (face.layoutId in WebspaceWidget.Origin.entries.map { it.open }) 1 else 0
    }

    /** What the launcher was last sent for the widget, at its size. */
    private fun drawn(id: Int): View {
        val info = org.robolectric.shadows.ShadowAppWidgetManager::class.java.getDeclaredField("widgetInfos").apply { isAccessible = true }.get(shadowOf(manager))
            .let { (it as Map<*, *>)[id]!! }
        val views = info.javaClass.getDeclaredField("lastRemoteViews").apply { isAccessible = true }.get(info) as android.widget.RemoteViews
        val options = manager.getAppWidgetOptions(id)
        val size = android.util.SizeF(options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH).toFloat(), options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT).toFloat())
        val pick = android.widget.RemoteViews::class.java.getDeclaredMethod("getRemoteViewsToApply", Context::class.java, android.util.SizeF::class.java)
            .apply { isAccessible = true }
        return (pick.invoke(views, context, size) as android.widget.RemoteViews).apply(context, android.widget.FrameLayout(context))
    }

    private fun HomeWidgetListService.Factory.names(): List<String> = (0 until count).map {
        getViewAt(it)!!.apply(context, android.widget.FrameLayout(context)).contentDescription.toString()
    }

    @Test
    fun aFolderWhoseSitesFitOpensInTheWidget() {
        val id = place(R.layout.widget_search_folders)
        sized(id, widthDp = 276, heightDp = 338)
        val provider = WebspaceWidget()
        val tap = Intent(provider.folderTap(context, id)).apply { fillIn(Intent().putExtra(WidgetIntents.EXTRA_SPACE, "w-social"), 0) }
        val router = Robolectric.buildActivity(WidgetFolderActivity::class.java, tap).create().get()
        assertTrue("the tap opens no panel", router.isFinishing)
        assertEquals("w-social", WidgetPrefs(context, id).opened)
        assertEquals("the widget shows Social's sites in a card", 1, page(id))
        assertEquals(listOf("Mastodon"), sites(id).names())
        assertEquals("the folders keep their own grid, so no site's cell is drawn as a folder", listOf("All", "Social"), folders(id).names())

        provider.onReceive(context, Intent(context, WebspaceWidget::class.java).setAction(WebspaceWidget.ACTION_BACK)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id))
        assertEquals(null, WidgetPrefs(context, id).opened)
        assertNotNull("back first shrinks the card back into its column", drawn(id).findViewById(R.id.w_closing))
        assertNotNull("with Social's sites still on it", drawn(id).findViewById(R.id.w_card_box))
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(WebspaceWidget.CLOSE_MS))
        assertEquals("then the folders are drawn", null, drawn(id).findViewById(R.id.w_card_box))
        assertEquals("back turns to the folders", 0, page(id))

        WidgetPrefs(context, id).opened = "w-gone"
        assertEquals("a deleted webspace shows the folders", 0, page(id))
        assertEquals(emptyList<String>(), sites(id).names())
    }

    @Test
    fun aLayoutChangeSwapsTwoFilledGridsInPlaceUnderAnAnimatingParent() {
        val id = place(R.layout.widget_search_folders)
        sized(id, widthDp = 276, heightDp = 338)
        val prefs = WidgetPrefs(context, id)
        prefs.layout = WidgetLayout.grid
        fun face(): android.widget.RemoteViews {
            val snapshot = HomeWidgetStore.read(context)
            return WebspaceWidget().face(context, id, snapshot, prefs, WidgetLook.of(context, prefs.style, snapshot), WebspaceFace.barAndFolders)
        }
        val shown = face().apply(context, android.widget.FrameLayout(context))
        val icons = shown.findViewById<View>(R.id.w_grid)
        val rows = shown.findViewById<View>(R.id.w_grid_rows)
        assertEquals(View.VISIBLE, icons.visibility)
        assertEquals("the other form stays laid out, so its items are ready", View.INVISIBLE, rows.visibility)
        val parent = icons.parent as ViewGroup
        assertNotNull("the grids' parent animates a change of visibility", parent.layoutTransition)
        assertTrue("both forms share that parent", rows.parent === parent)

        prefs.layout = WidgetLayout.list
        face().reapply(context, shown)
        assertTrue("the host applies the change in place, where the transition runs", shown.findViewById<View>(R.id.w_grid_rows) === rows)
        assertEquals(View.VISIBLE, rows.visibility)
        assertEquals(View.INVISIBLE, icons.visibility)
    }

    @Test
    fun eachFoldersSitesHaveAListOfTheirOwn() {
        val id = place(R.layout.widget_search_folders)
        val all = HomeWidgetListService.adapter(context, id, HomeWidgetListService.Shows.sites, form = WidgetForm.icons, space = "w-all")
        val social = HomeWidgetListService.adapter(context, id, HomeWidgetListService.Shows.sites, form = WidgetForm.icons, space = "w-social")
        assertFalse("a launcher keeps a list by its intent, so two folders' lists differ", all.filterEquals(social))
        val service = Robolectric.setupService(HomeWidgetListService::class.java)
        val kept = service.onGetViewFactory(social).also { it.onDataSetChanged() }
        WidgetPrefs(context, id).opened = "w-all"
        kept.onDataSetChanged()
        assertEquals("a list kept for Social shows Social after All opens", listOf("Mastodon"), (0 until kept.count).map {
            kept.getViewAt(it)!!.apply(context, android.widget.FrameLayout(context)).contentDescription.toString()
        })
    }

    @Test
    fun theSearchScreenIsAPanelOverTheHomeScreen() {
        val activity = Robolectric.buildActivity(WidgetSearchActivity::class.java, widgetIntent(WidgetSearchActivity::class.java, 0)).setup().get()
        val attrs = activity.window.attributes
        assertTrue("the home screen shows through, dimmed", (attrs.flags and android.view.WindowManager.LayoutParams.FLAG_DIM_BEHIND) != 0 && attrs.dimAmount < 0.6f)
        val scrim = (activity.findViewById<ViewGroup>(android.R.id.content)).getChildAt(0)
        scrim.performClick()
        assertTrue("a tap outside the panel closes it", activity.isFinishing)
    }

    @Test
    fun theWebspaceWidgetsFoldersAreEveryWebspaceAndOpenTheirPanel() {
        val id = place(R.layout.widget_search_folders)
        assertEquals("a folder per webspace, in the app's order", listOf("All", "Social"), folders(id).names())

        val template = WebspaceWidget().folderTap(context, id)
        val tap = Intent(template).apply { fillIn(Intent().putExtra(WidgetIntents.EXTRA_SPACE, "__all_webspace__"), 0) }
        assertEquals("the template leaves the folder to the item", null, template.getStringExtra(WidgetIntents.EXTRA_SPACE))
        assertEquals("__all_webspace__", tap.getStringExtra(WidgetIntents.EXTRA_SPACE))

        val panel = Robolectric.buildActivity(WidgetFolderActivity::class.java, tap).setup().get()
        assertFalse("All's sites do not fit the smallest face, so it opens the panel", panel.isFinishing)
        val cells = views(panel.root()).filter { it.contentDescription != null && it.isClickable }
        assertTrue("the panel opens on All", cells.any { it.contentDescription == "Mastodon" })
        views(panel.root()).filterIsInstance<TextView>().first { it.text.toString() == "Social" && it.isClickable }.performClick()
        assertEquals("a pick in a search widget's panel is not kept as its webspace", null, WidgetPrefs(context, id).space)
    }

    @Test
    fun aFolderRowFitsTheSmallestSizeTheFoldersShowAt() {
        val id = place(R.layout.widget_search_folders)
        val snapshot = HomeWidgetStore.read(context)
        val prefs = WidgetPrefs(context, id)
        val min = WebspaceFace.barAndFolders
        val density = context.resources.displayMetrics.density
        val face = WebspaceWidget().face(context, id, snapshot, prefs, WidgetLook.of(context, prefs.style, snapshot), min)
            .apply(context, android.widget.FrameLayout(context))
        val w = (min.minWidthDp * density).toInt()
        measured(face, w, View.MeasureSpec.makeMeasureSpec((min.minHeightDp * density).toInt(), View.MeasureSpec.EXACTLY))
        val grid = face.findViewById<View>(R.id.w_grid)
        val item = measured(
            folders(id).getViewAt(0)!!.apply(context, android.widget.FrameLayout(context)),
            (56 * density).toInt(),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
        )
        assertTrue("one row of folders shows whole (${item.height} <= ${grid.height})", item.height <= grid.height)
    }

    @Test
    fun aFolderWhoseSitesDoNotFitOpensThePanel() {
        val id = place(R.layout.widget_search_folders)
        sized(id, widthDp = 110, heightDp = 160)
        assertEquals("a small folder fits", WebspaceWidget.FolderTap.inPlace, WebspaceWidget.tapFolder(context, id, "w-social"))
        WidgetPrefs(context, id).opened = null
        assertEquals("All's two sites do not fit one column", WebspaceWidget.FolderTap.panel, WebspaceWidget.tapFolder(context, id, "__all_webspace__"))
        assertEquals(null, WidgetPrefs(context, id).opened)
        val tap = Intent(WebspaceWidget().folderTap(context, id)).apply { fillIn(Intent().putExtra(WidgetIntents.EXTRA_SPACE, "__all_webspace__"), 0) }
        val panel = Robolectric.buildActivity(WidgetFolderActivity::class.java, tap).setup().get()
        assertFalse("the panel stays open", panel.isFinishing)
    }

    private fun sized(id: Int, widthDp: Int, heightDp: Int) {
        manager.updateAppWidgetOptions(id, android.os.Bundle().apply {
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, widthDp)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, widthDp)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, heightDp)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, heightDp)
        })
    }

    @Test
    fun anOpenFolderGrowsFromItsOwnColumn() {
        val of = WebspaceWidget.Origin::of
        assertEquals(listOf(WebspaceWidget.Origin.start, WebspaceWidget.Origin.middle, WebspaceWidget.Origin.end), (0..2).map { of(it, 3) })
        assertEquals(WebspaceWidget.Origin.end, of(5, 6))
        assertEquals("one column grows from the middle", WebspaceWidget.Origin.middle, of(0, 1))
        assertEquals("a folder no longer listed grows from the middle", WebspaceWidget.Origin.middle, of(-1, 4))
    }

    @Test
    fun theLayoutButtonGoesThroughAutomaticGridAndList() {
        val id = place(R.layout.widget_search_folders)
        assertEquals(WidgetLayout.auto, WidgetPrefs(context, id).layout)
        val seen = (1..3).map {
            WebspaceWidget().onReceive(context, Intent(context, WebspaceWidget::class.java).setAction(WebspaceWidget.ACTION_LAYOUT)
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id))
            WidgetPrefs(context, id).layout
        }
        assertEquals(listOf(WidgetLayout.grid, WidgetLayout.list, WidgetLayout.auto), seen)

        WidgetPrefs(context, id).layout = WidgetLayout.list
        assertEquals("List draws rows", R.layout.widget_item_row, folders(id).getViewAt(0)!!.layoutId)
        WidgetPrefs(context, id).layout = WidgetLayout.grid
        assertEquals("Grid draws icons", R.layout.widget_item_folder, folders(id).getViewAt(0)!!.layoutId)
    }

    @Test
    fun theLayoutsPlaceItemsAsTheAppsLibraryDoes() {
        val room = WidgetRoom.of(widthDp = 320, heightDp = 160)
        assertEquals(WidgetPlacement(WidgetForm.rows, 1), WidgetLayout.list.place(count = 9, room = room))
        assertEquals(WidgetPlacement(WidgetForm.icons, room.gridColumns), WidgetLayout.grid.place(count = 2, room = room))
        assertEquals("a few fit in one column of rows", WidgetPlacement(WidgetForm.rows, 1), WidgetLayout.auto.place(count = 3, room = room))
        assertEquals("more take a second column of rows", WidgetPlacement(WidgetForm.rows, 2), WidgetLayout.auto.place(count = 5, room = room))
        assertEquals("past the rows' room they are icons", WidgetForm.icons, WidgetLayout.auto.place(count = 8, room = room).form)
        assertEquals("too many to show scroll in the most columns", room.mostColumns, WidgetLayout.auto.place(count = 99, room = room).columns)
    }

    @Test
    fun everyFaceDrawsOnTheSnapshot() {
        val id = place(R.layout.widget_search_bar)
        WebspaceWidget.refresh(context, id)
        assertNotNull("the widget drew", shadowOf(manager).getViewFor(id))
        for (face in WebspaceFace.entries) assertNotNull("$face drew", shown(id, face))
    }
}
