package org.codeberg.theoden8.webspace.homewidget

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import org.codeberg.theoden8.webspace.R

/** The items of a library or webspace widget: webspace tiles, or a
 * webspace's sites, as tiles or rows. */
class HomeWidgetListService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory = Factory(
        applicationContext,
        intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID),
        WidgetKind.entries.firstOrNull { it.name == intent.getStringExtra(EXTRA_KIND) } ?: WidgetKind.library,
    )

    /** One entry: a webspace to open, or a site to launch. */
    private sealed interface Item {
        data class Space(val space: WidgetSpace, val sites: List<WidgetSite>, val selected: Boolean) : Item
        data class Site(val site: WidgetSite) : Item
    }

    /** What the widget showed when the launcher last asked, replaced whole
     * on the binder thread that asks, and read there. */
    private class Shown(val items: List<Item>, val rows: Boolean, val look: WidgetLook)

    private class Factory(val context: Context, val id: Int, val kind: WidgetKind) : RemoteViewsFactory {
        @Volatile private var shown: Shown? = null

        override fun onCreate() = Unit
        override fun onDestroy() = Unit
        override fun getLoadingView(): RemoteViews? = null
        override fun getViewTypeCount() = 2
        override fun getItemId(position: Int) = position.toLong()
        override fun hasStableIds() = false
        override fun getCount() = shown?.items?.size ?: 0

        override fun onDataSetChanged() {
            val snapshot = HomeWidgetStore.read(context)
            val prefs = WidgetPrefs(context, id)
            val space = when (kind) {
                WidgetKind.webspace -> snapshot.spaceOrAll(prefs.space)
                else -> prefs.opened?.let { snapshot.space(it) }
            }
            val items: List<Item> = if (space == null) {
                snapshot.spaces.map { Item.Space(it, snapshot.sitesOf(it), it.id == snapshot.selected) }
            } else {
                snapshot.sitesOf(space).map { Item.Site(it) }
            }
            shown = Shown(items, prefs.layout == WidgetLayout.rows, WidgetLook.of(context, prefs.style, snapshot))
        }

        override fun getViewAt(position: Int): RemoteViews? {
            val s = shown ?: return null
            val item = s.items.getOrNull(position) ?: return null
            val v = RemoteViews(context.packageName, if (s.rows) R.layout.widget_item_row else R.layout.widget_item_tile)
            s.look.text(v, R.id.i_name) { it.text }
            s.look.text(v, R.id.i_sub) { it.subtext }
            val dark = s.look.nightNow
            when (item) {
                is Item.Space -> {
                    v.setImageViewBitmap(R.id.i_icon, SiteArt.spaceTile(context, item.sites, 156, dark, s.look.now.accent))
                    v.setTextViewText(R.id.i_name, if (item.selected) "${item.space.name} ✓" else item.space.name)
                    v.setTextViewText(R.id.i_sub, context.resources.getQuantityString(R.plurals.home_widget_sites, item.sites.size, item.sites.size))
                    v.setViewVisibility(R.id.i_sub, View.VISIBLE)
                    v.setOnClickFillInIntent(R.id.i_root, Intent().putExtra(HomeWidgetProvider.EXTRA_VALUE, item.space.id))
                }
                is Item.Site -> {
                    v.setImageViewBitmap(R.id.i_icon, SiteArt.well(context, item.site, 156, dark))
                    v.setTextViewText(R.id.i_name, item.site.name)
                    val sub = if (item.site.running) {
                        context.getString(R.string.home_widget_running, item.site.host)
                    } else {
                        item.site.host
                    }
                    v.setTextViewText(R.id.i_sub, sub)
                    v.setViewVisibility(R.id.i_sub, if (s.rows) View.VISIBLE else View.GONE)
                    v.setOnClickFillInIntent(R.id.i_root, Intent().setData(Uri.parse(item.site.link)))
                }
            }
            return v
        }
    }

    companion object {
        const val EXTRA_KIND = "kind"
    }
}
