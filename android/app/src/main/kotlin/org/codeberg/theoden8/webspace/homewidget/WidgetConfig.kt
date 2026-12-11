package org.codeberg.theoden8.webspace.homewidget

import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import org.codeberg.theoden8.webspace.MainActivity

/** The kinds of home screen widget, each its own provider (HSW-002). What a
 * kind's configure screen asks is a property of the kind, so a new kind does
 * not compile until it answers each. */
enum class WidgetKind(val asksSearch: Boolean, val asksSpace: Boolean, val asksLayout: Boolean) {
    searchBar(asksSearch = true, asksSpace = false, asksLayout = false),
    searchSites(asksSearch = true, asksSpace = true, asksLayout = false),
    searchIcon(asksSearch = true, asksSpace = false, asksLayout = false),
    library(asksSearch = false, asksSpace = false, asksLayout = true),
    webspace(asksSearch = false, asksSpace = true, asksLayout = true),
    folderTile(asksSearch = false, asksSpace = true, asksLayout = false);

    fun provider(): Class<out HomeWidgetProvider> = when (this) {
        searchBar -> SearchBarWidget::class.java
        searchSites -> SearchSitesWidget::class.java
        searchIcon -> SearchIconWidget::class.java
        library -> LibraryWidget::class.java
        webspace -> WebspaceWidget::class.java
        folderTile -> FolderTileWidget::class.java
    }

    companion object {
        fun of(component: ComponentName?): WidgetKind? =
            entries.firstOrNull { it.provider().name == component?.className }
    }
}

/** How a webspace's sites are laid out in a widget. */
enum class WidgetLayout { grid, rows }

/** One widget's choices and its place in the library widget, by its id. */
class WidgetPrefs(context: Context, private val id: Int) {
    private val prefs = context.getSharedPreferences("home_widgets", Context.MODE_PRIVATE)

    var style: WidgetStyle
        get() = WidgetStyle.entries.firstOrNull { it.name == prefs.getString("$id.style", null) } ?: WidgetStyle.app
        set(v) = prefs.edit().putString("$id.style", v.name).apply()

    /** The site a search widget searches in; null follows the app's default. */
    var searchSite: String?
        get() = prefs.getString("$id.search", null)
        set(v) = prefs.edit().putString("$id.search", v).apply()

    /** The webspace a widget shows; null shows the one on screen in the app. */
    var space: String?
        get() = prefs.getString("$id.space", null)
        set(v) = prefs.edit().putString("$id.space", v).apply()

    var layout: WidgetLayout
        get() = WidgetLayout.entries.firstOrNull { it.name == prefs.getString("$id.layout", null) } ?: WidgetLayout.grid
        set(v) = prefs.edit().putString("$id.layout", v.name).apply()

    /** The webspace the library widget has open, or null for its list. */
    var opened: String?
        get() = prefs.getString("$id.opened", null)
        set(v) = prefs.edit().putString("$id.opened", v).apply()

    fun forget() {
        val e = prefs.edit()
        for (k in listOf("style", "search", "space", "layout", "opened")) e.remove("$id.$k")
        e.apply()
    }
}

/** Where a tap in a widget goes: always a `webspace://` link the snapshot
 * spells out, or its search link with what was typed and the site picked.
 * The app decides what each does (HSW-007). */
object WidgetIntents {
    fun link(context: Context, link: String): Intent =
        Intent(Intent.ACTION_VIEW, Uri.parse(link))
            .setClass(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)

    /** The intent a collection's items fill in with their link as data. */
    fun linkTemplate(context: Context): Intent = Intent(Intent.ACTION_VIEW)
        .setClass(context, MainActivity::class.java)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)

    /** The snapshot's search link with [query] and, when one was picked, [siteId]. */
    fun search(context: Context, snapshot: HomeWidgetSnapshot, query: String, siteId: String?): Intent {
        val b = Uri.parse(snapshot.searchLink).buildUpon()
        if (query.isNotEmpty()) b.appendQueryParameter("q", query)
        if (siteId != null) b.appendQueryParameter("site", siteId)
        return link(context, b.build().toString())
    }

    fun app(context: Context): Intent = Intent(context, MainActivity::class.java)
        .setAction(Intent.ACTION_MAIN)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

    fun searchScreen(context: Context, widgetId: Int, paste: Boolean = false): Intent =
        Intent(context, WidgetSearchActivity::class.java)
            .putExtra(EXTRA_ID, widgetId)
            .putExtra(EXTRA_PASTE, paste)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)

    fun folder(context: Context, widgetId: Int): Intent =
        Intent(context, WidgetFolderActivity::class.java)
            .putExtra(EXTRA_ID, widgetId)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)

    /** A tap's activity, one request code per widget and purpose so their
     * extras never merge. */
    fun activity(context: Context, code: Int, intent: Intent, mutable: Boolean = false): PendingIntent =
        PendingIntent.getActivity(context, code, intent, flags(mutable))

    fun broadcast(context: Context, code: Int, intent: Intent, mutable: Boolean = false): PendingIntent =
        PendingIntent.getBroadcast(context, code, intent, flags(mutable))

    private fun flags(mutable: Boolean) = PendingIntent.FLAG_UPDATE_CURRENT or
        (if (mutable) PendingIntent.FLAG_MUTABLE else PendingIntent.FLAG_IMMUTABLE)

    const val EXTRA_ID = "appWidgetId"
    const val EXTRA_PASTE = "paste"
}
