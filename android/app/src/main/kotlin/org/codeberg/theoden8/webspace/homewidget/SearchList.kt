package org.codeberg.theoden8.webspace.homewidget

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Typeface
import android.text.SpannableString
import android.text.Spanned
import android.text.TextUtils
import android.text.style.StyleSpan
import android.util.TypedValue
import android.view.Gravity
import android.view.ViewGroup
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import org.codeberg.theoden8.webspace.R

/**
 * What a search field offers for what is typed (HSW-003): the user's sites
 * that match, the search it runs and the address it opens, the first of them
 * what Enter takes. The search screen and the folder panel both show it.
 */
class SearchList(
    private val context: Context,
    private val snapshot: HomeWidgetSnapshot,
    private val palette: Palette,
    private val dark: Boolean,
    private val open: (Intent) -> Unit,
) {
    val view = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    var search: WidgetSearch? = null
    private var first: (() -> Unit)? = null

    fun enter() {
        first?.invoke()
    }

    fun show(typed: String, sitesWhenEmpty: Boolean = true) {
        view.removeAllViews()
        first = null
        val q = typed.trim()
        val matches = if (q.isEmpty() && !sitesWhenEmpty) emptyList() else snapshot.matching(q)
        if (matches.isNotEmpty()) {
            section(if (q.isEmpty()) R.string.home_widget_your_sites else R.string.home_widget_matching_sites)
            for (site in matches.take(if (q.isEmpty()) 12 else 8)) {
                row(SiteArt.well(context, site, dp(36), dark), site.name, highlight = q,
                    sub = if (site.running) context.getString(R.string.home_widget_running, site.host) else site.host) {
                    open(WidgetIntents.link(context, site.link))
                }
            }
        }
        if (q.isEmpty()) return
        if (matches.isEmpty()) goSection(q)
        val s = search
        val searchSite = s?.let { snapshot.site(it.siteId) }
        section(R.string.home_widget_search_section)
        if (s != null && searchSite != null) {
            row(SiteArt.dot(context, searchSite, dp(36)), context.getString(R.string.home_widget_search_row, q),
                sub = context.getString(R.string.home_widget_in_site, searchSite.name)) {
                open(WidgetIntents.search(context, snapshot, q, s.siteId))
            }
        } else {
            note(R.string.home_widget_no_search)
        }
        if (matches.isNotEmpty()) goSection(q)
    }

    /** What was typed, handed to the app, which opens it if it is an
     * address and searches for it if not: the URL bar's rule, not ours. */
    private fun goSection(q: String) {
        section(R.string.home_widget_address_section)
        row(null, context.getString(R.string.home_widget_open_address, q),
            sub = context.getString(R.string.home_widget_open_address_sub)) {
            open(WidgetIntents.search(context, snapshot, q, null))
        }
    }

    private fun section(text: Int) {
        view.addView(TextView(context).apply {
            setText(text)
            isAllCaps = true
            letterSpacing = 0.06f
            setTextColor(palette.subtext)
            textSize = 11f
            typeface = Typeface.DEFAULT_BOLD
            setPadding(dp(18), dp(14), dp(18), dp(6))
        })
    }

    private fun note(text: Int) {
        view.addView(TextView(context).apply {
            setText(text)
            setTextColor(palette.subtext)
            textSize = 13f
            setPadding(dp(18), dp(6), dp(18), dp(6))
        })
    }

    private fun row(art: Bitmap?, title: String, sub: String, highlight: String = "", onTap: () -> Unit) {
        val selected = first == null
        if (selected) first = onTap
        val row = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(18), dp(9), dp(18), dp(9))
            if (selected) setBackgroundColor(SiteArt.blend(palette.surface, palette.accent, 0.16f))
            isClickable = true
            setOnClickListener { onTap() }
            val tv = TypedValue()
            if (!selected && context.theme.resolveAttribute(android.R.attr.selectableItemBackground, tv, true)) {
                setBackgroundResource(tv.resourceId)
            }
        }
        row.addView(ImageView(context).apply {
            if (art != null) setImageBitmap(art) else {
                setImageResource(R.drawable.ic_widget_open)
                setColorFilter(palette.subtext)
                setPadding(dp(6), dp(6), dp(6), dp(6))
            }
        }, LinearLayout.LayoutParams(dp(36), dp(36)))
        val texts = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(12), 0, 0, 0) }
        texts.addView(TextView(context).apply {
            text = bold(title, highlight)
            setTextColor(palette.text)
            textSize = 14.5f
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        })
        texts.addView(TextView(context).apply {
            text = sub
            setTextColor(palette.subtext)
            textSize = 12f
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        })
        row.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        if (selected) {
            row.addView(TextView(context).apply {
                setText(R.string.home_widget_enter)
                setTextColor(palette.accent)
                textSize = 11f
            })
        }
        view.addView(row)
    }

    private fun dp(v: Int) = (v * context.resources.displayMetrics.density).toInt()

    /** [text] with the first occurrence of [q] in bold. */
    private fun bold(text: String, q: String): CharSequence {
        if (q.isEmpty()) return text
        val at = text.lowercase().indexOf(q.lowercase())
        if (at < 0) return text
        return SpannableString(text).apply {
            setSpan(StyleSpan(Typeface.BOLD), at, at + q.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
    }

    companion object {
        private const val SCREENSHOT_BLOCK_KEY = "blockScreenshots"

        /** The app-wide screenshot block covers what is typed here too (SCREENBLOCK-002). */
        fun blocksCapture(context: Context): Boolean =
            context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .getBoolean("flutter.$SCREENSHOT_BLOCK_KEY", false)
    }
}
