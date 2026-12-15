package org.codeberg.theoden8.webspace.homewidget

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import org.codeberg.theoden8.webspace.R

/** The grid under a search widget's bar: every webspace's folder in the
 * app's order, or the sites of the one a tall widget has open. */
class HomeWidgetListService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory = Factory(
        applicationContext,
        intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID),
        inPlace = intent.getBooleanExtra(EXTRA_IN_PLACE, false),
    )

    private sealed interface Item {
        data class Folder(val space: WidgetSpace, val sites: List<WidgetSite>) : Item
        data class Site(val site: WidgetSite) : Item
    }

    /** What the widget showed when the launcher last asked, replaced whole
     * on the binder thread that asks, and read there. */
    private class Shown(val items: List<Item>, val look: WidgetLook)

    internal class Factory(val context: Context, val id: Int, val inPlace: Boolean) : RemoteViewsFactory {
        @Volatile private var shown: Shown? = null

        override fun onCreate() = Unit
        override fun onDestroy() = Unit
        override fun getLoadingView(): RemoteViews? = null
        override fun getViewTypeCount() = 1
        override fun getItemId(position: Int) = position.toLong()
        override fun hasStableIds() = false
        override fun getCount() = shown?.items?.size ?: 0

        override fun onDataSetChanged() {
            val snapshot = HomeWidgetStore.read(context)
            val prefs = WidgetPrefs(context, id)
            val opened = if (inPlace) SearchWidget.openedIn(snapshot, prefs) else null
            val items = if (opened == null) {
                snapshot.spaces.map { Item.Folder(it, snapshot.sitesOf(it)) }
            } else {
                snapshot.sitesOf(opened).map { Item.Site(it) }
            }
            shown = Shown(items, WidgetLook.of(context, prefs.style, snapshot))
        }

        override fun getViewAt(position: Int): RemoteViews? {
            val s = shown ?: return null
            val item = s.items.getOrNull(position) ?: return null
            return RemoteViews(context.packageName, R.layout.widget_item_folder).also { v ->
                s.look.text(v, R.id.i_name) { it.text }
                when (item) {
                    is Item.Folder -> {
                        v.setImageViewBitmap(R.id.i_icon, SiteArt.spaceTile(context, item.sites, 120, s.look.nightNow, s.look.now.accent))
                        v.setTextViewText(R.id.i_name, item.space.name)
                        v.setContentDescription(R.id.i_root, item.space.name)
                        v.setOnClickFillInIntent(R.id.i_root, Intent().putExtra(WidgetIntents.EXTRA_SPACE, item.space.id))
                    }
                    is Item.Site -> {
                        v.setImageViewBitmap(R.id.i_icon, SiteArt.well(context, item.site, 120, s.look.nightNow))
                        v.setTextViewText(R.id.i_name, item.site.name)
                        v.setContentDescription(R.id.i_root, item.site.name)
                        v.setOnClickFillInIntent(R.id.i_root, Intent().setData(Uri.parse(item.site.link)))
                    }
                }
            }
        }
    }

    companion object {
        const val EXTRA_IN_PLACE = "inPlace"
    }
}
