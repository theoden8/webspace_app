package org.codeberg.theoden8.webspace.homewidget

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.net.Uri
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import org.codeberg.theoden8.webspace.AppLog
import org.codeberg.theoden8.webspace.R

/** The grid under a search widget's bar: every webspace's folder in the
 * app's order, or the sites of the one a tall widget has open. */
class HomeWidgetListService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory = Factory(
        applicationContext,
        intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID),
        shows = Shows.entries.getOrElse(intent.getIntExtra(EXTRA_SHOWS, 0)) { Shows.folders },
        form = WidgetForm.entries.getOrElse(intent.getIntExtra(EXTRA_FORM, 0)) { WidgetForm.icons },
        space = intent.getStringExtra(EXTRA_SPACE),
    )

    enum class Shows { folders, sites }

    private sealed interface Item {
        data class Folder(val space: WidgetSpace, val sites: List<WidgetSite>) : Item
        data class Site(val site: WidgetSite) : Item
    }

    /** What the widget showed when the launcher last asked, replaced whole
     * on the binder thread that asks, and read there. */
    private class Shown(val items: List<Item>, val views: List<RemoteViews>)

    internal class Factory(val context: Context, val id: Int, val shows: Shows, val form: WidgetForm, val space: String? = null) : RemoteViewsFactory {
        @Volatile private var shown: Shown? = null

        override fun onCreate() = Unit
        override fun onDestroy() = Unit
        override fun getLoadingView(): RemoteViews? = null
        override fun getViewTypeCount() = WidgetForm.entries.size
        override fun getItemId(position: Int) = when (val item = shown?.items?.getOrNull(position)) {
            is Item.Folder -> item.space.id.hashCode().toLong()
            is Item.Site -> item.site.id.hashCode().toLong()
            null -> position.toLong()
        }
        override fun hasStableIds() = true
        override fun getCount() = shown?.items?.size ?: 0

        override fun onDataSetChanged() {
            val snapshot = HomeWidgetStore.read(context)
            val prefs = WidgetPrefs(context, id)
            val items = when (shows) {
                Shows.folders -> snapshot.spaces.map { Item.Folder(it, snapshot.sitesOf(it, room = SiteArt.TILE_ROOM)) }
                Shows.sites -> space?.let { snapshot.space(it) }?.let { opened -> snapshot.sitesOf(opened).map { Item.Site(it) } }.orEmpty()
            }
            if (shows == Shows.sites) {
                val known = space?.let { snapshot.space(it) } != null
                AppLog.info(AppLog.Tag.homeWidget, "widget $id: an open folder's list filled with ${items.size} site(s); " +
                    "${if (space == null) "its list names no folder" else if (known) "its folder is in the snapshot" else "its folder is not in the snapshot"}, " +
                    "${if (space != null && space == prefs.opened) "the open one" else "not the open one"}; snapshot written ${HomeWidgetStore.age(context)}")
            }
            val look = WidgetLook.of(context, prefs.style, snapshot)
            shown = Shown(items, items.map { viewOf(it, look, form) })
        }

        override fun getViewAt(position: Int): RemoteViews? = shown?.views?.getOrNull(position)

        private fun viewOf(item: Item, look: WidgetLook, form: WidgetForm): RemoteViews {
            val layout = when (form) {
                WidgetForm.icons -> R.layout.widget_item_folder
                WidgetForm.rows -> R.layout.widget_item_row
            }
            return RemoteViews(context.packageName, layout).also { v ->
                look.text(v, R.id.i_name) { it.text }
                when (item) {
                    is Item.Folder -> {
                        picture(v, SiteArt.spaceTile(context, item.sites, 120, look.nightNow, look.now.accent))
                        v.setTextViewText(R.id.i_name, item.space.name)
                        v.setContentDescription(R.id.i_root, item.space.name)
                        v.setOnClickFillInIntent(R.id.i_root, Intent().putExtra(WidgetIntents.EXTRA_SPACE, item.space.id))
                    }
                    is Item.Site -> {
                        picture(v, SiteArt.well(context, item.site, 120, look.nightNow))
                        v.setTextViewText(R.id.i_name, item.site.name)
                        v.setContentDescription(R.id.i_root, item.site.name)
                        v.setOnClickFillInIntent(R.id.i_root, Intent().setData(Uri.parse(item.site.link)))
                    }
                }
            }
        }
    }

    companion object {
        private const val EXTRA_SHOWS = "shows"
        private const val EXTRA_SPACE = "space"
        private const val EXTRA_FORM = "form"

        // An item's bitmap is looked up by its index in a cache some launchers
        // resolve against the widget's own, showing the bar's search dot in
        // place of a folder; an Icon carries its bitmap with it.
        private fun picture(v: RemoteViews, bitmap: android.graphics.Bitmap) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                v.setImageViewIcon(R.id.i_icon, Icon.createWithBitmap(bitmap))
            } else {
                v.setImageViewBitmap(R.id.i_icon, bitmap)
            }
        }

        /** A launcher keeps a list's items by its intent after the list leaves
         * the screen, so each folder's sites have an intent of their own. */
        fun adapter(context: Context, id: Int, shows: Shows, form: WidgetForm, space: String? = null): Intent =
            Intent(context, HomeWidgetListService::class.java)
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                .putExtra(EXTRA_SHOWS, shows.ordinal)
                .putExtra(EXTRA_FORM, form.ordinal)
                .also { if (space != null) it.putExtra(EXTRA_SPACE, space) }
                .also { it.data = Uri.parse(it.toUri(Intent.URI_INTENT_SCHEME)) }
    }
}
