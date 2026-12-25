package eu.kanade.tachiyomi.network.interceptor

import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import java.io.EOFException
import java.io.IOException
import java.net.ConnectException
import java.net.ProtocolException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.security.cert.CertificateException
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLPeerUnverifiedException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertSame
import kotlin.test.assertTrue

class TransientTlsRetryInterceptorTest {
    private fun okResponse(request: Request): Response =
        Response
            .Builder()
            .request(request)
            .protocol(Protocol.HTTP_2)
            .code(200)
            .message("OK")
            .body("ok".toResponseBody("text/plain".toMediaType()))
            .build()

    @Test
    fun `GET with terminated handshake retries and succeeds on second attempt`() {
        val attempts = AtomicInteger(0)
        val delays = mutableListOf<Long>()
        val client =
            OkHttpClient
                .Builder()
                .addInterceptor(
                    TransientTlsRetryInterceptor(
                        backoffMillis = longArrayOf(250L, 600L),
                        sleep = { delays += it },
                    ),
                ).addInterceptor { chain ->
                    if (attempts.incrementAndGet() == 1) {
                        throw SSLHandshakeException("Remote host terminated the handshake")
                    }
                    okResponse(chain.request())
                }.build()

        val request = Request.Builder().url("https://example.com/api/v1/manga?token=secret").build()
        val response = client.newCall(request).execute()

        response.use {
            assertEquals(200, it.code)
            assertEquals("ok", it.body.string())
        }
        assertEquals(2, attempts.get())
        assertEquals(listOf(250L), delays)
    }

    @Test
    fun `HEAD with terminated handshake retries and succeeds on third attempt`() {
        val attempts = AtomicInteger(0)
        val delays = mutableListOf<Long>()
        val client =
            OkHttpClient
                .Builder()
                .addInterceptor(
                    TransientTlsRetryInterceptor(
                        backoffMillis = longArrayOf(250L, 600L),
                        sleep = { delays += it },
                    ),
                ).addInterceptor { chain ->
                    if (attempts.incrementAndGet() < 3) {
                        throw SSLHandshakeException("Remote host terminated the handshake")
                    }
                    okResponse(chain.request())
                }.build()

        val request = Request.Builder().url("https://example.com/image.jpg").head().build()
        val response = client.newCall(request).execute()

        response.use {
            assertEquals(200, it.code)
        }
        assertEquals(3, attempts.get())
        assertEquals(listOf(250L, 600L), delays)
    }

    @Test
    fun `exhausting retries rethrows the last exception`() {
        val attempts = AtomicInteger(0)
        val delays = mutableListOf<Long>()
        val last = SSLHandshakeException("Remote host terminated the handshake (attempt 3)")
        val client =
            OkHttpClient
                .Builder()
                .addInterceptor(
                    TransientTlsRetryInterceptor(
                        backoffMillis = longArrayOf(250L, 600L),
                        sleep = { delays += it },
                    ),
                ).addInterceptor {
                    val attempt = attempts.incrementAndGet()
                    if (attempt == 3) {
                        throw last
                    }
                    throw SSLHandshakeException("Remote host terminated the handshake (attempt $attempt)")
                }.build()

        val request = Request.Builder().url("https://example.com/page/1").build()
        val thrown =
            assertFailsWith<SSLHandshakeException> {
                client.newCall(request).execute()
            }

        assertSame(last, thrown)
        assertEquals(3, attempts.get())
        assertEquals(listOf(250L, 600L), delays)
    }

    @Test
    fun `SSLPeerUnverifiedException and CertificateException do not retry`() {
        val cases =
            listOf(
                SSLPeerUnverifiedException("Hostname example.com not verified"),
                SSLHandshakeException("Certificate error").apply {
                    initCause(CertificateException("expired"))
                },
                SSLHandshakeException("PKIX path building failed: unable to find valid certification path"),
            )

        for (error in cases) {
            val attempts = AtomicInteger(0)
            val delays = mutableListOf<Long>()
            val client =
                OkHttpClient
                    .Builder()
                    .addInterceptor(
                        TransientTlsRetryInterceptor(
                            backoffMillis = longArrayOf(250L, 600L),
                            sleep = { delays += it },
                        ),
                    ).addInterceptor {
                        attempts.incrementAndGet()
                        throw error
                    }.build()

            val request = Request.Builder().url("https://example.com/page").build()
            val thrown =
                assertFailsWith<IOException> {
                    client.newCall(request).execute()
                }

            assertSame(error, thrown)
            assertEquals(1, attempts.get(), "Should not retry for ${error::class.simpleName}: ${error.message}")
            assertTrue(delays.isEmpty())
        }
    }

    @Test
    fun `POST with SSLHandshakeException does not retry`() {
        val attempts = AtomicInteger(0)
        val delays = mutableListOf<Long>()
        val error = SSLHandshakeException("Remote host terminated the handshake")
        val client =
            OkHttpClient
                .Builder()
                .addInterceptor(
                    TransientTlsRetryInterceptor(
                        backoffMillis = longArrayOf(250L, 600L),
                        sleep = { delays += it },
                    ),
                ).addInterceptor {
                    attempts.incrementAndGet()
                    throw error
                }.build()

        val request =
            Request
                .Builder()
                .url("https://example.com/api/v1/submit")
                .post("{}".toRequestBody("application/json".toMediaType()))
                .build()
        val thrown =
            assertFailsWith<SSLHandshakeException> {
                client.newCall(request).execute()
            }

        assertSame(error, thrown)
        assertEquals(1, attempts.get())
        assertTrue(delays.isEmpty())
    }

    @Test
    fun `canceled call does not retry`() {
        val attempts = AtomicInteger(0)
        val delays = mutableListOf<Long>()
        val error = SSLHandshakeException("Remote host terminated the handshake")
        val client =
            OkHttpClient
                .Builder()
                .addInterceptor(
                    TransientTlsRetryInterceptor(
                        backoffMillis = longArrayOf(250L, 600L),
                        sleep = { delays += it },
                    ),
                ).addInterceptor { chain ->
                    attempts.incrementAndGet()
                    chain.call().cancel()
                    throw error
                }.build()

        val request = Request.Builder().url("https://example.com/page").build()
        assertFailsWith<IOException> {
            client.newCall(request).execute()
        }

        assertEquals(1, attempts.get())
        assertTrue(delays.isEmpty())
    }

    @Test
    fun `classifies transient and non-transient failures accurately`() {
        assertTrue(TransientTlsRetryInterceptor.isTransientTlsOrReset(SSLHandshakeException("Remote host terminated the handshake")))
        assertTrue(TransientTlsRetryInterceptor.isTransientTlsOrReset(EOFException("SSL peer shut down incorrectly")))
        assertTrue(TransientTlsRetryInterceptor.isTransientTlsOrReset(SocketException("Connection reset")))
        assertTrue(
            TransientTlsRetryInterceptor.isTransientTlsOrReset(
                ConnectException("Software caused connection abort"),
            ),
        )
        assertTrue(TransientTlsRetryInterceptor.isTransientTlsOrReset(ProtocolException("unexpected end of stream")))

        assertFalse(TransientTlsRetryInterceptor.isTransientTlsOrReset(UnknownHostException("example.com")))
        assertFalse(TransientTlsRetryInterceptor.isTransientTlsOrReset(SocketTimeoutException("Read timed out")))
        assertFalse(TransientTlsRetryInterceptor.isTransientTlsOrReset(ConnectException("Connection refused")))
        assertFalse(TransientTlsRetryInterceptor.isTransientTlsOrReset(IOException("disk full")))
    }
}
