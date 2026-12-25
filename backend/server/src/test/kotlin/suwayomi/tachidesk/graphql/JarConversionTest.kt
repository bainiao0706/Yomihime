package suwayomi.tachidesk.graphql

import com.googlecode.d2j.Field
import com.googlecode.d2j.Method
import com.googlecode.d2j.dex.writer.DexFileWriter
import com.googlecode.d2j.reader.Op
import eu.kanade.tachiyomi.source.Source
import eu.kanade.tachiyomi.source.SourceFactory
import eu.kanade.tachiyomi.source.online.HttpSource
import org.junit.jupiter.api.Assumptions.assumeTrue
import org.junit.jupiter.api.io.TempDir
import org.objectweb.asm.Opcodes
import pxb.android.axml.AxmlWriter
import pxb.android.axml.NodeVisitor
import suwayomi.tachidesk.manga.impl.extension.ExtensionJar
import suwayomi.tachidesk.manga.impl.util.AndroidManifestParser
import suwayomi.tachidesk.manga.impl.util.PackageTools
import suwayomi.tachidesk.test.ApplicationTest
import java.io.ByteArrayOutputStream
import java.nio.file.Path
import java.util.jar.JarFile
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream
import kotlin.io.path.Path
import kotlin.io.path.absolutePathString
import kotlin.io.path.div
import kotlin.io.path.isRegularFile
import kotlin.io.path.writeBytes
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking

internal object SyntheticExtensionApk {
    private const val ANDROID_NS = "http://schemas.android.com/apk/res/android"
    private const val TYPE_FLOAT = 4
    private const val ATTR_LABEL = 0x01010001
    private const val ATTR_NAME = 0x01010003
    private const val ATTR_VALUE = 0x01010024
    private const val ATTR_VERSION_CODE = 0x0101021b
    private const val ATTR_VERSION_NAME = 0x0101021c

    fun buildApkBytes(
        pkgName: String = "eu.kanade.tachiyomi.extension.en.syntheticjar",
        extensionLabel: String = "Tachiyomi: Synthetic Jar",
        sourceName: String = "Synthetic Jar Source",
        lang: String = "en",
        versionName: String = "1.5.1",
        versionCode: Int = 1,
        libVersion: Float = 1.5f,
        nsfw: Int = 1,
    ): ByteArray {
        val classSimpleName = "SyntheticSource"
        val manifestBytes =
            buildBinaryManifest(
                pkgName = pkgName,
                extensionLabel = extensionLabel,
                entryClass = ".$classSimpleName",
                versionName = versionName,
                versionCode = versionCode,
                libVersion = libVersion,
                nsfw = nsfw,
            )
        val dexBytes =
            buildDexWithInlinedConstructor(
                pkgName = pkgName,
                classSimpleName = classSimpleName,
                sourceName = sourceName,
                lang = lang,
            )
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).use { zip ->
            zip.putNextEntry(ZipEntry("AndroidManifest.xml"))
            zip.write(manifestBytes)
            zip.closeEntry()

            zip.putNextEntry(ZipEntry("classes.dex"))
            zip.write(dexBytes)
            zip.closeEntry()

            zip.putNextEntry(ZipEntry("assets/sample.txt"))
            zip.write("universal-jar-asset".encodeToByteArray())
            zip.closeEntry()
        }
        return out.toByteArray()
    }

    private fun buildBinaryManifest(
        pkgName: String,
        extensionLabel: String,
        entryClass: String,
        versionName: String,
        versionCode: Int,
        libVersion: Float,
        nsfw: Int,
    ): ByteArray {
        val writer = AxmlWriter()
        writer.ns("android", ANDROID_NS, 1)
        val manifest = writer.child(null, "manifest")
        manifest.attr(null, "package", -1, NodeVisitor.TYPE_STRING, pkgName)
        manifest.attr(ANDROID_NS, "versionCode", ATTR_VERSION_CODE, NodeVisitor.TYPE_FIRST_INT, versionCode)
        manifest.attr(ANDROID_NS, "versionName", ATTR_VERSION_NAME, NodeVisitor.TYPE_STRING, versionName)

        val feature = manifest.child(null, "uses-feature")
        feature.attr(ANDROID_NS, "name", ATTR_NAME, NodeVisitor.TYPE_STRING, PackageTools.EXTENSION_FEATURE)
        feature.end()

        val app = manifest.child(null, "application")
        app.attr(ANDROID_NS, "label", ATTR_LABEL, NodeVisitor.TYPE_STRING, extensionLabel)

        fun addStringMeta(
            name: String,
            value: String,
        ) {
            val meta = app.child(null, "meta-data")
            meta.attr(ANDROID_NS, "name", ATTR_NAME, NodeVisitor.TYPE_STRING, name)
            meta.attr(ANDROID_NS, "value", ATTR_VALUE, NodeVisitor.TYPE_STRING, value)
            meta.end()
        }

        addStringMeta(PackageTools.METADATA_SOURCE_CLASS, entryClass)
        addStringMeta(PackageTools.METADATA_NSFW, nsfw.toString())

        // Encode extensionLib as binary TYPE_FLOAT to exercise {4:<bits>} decoding & XML normalization.
        val libMeta = app.child(null, "meta-data")
        libMeta.attr(ANDROID_NS, "name", ATTR_NAME, NodeVisitor.TYPE_STRING, PackageTools.METADATA_EXTENSION_LIB)
        libMeta.attr(ANDROID_NS, "value", ATTR_VALUE, TYPE_FLOAT, libVersion)
        libMeta.end()

        app.end()
        manifest.end()
        writer.end()
        return writer.toByteArray()
    }

    private fun buildDexWithInlinedConstructor(
        pkgName: String,
        classSimpleName: String,
        sourceName: String,
        lang: String,
    ): ByteArray {
        val pkgInternal = pkgName.replace('.', '/')
        val baseDesc = "L$pkgInternal/InlinedBase;"
        val childDesc = "L$pkgInternal/InlinedChild;"
        val sourceDesc = "L$pkgInternal/$classSimpleName;"
        val httpSourceDesc = "Leu/kanade/tachiyomi/source/online/HttpSource;"

        val writer = DexFileWriter()

        // Constructor-less hierarchy simulating R8 empty-constructor inlining across two levels.
        writer.visit(Opcodes.ACC_PUBLIC, baseDesc, "Ljava/lang/Object;", emptyArray()).visitEnd()
        writer.visit(Opcodes.ACC_PUBLIC, childDesc, baseDesc, emptyArray()).visitEnd()

        val cls = writer.visit(Opcodes.ACC_PUBLIC, sourceDesc, httpSourceDesc, emptyArray())

        cls.visitMethod(Opcodes.ACC_PUBLIC, Method(sourceDesc, "<init>", emptyArray(), "V")).apply {
            visitCode().apply {
                visitRegister(3) // v2 = this
                visitMethodStmt(Op.INVOKE_DIRECT, intArrayOf(2), Method(httpSourceDesc, "<init>", emptyArray(), "V"))
                // R8 inlined pattern: new-instance InlinedChild followed by Object.<init>()
                visitTypeStmt(Op.NEW_INSTANCE, 0, 0, childDesc)
                visitMethodStmt(Op.INVOKE_DIRECT, intArrayOf(0), Method("Ljava/lang/Object;", "<init>", emptyArray(), "V"))
                // Exercise BytecodeEditor ASM9 SimpleDateFormat replacement as well.
                visitTypeStmt(Op.NEW_INSTANCE, 0, 0, "Ljava/text/SimpleDateFormat;")
                visitConstStmt(Op.CONST_STRING, 1, "yyyy-MM-dd")
                visitMethodStmt(
                    Op.INVOKE_DIRECT,
                    intArrayOf(0, 1),
                    Method("Ljava/text/SimpleDateFormat;", "<init>", arrayOf("Ljava/lang/String;"), "V"),
                )
                visitStmt0R(Op.RETURN_VOID)
                visitEnd()
            }
            visitEnd()
        }

        fun addStringGetter(
            methodName: String,
            returnValue: String,
        ) {
            cls.visitMethod(Opcodes.ACC_PUBLIC, Method(sourceDesc, methodName, emptyArray(), "Ljava/lang/String;")).apply {
                visitCode().apply {
                    visitRegister(2) // v1 = this
                    visitConstStmt(Op.CONST_STRING, 0, returnValue)
                    visitStmt1R(Op.RETURN_OBJECT, 0)
                    visitEnd()
                }
                visitEnd()
            }
        }

        addStringGetter("getName", sourceName)
        addStringGetter("getLang", lang)
        addStringGetter("getBaseUrl", "https://synthetic.invalid")

        cls.visitMethod(Opcodes.ACC_PUBLIC, Method(sourceDesc, "getSupportsLatest", emptyArray(), "Z")).apply {
            visitCode().apply {
                visitRegister(2)
                visitConstStmt(Op.CONST_4, 0, 0)
                visitStmt1R(Op.RETURN, 0)
                visitEnd()
            }
            visitEnd()
        }

        cls.visitEnd()
        writer.visitEnd()
        return writer.toByteArray()
    }
}

class JarConversionTest : ApplicationTest() {
    @Test
    fun repairsRangeConstructorWithStaticArgument(@TempDir tempDir: Path) {
        val writer = DexFileWriter()
        val child = "LExampleReference;"
        val parent = "Lkotlin/jvm/internal/FunctionReferenceImpl;"
        writer.visit(Opcodes.ACC_PUBLIC, child, parent, emptyArray()).visitEnd()
        val factory = writer.visit(Opcodes.ACC_PUBLIC, "LExampleFactory;", "Ljava/lang/Object;", emptyArray())
        factory.visitMethod(Opcodes.ACC_PUBLIC or Opcodes.ACC_STATIC, Method("LExampleFactory;", "make", emptyArray(), child)).apply {
            visitCode().apply {
                visitRegister(7)
                visitTypeStmt(Op.NEW_INSTANCE, 0, 0, child)
                visitFieldStmt(Op.SGET_OBJECT, 2, 0, Field("Ljava/lang/Boolean;", "TRUE", "Ljava/lang/Boolean;"))
                visitConstStmt(Op.CONST_CLASS, 3, com.googlecode.d2j.DexType("Ljava/lang/Boolean;"))
                visitConstStmt(Op.CONST_STRING, 4, "booleanValue")
                visitConstStmt(Op.CONST_STRING, 5, "booleanValue()Z")
                visitConstStmt(Op.CONST_4, 6, 0)
                visitConstStmt(Op.CONST_4, 1, 0)
                val params = arrayOf("I", "Ljava/lang/Object;", "Ljava/lang/Class;", "Ljava/lang/String;", "Ljava/lang/String;", "I")
                visitMethodStmt(Op.INVOKE_DIRECT_RANGE, IntArray(7) { it }, Method(parent, "<init>", params, "V"))
                visitStmt1R(Op.RETURN_OBJECT, 0)
                visitEnd()
            }
            visitEnd()
        }
        factory.visitEnd()
        writer.visitEnd()
        val dex = tempDir / "example.dex"
        val jar = tempDir / "example.jar"
        dex.writeBytes(writer.toByteArray())
        PackageTools.dex2jar(dex, jar)
        java.net.URLClassLoader(arrayOf(jar.toUri().toURL()), javaClass.classLoader).use { loader ->
            val ref = loader.loadClass("ExampleFactory").getMethod("make").invoke(null)
            assertEquals("ExampleReference", ref.javaClass.name)
        }
    }

    @Test
    fun syntheticApkConvertsToStandardRunnableJarWithConstructorRepair(
        @TempDir tempDir: Path,
    ) {
        val pkgName = "eu.kanade.tachiyomi.extension.en.syntheticjar"
        val apkPath = tempDir / "synthetic.apk"
        val jarPath = tempDir / "synthetic.jar"
        apkPath.writeBytes(SyntheticExtensionApk.buildApkBytes(pkgName = pkgName))

        val diagnostics = PackageTools.dex2jar(apkPath, jarPath)
        ExtensionJar.copyApkResources(apkPath, jarPath)

        assertTrue(
            diagnostics.any { it.contains("restored 1 inlined constructor calls") },
            "Expected ConstructorRepairReader diagnostic, got: $diagnostics",
        )

        ZipFile(jarPath.toFile()).use { zip ->
            assertNotNull(zip.getEntry("AndroidManifest.xml"))
            val asset = zip.getEntry("assets/sample.txt")
            assertNotNull(asset)
            assertEquals("universal-jar-asset", zip.getInputStream(asset).bufferedReader().readText())
        }

        JarFile(jarPath.toFile()).use { jar ->
            val classEntry = jar.getJarEntry("eu/kanade/tachiyomi/extension/en/syntheticjar/SyntheticSource.class")
            assertNotNull(classEntry)
            val manifestEntry = jar.getJarEntry("AndroidManifest.xml")
            assertNotNull(manifestEntry)
            val xml = jar.getInputStream(manifestEntry).bufferedReader().readText()
            assertFalse(xml.contains("{4:"), "Exported AndroidManifest.xml must normalize float metadata: $xml")
            val parsed = jar.getInputStream(manifestEntry).use(AndroidManifestParser::parse)
            assertEquals(pkgName, parsed.packageName)
            assertEquals("1.5", parsed.application?.metaData?.find { it.name == PackageTools.METADATA_EXTENSION_LIB }?.value)
        }

        try {
            val instance =
                runBlocking {
                    PackageTools.loadExtensionSources(jarPath, "$pkgName.SyntheticSource")
                }
            val source = assertIs<HttpSource>(instance)
            assertEquals("Synthetic Jar Source", source.name)
            assertEquals("en", source.lang)
            assertEquals("https://synthetic.invalid", source.baseUrl)
            assertTrue(source.id > 0L)
        } finally {
            PackageTools.jarLoaderMap.remove(jarPath.absolutePathString())?.close()
        }
    }

    @Test
    fun pinnedXkcdApkConvertsToStandardRunnableJarWhenPresent(
        @TempDir tempDir: Path,
    ) {
        val configured = System.getenv("SUWAYOMI_TEST_XKCD_APK")?.takeIf { it.isNotBlank() }?.let(::Path)
        val candidates =
            listOfNotNull(
                configured,
                Path("build/xkcd.apk"),
                Path("server/build/xkcd.apk"),
            )
        val apkPath = candidates.firstOrNull { it.isRegularFile() }
        assumeTrue(apkPath != null, "Skipping pinned xkcd APK regression (set SUWAYOMI_TEST_XKCD_APK or place build/xkcd.apk)")

        val jarPath = tempDir / "tachiyomi-en.xkcd.jar"
        val pkgInfo = PackageTools.getPackageInfo(apkPath!!)
        val entry =
            pkgInfo.applicationInfo.metaData.getString(PackageTools.METADATA_SOURCE_CLASS)
                ?: pkgInfo.applicationInfo.metaData.getString(PackageTools.METADATA_SOURCE_FACTORY)
        assertNotNull(entry)
        val className = if (entry.startsWith(".")) pkgInfo.packageName + entry else entry.trim()

        val diagnostics = PackageTools.dex2jar(apkPath, jarPath)
        ExtensionJar.copyApkResources(apkPath, jarPath)
        assertTrue(diagnostics.single().startsWith("dex2jar completed, restored "))

        JarFile(jarPath.toFile()).use { jar ->
            val manifestEntry = jar.getJarEntry("AndroidManifest.xml")
            assertNotNull(manifestEntry)
            val parsed = jar.getInputStream(manifestEntry).use(AndroidManifestParser::parse)
            assertEquals(pkgInfo.packageName, parsed.packageName)
        }

        try {
            val loaded = runBlocking { PackageTools.loadExtensionSources(jarPath, className) }
            val sources =
                when (loaded) {
                    is Source -> listOf(loaded)
                    is SourceFactory -> loaded.createSources()
                    else -> error("Unexpected entry point: ${loaded.javaClass}")
                }
            assertTrue(sources.isNotEmpty())
            val source = assertIs<HttpSource>(sources.first())
            assertTrue(source.name.contains("xkcd", ignoreCase = true))
            assertEquals("en", source.lang)
        } finally {
            PackageTools.jarLoaderMap.remove(jarPath.absolutePathString())?.close()
        }
    }
}
