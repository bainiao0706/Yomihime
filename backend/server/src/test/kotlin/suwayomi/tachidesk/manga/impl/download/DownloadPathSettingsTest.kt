package suwayomi.tachidesk.manga.impl.download

import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import java.nio.file.Path
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class DownloadPathSettingsTest {
    @AfterEach
    fun tearDown() {
        DownloadPathSettings.resetForTest()
    }

    private val sample =
        DownloadPathSettings.Context(
            sourceName = "ExampleSource",
            sourceId = "123",
            mangaTitle = "My Manga",
            mangaId = "42",
            author = "Author A",
            chapterName = "Ch 1",
            chapterId = "99",
            chapterNumber = 1f,
            scanlator = "TeamX",
        )

    @Test
    fun `default switches preserve upstream source-manga-chapter structure`() {
        val policy = DownloadPathSettings.Policy()
        assertEquals("ExampleSource/My Manga", DownloadPathSettings.renderRelativeMangaDir(sample, policy))
        assertEquals("ExampleSource/My Manga/TeamX_Ch 1", DownloadPathSettings.renderRelativeChapterPath(sample, policy))
    }

    @Test
    fun `disabling source and manga folders flattens and avoids title collisions`() {
        val noSource = DownloadPathSettings.Policy(createSourceFolder = false, createMangaFolder = true)
        assertEquals("My Manga", DownloadPathSettings.renderRelativeMangaDir(sample, noSource))
        assertEquals("My Manga/TeamX_Ch 1", DownloadPathSettings.renderRelativeChapterPath(sample, noSource))

        val flat = DownloadPathSettings.Policy(createSourceFolder = false, createMangaFolder = false)
        assertEquals("", DownloadPathSettings.renderRelativeMangaDir(sample, flat))
        assertEquals("My Manga - TeamX_Ch 1", DownloadPathSettings.renderRelativeChapterPath(sample, flat))

        val sourceOnly = DownloadPathSettings.Policy(createSourceFolder = true, createMangaFolder = false)
        assertEquals("ExampleSource", DownloadPathSettings.renderRelativeMangaDir(sample, sourceOnly))
        assertEquals("ExampleSource/My Manga - TeamX_Ch 1", DownloadPathSettings.renderRelativeChapterPath(sample, sourceOnly))
    }

    @Test
    fun `custom path template expands placeholders and supports arbitrary nesting`() {
        val policy =
            DownloadPathSettings.Policy(
                pathTemplate = "{author}/{manga}/第{chapterNumber}话 - {chapter}",
            )
        assertEquals("Author A/My Manga", DownloadPathSettings.renderRelativeMangaDir(sample, policy))
        assertEquals(
            "Author A/My Manga/第1话 - Ch 1",
            DownloadPathSettings.renderRelativeChapterPath(sample, policy),
        )

        val flatTemplate = DownloadPathSettings.Policy(pathTemplate = "{manga} - {scanlatorPrefix}{chapter}")
        assertEquals("", DownloadPathSettings.renderRelativeMangaDir(sample, flatTemplate))
        assertEquals("My Manga - TeamX_Ch 1", DownloadPathSettings.renderRelativeChapterPath(sample, flatTemplate))
    }

    @Test
    fun `neutralizes path traversal and illegal characters in templates`() {
        val policy =
            DownloadPathSettings.Policy(
                pathTemplate = "../../C:/windows/{manga}/../{chapter}:*?",
            )
        val rendered = DownloadPathSettings.renderRelativeChapterPath(sample, policy)
        assertFalse(rendered.contains(".."), "Should not contain traversal: $rendered")
        assertFalse(rendered.contains(':'), "Should not contain illegal colon: $rendered")
        assertFalse(rendered.contains('*'), "Should not contain illegal asterisk: $rendered")
        assertFalse(rendered.contains('?'), "Should not contain illegal question mark: $rendered")
        assertTrue(rendered.contains("My Manga"))
        assertTrue(rendered.contains("Ch 1"))
    }

    @Test
    fun `persists download path policy across reloads`(
        @TempDir tempDir: Path,
    ) {
        val file = tempDir.resolve("download-path-settings.properties")
        DownloadPathSettings.configureStorageFile(file)
        DownloadPathSettings.updatePolicy(
            createSourceFolder = false,
            createMangaFolder = true,
            pathTemplate = "{manga}/{chapterNumber}_{chapter}",
            includeComicInfo = false,
        )

        DownloadPathSettings.resetForTest()
        DownloadPathSettings.configureStorageFile(file)
        DownloadPathSettings.loadSettings()

        val loaded = DownloadPathSettings.currentPolicy()
        assertFalse(loaded.createSourceFolder)
        assertTrue(loaded.createMangaFolder)
        assertEquals("{manga}/{chapterNumber}_{chapter}", loaded.pathTemplate)
        assertFalse(loaded.includeComicInfo)
    }
}
