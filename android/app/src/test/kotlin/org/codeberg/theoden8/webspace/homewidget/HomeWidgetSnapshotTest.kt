package org.codeberg.theoden8.webspace.homewidget

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * HSW-008: the Kotlin reader takes the snapshot the Dart engine builds, as
 * `test/fixtures/home_widget_snapshot.json` holds it; the Dart test holds the
 * engine to the same file, and the Swift reader's test reads it too.
 */
class HomeWidgetSnapshotTest {
    private val fixture = File("../../test/fixtures/home_widget_snapshot.json").readText()

    @Test
    fun readsEveryFactTheEngineDecided() {
        val s = HomeWidgetSnapshot.parse(fixture)
        assertNotNull("the fixture's version is the reader's", s)
        s!!
        assertEquals("dark", s.theme)
        assertEquals("w-social", s.selected)
        assertEquals("webspace://search", s.searchLink)
        assertEquals("an incognito site is named as any other", listOf("s-mastodon", "s-ddg", "s-secret"), s.sites.map { it.id })
        val m = s.site("s-mastodon")!!
        assertEquals("M", m.letter)
        assertEquals(3, m.unread)
        assertEquals(true, m.running)
        assertEquals("webspace://site?id=s-mastodon", m.link)
        assertEquals(4284139395L.toInt(), m.color)
        assertNull(s.site("s-ddg")!!.unread)
        assertEquals(listOf("s-mastodon"), s.space("w-social")!!.siteIds)
        assertEquals("webspace://webspace?id=w-social", s.space("w-social")!!.link)
        val all = s.space("__all_webspace__")
        assertEquals("what fits keeps the app's order", listOf("s-mastodon", "s-ddg", "s-secret"), s.sitesOf(all, room = 3).map { it.id })
        assertEquals("what does not fit is most recent first", listOf("s-ddg", "s-mastodon", "s-secret"), s.sitesOf(all, room = 2).map { it.id })
        assertEquals(listOf("s-ddg", "s-mastodon"), s.searches.map { it.siteId })
        assertEquals(4279704354L.toInt(), s.dark.surface)
        assertEquals(listOf("s-ddg"), s.matching("duck").map { it.id })
        assertEquals(listOf("s-mastodon"), s.matching("SOCIAL").map { it.id })
    }

    @Test
    fun refusesAnotherVersion() {
        assertNull(HomeWidgetSnapshot.parse(fixture.replaceFirst("\"v\": 2", "\"v\": 99")))
    }
}
