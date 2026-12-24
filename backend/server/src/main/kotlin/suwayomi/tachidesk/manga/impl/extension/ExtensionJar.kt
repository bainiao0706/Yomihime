package suwayomi.tachidesk.manga.impl.extension

import net.dongliu.apk.parser.ApkFile
import suwayomi.tachidesk.manga.impl.util.PackageTools
import java.net.URLEncoder
import java.nio.file.FileSystems
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Files
import java.nio.file.Path
import java.security.DigestInputStream
import java.security.MessageDigest
import java.util.zip.ZipFile
import kotlin.io.path.createParentDirectories
import kotlin.io.path.outputStream
import kotlin.io.path.writeText

internal object ExtensionJar {
    fun isFileName(name: String): Boolean =
        name.isNotBlank() && name != "." && name != ".." &&
            name.none { it in "/\\:<>|\"?*" || it.isISOControl() }

    fun encodeFileName(name: String): String =
        URLEncoder.encode(name, Charsets.UTF_8).replace("+", "%20").replace("*", "%2A")

    fun sha256(path: Path): String {
        val digest = MessageDigest.getInstance("SHA-256")
        DigestInputStream(Files.newInputStream(path, NOFOLLOW_LINKS), digest).use { input ->
            val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
            while (input.read(buffer) != -1) {
                // DigestInputStream updates the digest as bytes are read.
            }
        }
        return digest.digest().toHexString()
    }

    private val floatMetadataPattern = Regex("""\{4:(-?\d+)\}""")

    fun normalizeManifestXml(manifestXml: String): String =
        floatMetadataPattern.replace(manifestXml) { PackageTools.decodeValue(it.value) }

    fun copyApkResources(apkFile: Path, jarFile: Path) {
        FileSystems.newFileSystem(jarFile).use { jar ->
            ApkFile(apkFile.toFile()).use { apk ->
                jar.getPath("/AndroidManifest.xml").writeText(normalizeManifestXml(apk.manifestXml))
            }
            ZipFile(apkFile.toFile()).use { apk ->
                for (entry in apk.entries()) {
                    val name = entry.name
                    if (entry.isDirectory || (name != "resources.arsc" && !name.startsWith("assets/") && !name.startsWith("res/"))) {
                        continue
                    }
                    require('\\' !in name && name.split('/').none { it == "." || it == ".." }) {
                        "Invalid APK resource path: $name"
                    }
                    val target = jar.getPath("/").resolve(name)
                    target.createParentDirectories()
                    apk.getInputStream(entry).use { input -> target.outputStream().use { input.copyTo(it) } }
                }
            }
        }
    }
}
