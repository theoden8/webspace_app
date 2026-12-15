package org.codeberg.theoden8.webspace.homewidget

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProviderInfo
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.RadioButton
import android.widget.TextView
import androidx.test.core.app.ApplicationProvider
import java.io.File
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
    private fun place(kind: WidgetKind, layout: Int): Int {
        val info = AppWidgetProviderInfo().apply { provider = ComponentName(context, kind.provider()) }
        shadowOf(manager).addInstalledProvider(info)
        val id = shadowOf(manager).createWidget(kind.provider(), layout)
        shadowOf(manager).bindAppWidgetId(id, info.provider)
        return id
    }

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
        val id = place(WidgetKind.folderTile, R.layout.widget_folder_tile)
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
        val drawn = shadowOf(manager).getViewFor(id)
        assertNotNull("Done redraws the widget it configured", drawn)
        val label = drawn.findViewById<TextView>(R.id.w_label)
        assertEquals("Social", label.text.toString())
    }

    @Test
    fun aPickOnOneQuestionLeavesTheOthersAlone() {
        val id = place(WidgetKind.search, R.layout.widget_search_bar)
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
        val id = place(WidgetKind.folderTile, R.layout.widget_folder_tile)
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
        val id = place(WidgetKind.folderTile, R.layout.widget_folder_tile)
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
    fun aTapOnAWebspaceInTheLibraryOpensItInPlace() {
        val id = place(WidgetKind.library, R.layout.widget_collection)
        val provider = LibraryWidget()
        // What the launcher sends: the widget's template, filled in by the item.
        val tap = provider.openTemplate(context, id)
        tap.fillIn(Intent().putExtra(HomeWidgetProvider.EXTRA_VALUE, "w-social"), 0)
        provider.onReceive(context, tap)
        assertEquals("w-social", WidgetPrefs(context, id).opened)
        assertEquals("Social", shadowOf(manager).getViewFor(id).findViewById<TextView>(R.id.w_title).text.toString())
    }

    @Test
    fun aWebspacePickedInTheFolderPanelStaysOnTheTile() {
        val id = place(WidgetKind.folderTile, R.layout.widget_folder_tile)
        WidgetPrefs(context, id).space = "w-social"
        val activity = Robolectric.buildActivity(WidgetFolderActivity::class.java, widgetIntent(WidgetFolderActivity::class.java, id)).setup().get()
        views(activity.root()).filterIsInstance<TextView>().first { it.text.toString() == "All" && it.isClickable }.performClick()
        assertEquals("__all_webspace__", WidgetPrefs(context, id).space)
        assertEquals("All", shadowOf(manager).getViewFor(id).findViewById<TextView>(R.id.w_label).text.toString())
    }

    @Test
    fun aDeletedWebspaceFallsBackToAllEverywhere() {
        val tile = place(WidgetKind.folderTile, R.layout.widget_folder_tile)
        val library = place(WidgetKind.library, R.layout.widget_collection)
        WidgetPrefs(context, tile).space = "w-gone"
        WidgetPrefs(context, library).opened = "w-gone"
        HomeWidgetProvider.refreshAll(context)
        assertEquals("All", shadowOf(manager).getViewFor(tile).findViewById<TextView>(R.id.w_label).text.toString())
        assertEquals(
            "the library shows its list",
            context.getString(R.string.home_widget_library_title),
            shadowOf(manager).getViewFor(library).findViewById<TextView>(R.id.w_title).text.toString(),
        )
    }

    @Test
    fun theSearchWidgetIsAButtonABarOrABarOverFoldersBySize() {
        // Android's widget sizing table: a portrait cell is about 57dp wide
        // and 102dp tall, two rows about 220dp; a landscape row about 51dp.
        assertEquals(SearchFace.button, SearchFace.of(widthDp = 57f, heightDp = 102f))
        assertEquals(SearchFace.button, SearchFace.of(widthDp = 57f, heightDp = 220f))
        assertEquals(SearchFace.bar, SearchFace.of(widthDp = 276f, heightDp = 102f))
        assertEquals(SearchFace.bar, SearchFace.of(widthDp = 276f, heightDp = 51f))
        assertEquals(SearchFace.barAndFolders, SearchFace.of(widthDp = 276f, heightDp = 220f))
        assertEquals("a size below every face is still drawn", SearchFace.button, SearchFace.of(widthDp = 0f, heightDp = 0f))
    }

    /** The search widget's two-row face, as a launcher inflates it into
     * [widthDp] x [heightDp]. */
    private fun foldersFace(id: Int, widthDp: Int, heightDp: Int): ViewGroup {
        val prefs = WidgetPrefs(context, id)
        val snapshot = HomeWidgetStore.read(context)
        val remote = SearchWidget().face(
            context, id, snapshot, prefs, WidgetLook.of(context, prefs.style, snapshot), SearchFace.barAndFolders,
            folders = SearchFace.folders(widthDp.toFloat()),
        )
        val host = android.widget.FrameLayout(context)
        val view = remote.apply(context, host)
        val density = context.resources.displayMetrics.density
        val w = (widthDp * density).toInt()
        val h = (heightDp * density).toInt()
        view.measure(View.MeasureSpec.makeMeasureSpec(w, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(h, View.MeasureSpec.EXACTLY))
        view.layout(0, 0, w, h)
        return view as ViewGroup
    }

    @Test
    fun theSearchWidgetsFoldersAreTheWebspacesAndOpenTheirPanel() {
        val id = place(WidgetKind.search, R.layout.widget_search_folders)
        val face = foldersFace(id, widthDp = 276, heightDp = 220)
        val folders = views(face).filter { it.contentDescription != null && it.visibility == View.VISIBLE }.map { it.contentDescription.toString() }
        assertEquals("a folder per webspace, in the app's order", listOf("All", "Social"), folders)
        val social = views(face).first { it.contentDescription == "Social" }
        social.performClick()
        val opened = shadowOf(context as android.app.Application).nextStartedActivity
        assertEquals(WidgetFolderActivity::class.java.name, opened.component?.className)
        assertEquals("w-social", opened.getStringExtra(WidgetIntents.EXTRA_SPACE))

        val panel = Robolectric.buildActivity(WidgetFolderActivity::class.java, opened).setup().get()
        val cells = views(panel.root()).filter { it.contentDescription != null && it.isClickable }
        assertTrue("the panel opens on Social", cells.any { it.contentDescription == "Mastodon" })
        views(panel.root()).filterIsInstance<TextView>().first { it.text.toString() == "All" && it.isClickable }.performClick()
        assertEquals("a pick in a search widget's panel is not kept as its webspace", null, WidgetPrefs(context, id).space)
    }

    @Test
    fun theFoldersRowFitsTheSmallestSizeItIsShownAt() {
        val id = place(WidgetKind.search, R.layout.widget_search_folders)
        val min = SearchFace.barAndFolders
        val face = foldersFace(id, widthDp = min.minWidthDp.toInt(), heightDp = min.minHeightDp.toInt())
        val labels = listOf(R.id.w_label0, R.id.w_label1).map { face.findViewById<TextView>(it) }
        for (label in labels) {
            var bottom = label.bottom
            var p = label.parent
            while (p is View && p !== face) { bottom += p.top; p = p.parent }
            assertTrue("${label.text} ends inside the widget (${bottom} <= ${face.height})", bottom <= face.height)
            assertTrue("${label.text} is drawn whole (${label.height} >= ${label.textSize})", label.height >= label.textSize)
        }
    }

    @Test
    fun aNarrowSearchWidgetShowsTheFoldersItHoldsWhole() {
        assertEquals(2, SearchFace.folders(130f))
        assertEquals(4, SearchFace.folders(240f))
        assertEquals(SearchFace.MAX_FOLDERS, SearchFace.folders(400f))
        val id = place(WidgetKind.search, R.layout.widget_search_folders)
        val face = foldersFace(id, widthDp = 130, heightDp = 220)
        assertEquals(View.GONE, face.findViewById<View>(R.id.w_cell2).visibility)
        val icons = listOf(R.id.w_icon0, R.id.w_icon1).map { face.findViewById<View>(it) }
        val density = context.resources.displayMetrics.density
        assertTrue("each folder keeps its icon's size", icons.all { it.width >= (40 * density).toInt() })
    }

    private fun sized(id: Int, widthDp: Int) {
        manager.updateAppWidgetOptions(id, android.os.Bundle().apply {
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, widthDp)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, widthDp)
        })
    }

    @Test
    fun theLibraryOffersRowsOnlyWhereTheGridWouldWrapItsFolders() {
        assertTrue("one folder", LibraryWidget.rowsOffered(folders = 1, columns = 4))
        assertFalse("two folders in one grid row", LibraryWidget.rowsOffered(folders = 2, columns = 4))
        assertTrue("five folders over two grid rows", LibraryWidget.rowsOffered(folders = 5, columns = 4))

        val id = place(WidgetKind.library, R.layout.widget_collection)
        WidgetPrefs(context, id).layout = WidgetLayout.rows
        val snapshot = HomeWidgetStore.read(context)
        sized(id, widthDp = 300)
        HomeWidgetProvider.refresh(context, id)
        assertEquals("the fixture's two folders fit one grid row", WidgetLayout.grid, LibraryWidget.layoutOf(context, id, snapshot, WidgetPrefs(context, id)))
        assertEquals(View.GONE, shadowOf(manager).getViewFor(id).findViewById<View>(R.id.w_layout).visibility)
        sized(id, widthDp = 100)
        HomeWidgetProvider.refresh(context, id)
        assertEquals("one column wraps them", WidgetLayout.rows, LibraryWidget.layoutOf(context, id, snapshot, WidgetPrefs(context, id)))
        assertEquals(View.VISIBLE, shadowOf(manager).getViewFor(id).findViewById<View>(R.id.w_layout).visibility)

        WidgetPrefs(context, id).opened = "w-social"
        sized(id, widthDp = 300)
        assertEquals("inside a folder the pick stands", WidgetLayout.rows, LibraryWidget.layoutOf(context, id, snapshot, WidgetPrefs(context, id)))
    }

    @Test
    fun everyKindDrawsOnTheSnapshot() {
        val layouts = mapOf(
            WidgetKind.search to R.layout.widget_search_bar,
            WidgetKind.library to R.layout.widget_collection,
            WidgetKind.folderTile to R.layout.widget_folder_tile,
        )
        for (kind in WidgetKind.entries) {
            val id = place(kind, layouts.getValue(kind))
            HomeWidgetProvider.refresh(context, id)
            assertNotNull("$kind drew", shadowOf(manager).getViewFor(id))
        }
    }
}
