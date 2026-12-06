package org.codeberg.theoden8.webspace.homewidget

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.io.File
import java.io.IOException
import org.codeberg.theoden8.webspace.AppLog
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** A site as the Dart side sent it (`home_widget_engine.dart`). */
data class WidgetSite(
    val id: String,
    val name: String,
    val url: String,
    val host: String,
    val running: Boolean,
)

/** A webspace and its sites, in display order; [all] is the All webspace. */
data class WidgetSpace(val id: String, val name: String, val all: Boolean, val siteIds: List<String>)

/** A site a search can run in: its address with `%s` for the query. */
data class WidgetSearch(val siteId: String, val template: String, val web: Boolean)

/** What the app last told the widgets (HSW-001). Read whole from one file the
 * app replaces whole, so a reader never sees half of a write. */
data class HomeWidgetSnapshot(
    val theme: String,
    val accent: Int,
    val selected: String?,
    val sites: List<WidgetSite>,
    val spaces: List<WidgetSpace>,
    val searches: List<WidgetSearch>,
) {
    private val byId: Map<String, WidgetSite> = sites.associateBy { it.id }

    fun site(id: String): WidgetSite? = byId[id]

    fun space(id: String?): WidgetSpace? = spaces.firstOrNull { it.id == id }

    /** The webspace a widget set to [id] shows: that one, else All. */
    fun spaceOrAll(id: String?): WidgetSpace? = space(id) ?: spaces.firstOrNull { it.all } ?: spaces.firstOrNull()

    fun sitesOf(space: WidgetSpace?): List<WidgetSite> =
        (space?.siteIds ?: sites.map { it.id }).mapNotNull { byId[it] }

    /** The search a widget set to [siteId] runs in: that site, else the app's default. */
    fun searchOf(siteId: String?): WidgetSearch? =
        searches.firstOrNull { it.siteId == siteId } ?: searches.firstOrNull()

    companion object {
        const val VERSION = 1
        val EMPTY = HomeWidgetSnapshot("system", 0xFF6B8DD6.toInt(), null, emptyList(), emptyList(), emptyList())

        fun parse(text: String): HomeWidgetSnapshot? {
            val o = try {
                JSONObject(text)
            } catch (e: JSONException) {
                AppLog.failed(AppLog.Tag.shortcut, "reading the home widget snapshot", e)
                return null
            }
            if (o.optInt("v") != VERSION) return null
            return HomeWidgetSnapshot(
                theme = o.optString("theme", "system"),
                accent = o.optLong("accent", 0xFF6B8DD6).toInt(),
                selected = o.optString("selected").ifEmpty { null },
                sites = objects(o.optJSONArray("sites")).map {
                    WidgetSite(
                        id = it.optString("id"),
                        name = it.optString("name"),
                        url = it.optString("url"),
                        host = it.optString("host"),
                        running = it.optBoolean("running"),
                    )
                }.filter { it.id.isNotEmpty() },
                spaces = objects(o.optJSONArray("webspaces")).map {
                    WidgetSpace(
                        id = it.optString("id"),
                        name = it.optString("name"),
                        all = it.optBoolean("all"),
                        siteIds = strings(it.optJSONArray("sites")),
                    )
                },
                searches = objects(o.optJSONArray("search")).map {
                    WidgetSearch(it.optString("id"), it.optString("template"), it.optBoolean("web"))
                }.filter { it.template.contains("%s") },
            )
        }

        private fun objects(a: JSONArray?): List<JSONObject> =
            if (a == null) emptyList() else (0 until a.length()).mapNotNull { a.optJSONObject(it) }

        private fun strings(a: JSONArray?): List<String> =
            if (a == null) emptyList() else (0 until a.length()).map { a.optString(it) }.filter { it.isNotEmpty() }
    }
}

/** Where the snapshot and the sites' icons live: the app's own files, which
 * hold only app-tier, non-incognito sites (the Dart side filters them). */
object HomeWidgetStore {
    private fun dir(context: Context) = File(context.filesDir, "home_widgets")
    private fun iconDir(context: Context) = File(dir(context), "icons")
    private fun snapshotFile(context: Context) = File(dir(context), "snapshot.json")

    fun read(context: Context): HomeWidgetSnapshot {
        val f = snapshotFile(context)
        if (!f.exists()) return HomeWidgetSnapshot.EMPTY
        return try {
            HomeWidgetSnapshot.parse(f.readText()) ?: HomeWidgetSnapshot.EMPTY
        } catch (e: IOException) {
            AppLog.failed(AppLog.Tag.shortcut, "reading the home widget snapshot file", e)
            HomeWidgetSnapshot.EMPTY
        }
    }

    /** Replaces the snapshot, writes [icons] by site id, and drops the icons
     * of sites the snapshot no longer names. */
    fun write(context: Context, snapshot: String, icons: Map<String, ByteArray>) {
        val icDir = iconDir(context)
        icDir.mkdirs()
        for ((id, bytes) in icons) {
            if (!safeName(id)) continue
            val tmp = File(icDir, "$id.tmp")
            tmp.writeBytes(bytes)
            tmp.renameTo(File(icDir, "$id.img"))
        }
        val tmp = File(dir(context), "snapshot.tmp")
        tmp.writeText(snapshot)
        tmp.renameTo(snapshotFile(context))
        val keep = HomeWidgetSnapshot.parse(snapshot)?.sites?.map { "${it.id}.img" }?.toSet() ?: return
        icDir.listFiles()?.filter { it.name !in keep }?.forEach { it.delete() }
    }

    /** A site's icon at most [px] on a side, or null when it has none. */
    fun icon(context: Context, siteId: String, px: Int): Bitmap? {
        if (!safeName(siteId)) return null
        val f = File(iconDir(context), "$siteId.img")
        if (!f.exists()) return null
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(f.path, bounds)
        if (bounds.outWidth <= 0) return null
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= px) sample *= 2
        val bmp = BitmapFactory.decodeFile(f.path, BitmapFactory.Options().apply { inSampleSize = sample })
            ?: return null
        if (bmp.width <= px) return bmp
        return Bitmap.createScaledBitmap(bmp, px, px * bmp.height / bmp.width, true)
    }

    /** A site id names a file only as the app minted it: no path in it. */
    private fun safeName(id: String) = id.isNotEmpty() && id.all { it.isLetterOrDigit() || it == '-' || it == '_' }
}
