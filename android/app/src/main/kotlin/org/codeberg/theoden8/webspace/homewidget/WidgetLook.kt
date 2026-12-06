package org.codeberg.theoden8.webspace.homewidget

import android.content.Context
import android.content.res.Configuration
import android.os.Build
import android.widget.RemoteViews
import androidx.annotation.RequiresApi

/** The colours one face of a widget is drawn in. */
data class Palette(
    val surface: Int,
    val field: Int,
    val text: Int,
    val subtext: Int,
    val accent: Int,
    val onAccent: Int,
)

/** How a widget is coloured, as its configure screen sets it. */
enum class WidgetStyle { app, light, dark, wallpaper }

/**
 * A widget's colours: a light and a dark palette, and whether it follows the
 * device's dark mode. On Android 12 and later a widget that follows it is sent
 * both, so the launcher flips it with the device; before that it takes the
 * one in force as it is drawn.
 */
class WidgetLook(val light: Palette, val dark: Palette, private val followsNight: Boolean, val nightNow: Boolean) {
    val now: Palette get() = if (nightNow) dark else light

    fun color(views: RemoteViews, id: Int, method: String, pick: (Palette) -> Int) {
        if (followsNight && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            views.setColorInt(id, method, pick(light), pick(dark))
        } else {
            views.setInt(id, method, pick(now))
        }
    }

    fun text(views: RemoteViews, id: Int, pick: (Palette) -> Int) = color(views, id, "setTextColor", pick)

    fun tint(views: RemoteViews, id: Int, pick: (Palette) -> Int) = color(views, id, "setColorFilter", pick)

    companion object {
        fun of(context: Context, style: WidgetStyle, snapshot: HomeWidgetSnapshot): WidgetLook {
            val accent = snapshot.accent
            val light = Palette(0xFFFBFCFE.toInt(), 0xFFF0F3F8.toInt(), 0xFF1D232C.toInt(), 0xFF6B7482.toInt(), accent, onAccent(accent))
            val dark = Palette(0xFF171B22.toInt(), 0xFF252C36.toInt(), 0xFFE6EAF0.toInt(), 0xFF9AA3B0.toInt(), accent, onAccent(accent))
            val night = (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
                Configuration.UI_MODE_NIGHT_YES
            return when (style) {
                WidgetStyle.light -> WidgetLook(light, light, false, false)
                WidgetStyle.dark -> WidgetLook(dark, dark, false, true)
                WidgetStyle.wallpaper -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    WidgetLook(wallpaper(context, dark = false), wallpaper(context, dark = true), true, night)
                } else {
                    WidgetLook(light, dark, true, night)
                }
                WidgetStyle.app -> when (snapshot.theme) {
                    "light" -> WidgetLook(light, light, false, false)
                    "dark" -> WidgetLook(dark, dark, false, true)
                    else -> WidgetLook(light, dark, true, night)
                }
            }
        }

        @RequiresApi(Build.VERSION_CODES.S)
        private fun wallpaper(context: Context, dark: Boolean): Palette {
            fun c(id: Int) = context.getColor(id)
            return if (dark) {
                Palette(
                    c(android.R.color.system_neutral1_900), c(android.R.color.system_neutral2_800),
                    c(android.R.color.system_neutral1_50), c(android.R.color.system_neutral2_200),
                    c(android.R.color.system_accent1_200), c(android.R.color.system_accent1_800),
                )
            } else {
                Palette(
                    c(android.R.color.system_accent1_50), c(android.R.color.system_accent1_100),
                    c(android.R.color.system_neutral1_900), c(android.R.color.system_neutral2_600),
                    c(android.R.color.system_accent1_600), c(android.R.color.system_accent1_0),
                )
            }
        }

        /** Ink on an accent fill: dark on the light accents, white on the rest. */
        fun onAccent(accent: Int): Int {
            val r = (accent shr 16) and 0xFF
            val g = (accent shr 8) and 0xFF
            val b = accent and 0xFF
            val luma = (299 * r + 587 * g + 114 * b) / 1000
            return if (luma > 150) 0xFF0D1422.toInt() else 0xFFFFFFFF.toInt()
        }
    }
}
