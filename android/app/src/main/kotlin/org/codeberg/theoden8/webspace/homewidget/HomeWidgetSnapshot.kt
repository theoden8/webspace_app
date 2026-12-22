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

/** A site as the Dart side decided it (`home_widget_engine.dart`): every
 * fact a widget draws, and the link a tap on it sends. */
data class WidgetSite(
    val id: String,
    val name: String,
    val host: String,
    /** Lowercased name and host: what typed text is looked for in. */
    val match: String,
    val letter: String,
    val color: Int,
    val running: Boolean,
    val unread: Int?,
    val link: String,
)

/** A webspace and its sites, in display order and most recently used first; [all] is the All webspace. */
data class WidgetSpace(val id: String, val name: String, val all: Boolean, val siteIds: List<String>, val recent: List<String>, val link: String)

/** A site a search can run in. */
data class WidgetSearch(val siteId: String, val web: Boolean)

/** One look's colours, as the Dart side picked them. */
data class Palette(val surface: Int, val field: Int, val text: Int, val subtext: Int, val accent: Int, val onAccent: Int)

/** What the app last told the widgets (HSW-001). Read whole from one file the
 * app replaces whole, so a reader never sees half of a write. Nothing here is
 * decided natively: a tap sends a link the snapshot spells out, or the search
 * link with what was typed (HSW-007). */
data class HomeWidgetSnapshot(
    val theme: String,
    val light: Palette,
    val dark: Palette,
    val selected: String?,
    val searchLink: String,
    val sites: List<WidgetSite>,
    val spaces: List<WidgetSpace>,
    val searches: List<WidgetSearch>,
) {
    private val byId: Map<String, WidgetSite> = sites.associateBy { it.id }

    fun site(id: String): WidgetSite? = byId[id]

    fun space(id: String?): WidgetSpace? = spaces.firstOrNull { it.id == id }

    /** The webspace a widget set to [id] shows: that one, else All. */
    fun spaceOrAll(id: String?): WidgetSpace? = space(id) ?: spaces.firstOrNull { it.all } ?: spaces.firstOrNull()

    /** A webspace's sites in the app's order, or most recently used first
     * when there are more than [room] of them, so what a widget shows of a
     * list it cannot hold whole is what the user opens most (HSW-009). */
    fun sitesOf(space: WidgetSpace?, room: Int = Int.MAX_VALUE): List<WidgetSite> {
        val ids = when {
            space == null -> sites.map { it.id }
            space.siteIds.size > room && space.recent.isNotEmpty() -> space.recent
            else -> space.siteIds
        }
        return ids.mapNotNull { byId[it] }
    }

    /** The search a widget set to [siteId] runs in: that site, else the app's default. */
    fun searchOf(siteId: String?): WidgetSearch? =
        searches.firstOrNull { it.siteId == siteId } ?: searches.firstOrNull()

    /** The sites whose name or host holds [q], in the app's order. */
    fun matching(q: String): List<WidgetSite> {
        val needle = q.trim().lowercase()
        return if (needle.isEmpty()) sites else sites.filter { it.match.contains(needle) }
    }

    companion object {
        const val VERSION = 2
        private val DEFAULT_LIGHT = Palette(
            0xFFFBFCFE.toInt(), 0xFFF0F3F8.toInt(), 0xFF1D232C.toInt(), 0xFF6B7482.toInt(),
            0xFF6B8DD6.toInt(), 0xFFFFFFFF.toInt(),
        )
        private val DEFAULT_DARK = Palette(
            0xFF171B22.toInt(), 0xFF252C36.toInt(), 0xFFE6EAF0.toInt(), 0xFF9AA3B0.toInt(),
            0xFF6B8DD6.toInt(), 0xFFFFFFFF.toInt(),
        )
        val EMPTY = HomeWidgetSnapshot(
            "system", DEFAULT_LIGHT, DEFAULT_DARK, null, "webspace://search",
            emptyList(), emptyList(), emptyList(),
        )

        fun parse(text: String): HomeWidgetSnapshot? {
            val o = try {
                JSONObject(text)
            } catch (e: JSONException) {
                AppLog.failed(AppLog.Tag.shortcut, "reading the home widget snapshot", e)
                return null
            }
            if (o.optInt("v") != VERSION) return null
            val palettes = o.optJSONObject("palette")
            return HomeWidgetSnapshot(
                theme = o.optString("theme", "system"),
                light = palette(palettes?.optJSONObject("light")) ?: DEFAULT_LIGHT,
                dark = palette(palettes?.optJSONObject("dark")) ?: DEFAULT_DARK,
                selected = o.optString("selected").ifEmpty { null },
                searchLink = o.optString("searchLink").ifEmpty { "webspace://search" },
                sites = objects(o.optJSONArray("sites")).map {
                    WidgetSite(
                        id = it.optString("id"),
                        name = it.optString("name"),
                        host = it.optString("host"),
                        match = it.optString("match"),
                        letter = it.optString("letter").ifEmpty { "?" },
                        color = it.optLong("color", 0xFF8A93A3).toInt(),
                        running = it.optBoolean("running"),
                        unread = if (it.has("unread")) it.optInt("unread") else null,
                        link = it.optString("link"),
                    )
                }.filter { it.id.isNotEmpty() && it.link.isNotEmpty() },
                spaces = objects(o.optJSONArray("webspaces")).map {
                    WidgetSpace(
                        id = it.optString("id"),
                        name = it.optString("name"),
                        all = it.optBoolean("all"),
                        siteIds = strings(it.optJSONArray("sites")),
                        recent = strings(it.optJSONArray("recent")),
                        link = it.optString("link"),
                    )
                },
                searches = objects(o.optJSONArray("search")).map {
                    WidgetSearch(it.optString("id"), it.optBoolean("web"))
                }.filter { it.siteId.isNotEmpty() },
            )
        }

        private fun palette(o: JSONObject?): Palette? {
            if (o == null) return null
            fun c(key: String): Int? = if (o.has(key)) o.optLong(key).toInt() else null
            return Palette(
                surface = c("surface") ?: return null,
                field = c("field") ?: return null,
                text = c("text") ?: return null,
                subtext = c("subtext") ?: return null,
                accent = c("accent") ?: return null,
                onAccent = c("onAccent") ?: return null,
            )
        }

        private fun objects(a: JSONArray?): List<JSONObject> =
            if (a == null) emptyList() else (0 until a.length()).mapNotNull { a.optJSONObject(it) }

        private fun strings(a: JSONArray?): List<String> =
            if (a == null) emptyList() else (0 until a.length()).map { a.optString(it) }.filter { it.isNotEmpty() }
    }
}

/** Where the snapshot and the sites' icons live: the app's own files, which
 * hold only app-tier sites (the Dart side filters them). */
object HomeWidgetStore {
    private fun dir(context: Context) = File(context.filesDir, "home_widgets")
    private fun iconDir(context: Context) = File(dir(context), "icons")
    private fun snapshotFile(context: Context) = File(dir(context), "snapshot.json")

    /** How long ago the app last wrote the snapshot, for the widget's log. */
    fun age(context: Context): String {
        val f = snapshotFile(context)
        if (!f.exists()) return "never"
        return "${(System.currentTimeMillis() - f.lastModified()) / 1000} s ago"
    }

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
