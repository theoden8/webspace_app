package org.codeberg.theoden8.webspace.homewidget

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews
import org.codeberg.theoden8.webspace.R

/**
 * A home screen widget (HSW-002). Each kind draws itself from the app's last
 * snapshot and its own choices; [refreshAll] redraws every widget of every
 * kind, after the app sends a new snapshot.
 */
abstract class HomeWidgetProvider : AppWidgetProvider() {
    abstract val kind: WidgetKind

    abstract fun render(context: Context, id: Int, snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs, look: WidgetLook): RemoteViews

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val snapshot = HomeWidgetStore.read(context)
        for (id in ids) draw(context, manager, id, snapshot)
    }

    override fun onDeleted(context: Context, ids: IntArray) {
        for (id in ids) WidgetPrefs(context, id).forget()
    }

    fun draw(context: Context, manager: AppWidgetManager, id: Int, snapshot: HomeWidgetSnapshot) {
        if (!isPlaced(context, id)) return
        val prefs = WidgetPrefs(context, id)
        val look = WidgetLook.of(context, prefs.style, snapshot)
        manager.notifyAppWidgetViewDataChanged(id, R.id.w_grid)
        for (o in SearchWidget.Origin.entries) manager.notifyAppWidgetViewDataChanged(id, o.sites)
        manager.updateAppWidget(id, render(context, id, snapshot, prefs, look))
    }

    protected fun code(id: Int, purpose: Int) = id * 16 + purpose

    companion object {
        fun refreshAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val snapshot = HomeWidgetStore.read(context)
            for (kind in WidgetKind.entries) {
                val provider = kind.provider().getDeclaredConstructor().newInstance()
                for (id in manager.getAppWidgetIds(ComponentName(context, kind.provider()))) {
                    provider.draw(context, manager, id, snapshot)
                }
            }
        }

        fun isPlaced(context: Context, id: Int): Boolean =
            AppWidgetManager.getInstance(context).getAppWidgetInfo(id) != null

        fun refresh(context: Context, id: Int) {
            val manager = AppWidgetManager.getInstance(context)
            val kind = WidgetKind.of(manager.getAppWidgetInfo(id)?.provider) ?: return
            kind.provider().getDeclaredConstructor().newInstance()
                .draw(context, manager, id, HomeWidgetStore.read(context))
        }
    }
}

/** What a search widget shows at a size: the button in one cell, the bar
 * across a row, the bar over the folders from two portrait rows up, a folder
 * opening in place from three. */
enum class SearchFace(val minWidthDp: Float, val minHeightDp: Float) {
    button(1f, 1f),
    bar(110f, 1f),
    barAndFolders(110f, 160f),
    barAndFoldersInPlace(110f, 280f);

    companion object {
        /** The largest face that fits [widthDp] x [heightDp], as a launcher
         * picks from a size map (Android 12 and later). */
        fun of(widthDp: Float, heightDp: Float): SearchFace =
            entries.lastOrNull { widthDp >= it.minWidthDp && heightDp >= it.minHeightDp } ?: button
    }
}

/**
 * The search widget (HSW-002): one widget the user resizes between a button
 * (1x1), a bar (a row) and a bar over every webspace's folder, scrolling
 * past what its height holds (two rows and up), each a
 * [SearchFace]. Android 12 and later pick the face from a size map as the
 * widget is resized; earlier, the size the launcher reports picks it.
 */
class SearchWidget : HomeWidgetProvider() {
    override val kind = WidgetKind.search

    override fun render(context: Context, id: Int, snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs, look: WidgetLook): RemoteViews {
        fun face(f: SearchFace) = face(context, id, snapshot, prefs, look, f)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return RemoteViews(SearchFace.entries.associate { SizeF(it.minWidthDp, it.minHeightDp) to face(it) })
        }
        val options = AppWidgetManager.getInstance(context).getAppWidgetOptions(id)
        return face(SearchFace.of(
            widthDp = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH).toFloat(),
            heightDp = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT).toFloat(),
        ))
    }

    internal fun face(context: Context, id: Int, snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs, look: WidgetLook, face: SearchFace) =
        when (face) {
            SearchFace.button -> button(context, id, look)
            SearchFace.bar -> bar(context, id, snapshot, prefs, look)
            SearchFace.barAndFolders -> barAndFolders(context, id, snapshot, prefs, look, inPlace = false)
            SearchFace.barAndFoldersInPlace -> barAndFolders(context, id, snapshot, prefs, look, inPlace = true)
        }

    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        if (intent.action in listOf(ACTION_OPEN, ACTION_BACK, ACTION_LAYOUT) && !isPlaced(context, id)) return
        val prefs = WidgetPrefs(context, id)
        when (intent.action) {
            ACTION_OPEN -> {
                val snapshot = HomeWidgetStore.read(context)
                val space = intent.getStringExtra(WidgetIntents.EXTRA_SPACE)
                val columns = placement(context, id, HomeWidgetListService.Shows.folders, snapshot.spaces.size, prefs.layout).columns
                prefs.from = Origin.of(index = snapshot.spaces.indexOfFirst { it.id == space }, columns = columns).name
                prefs.opened = space
            }
            ACTION_BACK -> prefs.opened = null
            ACTION_LAYOUT -> prefs.layout = prefs.layout.next
            else -> return super.onReceive(context, intent)
        }
        draw(context, AppWidgetManager.getInstance(context), id, HomeWidgetStore.read(context))
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        draw(context, manager, id, HomeWidgetStore.read(context))
    }

    private fun button(context: Context, id: Int, look: WidgetLook) =
        RemoteViews(context.packageName, R.layout.widget_search_icon).also { v ->
            look.tint(v, R.id.w_badge_bg) { it.accent }
            look.tint(v, R.id.w_badge) { it.onAccent }
            v.setOnClickPendingIntent(R.id.w_root, WidgetIntents.activity(context, code(id, 0), WidgetIntents.searchScreen(context, id)))
        }

    private fun bar(context: Context, id: Int, snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs, look: WidgetLook) =
        RemoteViews(context.packageName, R.layout.widget_search_bar).also { v ->
            look.tint(v, R.id.w_bg) { it.surface }
            look.text(v, R.id.w_hint) { it.subtext }
            look.tint(v, R.id.w_paste) { it.subtext }
            look.tint(v, R.id.w_chip_bg) { SiteArt.blend(it.field, it.accent, 0.25f) }
            look.text(v, R.id.w_chip_name) { it.text }
            val search = snapshot.searchOf(prefs.searchSite)
            val site = search?.let { snapshot.site(it.siteId) }
            if (site == null) {
                v.setViewVisibility(R.id.w_chip, View.GONE)
            } else {
                v.setViewVisibility(R.id.w_chip, View.VISIBLE)
                v.setTextViewText(R.id.w_chip_name, site.name)
                v.setImageViewBitmap(R.id.w_chip_dot, SiteArt.dot(context, site, 60))
            }
            v.setOnClickPendingIntent(R.id.w_root, WidgetIntents.activity(context, code(id, 0), WidgetIntents.searchScreen(context, id)))
            v.setOnClickPendingIntent(R.id.w_paste, WidgetIntents.activity(context, code(id, 1), WidgetIntents.searchScreen(context, id, paste = true)))
        }

    private fun barAndFolders(context: Context, id: Int, snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs, look: WidgetLook, inPlace: Boolean) =
        RemoteViews(context.packageName, R.layout.widget_search_folders).also { v ->
            look.tint(v, R.id.w_bg) { it.surface }
            look.tint(v, R.id.w_field_bg) { it.field }
            look.text(v, R.id.w_hint) { it.subtext }
            look.tint(v, R.id.w_search) { it.subtext }
            val search = snapshot.searchOf(prefs.searchSite)?.let { snapshot.site(it.siteId) }
            if (search != null) {
                v.setTextViewText(R.id.w_hint, context.getString(R.string.home_widget_search_in, search.name))
            }
            v.setOnClickPendingIntent(R.id.w_field, WidgetIntents.activity(context, code(id, 0), WidgetIntents.searchScreen(context, id)))
            look.tint(v, R.id.w_layout) { it.subtext }
            v.setImageViewResource(R.id.w_layout, iconOf(prefs.layout))
            v.setContentDescription(R.id.w_layout, context.getString(R.string.home_widget_layout_now, context.getString(labelOf(prefs.layout))))
            v.setOnClickPendingIntent(R.id.w_layout, WidgetIntents.broadcast(context, code(id, 6), layoutNext(context, id)))
            val folders = placement(context, id, HomeWidgetListService.Shows.folders, snapshot.spaces.size, prefs.layout)
            v.setInt(R.id.w_grid, "setNumColumns", folders.columns)
            v.setRemoteAdapter(R.id.w_grid, HomeWidgetListService.adapter(context, id, HomeWidgetListService.Shows.folders))
            val folderTemplate = if (inPlace) {
                WidgetIntents.broadcast(context, code(id, 3), openTemplate(context, id), mutable = true)
            } else {
                WidgetIntents.activity(context, code(id, 2), folderTap(context, id), mutable = true)
            }
            v.setPendingIntentTemplate(R.id.w_grid, folderTemplate)
            val opened = if (inPlace) openedIn(snapshot, prefs) else null
            val origin = Origin.entries.firstOrNull { it.name == prefs.from } ?: Origin.middle
            for (o in Origin.entries) v.setViewVisibility(o.flipper, if (o == origin && inPlace) View.VISIBLE else View.GONE)
            look.tint(v, origin.card) { it.surface }
            look.tint(v, origin.back) { it.subtext }
            look.text(v, origin.title) { it.text }
            if (opened != null) {
                val close = WidgetIntents.broadcast(context, code(id, 4), back(context, id))
                v.setTextViewText(origin.title, opened.name)
                v.setOnClickPendingIntent(origin.head, close)
                v.setOnClickPendingIntent(origin.scrim, close)
                val sites = placement(context, id, HomeWidgetListService.Shows.sites, snapshot.sitesOf(opened).size, prefs.layout)
                v.setInt(origin.sites, "setNumColumns", sites.columns)
                v.setRemoteAdapter(origin.sites, HomeWidgetListService.adapter(context, id, HomeWidgetListService.Shows.sites))
                v.setPendingIntentTemplate(origin.sites, WidgetIntents.activity(context, code(id, 5), WidgetIntents.linkTemplate(context), mutable = true))
            }
            v.setDisplayedChild(origin.flipper, if (opened == null) 0 else 1)
        }

    /** What a tap on a folder of a tall widget sends, before the folder
     * fills in which: it names no webspace, since fillIn keeps what the
     * template already has. */
    fun openTemplate(context: Context, id: Int): Intent =
        Intent(context, SearchWidget::class.java).setAction(ACTION_OPEN)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)

    private fun layoutNext(context: Context, id: Int): Intent =
        Intent(context, SearchWidget::class.java).setAction(ACTION_LAYOUT)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)

    private fun back(context: Context, id: Int): Intent =
        Intent(context, SearchWidget::class.java).setAction(ACTION_BACK)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)

    enum class Origin(val flipper: Int, val scrim: Int, val card: Int, val head: Int, val back: Int, val title: Int, val sites: Int) {
        start(R.id.w_open_start, R.id.w_scrim_start, R.id.w_card_start, R.id.w_head_start, R.id.w_back_start, R.id.w_title_start, R.id.w_sites_start),
        middle(R.id.w_open_middle, R.id.w_scrim_middle, R.id.w_card_middle, R.id.w_head_middle, R.id.w_back_middle, R.id.w_title_middle, R.id.w_sites_middle),
        end(R.id.w_open_end, R.id.w_scrim_end, R.id.w_card_end, R.id.w_head_end, R.id.w_back_end, R.id.w_title_end, R.id.w_sites_end);

        companion object {
            fun of(index: Int, columns: Int): Origin =
                if (index < 0 || columns < 2) middle else entries[(index % columns) * entries.size / columns]
        }
    }

    companion object {
        const val ACTION_OPEN = "org.codeberg.theoden8.webspace.homewidget.OPEN"
        const val ACTION_BACK = "org.codeberg.theoden8.webspace.homewidget.BACK"
        const val ACTION_LAYOUT = "org.codeberg.theoden8.webspace.homewidget.LAYOUT"

        private const val ABOVE_FOLDERS_DP = 8 + 40 + 6 + 8
        private const val HEAD_DP = 34 + 8 + 16

        fun placement(context: Context, id: Int, shows: HomeWidgetListService.Shows, count: Int, layout: WidgetLayout): WidgetPlacement {
            val options = AppWidgetManager.getInstance(context).getAppWidgetOptions(id)
            val face = SearchFace.barAndFolders
            val width = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH).takeIf { it > 0 } ?: face.minWidthDp.toInt()
            val height = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT).takeIf { it > 0 } ?: face.minHeightDp.toInt()
            val above = ABOVE_FOLDERS_DP + if (shows == HomeWidgetListService.Shows.sites) HEAD_DP else 0
            return layout.place(count, WidgetRoom.of(widthDp = width - 16, heightDp = maxOf(1, height - above)))
        }

        fun labelOf(layout: WidgetLayout): Int = when (layout) {
            WidgetLayout.auto -> R.string.home_widget_layout_auto
            WidgetLayout.grid -> R.string.home_widget_layout_grid
            WidgetLayout.list -> R.string.home_widget_layout_list
        }

        private fun iconOf(layout: WidgetLayout): Int = when (layout) {
            WidgetLayout.auto -> R.drawable.ic_widget_auto
            WidgetLayout.grid -> R.drawable.ic_widget_grid
            WidgetLayout.list -> R.drawable.ic_widget_rows
        }

        fun openedIn(snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs): WidgetSpace? = prefs.opened?.let { snapshot.space(it) }
    }

    /** What a tap on a folder opens, before the folder fills in which: the
     * template names no webspace, since fillIn keeps what it already has. */
    fun folderTap(context: Context, id: Int): Intent = WidgetIntents.folder(context, id)
}

/** A webspace's tile (1x1) that opens its sites in a panel over the home screen. */
class FolderTileWidget : HomeWidgetProvider() {
    override val kind = WidgetKind.folderTile

    override fun render(context: Context, id: Int, snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs, look: WidgetLook) =
        RemoteViews(context.packageName, R.layout.widget_folder_tile).also { v ->
            val space = snapshot.spaceOrAll(prefs.space)
            v.setImageViewBitmap(R.id.w_tile, SiteArt.spaceTile(context, snapshot.sitesOf(space), 174, look.nightNow, look.now.accent))
            v.setTextViewText(R.id.w_label, space?.name ?: context.getString(R.string.app_name))
            v.setContentDescription(R.id.w_root, space?.name)
            v.setOnClickPendingIntent(R.id.w_root, WidgetIntents.activity(context, code(id, 0), WidgetIntents.folder(context, id)))
        }
}
