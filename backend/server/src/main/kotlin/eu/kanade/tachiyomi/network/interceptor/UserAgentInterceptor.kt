package eu.kanade.tachiyomi.network.interceptor

import okhttp3.Interceptor
import okhttp3.Response

class UserAgentInterceptor(
    private val userAgentProvider: () -> String,
    private val forceOverrideProvider: () -> Boolean = { false },
) : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val originalRequest = chain.request()
        val configuredUserAgent = userAgentProvider().trim()
        val shouldReplace =
            if (forceOverrideProvider()) {
                configuredUserAgent.isNotEmpty()
            } else {
                originalRequest.header("User-Agent").isNullOrEmpty() && configuredUserAgent.isNotEmpty()
            }

        return if (shouldReplace) {
            val newRequest =
                originalRequest
                    .newBuilder()
                    .header("User-Agent", configuredUserAgent)
                    .build()
            chain.proceed(newRequest)
        } else {
            chain.proceed(originalRequest)
        }
    }
}
