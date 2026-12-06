package org.codeberg.theoden8.webspace.homewidget

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface

/**
 * The pictures a widget shows, drawn here rather than as nested views so
 * every launcher draws them alike: a site's icon in its well, as the library
 * draws it, and a webspace's tile of up to four of its sites.
 */
object SiteArt {
    /** A site's colour when it has no icon, the same for a host every time. */
    fun colorOf(site: WidgetSite): Int {
        val key = site.host.ifEmpty { site.name }
        val hue = ((key.hashCode() % 360) + 360) % 360
        return Color.HSVToColor(floatArrayOf(hue.toFloat(), 0.55f, 0.78f))
    }

    /** A site's icon in a rounded well [px] on a side. */
    fun well(context: Context, site: WidgetSite, px: Int, dark: Boolean): Bitmap {
        val out = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
        val c = Canvas(out)
        val icon = HomeWidgetStore.icon(context, site.id, px)
        val wellColor = if (dark) 0xFF2B3441.toInt() else 0xFFEAEDF2.toInt()
        val r = px * 0.28f
        c.drawRoundRect(RectF(0f, 0f, px.toFloat(), px.toFloat()), r, r, fill(wellColor))
        val inset = px * 0.18f
        val inner = RectF(inset, inset, px - inset, px - inset)
        if (icon != null) {
            c.drawBitmap(icon, null, inner, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
        } else {
            letter(c, inner, site)
        }
        return out
    }

    /** A webspace's tile: up to four of its sites in a 2 by 2 grid, and how
     * many more there are in the fourth place. */
    fun spaceTile(context: Context, sites: List<WidgetSite>, px: Int, dark: Boolean, tint: Int): Bitmap {
        val out = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
        val c = Canvas(out)
        val r = px * 0.28f
        val base = if (dark) 0xFF2B3441.toInt() else 0xFFEAF0F6.toInt()
        c.drawRoundRect(RectF(0f, 0f, px.toFloat(), px.toFloat()), r, r, fill(blend(base, tint, 0.14f)))
        val pad = px * 0.12f
        val gap = px * 0.07f
        val cell = (px - 2 * pad - gap) / 2
        val more = sites.size - 4
        for (i in 0 until minOf(4, sites.size)) {
            val x = pad + (i % 2) * (cell + gap)
            val y = pad + (i / 2) * (cell + gap)
            val rect = RectF(x, y, x + cell, y + cell)
            if (i == 3 && more > 0) {
                val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    color = if (dark) 0xFFAAB3C0.toInt() else 0xFF5B6573.toInt()
                    textSize = cell * 0.5f
                    typeface = Typeface.DEFAULT_BOLD
                    textAlign = Paint.Align.CENTER
                }
                c.drawText("+${more + 1}", rect.centerX(), rect.centerY() - (p.descent() + p.ascent()) / 2, p)
                continue
            }
            val icon = HomeWidgetStore.icon(context, sites[i].id, cell.toInt())
            if (icon != null) {
                val clip = android.graphics.Path().apply { addRoundRect(rect, cell * 0.22f, cell * 0.22f, android.graphics.Path.Direction.CW) }
                c.save()
                c.clipPath(clip)
                c.drawBitmap(icon, null, rect, Paint(Paint.FILTER_BITMAP_FLAG))
                c.restore()
            } else {
                letter(c, rect, sites[i])
            }
        }
        return out
    }

    /** A small round dot in a site's colour with its initial, as a chip's mark. */
    fun dot(context: Context, site: WidgetSite, px: Int): Bitmap {
        val out = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
        val c = Canvas(out)
        val icon = HomeWidgetStore.icon(context, site.id, px)
        val rect = RectF(0f, 0f, px.toFloat(), px.toFloat())
        if (icon != null) {
            val clip = android.graphics.Path().apply { addOval(rect, android.graphics.Path.Direction.CW) }
            c.clipPath(clip)
            c.drawColor(Color.WHITE)
            c.drawBitmap(icon, null, rect, Paint(Paint.FILTER_BITMAP_FLAG))
        } else {
            c.drawOval(rect, fill(colorOf(site)))
            initial(c, rect, site)
        }
        return out
    }

    private fun letter(c: Canvas, rect: RectF, site: WidgetSite) {
        c.drawRoundRect(rect, rect.width() * 0.26f, rect.width() * 0.26f, fill(colorOf(site)))
        initial(c, rect, site)
    }

    private fun initial(c: Canvas, rect: RectF, site: WidgetSite) {
        val ch = (site.name.trim().firstOrNull() ?: site.host.firstOrNull() ?: '?').uppercaseChar().toString()
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            textSize = rect.height() * 0.55f
            typeface = Typeface.DEFAULT_BOLD
            textAlign = Paint.Align.CENTER
        }
        val b = Rect()
        p.getTextBounds(ch, 0, ch.length, b)
        c.drawText(ch, rect.centerX(), rect.centerY() + b.height() / 2f, p)
    }

    private fun fill(color: Int) = Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = color }

    fun blend(a: Int, b: Int, t: Float): Int {
        fun ch(shift: Int) = (((a shr shift) and 0xFF) * (1 - t) + ((b shr shift) and 0xFF) * t).toInt()
        return Color.rgb(ch(16), ch(8), ch(0))
    }
}
