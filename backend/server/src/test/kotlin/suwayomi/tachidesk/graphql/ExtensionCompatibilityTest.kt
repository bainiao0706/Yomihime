package suwayomi.tachidesk.graphql

import android.graphics.Bitmap
import android.os.Bundle
import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.insert
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import suwayomi.tachidesk.manga.impl.extension.Extension
import suwayomi.tachidesk.manga.impl.extension.ExtensionStoreService
import suwayomi.tachidesk.manga.model.table.ExtensionTable
import suwayomi.tachidesk.test.ApplicationTest
import java.net.InetSocketAddress
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertSame
import kotlin.test.assertTrue

class ExtensionCompatibilityTest : ApplicationTest() {
    @Test
    fun metadataAcceptsIntegerAndStringValues() {
        val bundle = Bundle()
        val metadata = Extension.MetadataProvider.FromPackageInfo(bundle)
        bundle.putInt("flag", 0)
        assertEquals(0, metadata.getInt("flag"))
        bundle.putString("flag", "1")
        assertEquals(1, metadata.getInt("flag"))
        bundle.putString("flag", "unknown")
        assertEquals(0, metadata.getInt("flag"))
    }

    @Test
    fun scalingPreservesAlphaAndHonorsFiltering() {
        val src = Bitmap.createBitmap(intArrayOf(0, -1), 2, 1, Bitmap.Config.ARGB_8888)
        assertTrue(src.hasAlpha())
        assertSame(src, Bitmap.createScaledBitmap(src, 2, 1, false))
        val nearest = Bitmap.createScaledBitmap(src, 4, 2, false)
        assertEquals(0, nearest.getPixel(1, 1))
        assertEquals(-1, nearest.getPixel(2, 1))
        val smooth = Bitmap.createScaledBitmap(src, 3, 1, true)
        assertTrue((smooth.getPixel(1, 0) ushr 24) in 126..129)
        val opaque = Bitmap.createBitmap(2, 2, Bitmap.Config.RGB_565)
        assertFalse(Bitmap.createScaledBitmap(opaque, 1, 1, true).hasAlpha())
        assertFailsWith<IllegalArgumentException> { Bitmap.createScaledBitmap(src, 0, 2, true) }
    }

    @Test
    fun redirectedCatalogWithMissingJarFallsBackToApk() = runBlocking {
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        val pkg = "test.extension.fallback"
        val apk = SyntheticExtensionApk.buildApkBytes(pkgName = pkg)
        val base = "http://127.0.0.1:${server.address.port}"
        server.createContext("/") { exchange ->
            exchange.use {
                val bytes = when (it.requestURI.path) {
                    "/index" -> {
                        it.responseHeaders.add("Location", "/store/index.json")
                        it.sendResponseHeaders(302, -1)
                        return@use
                    }
                    "/store/index.json" -> """
                        {"name":"Test","badgeLabel":"T","signingKey":"test","contact":{"website":"$base"},
                         "extensionListUrl":"list.json"}
                    """.trimIndent().encodeToByteArray()
                    "/store/list.json" -> """
                        {"extensions":[{"name":"Test","packageName":"$pkg","extensionLib":"1.5","versionCode":1,
                         "versionName":"1.5.1","contentWarning":"SAFE","sources":[],
                         "resources":{"apkUrl":"test.apk","jarUrl":"missing.jar","iconUrl":"test.png"}}]}
                    """.trimIndent().encodeToByteArray()
                    "/store/test.apk" -> apk
                    else -> {
                        it.sendResponseHeaders(404, -1)
                        return@use
                    }
                }
                it.sendResponseHeaders(200, bytes.size.toLong())
                it.responseBody.write(bytes)
            }
        }
        server.start()
        try {
            val store = ExtensionStoreService.fetch("$base/index")
            val info = ExtensionStoreService.getExtensions(store).single()
            assertEquals("$base/store/missing.jar", info.jarUrl)
            transaction {
                ExtensionTable.insert {
                    it[pkgName] = pkg
                    it[name] = info.name
                    it[extensionLib] = info.extensionLib
                    it[versionName] = info.versionName
                    it[versionCode] = info.versionCode
                    it[lang] = info.lang
                    it[contentWarning] = 0
                    it[apkUrl] = info.apkUrl
                    it[jarUrl] = info.jarUrl
                }
            }
            assertEquals(pkg, Extension.installExtension(pkg))
            Extension.uninstallExtension(pkg)
        } finally {
            server.stop(0)
            transaction { ExtensionTable.deleteWhere { ExtensionTable.pkgName eq pkg } }
        }
    }
}
