package org.codeberg.theoden8.webspace.homewidget

import android.graphics.Typeface
import android.text.SpannableString
import android.text.Spanned
import android.text.style.StyleSpan

/** What the search screen offers for what is typed (HSW-003). */
object SearchMatch {
    /** The user's sites whose name or host has [q] in it: a name that starts
     * with it first, then a host that does, then the rest; all of them, in
     * the app's order, when nothing is typed. */
    fun sites(snapshot: HomeWidgetSnapshot, q: String): List<WidgetSite> {
        if (q.isEmpty()) return snapshot.sites
        val needle = q.lowercase()
        fun rank(s: WidgetSite): Int {
            val name = s.name.lowercase()
            val host = s.host.lowercase().removePrefix("www.")
            return when {
                name.startsWith(needle) -> 0
                host.startsWith(needle) -> 1
                name.contains(needle) -> 2
                host.contains(needle) -> 3
                else -> 9
            }
        }
        return snapshot.sites.map { it to rank(it) }.filter { it.second < 9 }.sortedBy { it.second }.map { it.first }
    }

    /** The https address [q] names, when it reads as one: no spaces, and a
     * scheme or a dot between two labels. */
    fun address(q: String): String? {
        if (q.any { it.isWhitespace() }) return null
        val lower = q.lowercase()
        if (lower.startsWith("https://") || lower.startsWith("http://")) return q
        val host = q.substringBefore('/')
        val labels = host.split('.')
        if (labels.size < 2 || labels.any { it.isEmpty() }) return null
        if (labels.last().length < 2 || !labels.last().all { it.isLetter() }) return null
        return "https://$q"
    }

    /** [text] with the first occurrence of [q] in bold. */
    fun bold(text: String, q: String): CharSequence {
        if (q.isEmpty()) return text
        val at = text.lowercase().indexOf(q.lowercase())
        if (at < 0) return text
        return SpannableString(text).apply {
            setSpan(StyleSpan(Typeface.BOLD), at, at + q.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
    }
}
