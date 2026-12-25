package eu.kanade.tachiyomi.network.interceptor

import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class ImageAcceptNegotiationInterceptorTest {
    private fun executeAndCaptureAccept(acceptHeader: String?): String? {
        var capturedAccept: String? = null
        val client =
            OkHttpClient
                .Builder()
                .addInterceptor(ImageAcceptNegotiationInterceptor())
                .addInterceptor { chain ->
                    capturedAccept = chain.request().header("Accept")
                    Response
                        .Builder()
                        .request(chain.request())
                        .protocol(Protocol.HTTP_1_1)
                        .code(200)
                        .message("OK")
                        .body("ok".toResponseBody("text/plain".toMediaType()))
                        .build()
                }.build()

        val request =
            Request
                .Builder()
                .url("https://example.com/resource")
                .apply {
                    if (acceptHeader != null) {
                        header("Accept", acceptHeader)
                    }
                }.build()

        client.newCall(request).execute().use {
            assertEquals(200, it.code)
        }
        return capturedAccept
    }

    @Test
    fun `strips avif from bilimanga-style image accept header`() {
        val result = executeAndCaptureAccept("image/avif,image/webp,image/apng,image/*,*/*;q=0.8")
        assertEquals("image/webp,image/apng,image/*,*/*;q=0.8", result)
    }

    @Test
    fun `strips all unsupported image formats while preserving webp and non-image entries`() {
        val result =
            executeAndCaptureAccept(
                "image/webp,image/avif,image/jxl,image/heic,image/heic-sequence,video/*,*/*;q=0.8",
            )
        assertEquals("image/webp,video/*,*/*;q=0.8", result)
    }

    @Test
    fun `preserves non-image tokens on html navigation requests`() {
        val result =
            executeAndCaptureAccept(
                "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
            )
        assertEquals("text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8", result)
    }

    @Test
    fun `falls back gracefully when only image avif is accepted`() {
        val result = executeAndCaptureAccept("image/avif")
        assertEquals("image/webp,image/png,image/jpeg,image/*;q=0.8", result)
    }

    @Test
    fun `prepends supported concrete image types when only wildcard remains on image accept`() {
        val result = executeAndCaptureAccept("IMAGE/AVIF;q=0.9, image/heif;q=0.8, image/heif-sequence, image/*;q=0.5")
        assertEquals("image/webp,image/png,image/jpeg,image/*;q=0.5", result)
    }

    @Test
    fun `leaves non-image accept header unchanged`() {
        val result = executeAndCaptureAccept("application/json")
        assertEquals("application/json", result)
    }

    @Test
    fun `leaves request without accept header unchanged`() {
        val result = executeAndCaptureAccept(null)
        assertNull(result)
    }
}
