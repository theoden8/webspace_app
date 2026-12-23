package org.codeberg.theoden8.webspace.homewidget

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews
import org.codeberg.theoden8.webspace.AppLog
import org.codeberg.theoden8.webspace.R

/** What the webspace widget shows at a size: a webspace's folder in one
 * cell, the search bar across a row, the bar over every webspace's folder
 * from two portrait rows up. */
enum class WebspaceFace(val minWidthDp: Float, val minHeightDp: Float) {
    folder(1f, 1f),
    bar(110f, 1f),
    barAndFolders(110f, 160f);

    companion object {
        /** The largest face that fits [widthDp] x [heightDp], as a launcher
         * picks from a size map (Android 12 and later). */
        fun of(widthDp: Float, heightDp: Float): WebspaceFace =
            entries.lastOrNull { widthDp >= it.minWidthDp && heightDp >= it.minHeightDp } ?: folder
    }
}

/**
 * The webspace widget (HSW-002), the one Android widget: the user resizes it
 * between a webspace's folder (1x1), the search bar (a row) and the bar over
 * every webspace's folder, scrolling past what its height holds (two rows and
 * up), each a [WebspaceFace]. Android 12 and later pick the face from a size
 * map as the widget is resized; earlier, the size the launcher reports picks
 * it. It draws from the app's last snapshot and its own choices; [refreshAll]
 * redraws every one after the app sends a new snapshot.
 */
class WebspaceWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val snapshot = HomeWidgetStore.read(context)
        for (id in ids) draw(context, id, snapshot)
    }

    override fun onDeleted(context: Context, ids: IntArray) {
        for (id in ids) WidgetPrefs(context, id).forget()
    }

    /** Draws from the application's context: a manager got from an activity
     * binds the grids' service to it, and the folder panel finishes at once. */
    fun draw(context: Context, id: Int, snapshot: HomeWidgetSnapshot) {
        val app = context.applicationContext
        if (!isPlaced(app, id)) return
        val manager = AppWidgetManager.getInstance(app)
        val prefs = WidgetPrefs(app, id)
        val look = WidgetLook.of(app, prefs.style, snapshot)
        manager.updateAppWidget(id, render(app, id, snapshot, prefs, look))
        for (shows in HomeWidgetListService.Shows.entries) {
            for (form in WidgetForm.entries) manager.notifyAppWidgetViewDataChanged(id, gridOf(shows, form))
        }
    }

    private fun code(id: Int, purpose: Int) = id * 16 + purpose

    private fun render(context: Context, id: Int, snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs, look: WidgetLook): RemoteViews {
        fun face(f: WebspaceFace) = face(context, id, snapshot, prefs, look, f)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return RemoteViews(WebspaceFace.entries.associate { SizeF(it.minWidthDp, it.minHeightDp) to face(it) })
        }
        val options = AppWidgetManager.getInstance(context.applicationContext).getAppWidgetOptions(id)
        return face(WebspaceFace.of(
            widthDp = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH).toFloat(),
            heightDp = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT).toFloat(),
        ))
    }

    internal fun face(context: Context, id: Int, snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs, look: WidgetLook, face: WebspaceFace) =
        when (face) {
            WebspaceFace.folder -> folder(context, id, snapshot, prefs, look)
            WebspaceFace.bar -> bar(context, id, snapshot, prefs, look)
            WebspaceFace.barAndFolders -> barAndFolders(context, id, snapshot, prefs, look)
        }

    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        if (intent.action in listOf(ACTION_BACK, ACTION_LAYOUT) && !isPlaced(context, id)) return
        val prefs = WidgetPrefs(context, id)
        when (intent.action) {
            ACTION_BACK -> {
                val snapshot = HomeWidgetStore.read(context)
                val closing = openedIn(snapshot, prefs)
                prefs.opened = null
                if (closing != null) return close(context, id, snapshot, closing)
            }
            ACTION_LAYOUT -> prefs.layout = prefs.layout.next
            else -> return super.onReceive(context, intent)
        }
        draw(context, id, HomeWidgetStore.read(context))
    }

    /** The open folder's card shrinks back into its column as it grew out of
     * it, then the folders are drawn: the closing layout's own animation runs
     * once, when the launcher first inflates it, as the opening one's does. */
    private fun close(context: Context, id: Int, snapshot: HomeWidgetSnapshot, closing: WidgetSpace) {
        val app = context.applicationContext
        val prefs = WidgetPrefs(app, id)
        val look = WidgetLook.of(app, prefs.style, snapshot)
        AppWidgetManager.getInstance(app).updateAppWidget(id, barAndFolders(app, id, snapshot, prefs, look, closing = closing))
        val pending: PendingResult? = goAsync()
        Handler(Looper.getMainLooper()).postDelayed({
            draw(app, id, HomeWidgetStore.read(app))
            pending?.finish()
        }, CLOSE_MS)
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        draw(context, id, HomeWidgetStore.read(context))
    }

    private fun folder(context: Context, id: Int, snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs, look: WidgetLook) =
        RemoteViews(context.packageName, R.layout.widget_folder_tile).also { v ->
            val space = snapshot.spaceOrAll(prefs.space)
            v.setImageViewBitmap(R.id.w_tile, SiteArt.spaceTile(context, snapshot.sitesOf(space, room = SiteArt.TILE_ROOM), 174, look.nightNow, look.now.accent))
            v.setTextViewText(R.id.w_label, space?.name ?: context.getString(R.string.app_name))
            v.setContentDescription(R.id.w_root, space?.name)
            v.setOnClickPendingIntent(R.id.w_root, WidgetIntents.activity(context, code(id, 0), WidgetIntents.folder(context, id)))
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

    private fun barAndFolders(
        context: Context,
        id: Int,
        snapshot: HomeWidgetSnapshot,
        prefs: WidgetPrefs,
        look: WidgetLook,
        closing: WidgetSpace? = null,
    ): RemoteViews {
        val origin = Origin.entries.firstOrNull { it.name == prefs.from } ?: Origin.middle
        val layout = when {
            openedIn(snapshot, prefs) != null -> origin.open
            closing != null -> origin.close
            else -> R.layout.widget_search_folders
        }
        val opened = openedIn(snapshot, prefs) ?: closing
        return RemoteViews(context.packageName, layout).also { v ->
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
            bindList(
                v, context, id, HomeWidgetListService.Shows.folders,
                place = placement(context, id, HomeWidgetListService.Shows.folders, snapshot.spaces.size, prefs.layout),
                space = null,
                tap = WidgetIntents.activity(context, code(id, 2), folderTap(context, id), mutable = true),
            )
            if (opened != null) {
                val close = WidgetIntents.broadcast(context, code(id, 4), back(context, id))
                look.tint(v, R.id.w_card) { it.surface }
                look.tint(v, R.id.w_back) { it.subtext }
                look.text(v, R.id.w_title) { it.text }
                v.setTextViewText(R.id.w_title, opened.name)
                v.setOnClickPendingIntent(R.id.w_head, close)
                v.setOnClickPendingIntent(R.id.w_scrim, close)
                bindList(
                    v, context, id, HomeWidgetListService.Shows.sites,
                    place = placement(context, id, HomeWidgetListService.Shows.sites, snapshot.sitesOf(opened).size, prefs.layout),
                    space = opened.id,
                    tap = WidgetIntents.activity(context, code(id, 5), WidgetIntents.linkTemplate(context), mutable = true),
                )
            }
        }
    }

    /** A list is drawn by a grid per form, the other kept laid out but invisible, so a change of
     * layout is a change of visibility the host animates in place, with both lists already filled. */
    private fun bindList(
        v: RemoteViews,
        context: Context,
        id: Int,
        shows: HomeWidgetListService.Shows,
        place: WidgetPlacement,
        space: String?,
        tap: android.app.PendingIntent,
    ) {
        for (form in WidgetForm.entries) {
            val grid = gridOf(shows, form)
            v.setViewVisibility(grid, if (form == place.form) View.VISIBLE else View.INVISIBLE)
            v.setInt(grid, "setNumColumns", place.columns)
            v.setRemoteAdapter(grid, HomeWidgetListService.adapter(context, id, shows, form = form, space = space))
            v.setPendingIntentTemplate(grid, tap)
        }
    }

    private fun layoutNext(context: Context, id: Int): Intent =
        Intent(context, WebspaceWidget::class.java).setAction(ACTION_LAYOUT)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)

    private fun back(context: Context, id: Int): Intent =
        Intent(context, WebspaceWidget::class.java).setAction(ACTION_BACK)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)

    enum class Origin(val open: Int, val close: Int) {
        start(R.layout.widget_search_open_start, R.layout.widget_search_close_start),
        middle(R.layout.widget_search_open_middle, R.layout.widget_search_close_middle),
        end(R.layout.widget_search_open_end, R.layout.widget_search_close_end);

        companion object {
            fun of(index: Int, columns: Int): Origin =
                if (index < 0 || columns < 2) middle else entries[(index % columns) * entries.size / columns]
        }
    }

    enum class FolderTap { inPlace, panel, gone }

    companion object {
        fun refreshAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context.applicationContext)
            val snapshot = HomeWidgetStore.read(context)
            for (id in manager.getAppWidgetIds(ComponentName(context, WebspaceWidget::class.java))) {
                WebspaceWidget().draw(context, id, snapshot)
            }
        }

        fun isPlaced(context: Context, id: Int): Boolean =
            AppWidgetManager.getInstance(context.applicationContext).getAppWidgetInfo(id) != null

        fun refresh(context: Context, id: Int) {
            if (!isPlaced(context, id)) return
            WebspaceWidget().draw(context, id, HomeWidgetStore.read(context))
        }

        const val ACTION_BACK = "org.codeberg.theoden8.webspace.homewidget.BACK"
        const val ACTION_LAYOUT = "org.codeberg.theoden8.webspace.homewidget.LAYOUT"

        /** How long the closing card shrinks before the folders are drawn. */
        const val CLOSE_MS = 240L

        private const val ABOVE_FOLDERS_DP = 8 + 40 + 6 + 8
        private const val HEAD_DP = 34 + 8 + 16

        private fun roomOf(context: Context, id: Int, shows: HomeWidgetListService.Shows): WidgetRoom {
            val options = AppWidgetManager.getInstance(context.applicationContext).getAppWidgetOptions(id)
            val face = WebspaceFace.barAndFolders
            val width = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH).takeIf { it > 0 } ?: face.minWidthDp.toInt()
            val height = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT).takeIf { it > 0 } ?: face.minHeightDp.toInt()
            val above = ABOVE_FOLDERS_DP + if (shows == HomeWidgetListService.Shows.sites) HEAD_DP else 0
            return WidgetRoom.of(widthDp = width - 16, heightDp = maxOf(1, height - above))
        }

        fun gridOf(shows: HomeWidgetListService.Shows, form: WidgetForm): Int = when (shows) {
            HomeWidgetListService.Shows.folders -> when (form) {
                WidgetForm.icons -> R.id.w_grid
                WidgetForm.rows -> R.id.w_grid_rows
            }
            HomeWidgetListService.Shows.sites -> when (form) {
                WidgetForm.icons -> R.id.w_sites
                WidgetForm.rows -> R.id.w_sites_rows
            }
        }

        fun placement(context: Context, id: Int, shows: HomeWidgetListService.Shows, count: Int, layout: WidgetLayout): WidgetPlacement =
            layout.place(count, roomOf(context, id, shows))

        fun fits(context: Context, id: Int, count: Int, layout: WidgetLayout): Boolean {
            val room = roomOf(context, id, HomeWidgetListService.Shows.sites)
            val place = layout.place(count, room)
            val tall = when (place.form) {
                WidgetForm.rows -> room.rowsTall
                WidgetForm.icons -> room.iconsTall
            }
            return count <= place.columns * tall
        }


        fun tapFolder(context: Context, id: Int, space: String): FolderTap {
            if (!isPlaced(context, id)) return FolderTap.gone
            val snapshot = HomeWidgetStore.read(context)
            val target = snapshot.space(space)
            if (target == null) {
                AppLog.info(AppLog.Tag.homeWidget, "widget $id: a tapped folder is not in the snapshot; opening the panel")
                return FolderTap.panel
            }
            val prefs = WidgetPrefs(context, id)
            val count = snapshot.sitesOf(target).size
            if (!fits(context, id, count, prefs.layout)) {
                AppLog.info(AppLog.Tag.homeWidget, "widget $id: a tapped folder's $count site(s) do not fit; opening the panel")
                return FolderTap.panel
            }
            AppLog.info(AppLog.Tag.homeWidget, "widget $id: a tapped folder with $count site(s) opens in the widget")
            val columns = placement(context, id, HomeWidgetListService.Shows.folders, snapshot.spaces.size, prefs.layout).columns
            prefs.from = Origin.of(index = snapshot.spaces.indexOf(target), columns = columns).name
            prefs.opened = space
            refresh(context, id)
            return FolderTap.inPlace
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
