package eu.kanade.tachiyomi.network.interceptor

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import okhttp3.Interceptor
import okhttp3.Response
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

/**
 * Legitimate conservative request mode to reduce accidental rate-limit / WAF triggers.
 *
 * When enabled, it:
 * 1. Fills missing browser-consistent headers (without overwriting explicit source headers).
 * 2. Applies a configurable per-host minimum request interval (optionally skipping images).
 *
 * It does NOT solve, automate, or bypass CAPTCHAs or anti-bot challenges.
 */
class ConservativeRequestInterceptor(
    private val enabledProvider: () -> Boolean,
    private val minIntervalMsProvider: () -> Long,
    private val throttleImagesProvider: () -> Boolean = { false },
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    private val sleeper: (Long) -> Unit = { Thread.sleep(it) },
) : Interceptor {
    private val hostLocks = ConcurrentHashMap<String, Any>()
    private val hostLastRequestAtMs = ConcurrentHashMap<String, Long>()

    override fun intercept(chain: Interceptor.Chain): Response {
        val original = chain.request()
        if (!enabledProvider()) {
            return chain.proceed(original)
        }

        val host = original.url.host.lowercase(Locale.ROOT)
        if (host.isEmpty() || isLoopbackHost(host)) {
            return chain.proceed(original)
        }

        val isImage = isImageRequest(original.url.encodedPath, original.header("Accept"))
        val minIntervalMs = minIntervalMsProvider().coerceIn(0L, MAX_INTERVAL_MS)
        if (minIntervalMs > 0L && (!isImage || throttleImagesProvider())) {
            paceHost(host, minIntervalMs)
        }

        val builder = original.newBuilder()
        if (original.header("Accept-Language").isNullOrBlank()) {
            builder.header("Accept-Language", DEFAULT_ACCEPT_LANGUAGE)
        }
        if (isImage) {
            if (original.header("Accept").isNullOrBlank()) {
                builder.header("Accept", DEFAULT_IMAGE_ACCEPT)
            }
            if (original.header("Sec-Fetch-Dest").isNullOrBlank()) {
                builder.header("Sec-Fetch-Dest", "image")
            }
            if (original.header("Sec-Fetch-Mode").isNullOrBlank()) {
                builder.header("Sec-Fetch-Mode", "no-cors")
            }
            if (original.header("Sec-Fetch-Site").isNullOrBlank()) {
                builder.header("Sec-Fetch-Site", "cross-site")
            }
        } else {
            if (original.header("Accept").isNullOrBlank()) {
                builder.header("Accept", DEFAULT_DOCUMENT_ACCEPT)
            }
            if (original.header("Sec-Fetch-Dest").isNullOrBlank()) {
                builder.header("Sec-Fetch-Dest", "document")
            }
            if (original.header("Sec-Fetch-Mode").isNullOrBlank()) {
                builder.header("Sec-Fetch-Mode", "navigate")
            }
            if (original.header("Sec-Fetch-Site").isNullOrBlank()) {
                builder.header("Sec-Fetch-Site", "same-origin")
            }
            if (original.header("Upgrade-Insecure-Requests").isNullOrBlank()) {
                builder.header("Upgrade-Insecure-Requests", "1")
            }
        }

        return chain.proceed(builder.build())
    }

    private fun paceHost(
        host: String,
        minIntervalMs: Long,
    ) {
        val lock = hostLocks.computeIfAbsent(host) { Any() }
        synchronized(lock) {
            val now = clockMs()
            val last = hostLastRequestAtMs[host]
            if (last != null) {
                val elapsed = now - last
                if (elapsed < minIntervalMs) {
                    try {
                        sleeper(minIntervalMs - elapsed)
                    } catch (_: InterruptedException) {
                        Thread.currentThread().interrupt()
                    }
                }
            }
            hostLastRequestAtMs[host] = clockMs()
        }
    }

    companion object {
        const val DEFAULT_MIN_INTERVAL_MS = 800L
        const val MAX_INTERVAL_MS = 5000L

        private const val DEFAULT_ACCEPT_LANGUAGE = "zh-CN,zh;q=0.9,zh-TW;q=0.8,en;q=0.6"
        private const val DEFAULT_DOCUMENT_ACCEPT =
            "text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8"
        private const val DEFAULT_IMAGE_ACCEPT =
            "image/webp,image/png,image/jpeg,image/*;q=0.8"

        private val IMAGE_EXTENSIONS = listOf(".avif", ".webp", ".jpg", ".jpeg", ".png", ".gif", ".bmp")

        private fun isLoopbackHost(host: String): Boolean =
            host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"

        private fun isImageRequest(
            encodedPath: String,
            acceptHeader: String?,
        ): Boolean {
            if (acceptHeader != null && acceptHeader.lowercase(Locale.ROOT).contains("image/")) {
                return true
            }
            val lower = encodedPath.lowercase(Locale.ROOT)
            return IMAGE_EXTENSIONS.any { lower.endsWith(it) }
        }
    }
}
