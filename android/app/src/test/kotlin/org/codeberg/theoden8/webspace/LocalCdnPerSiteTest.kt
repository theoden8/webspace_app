// JVM unit tests for the per-site LocalCDN gate (LCDN-007): the cache is
// app-wide, so the interceptor's own flag is the only thing that keeps a site
// that turned LocalCDN off from being served from it.
package org.codeberg.theoden8.webspace

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test
import java.io.File

class LocalCdnPerSiteTest {

    private val url = "https://cdn.jsdelivr.net/npm/jquery@3.7.1/dist/jquery.min.js"
    private val pattern =
        Regex("""^https://cdn\.jsdelivr\.net/npm/([^@/]+)@([^/]+)/(.+)$""")
    private val tables = LocalCdnTables()
    private val replaced = mutableListOf<String>()

    @Before
    fun cacheOneFile() {
        val cached = File.createTempFile("jquery", ".js").apply {
            writeText("/* cached */")
            deleteOnExit()
        }
        tables.patterns = listOf(pattern)
        tables.index = mapOf("jquery/3.7.1/dist/jquery.min.js" to cached.path)
    }

    private val asked = mutableListOf<String>()

    private fun interceptor(
        localCdnEnabled: Boolean,
        fetched: (String) -> File? = { null },
    ) = FastSubresourceInterceptor(
        dnsBlocklist = DnsHostBlocklist(),
        localCdnEnabled = localCdnEnabled,
        cdnTables = tables,
        onBlockChecked = {},
        onCdnReplaced = { replaced += it.cacheKey },
        fetchMiss = { key -> asked += key; fetched(key) },
        onLog = { _, _ -> },
    )

    @Test
    fun enabledSite_isServedFromTheCache() {
        assertNotNull(interceptor(localCdnEnabled = true).localCdnResponse(url))
        assertEquals(listOf("jquery/3.7.1/dist/jquery.min.js"), replaced)
    }

    // A fetch(), an XHR or a <script crossorigin> for the URL reads the copy
    // across origins as it would the CDN's (LCDN-013).
    @Test
    fun aCachedCopy_answersCrossOriginReads() {
        val hit = interceptor(localCdnEnabled = true).localCdnHit(url)
        assertNotNull(hit)
        assertEquals(mapOf("Access-Control-Allow-Origin" to "*"), hit!!.headers)
        assertEquals("jquery/3.7.1/dist/jquery.min.js", hit.cacheKey)
    }

    @Test
    fun disabledSite_goesToTheNetwork() {
        assertNull(interceptor(localCdnEnabled = false).localCdnResponse(url))
        assertEquals(emptyList<String>(), replaced)
    }

    @Test
    fun aSettingsEdit_movesAnAttachedInterceptor() {
        val attached = interceptor(localCdnEnabled = true)
        attached.localCdnEnabled = false
        assertNull(attached.localCdnResponse(url))
        attached.localCdnEnabled = true
        assertNotNull(attached.localCdnResponse(url))
    }

    @Test
    fun emptyTables_goToTheNetwork() {
        tables.index = emptyMap()
        assertNull(interceptor(localCdnEnabled = true).localCdnResponse(url))
    }

    @Test
    fun uncachedUrl_goesToTheNetwork() {
        assertNull(interceptor(localCdnEnabled = true)
            .localCdnResponse("https://cdn.jsdelivr.net/npm/vue@3.4.0/dist/vue.js"))
    }

    private val vue = "https://cdn.jsdelivr.net/npm/vue@3.4.0/dist/vue.js"

    // A miss is asked of Dart, which fetches it from cdnjs through the site's
    // proxy; the copy it names is served as a cached one is (LCDN-005).
    @Test
    fun aMissDartFetched_isServedTheFetchedCopy() {
        val fetched = File.createTempFile("vue", ".js").apply {
            writeText("/* from cdnjs */")
            deleteOnExit()
        }
        val response = interceptor(localCdnEnabled = true, fetched = { fetched })
            .localCdnResponse(vue)
        assertNotNull(response)
        assertEquals(listOf("vue/3.4.0/dist/vue.js"), asked)
        assertEquals(listOf("vue/3.4.0/dist/vue.js"), replaced)
    }

    // The fetched copy answers cross-origin reads as a cached one does
    // (LCDN-013). Read off the hit: on the JVM WebResourceResponse is the
    // android.jar stub, whose getters return null.
    @Test
    fun aFetchedCopy_answersCrossOriginReads() {
        val fetched = File.createTempFile("vue", ".js").apply {
            writeText("/* from cdnjs */")
            deleteOnExit()
        }
        val hit = interceptor(localCdnEnabled = true, fetched = { fetched }).localCdnHit(vue)
        assertNotNull(hit)
        assertEquals(mapOf("Access-Control-Allow-Origin" to "*"), hit!!.headers)
        assertEquals("vue/3.4.0/dist/vue.js", hit.cacheKey)
    }

    // One Dart did not fetch reaches the CDN the page named (LCDN-003).
    @Test
    fun aMissDartLeft_goesToTheNetwork() {
        assertNull(interceptor(localCdnEnabled = true).localCdnResponse(vue))
        assertEquals(listOf("vue/3.4.0/dist/vue.js"), asked)
    }

    @Test
    fun aCachedCopy_isNeverAskedFor() {
        assertNotNull(interceptor(localCdnEnabled = true).localCdnResponse(url))
        assertEquals(emptyList<String>(), asked)
    }

    @Test
    fun aDisabledSite_neverAsksForAMiss() {
        assertNull(interceptor(localCdnEnabled = false).localCdnResponse(vue))
        assertEquals(emptyList<String>(), asked)
    }

    @Test
    fun noCacheAndNoSiteFetching_isInert() {
        tables.index = emptyMap()
        assertNull(interceptor(localCdnEnabled = true).localCdnResponse(vue))
        assertEquals(emptyList<String>(), asked)
        tables.fetchSites = setOf("a site")
        interceptor(localCdnEnabled = true).localCdnResponse(vue)
        assertEquals(listOf("vue/3.4.0/dist/vue.js"), asked)
    }
}
