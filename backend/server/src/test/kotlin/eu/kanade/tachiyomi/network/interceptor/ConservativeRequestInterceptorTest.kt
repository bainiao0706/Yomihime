package eu.kanade.tachiyomi.network.interceptor

import eu.kanade.tachiyomi.network.NetworkHelper
import io.mockk.every
import io.mockk.mockk
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import java.nio.file.Path
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ConservativeRequestInterceptorTest {
    private fun executeWith(
        interceptor: ConservativeRequestInterceptor,
        request: Request,
    ): Request {
        var captured: Request? = null
        val client =
            OkHttpClient
                .Builder()
                .addInterceptor(interceptor)
                .addInterceptor { chain ->
                    captured = chain.request()
                    Response
                        .Builder()
                        .request(chain.request())
                        .protocol(Protocol.HTTP_1_1)
                        .code(200)
                        .message("OK")
                        .body("ok".toResponseBody("text/plain".toMediaType()))
                        .build()
                }.build()
        client.newCall(request).execute().close()
        return requireNotNull(captured)
    }

    @Test
    fun `does nothing when disabled`() {
        val sleeps = mutableListOf<Long>()
        val interceptor =
            ConservativeRequestInterceptor(
                enabledProvider = { false },
                minIntervalMsProvider = { 1000L },
                sleeper = { sleeps.add(it) },
            )
        val req = Request.Builder().url("https://example.com/page").build()
        val captured = executeWith(interceptor, req)
        assertNull(captured.header("Sec-Fetch-Mode"))
        assertTrue(sleeps.isEmpty())
    }

    @Test
    fun `adds consistent document headers without overriding explicit ones`() {
        val interceptor =
            ConservativeRequestInterceptor(
                enabledProvider = { true },
                minIntervalMsProvider = { 0L },
            )
        val req =
            Request
                .Builder()
                .url("https://example.com/detail/1.html")
                .header("Accept-Language", "ja-JP")
                .build()
        val captured = executeWith(interceptor, req)
        assertEquals("ja-JP", captured.header("Accept-Language"))
        assertEquals("document", captured.header("Sec-Fetch-Dest"))
        assertEquals("navigate", captured.header("Sec-Fetch-Mode"))
        assertEquals("same-origin", captured.header("Sec-Fetch-Site"))
        assertEquals("1", captured.header("Upgrade-Insecure-Requests"))
    }

    @Test
    fun `skips throttling for images unless throttleImages enabled`() {
        var now = 1000L
        val sleeps = mutableListOf<Long>()
        var throttleImages = false
        val interceptor =
            ConservativeRequestInterceptor(
                enabledProvider = { true },
                minIntervalMsProvider = { 800L },
                throttleImagesProvider = { throttleImages },
                clockMs = { now },
                sleeper = {
                    sleeps.add(it)
                    now += it
                },
            )
        val docReq = Request.Builder().url("https://example.com/1").build()
        executeWith(interceptor, docReq)
        now += 200L
        executeWith(interceptor, docReq)
        assertEquals(listOf(600L), sleeps)

        val imgReq =
            Request
                .Builder()
                .url("https://example.com/page.avif")
                .header("Accept", "image/webp,*/*")
                .build()
        executeWith(interceptor, imgReq)
        assertEquals(1, sleeps.size)

        throttleImages = true
        now += 100L
        executeWith(interceptor, imgReq)
        assertEquals(2, sleeps.size)
        assertEquals(700L, sleeps[1])
    }

    @Test
    fun `skips loopback hosts`() {
        val interceptor =
            ConservativeRequestInterceptor(
                enabledProvider = { true },
                minIntervalMsProvider = { 1000L },
            )
        val req = Request.Builder().url("http://127.0.0.1:4567/api/graphql").build()
        val captured = executeWith(interceptor, req)
        assertNull(captured.header("Sec-Fetch-Dest"))
    }

    @Test
    fun `persists cloudflare policy across NetworkHelper instances`(
        @TempDir tempDir: Path,
    ) {
        val storage = tempDir.resolve("cloudflare-policy.properties")
        val ctx = mockk<android.content.Context>(relaxed = true)
        every { ctx.getSharedPreferences(any<String>(), any<Int>()) } returns mockk(relaxed = true)

        val first = NetworkHelper(ctx)
        first.configureCloudflarePolicyStorage(storage)
        first.setCloudflarePolicy(conservativeMode = true, minIntervalMs = 1500L, throttleImages = true)

        val second = NetworkHelper(ctx)
        second.configureCloudflarePolicyStorage(storage)
        second.loadCloudflarePolicySettings()
        assertEquals(true, second.isCloudflareConservativeMode())
        assertEquals(1500L, second.getCloudflareMinIntervalMs())
        assertEquals(true, second.isCloudflareThrottleImages())
    }
}
