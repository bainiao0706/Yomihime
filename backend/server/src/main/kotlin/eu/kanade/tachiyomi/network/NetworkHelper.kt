package eu.kanade.tachiyomi.network

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import android.content.Context
import eu.kanade.tachiyomi.network.interceptor.CloudflareInterceptor
import eu.kanade.tachiyomi.network.interceptor.ConservativeRequestInterceptor
import eu.kanade.tachiyomi.network.interceptor.ImageAcceptNegotiationInterceptor
import eu.kanade.tachiyomi.network.interceptor.TransientTlsRetryInterceptor
import eu.kanade.tachiyomi.network.interceptor.UncaughtExceptionInterceptor
import eu.kanade.tachiyomi.network.interceptor.UserAgentInterceptor
import io.github.oshai.kotlinlogging.KotlinLogging
import kotlinx.coroutines.DelicateCoroutinesApi
import kotlinx.coroutines.GlobalScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.launchIn
import kotlinx.coroutines.flow.onEach
import okhttp3.Cache
import okhttp3.Dispatcher
import okhttp3.OkHttpClient
import okhttp3.logging.HttpLoggingInterceptor
import suwayomi.tachidesk.manga.impl.util.source.GetSource
import suwayomi.tachidesk.server.ApplicationDirs
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import java.net.CookieHandler
import java.net.CookieManager
import java.net.CookiePolicy
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.Paths
import java.nio.file.StandardCopyOption
import java.util.Properties
import java.util.concurrent.TimeUnit

class NetworkHelper(
    context: Context,
) {
    //    private val preferences: PreferencesHelper by injectLazy()

//    private val cacheDir = File(context.cacheDir, "network_cache")

//    private val cacheSize = 5L * 1024 * 1024 // 5 MiB

    // Tachidesk -->
    val cookieStore = PersistentCookieStore(context)

    init {
        CookieHandler.setDefault(
            CookieManager(cookieStore, CookiePolicy.ACCEPT_ALL),
        )
    }
    // Tachidesk <--

    private val logger = KotlinLogging.logger {}

    private val userAgent = MutableStateFlow(DEFAULT_USER_AGENT)
    val userAgentFlow = userAgent.asStateFlow()

    private val customUserAgent = MutableStateFlow("")
    val customUserAgentFlow = customUserAgent.asStateFlow()

    private val forceOverrideUserAgent = MutableStateFlow(false)
    val forceOverrideUserAgentFlow = forceOverrideUserAgent.asStateFlow()

    private val cloudflareConservativeMode = MutableStateFlow(false)
    val cloudflareConservativeModeFlow = cloudflareConservativeMode.asStateFlow()

    private val cloudflareMinIntervalMs = MutableStateFlow(ConservativeRequestInterceptor.DEFAULT_MIN_INTERVAL_MS)
    val cloudflareMinIntervalMsFlow = cloudflareMinIntervalMs.asStateFlow()

    private val cloudflareThrottleImages = MutableStateFlow(false)
    val cloudflareThrottleImagesFlow = cloudflareThrottleImages.asStateFlow()

    @Volatile
    private var userAgentStorageFile: Path? = null

    @Volatile
    private var cloudflarePolicyStorageFile: Path? = null

    fun defaultUserAgentProvider(): String = userAgent.value

    fun customUserAgentProvider(): String = customUserAgent.value

    fun isForceOverrideUserAgent(): Boolean = forceOverrideUserAgent.value

    fun isCloudflareConservativeMode(): Boolean = cloudflareConservativeMode.value

    fun getCloudflareMinIntervalMs(): Long = cloudflareMinIntervalMs.value

    fun isCloudflareThrottleImages(): Boolean = cloudflareThrottleImages.value

    fun setCloudflarePolicy(
        conservativeMode: Boolean,
        minIntervalMs: Long = cloudflareMinIntervalMs.value,
        throttleImages: Boolean = cloudflareThrottleImages.value,
    ) {
        cloudflareConservativeMode.value = conservativeMode
        cloudflareMinIntervalMs.value = minIntervalMs.coerceIn(0L, ConservativeRequestInterceptor.MAX_INTERVAL_MS)
        cloudflareThrottleImages.value = throttleImages
        saveCloudflarePolicySettings()
    }

    fun configureCloudflarePolicyStorage(path: Path?) {
        cloudflarePolicyStorageFile = path
    }

    private fun resolveCloudflarePolicyStorageFile(): Path? {
        cloudflarePolicyStorageFile?.let { return it }
        val dataRoot = runCatching { Injekt.get<ApplicationDirs>().dataRoot }.getOrNull() ?: return null
        if (dataRoot.isBlank()) return null
        return Paths.get(dataRoot, CLOUDFLARE_POLICY_SETTINGS_FILE)
    }

    fun loadCloudflarePolicySettings() {
        val file = resolveCloudflarePolicyStorageFile() ?: return
        if (!Files.exists(file)) return
        runCatching {
            val props = Properties()
            Files.newBufferedReader(file, StandardCharsets.UTF_8).use { props.load(it) }
            val enabled = props.getProperty(PROP_CF_CONSERVATIVE_MODE)?.trim()?.toBooleanStrictOrNull() ?: false
            val interval =
                props
                    .getProperty(PROP_CF_MIN_INTERVAL_MS)
                    ?.trim()
                    ?.toLongOrNull()
                    ?.coerceIn(0L, ConservativeRequestInterceptor.MAX_INTERVAL_MS)
                    ?: ConservativeRequestInterceptor.DEFAULT_MIN_INTERVAL_MS
            val throttleImages = props.getProperty(PROP_CF_THROTTLE_IMAGES)?.trim()?.toBooleanStrictOrNull() ?: false
            cloudflareConservativeMode.value = enabled
            cloudflareMinIntervalMs.value = interval
            cloudflareThrottleImages.value = throttleImages
        }.onFailure { e ->
            logger.warn(e) { "Failed to load persisted Cloudflare policy settings from $file" }
        }
    }

    private fun saveCloudflarePolicySettings() {
        val file = resolveCloudflarePolicyStorageFile() ?: return
        runCatching {
            file.parent?.let { Files.createDirectories(it) }
            val props =
                Properties().apply {
                    setProperty(PROP_CF_CONSERVATIVE_MODE, cloudflareConservativeMode.value.toString())
                    setProperty(PROP_CF_MIN_INTERVAL_MS, cloudflareMinIntervalMs.value.toString())
                    setProperty(PROP_CF_THROTTLE_IMAGES, cloudflareThrottleImages.value.toString())
                }
            val tmpFile = file.resolveSibling("${file.fileName}.tmp")
            Files.newBufferedWriter(tmpFile, StandardCharsets.UTF_8).use { writer ->
                props.store(writer, "Suwayomi Cloudflare conservative request policy")
            }
            try {
                Files.move(tmpFile, file, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
            } catch (_: Exception) {
                Files.move(tmpFile, file, StandardCopyOption.REPLACE_EXISTING)
            }
        }.onFailure { e ->
            logger.warn(e) { "Failed to persist Cloudflare policy settings to $file" }
        }
    }

    fun setUserAgent(newUserAgent: String) {
        val trimmed = newUserAgent.trim()
        if (trimmed.isNotEmpty()) {
            userAgent.value = trimmed
        }
    }

    fun setDefaultUserAgent(
        newUserAgent: String,
        forceOverride: Boolean? = null,
    ) {
        val changed = applyDefaultUserAgent(newUserAgent, forceOverride)
        saveUserAgentSettings()
        if (changed) {
            GetSource.unregisterAllSources()
        }
    }

    private fun applyDefaultUserAgent(
        newUserAgent: String,
        forceOverride: Boolean?,
    ): Boolean {
        val trimmed = newUserAgent.trim()
        val nextEffective = trimmed.ifEmpty { DEFAULT_USER_AGENT }
        val nextForce = forceOverride ?: forceOverrideUserAgent.value
        val changed =
            userAgent.value != nextEffective ||
                customUserAgent.value != trimmed ||
                forceOverrideUserAgent.value != nextForce
        customUserAgent.value = trimmed
        userAgent.value = nextEffective
        forceOverrideUserAgent.value = nextForce
        return changed
    }

    fun configureUserAgentStorage(path: Path?) {
        userAgentStorageFile = path
    }

    private fun resolveUserAgentStorageFile(): Path? {
        userAgentStorageFile?.let { return it }
        val dataRoot = runCatching { Injekt.get<ApplicationDirs>().dataRoot }.getOrNull() ?: return null
        if (dataRoot.isBlank()) return null
        return Paths.get(dataRoot, USER_AGENT_SETTINGS_FILE)
    }

    fun loadUserAgentSettings() {
        val file = resolveUserAgentStorageFile() ?: return
        if (!Files.exists(file)) return
        runCatching {
            val props = Properties()
            Files.newBufferedReader(file, StandardCharsets.UTF_8).use { props.load(it) }
            val storedCustom = props.getProperty(PROP_CUSTOM_USER_AGENT)?.trim().orEmpty()
            val storedForce = props.getProperty(PROP_FORCE_OVERRIDE)?.trim()?.toBooleanStrictOrNull() ?: false
            if (applyDefaultUserAgent(storedCustom, storedForce)) {
                GetSource.unregisterAllSources()
            }
        }.onFailure { e ->
            logger.warn(e) { "Failed to load persisted User-Agent settings from $file" }
        }
    }

    private fun saveUserAgentSettings() {
        val file = resolveUserAgentStorageFile() ?: return
        runCatching {
            file.parent?.let { Files.createDirectories(it) }
            val props =
                Properties().apply {
                    setProperty(PROP_CUSTOM_USER_AGENT, customUserAgent.value)
                    setProperty(PROP_FORCE_OVERRIDE, forceOverrideUserAgent.value.toString())
                }
            val tmpFile = file.resolveSibling("${file.fileName}.tmp")
            Files.newBufferedWriter(tmpFile, StandardCharsets.UTF_8).use { writer ->
                props.store(writer, "Suwayomi custom User-Agent settings")
            }
            try {
                Files.move(tmpFile, file, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
            } catch (_: Exception) {
                Files.move(tmpFile, file, StandardCopyOption.REPLACE_EXISTING)
            }
        }.onFailure { e ->
            logger.warn(e) { "Failed to persist User-Agent settings to $file" }
        }
    }

    init {
        @OptIn(DelicateCoroutinesApi::class)
        userAgent
            .drop(1)
            .onEach {
                GetSource.unregisterAllSources() // need to reset the headers
            }.launchIn(GlobalScope)
    }

    private val baseClientBuilder: OkHttpClient.Builder
        get() {
            val builder =
                OkHttpClient
                    .Builder()
                    .cookieJar(PersistentCookieJar(cookieStore))
                    .connectTimeout(30, TimeUnit.SECONDS)
                    .readTimeout(30, TimeUnit.SECONDS)
                    .callTimeout(2, TimeUnit.MINUTES)
                    .cache(
                        Cache(
                            directory = Files.createTempDirectory("tachidesk_network_cache").toFile(),
                            maxSize = 5L * 1024 * 1024, // 5 MiB
                        ),
                    ).addInterceptor(UncaughtExceptionInterceptor())
                    .addInterceptor(UserAgentInterceptor(::defaultUserAgentProvider, ::isForceOverrideUserAgent))
                    .addInterceptor(ImageAcceptNegotiationInterceptor())
                    .addInterceptor(
                        ConservativeRequestInterceptor(
                            enabledProvider = ::isCloudflareConservativeMode,
                            minIntervalMsProvider = ::getCloudflareMinIntervalMs,
                            throttleImagesProvider = ::isCloudflareThrottleImages,
                        ),
                    )

            // if (preferences.verboseLogging().get()) {
            val httpLoggingInterceptor =
                HttpLoggingInterceptor(
                    object : HttpLoggingInterceptor.Logger {
                        val logger = KotlinLogging.logger { }

                        override fun log(message: String) {
                            logger.debug { message }
                        }
                    },
                ).apply {
                    level = HttpLoggingInterceptor.Level.BASIC
                }
            builder.addNetworkInterceptor(httpLoggingInterceptor)
            // }

            builder.addInterceptor(
                CloudflareInterceptor(
                    setUserAgent = { newUserAgent ->
                        if (!forceOverrideUserAgent.value || customUserAgent.value.isBlank()) {
                            setUserAgent(newUserAgent)
                        } else {
                            logger.debug {
                                "Ignoring CloudflareInterceptor User-Agent update because forced custom User-Agent is active"
                            }
                        }
                    },
                ),
            )
            builder.addInterceptor(TransientTlsRetryInterceptor())

            // when (preferences.dohProvider().get()) {
            //     PREF_DOH_CLOUDFLARE -> builder.dohCloudflare()
            //     PREF_DOH_GOOGLE -> builder.dohGoogle()
            //     PREF_DOH_ADGUARD -> builder.dohAdGuard()
            //     PREF_DOH_QUAD9 -> builder.dohQuad9()
            //     PREF_DOH_ALIDNS -> builder.dohAliDNS()
            //     PREF_DOH_DNSPOD -> builder.dohDNSPod()
            //     PREF_DOH_360 -> builder.doh360()
            //     PREF_DOH_QUAD101 -> builder.dohQuad101()
            //     PREF_DOH_MULLVAD -> builder.dohMullvad()
            //     PREF_DOH_CONTROLD -> builder.dohControlD()
            //     PREF_DOH_NJALLA -> builder.dohNajalla()
            //     PREF_DOH_SHECAN -> builder.dohShecan()
            // }

            return builder
        }

//    val client by lazy { baseClientBuilder.cache(Cache(cacheDir, cacheSize)).build() }
    val client by lazy { baseClientBuilder.build() }

    internal val downloadDispatcher =
        Dispatcher().apply {
            maxRequests = 128
            maxRequestsPerHost = 64
        }

    @Deprecated("The regular client handles Cloudflare by default")
    @Suppress("UNUSED")
    val cloudflareClient by lazy { client }

    companion object {
        const val DEFAULT_USER_AGENT =
            "Mozilla/5.0 (Linux; Android 10; K) " +
                "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Mobile Safari/537.36"
        internal const val USER_AGENT_SETTINGS_FILE = "user-agent.properties"
        internal const val CLOUDFLARE_POLICY_SETTINGS_FILE = "cloudflare-policy.properties"
        private const val PROP_CF_CONSERVATIVE_MODE = "conservativeMode"
        private const val PROP_CF_MIN_INTERVAL_MS = "minIntervalMs"
        private const val PROP_CF_THROTTLE_IMAGES = "throttleImages"
        private const val PROP_CUSTOM_USER_AGENT = "customUserAgent"
        private const val PROP_FORCE_OVERRIDE = "forceOverride"
    }
}
