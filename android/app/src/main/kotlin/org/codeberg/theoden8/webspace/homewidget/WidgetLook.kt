package org.codeberg.theoden8.webspace.homewidget

import android.content.Context
import android.content.res.Configuration
import android.os.Build
import android.widget.RemoteViews
import androidx.annotation.RequiresApi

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
            val light = snapshot.light
            val dark = snapshot.dark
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
    }
}
