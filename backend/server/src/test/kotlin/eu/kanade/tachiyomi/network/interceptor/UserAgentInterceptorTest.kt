package eu.kanade.tachiyomi.network.interceptor

import android.content.Context
import android.content.SharedPreferences
import eu.kanade.tachiyomi.network.NetworkHelper
import io.mockk.every
import io.mockk.mockk
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import java.nio.file.Files
import kotlin.io.path.deleteIfExists
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class UserAgentInterceptorTest {
    private fun executeAndCaptureUserAgent(
        interceptor: UserAgentInterceptor,
        requestUserAgent: String?,
    ): String? {
        var capturedUa: String? = null
        val client =
            OkHttpClient
                .Builder()
                .addInterceptor(interceptor)
                .addInterceptor { chain ->
                    capturedUa = chain.request().header("User-Agent")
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
                .url("https://example.com/api")
                .apply {
                    if (requestUserAgent != null) {
                        header("User-Agent", requestUserAgent)
                    }
                }.build()

        client.newCall(request).execute().use {
            assertEquals(200, it.code)
        }
        return capturedUa
    }

    private fun newTestNetworkHelper(): NetworkHelper {
        val prefs = mockk<SharedPreferences>(relaxed = true)
        every { prefs.all } returns emptyMap()
        val context = mockk<Context>(relaxed = true)
        every { context.getSharedPreferences(any<String>(), any<Int>()) } returns prefs
        return NetworkHelper(context)
    }

    @Test
    fun `missing User-Agent gets default UA`() {
        val interceptor = UserAgentInterceptor(userAgentProvider = { "DefaultUA/1.0" })
        val captured = executeAndCaptureUserAgent(interceptor, requestUserAgent = null)
        assertEquals("DefaultUA/1.0", captured)
    }

    @Test
    fun `existing User-Agent is preserved when forceOverride is false`() {
        val interceptor =
            UserAgentInterceptor(
                userAgentProvider = { "DefaultUA/1.0" },
                forceOverrideProvider = { false },
            )
        val captured = executeAndCaptureUserAgent(interceptor, requestUserAgent = "ExtensionUA/2.0")
        assertEquals("ExtensionUA/2.0", captured)
    }

    @Test
    fun `existing User-Agent is replaced when forceOverride is true`() {
        val interceptor =
            UserAgentInterceptor(
                userAgentProvider = { "CustomForcedUA/3.0" },
                forceOverrideProvider = { true },
            )
        val captured = executeAndCaptureUserAgent(interceptor, requestUserAgent = "ExtensionUA/2.0")
        assertEquals("CustomForcedUA/3.0", captured)
    }

    @Test
    fun `setDefaultUserAgent blank resets to DEFAULT_USER_AGENT and persists round-trip`() {
        val tempDir = Files.createTempDirectory("yomihime-ua-test-")
        val storageFile = tempDir.resolve("user-agent.properties")
        try {
            val helper1 = newTestNetworkHelper()
            helper1.configureUserAgentStorage(storageFile)

            assertEquals(NetworkHelper.DEFAULT_USER_AGENT, helper1.defaultUserAgentProvider())
            assertEquals("", helper1.customUserAgentProvider())
            assertFalse(helper1.isForceOverrideUserAgent())

            val customUa = "Mozilla/5.0 YomihimeCustom/1.0"
            helper1.setDefaultUserAgent("  $customUa  ", forceOverride = true)
            assertEquals(customUa, helper1.defaultUserAgentProvider())
            assertEquals(customUa, helper1.customUserAgentProvider())
            assertTrue(helper1.isForceOverrideUserAgent())
            assertTrue(Files.exists(storageFile))

            val helper2 = newTestNetworkHelper()
            helper2.configureUserAgentStorage(storageFile)
            helper2.loadUserAgentSettings()
            assertEquals(customUa, helper2.defaultUserAgentProvider())
            assertEquals(customUa, helper2.customUserAgentProvider())
            assertTrue(helper2.isForceOverrideUserAgent())

            // Blank string resets to DEFAULT_USER_AGENT and persists cleared custom UA
            helper2.setDefaultUserAgent("   ", forceOverride = false)
            assertEquals(NetworkHelper.DEFAULT_USER_AGENT, helper2.defaultUserAgentProvider())
            assertEquals("", helper2.customUserAgentProvider())
            assertFalse(helper2.isForceOverrideUserAgent())

            val helper3 = newTestNetworkHelper()
            helper3.configureUserAgentStorage(storageFile)
            helper3.loadUserAgentSettings()
            assertEquals(NetworkHelper.DEFAULT_USER_AGENT, helper3.defaultUserAgentProvider())
            assertEquals("", helper3.customUserAgentProvider())
            assertFalse(helper3.isForceOverrideUserAgent())
        } finally {
            storageFile.deleteIfExists()
            Files.deleteIfExists(tempDir)
        }
    }
}
