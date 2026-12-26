package com.thodstein.omniforge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class ProviderContractTest {
    @Test
    fun constantsMatchContract() {
        assertEquals("com.thodstein.omniforge.provider", ProviderContract.AUTHORITY)
        assertEquals("com.thodstein.omniforge.permission.READ_RESULTS", ProviderContract.READ_PERMISSION)
        assertEquals("health", ProviderContract.PATH_HEALTH)
        assertEquals("jobs", ProviderContract.PATH_JOBS)
        assertEquals("presets", ProviderContract.PATH_PRESETS)
        assertEquals("search", ProviderContract.PATH_SEARCH)
        assertEquals("q", ProviderContract.QUERY_PARAM_Q)
        assertEquals("ok", ProviderContract.STATUS_OK)
        assertEquals("not_ready", ProviderContract.STATUS_NOT_READY)
        assertEquals("BAD_ARGS", ProviderContract.ERROR_BAD_ARGS)
        assertEquals("UNSUPPORTED", ProviderContract.ERROR_UNSUPPORTED)
        assertEquals("content://com.thodstein.omniforge.provider", ProviderContract.baseUri())
    }

    @Test
    fun columnsMatchContract() {
        assertEquals(listOf("status", "version"), ProviderContract.HEALTH_COLUMNS)
        assertEquals(
            listOf(
                "_id",
                "kind",
                "status",
                "progress",
                "stage",
                "error",
                "created_at",
                "finished_at",
                "outputs_json",
            ),
            ProviderContract.JOB_COLUMNS,
        )
        assertEquals(
            listOf("_id", "name", "description", "is_favorite", "graph_json"),
            ProviderContract.PRESET_COLUMNS,
        )
        assertEquals(listOf("_id", "path", "title", "snippet", "rank"), ProviderContract.SEARCH_COLUMNS)
        assertEquals(ProviderContract.HEALTH_COLUMNS, ProviderContract.columnsFor(ProviderContract.ProviderPath.HEALTH))
        assertEquals(ProviderContract.JOB_COLUMNS, ProviderContract.columnsFor(ProviderContract.ProviderPath.JOBS))
        assertEquals(ProviderContract.JOB_COLUMNS, ProviderContract.columnsFor(ProviderContract.ProviderPath.JOB))
        assertEquals(
            ProviderContract.PRESET_COLUMNS,
            ProviderContract.columnsFor(ProviderContract.ProviderPath.PRESETS),
        )
        assertEquals(ProviderContract.SEARCH_COLUMNS, ProviderContract.columnsFor(ProviderContract.ProviderPath.SEARCH))
    }

    @Test
    fun mimeTypesAndBridgePaths() {
        assertEquals(
            "vnd.android.cursor.dir/vnd.omniforge.health",
            ProviderContract.mimeTypeFor(ProviderContract.ProviderPath.HEALTH),
        )
        assertEquals(
            "vnd.android.cursor.dir/vnd.omniforge.jobs",
            ProviderContract.mimeTypeFor(ProviderContract.ProviderPath.JOBS),
        )
        assertEquals(
            "vnd.android.cursor.item/vnd.omniforge.job",
            ProviderContract.mimeTypeFor(ProviderContract.ProviderPath.JOB),
        )
        assertEquals(
            "vnd.android.cursor.dir/vnd.omniforge.presets",
            ProviderContract.mimeTypeFor(ProviderContract.ProviderPath.PRESETS),
        )
        assertEquals(
            "vnd.android.cursor.dir/vnd.omniforge.search",
            ProviderContract.mimeTypeFor(ProviderContract.ProviderPath.SEARCH),
        )
        assertEquals("health", ProviderContract.bridgePath(ProviderContract.ProviderPath.HEALTH))
        assertEquals("jobs", ProviderContract.bridgePath(ProviderContract.ProviderPath.JOBS))
        assertEquals("job", ProviderContract.bridgePath(ProviderContract.ProviderPath.JOB))
        assertEquals("presets", ProviderContract.bridgePath(ProviderContract.ProviderPath.PRESETS))
        assertEquals("search", ProviderContract.bridgePath(ProviderContract.ProviderPath.SEARCH))
    }

    @Test
    fun uriBuildersProduceExpectedStrings() {
        assertEquals("content://com.thodstein.omniforge.provider/health", ProviderContract.healthUri())
        assertEquals("content://com.thodstein.omniforge.provider/jobs", ProviderContract.jobsUri())
        assertEquals("content://com.thodstein.omniforge.provider/jobs/job-1", ProviderContract.jobUri("job-1"))
        assertEquals("content://com.thodstein.omniforge.provider/presets", ProviderContract.presetsUri())
        assertEquals(
            "content://com.thodstein.omniforge.provider/search?q=%D0%B4%D0%BE%D0%B3%D0%BE%D0%B2%D0%BE%D1%80%202024",
            ProviderContract.searchUri("договор 2024"),
        )
        assertEquals(
            "content://com.thodstein.omniforge.provider/jobs/a%2Fb%20c",
            ProviderContract.jobUri(" a/b c "),
        )
    }

    @Test(expected = IllegalArgumentException::class)
    fun jobUriRejectsBlankId() {
        ProviderContract.jobUri("   ")
    }

    @Test
    fun matchRecognizesAllPaths() {
        assertEquals(
            ProviderContract.MatchedUri(ProviderContract.ProviderPath.HEALTH),
            ProviderContract.match(ProviderContract.healthUri()),
        )
        assertEquals(
            ProviderContract.MatchedUri(ProviderContract.ProviderPath.JOBS),
            ProviderContract.match(ProviderContract.jobsUri()),
        )
        assertEquals(
            ProviderContract.MatchedUri(ProviderContract.ProviderPath.JOB, jobId = "job-1"),
            ProviderContract.match(ProviderContract.jobUri("job-1")),
        )
        assertEquals(
            ProviderContract.MatchedUri(ProviderContract.ProviderPath.PRESETS),
            ProviderContract.match(ProviderContract.presetsUri()),
        )
        assertEquals(
            ProviderContract.MatchedUri(ProviderContract.ProviderPath.SEARCH, query = "договор 2024"),
            ProviderContract.match(ProviderContract.searchUri("договор 2024")),
        )
    }

    @Test
    fun matchDecodesJobIdAndSearchQuery() {
        val job = ProviderContract.match("content://com.thodstein.omniforge.provider/jobs/a%2Fb%20c")
        assertNotNull(job)
        assertEquals(ProviderContract.ProviderPath.JOB, job?.path)
        assertEquals("a/b c", job?.jobId)

        val plusQuery = ProviderContract.match("content://com.thodstein.omniforge.provider/search?q=hello+world")
        assertEquals("hello world", plusQuery?.query)

        val noQuery = ProviderContract.match("content://com.thodstein.omniforge.provider/search")
        assertEquals(ProviderContract.ProviderPath.SEARCH, noQuery?.path)
        assertEquals("", noQuery?.query)

        val otherParams =
            ProviderContract.match(
                "content://com.thodstein.omniforge.provider/search?limit=5&q=%D1%82%D0%B5%D1%81%D1%82&x=1",
            )
        assertEquals("тест", otherParams?.query)
    }

    @Test
    fun matchAcceptsQueryOnJobsAndIgnoresFragment() {
        assertEquals(
            ProviderContract.MatchedUri(ProviderContract.ProviderPath.JOBS),
            ProviderContract.match("content://com.thodstein.omniforge.provider/jobs?limit=1"),
        )
        assertEquals(
            ProviderContract.MatchedUri(ProviderContract.ProviderPath.JOB, jobId = "x"),
            ProviderContract.match("content://com.thodstein.omniforge.provider/jobs/x#frag"),
        )
    }

    @Test
    fun matchRejectsUnknownOrMalformedUris() {
        val rejected =
            listOf(
                null,
                "",
                "   ",
                "content://other.authority/jobs",
                "content://com.thodstein.omniforge.provider",
                "content://com.thodstein.omniforge.provider/",
                "content://com.thodstein.omniforge.provider/unknown",
                "content://com.thodstein.omniforge.provider/health/extra",
                "content://com.thodstein.omniforge.provider/presets/",
                "content://com.thodstein.omniforge.provider/jobs/",
                "content://com.thodstein.omniforge.provider/jobs//x",
                "content://com.thodstein.omniforge.provider/jobs/a/b",
                "content://com.thodstein.omniforge.provider/jobs/%20%20",
                "content://com.thodstein.omniforge.provider/jobs/%ZZ",
                "content://com.thodstein.omniforge.provider/jobs/%D0",
                "content://com.thodstein.omniforge.provider/jobs/%FF",
                "content://com.thodstein.omniforge.provider/search/extra",
                "http://com.thodstein.omniforge.provider/jobs",
                "com.thodstein.omniforge.provider/jobs",
            )
        for (uri in rejected) {
            assertNull("URI должен быть отклонён: $uri", ProviderContract.match(uri))
        }
    }

    @Test
    fun malformedSearchQueryFallsBackToEmptyString() {
        val matched = ProviderContract.match("content://com.thodstein.omniforge.provider/search?q=%ZZ")
        assertEquals(ProviderContract.ProviderPath.SEARCH, matched?.path)
        assertEquals("", matched?.query)
    }

    @Test
    fun encodeComponentUsesPercentEncoding() {
        assertEquals("A-Z_a.z~0", ProviderContract.encodeComponent("A-Z_a.z~0"))
        assertEquals("a%20b", ProviderContract.encodeComponent("a b"))
        assertEquals("100%25", ProviderContract.encodeComponent("100%"))
        assertEquals("%2B%26%3D%3F%23", ProviderContract.encodeComponent("+&=?#"))
        assertEquals("%D1%82%D0%B5%D1%81%D1%82", ProviderContract.encodeComponent("тест"))
    }
}
