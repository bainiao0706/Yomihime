package eu.kanade.tachiyomi.network.interceptor

import okhttp3.Interceptor
import okhttp3.Response

class ImageAcceptNegotiationInterceptor : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val originalRequest = chain.request()
        val acceptHeaders = originalRequest.headers("Accept")
        if (acceptHeaders.isEmpty()) {
            return chain.proceed(originalRequest)
        }

        val combinedAccept =
            if (acceptHeaders.size == 1) {
                acceptHeaders[0]
            } else {
                acceptHeaders.joinToString(",")
            }

        val negotiated = negotiateAcceptHeader(combinedAccept)
        return if (negotiated == null) {
            chain.proceed(originalRequest)
        } else {
            val newRequest =
                originalRequest
                    .newBuilder()
                    .header("Accept", negotiated)
                    .build()
            chain.proceed(newRequest)
        }
    }

    companion object {
        internal const val FALLBACK_IMAGE_ACCEPT = "image/webp,image/png,image/jpeg,image/*;q=0.8"
        private const val FALLBACK_IMAGE_PREFIX = "image/webp,image/png,image/jpeg,"

        internal val UNSUPPORTED_IMAGE_TYPES =
            setOf(
                "image/avif",
                "image/jxl",
                "image/heic",
                "image/heic-sequence",
                "image/heif",
                "image/heif-sequence",
            )

        private val SUPPORTED_CONCRETE_IMAGE_TYPES =
            setOf(
                "image/webp",
                "image/png",
                "image/jpeg",
                "image/jpg",
                "image/gif",
                "image/apng",
            )

        /**
         * Returns a rewritten `Accept` header value when any unsupported image MIME type is present,
         * or `null` when the original header should be passed through unchanged.
         */
        internal fun negotiateAcceptHeader(acceptHeader: String?): String? {
            if (acceptHeader.isNullOrBlank()) {
                return null
            }

            val lower = acceptHeader.lowercase()
            if (UNSUPPORTED_IMAGE_TYPES.none { lower.contains(it) }) {
                return null
            }

            val entries =
                acceptHeader
                    .split(',')
                    .map { it.trim() }
                    .filter { it.isNotEmpty() }

            var removedAny = false
            val kept = mutableListOf<String>()
            val keptMimeTypes = mutableListOf<String>()

            for (entry in entries) {
                val mimeType = entry.substringBefore(';').trim().lowercase()
                if (mimeType in UNSUPPORTED_IMAGE_TYPES) {
                    removedAny = true
                } else {
                    kept += entry
                    keptMimeTypes += mimeType
                }
            }

            if (!removedAny) {
                return null
            }

            if (kept.isEmpty()) {
                return FALLBACK_IMAGE_ACCEPT
            }

            val isPureImageAccept = keptMimeTypes.all { it.startsWith("image/") || it == "*/*" }
            val hasConcreteSupportedFormat = keptMimeTypes.any { it in SUPPORTED_CONCRETE_IMAGE_TYPES }

            return if (isPureImageAccept && !hasConcreteSupportedFormat) {
                FALLBACK_IMAGE_PREFIX + kept.joinToString(",")
            } else {
                kept.joinToString(",")
            }
        }
    }
}
