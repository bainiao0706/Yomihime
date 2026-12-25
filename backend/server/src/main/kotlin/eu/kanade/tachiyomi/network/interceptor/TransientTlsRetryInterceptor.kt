package eu.kanade.tachiyomi.network.interceptor

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import io.github.oshai.kotlinlogging.KotlinLogging
import okhttp3.Interceptor
import okhttp3.Response
import java.io.EOFException
import java.io.IOException
import java.io.InterruptedIOException
import java.net.ConnectException
import java.net.ProtocolException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.security.cert.CertPathBuilderException
import java.security.cert.CertPathValidatorException
import java.security.cert.CertificateException
import javax.net.ssl.SSLException
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLPeerUnverifiedException

/**
 * Retries idempotent GET/HEAD requests a bounded number of times on transient TLS handshake
 * or connection-reset failures.
 *
 * Installed as an application interceptor after [UncaughtExceptionInterceptor],
 * [UserAgentInterceptor], and [CloudflareInterceptor] so it wraps OkHttp's connection setup
 * (including `ConnectPlan.connectTls`) without re-running Cloudflare challenge resolution or
 * stalling on non-retryable certificate/DNS/timeout errors.
 */
class TransientTlsRetryInterceptor(
    private val backoffMillis: LongArray = DEFAULT_BACKOFF_MILLIS,
    private val sleep: (Long) -> Unit = { Thread.sleep(it) },
) : Interceptor {
    private val logger = KotlinLogging.logger {}

    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val call = chain.call()

        if (request.method !in RETRYABLE_METHODS) {
            return chain.proceed(request)
        }

        val maxAttempts = backoffMillis.size + 1
        var attempt = 0
        while (true) {
            try {
                return chain.proceed(request)
            } catch (e: IOException) {
                val canRetry = attempt < backoffMillis.size && !call.isCanceled() && isTransientTlsOrReset(e)
                if (!canRetry) {
                    throw e
                }

                val delayMs = backoffMillis[attempt]
                val nextAttempt = attempt + 2
                logger.debug {
                    "Retrying ${request.method} ${request.url.host}${request.url.encodedPath} " +
                        "(attempt $nextAttempt/$maxAttempts) after ${delayMs}ms due to ${e::class.simpleName}: ${e.message}"
                }

                if (delayMs > 0L) {
                    try {
                        sleep(delayMs)
                    } catch (_: InterruptedException) {
                        Thread.currentThread().interrupt()
                        throw e
                    }
                }

                if (call.isCanceled()) {
                    throw e
                }

                attempt++
            }
        }
    }

    companion object {
        internal val DEFAULT_BACKOFF_MILLIS = longArrayOf(250L, 600L)
        private val RETRYABLE_METHODS = setOf("GET", "HEAD")
        private const val MAX_CAUSE_DEPTH = 16

        private val EXCLUDED_MESSAGE_FRAGMENTS =
            listOf(
                "pkix",
                "certification path",
                "certificate",
                "hostname not verified",
                "no subject alternative",
                "self-signed",
                "self signed",
                "untrusted",
            )

        private val TRANSIENT_RESET_FRAGMENTS =
            listOf(
                "terminated the handshake",
                "connection reset",
                "reset by peer",
                "broken pipe",
                "connection abort",
                "forcibly closed",
                "closed by peer",
                "unexpected end of stream",
            )

        internal fun isTransientTlsOrReset(error: Throwable): Boolean {
            val causes =
                generateSequence(error) { it.cause }
                    .take(MAX_CAUSE_DEPTH)
                    .toList()

            if (causes.any(::isExcludedFailure)) {
                return false
            }

            return causes.any(::isRetryableCause)
        }

        private fun isExcludedFailure(error: Throwable): Boolean {
            if (
                error is SSLPeerUnverifiedException ||
                error is CertificateException ||
                error is CertPathValidatorException ||
                error is CertPathBuilderException ||
                error is UnknownHostException ||
                error is SocketTimeoutException ||
                error is InterruptedIOException
            ) {
                return true
            }

            val message = error.message?.lowercase() ?: return false
            return EXCLUDED_MESSAGE_FRAGMENTS.any { it in message }
        }

        private fun isRetryableCause(error: Throwable): Boolean {
            if (error is SSLHandshakeException || error is EOFException) {
                return true
            }

            if (
                error is SocketException ||
                error is ConnectException ||
                error is ProtocolException ||
                error is SSLException
            ) {
                val message = error.message?.lowercase() ?: return false
                return TRANSIENT_RESET_FRAGMENTS.any { it in message }
            }

            return false
        }
    }
}
