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
        val prefs = WidgetPrefs(context, id)
        val look = WidgetLook.of(context, prefs.style, snapshot)
        manager.updateAppWidget(id, render(context, id, snapshot, prefs, look))
        manager.notifyAppWidgetViewDataChanged(id, R.id.w_grid)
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
        val prefs = WidgetPrefs(context, id)
        when (intent.action) {
            ACTION_OPEN -> prefs.opened = intent.getStringExtra(WidgetIntents.EXTRA_SPACE)
            ACTION_BACK -> prefs.opened = null
            else -> return super.onReceive(context, intent)
        }
        draw(context, AppWidgetManager.getInstance(context), id, HomeWidgetStore.read(context))
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) draw(context, manager, id, HomeWidgetStore.read(context))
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
            look.tint(v, R.id.w_back) { it.subtext }
            look.text(v, R.id.w_title) { it.text }
            val search = snapshot.searchOf(prefs.searchSite)?.let { snapshot.site(it.siteId) }
            if (search != null) {
                v.setTextViewText(R.id.w_hint, context.getString(R.string.home_widget_search_in, search.name))
            }
            v.setOnClickPendingIntent(R.id.w_field, WidgetIntents.activity(context, code(id, 0), WidgetIntents.searchScreen(context, id)))
            val opened = if (inPlace) openedIn(snapshot, prefs) else null
            v.setViewVisibility(R.id.w_head, if (opened == null) View.GONE else View.VISIBLE)
            if (opened != null) {
                v.setTextViewText(R.id.w_title, opened.name)
                v.setOnClickPendingIntent(R.id.w_head, WidgetIntents.broadcast(context, code(id, 4), back(context, id)))
            }
            val adapter = Intent(context, HomeWidgetListService::class.java)
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                .putExtra(HomeWidgetListService.EXTRA_IN_PLACE, inPlace)
            adapter.data = Uri.parse(adapter.toUri(Intent.URI_INTENT_SCHEME))
            @Suppress("DEPRECATION")
            v.setRemoteAdapter(R.id.w_grid, adapter)
            val template = when {
                opened != null -> WidgetIntents.activity(context, code(id, 5), WidgetIntents.linkTemplate(context), mutable = true)
                inPlace -> WidgetIntents.broadcast(context, code(id, 3), openTemplate(context, id), mutable = true)
                else -> WidgetIntents.activity(context, code(id, 2), folderTap(context, id), mutable = true)
            }
            v.setPendingIntentTemplate(R.id.w_grid, template)
        }

    /** What a tap on a folder of a tall widget sends, before the folder
     * fills in which: it names no webspace, since fillIn keeps what the
     * template already has. */
    fun openTemplate(context: Context, id: Int): Intent =
        Intent(context, SearchWidget::class.java).setAction(ACTION_OPEN)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)

    private fun back(context: Context, id: Int): Intent =
        Intent(context, SearchWidget::class.java).setAction(ACTION_BACK)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)

    companion object {
        const val ACTION_OPEN = "org.codeberg.theoden8.webspace.homewidget.OPEN"
        const val ACTION_BACK = "org.codeberg.theoden8.webspace.homewidget.BACK"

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
