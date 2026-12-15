package org.codeberg.theoden8.webspace.homewidget

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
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

    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        if (id != AppWidgetManager.INVALID_APPWIDGET_ID && act(context, id, intent)) {
            val manager = AppWidgetManager.getInstance(context)
            draw(context, manager, id, HomeWidgetStore.read(context))
            return
        }
        super.onReceive(context, intent)
    }

    /** A tap this kind answers in place; true redraws it. */
    open fun act(context: Context, id: Int, intent: Intent): Boolean = false

    fun draw(context: Context, manager: AppWidgetManager, id: Int, snapshot: HomeWidgetSnapshot) {
        val prefs = WidgetPrefs(context, id)
        val look = WidgetLook.of(context, prefs.style, snapshot)
        manager.updateAppWidget(id, render(context, id, snapshot, prefs, look))
        manager.notifyAppWidgetViewDataChanged(id, R.id.w_grid)
        manager.notifyAppWidgetViewDataChanged(id, R.id.w_list)
    }

    /** An in-place action of this widget, sent back to its own provider. A
     * collection item's [EXTRA_VALUE] reaches it only if this leaves the key
     * out: Intent.fillIn keeps every extra the template already has. */
    protected fun self(context: Context, id: Int, action: String): Intent =
        Intent(context, javaClass).setAction(action)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)

    protected fun code(id: Int, purpose: Int) = id * 16 + purpose

    companion object {
        const val EXTRA_VALUE = "value"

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

/** The search pill (4x1): the app's mark, the site a search runs in, paste. */
class SearchBarWidget : HomeWidgetProvider() {
    override val kind = WidgetKind.searchBar

    override fun render(context: Context, id: Int, snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs, look: WidgetLook) =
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
}

/** A 1x1 search button: the app's icon with a search badge, labelled. */
class SearchIconWidget : HomeWidgetProvider() {
    override val kind = WidgetKind.searchIcon

    override fun render(context: Context, id: Int, snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs, look: WidgetLook) =
        RemoteViews(context.packageName, R.layout.widget_search_icon).also { v ->
            look.tint(v, R.id.w_badge_bg) { it.accent }
            look.tint(v, R.id.w_badge) { it.onAccent }
            v.setOnClickPendingIntent(R.id.w_root, WidgetIntents.activity(context, code(id, 0), WidgetIntents.searchScreen(context, id)))
        }
}

/** The search pill over a row of a webspace's first five sites (4x2). */
class SearchSitesWidget : HomeWidgetProvider() {
    override val kind = WidgetKind.searchSites

    private val cells = intArrayOf(R.id.w_cell0, R.id.w_cell1, R.id.w_cell2, R.id.w_cell3, R.id.w_cell4)
    private val icons = intArrayOf(R.id.w_icon0, R.id.w_icon1, R.id.w_icon2, R.id.w_icon3, R.id.w_icon4)
    private val labels = intArrayOf(R.id.w_label0, R.id.w_label1, R.id.w_label2, R.id.w_label3, R.id.w_label4)

    override fun render(context: Context, id: Int, snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs, look: WidgetLook) =
        RemoteViews(context.packageName, R.layout.widget_search_sites).also { v ->
            look.tint(v, R.id.w_bg) { it.surface }
            look.tint(v, R.id.w_field_bg) { it.field }
            look.text(v, R.id.w_hint) { it.subtext }
            look.tint(v, R.id.w_search) { it.subtext }
            val search = snapshot.searchOf(prefs.searchSite)?.let { snapshot.site(it.siteId) }
            if (search != null) {
                v.setTextViewText(R.id.w_hint, context.getString(R.string.home_widget_search_in, search.name))
            }
            v.setOnClickPendingIntent(R.id.w_field, WidgetIntents.activity(context, code(id, 0), WidgetIntents.searchScreen(context, id)))
            val sites = snapshot.sitesOf(snapshot.spaceOrAll(prefs.space ?: snapshot.selected))
            for (i in cells.indices) {
                val site = sites.getOrNull(i)
                if (site == null) {
                    v.setViewVisibility(cells[i], View.INVISIBLE)
                    continue
                }
                v.setViewVisibility(cells[i], View.VISIBLE)
                v.setImageViewBitmap(icons[i], SiteArt.well(context, site, 132, look.nightNow))
                v.setTextViewText(labels[i], site.name)
                v.setContentDescription(cells[i], site.name)
                look.text(v, labels[i]) { it.text }
                v.setOnClickPendingIntent(
                    cells[i],
                    WidgetIntents.activity(context, code(id, 2 + i), WidgetIntents.link(context, site.link)),
                )
            }
        }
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

/**
 * The library (4x3): every webspace as the library shows them, and one
 * opened in place, its sites as a grid or as rows. [WebspaceWidget] is the
 * same face bound to one webspace.
 */
open class LibraryWidget : HomeWidgetProvider() {
    override val kind = WidgetKind.library

    /** The webspace whose sites show, or null for the list of webspaces. */
    open fun shown(snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs): WidgetSpace? =
        prefs.opened?.let { snapshot.space(it) }

    override fun act(context: Context, id: Int, intent: Intent): Boolean {
        val prefs = WidgetPrefs(context, id)
        when (intent.action) {
            ACTION_OPEN -> prefs.opened = intent.getStringExtra(EXTRA_VALUE)
            ACTION_BACK -> prefs.opened = null
            ACTION_LAYOUT -> prefs.layout =
                if (prefs.layout == WidgetLayout.grid) WidgetLayout.rows else WidgetLayout.grid
            else -> return false
        }
        return true
    }

    override fun render(context: Context, id: Int, snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs, look: WidgetLook) =
        RemoteViews(context.packageName, R.layout.widget_collection).also { v ->
            look.tint(v, R.id.w_bg) { it.surface }
            look.text(v, R.id.w_title) { it.text }
            look.text(v, R.id.w_subtitle) { it.subtext }
            look.text(v, R.id.w_empty) { it.subtext }
            for (b in intArrayOf(R.id.w_back, R.id.w_layout, R.id.w_search, R.id.w_open)) look.tint(v, b) { it.subtext }
            val space = shown(snapshot, prefs)
            heading(context, v, space, snapshot)
            val rows = prefs.layout == WidgetLayout.rows
            v.setImageViewResource(R.id.w_layout, if (rows) R.drawable.ic_widget_grid else R.drawable.ic_widget_rows)
            v.setOnClickPendingIntent(R.id.w_layout, WidgetIntents.broadcast(context, code(id, 1), self(context, id, ACTION_LAYOUT)))
            v.setOnClickPendingIntent(R.id.w_back, WidgetIntents.broadcast(context, code(id, 2), self(context, id, ACTION_BACK)))
            v.setOnClickPendingIntent(R.id.w_search, WidgetIntents.activity(context, code(id, 3), WidgetIntents.searchScreen(context, id)))
            v.setOnClickPendingIntent(R.id.w_open, WidgetIntents.activity(context, code(id, 4), WidgetIntents.app(context)))

            val shownView = if (rows) R.id.w_list else R.id.w_grid
            val hiddenView = if (rows) R.id.w_grid else R.id.w_list
            v.setViewVisibility(shownView, View.VISIBLE)
            v.setViewVisibility(hiddenView, View.GONE)
            val adapter = Intent(context, HomeWidgetListService::class.java)
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                .putExtra(HomeWidgetListService.EXTRA_KIND, kind.name)
            adapter.data = Uri.parse(adapter.toUri(Intent.URI_INTENT_SCHEME))
            @Suppress("DEPRECATION")
            v.setRemoteAdapter(shownView, adapter)
            v.setEmptyView(shownView, R.id.w_empty)
            // Mutable: each item fills in the webspace it opens or the site.
            val template = if (space == null) {
                WidgetIntents.broadcast(context, code(id, 5), openTemplate(context, id), mutable = true)
            } else {
                WidgetIntents.activity(context, code(id, 6), WidgetIntents.linkTemplate(context), mutable = true)
            }
            v.setPendingIntentTemplate(shownView, template)
        }

    /** What a tap on a webspace in the list sends, before the item fills in
     * which one. */
    fun openTemplate(context: Context, id: Int): Intent = self(context, id, ACTION_OPEN)

    protected open fun heading(context: Context, v: RemoteViews, space: WidgetSpace?, snapshot: HomeWidgetSnapshot) {
        if (space == null) {
            v.setViewVisibility(R.id.w_back, View.GONE)
            v.setViewVisibility(R.id.w_logo, View.VISIBLE)
            v.setTextViewText(R.id.w_title, context.getString(R.string.home_widget_library_title))
            v.setViewVisibility(R.id.w_subtitle, View.GONE)
        } else {
            v.setViewVisibility(R.id.w_back, View.VISIBLE)
            v.setViewVisibility(R.id.w_logo, View.GONE)
            v.setTextViewText(R.id.w_title, space.name)
            v.setViewVisibility(R.id.w_subtitle, View.VISIBLE)
            val n = snapshot.sitesOf(space).size
            v.setTextViewText(R.id.w_subtitle, context.resources.getQuantityString(R.plurals.home_widget_sites, n, n))
        }
    }

    companion object {
        const val ACTION_OPEN = "org.codeberg.theoden8.webspace.homewidget.OPEN"
        const val ACTION_BACK = "org.codeberg.theoden8.webspace.homewidget.BACK"
        const val ACTION_LAYOUT = "org.codeberg.theoden8.webspace.homewidget.LAYOUT"
    }
}

/** One webspace's sites (2x2 and up), like a folder on the home screen. */
class WebspaceWidget : LibraryWidget() {
    override val kind = WidgetKind.webspace

    override fun shown(snapshot: HomeWidgetSnapshot, prefs: WidgetPrefs): WidgetSpace? =
        snapshot.spaceOrAll(prefs.space)

    override fun act(context: Context, id: Int, intent: Intent): Boolean =
        intent.action == ACTION_LAYOUT && super.act(context, id, intent)

    override fun heading(context: Context, v: RemoteViews, space: WidgetSpace?, snapshot: HomeWidgetSnapshot) {
        v.setViewVisibility(R.id.w_back, View.GONE)
        v.setViewVisibility(R.id.w_logo, View.GONE)
        v.setViewVisibility(R.id.w_search, View.GONE)
        v.setViewVisibility(R.id.w_subtitle, View.GONE)
        v.setTextViewText(R.id.w_title, space?.name ?: context.getString(R.string.app_name))
    }
}
