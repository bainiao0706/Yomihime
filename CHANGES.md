# Modifications Notice (`CHANGES.md`)

This document records modifications made by Yomihime relative to its upstream
open-source projects, in accordance with **Apache License 2.0 §4(b)**,
**Mozilla Public License 2.0 §3.3**, and **MIT License** attribution practices.

> Original upstream `LICENSE` files and source file header notices are kept
> intact in `frontend_flutter/LICENSE`, `backend/LICENSE`, and
> `THIRD_PARTY_LICENSES/`.

---

## 1. Modifications to `Suwayomi-Server` (`backend/`, MPL-2.0)

- **Base commit**: `c10e0a66367bf4053de972d4f55dfeaa27f5ac41`
- **Upstream**: https://github.com/Suwayomi/Suwayomi-Server
- **License status**: Modified files remain under **MPL-2.0**.

### Major functional changes
- Added generic APK / JAR extension conversion, inspection, and management
  endpoints and bytecode/constructor repair helpers.
- Added manga auto-hydration, cold chapter page loading support, and
  source preference / cookie persistence improvements.
- Added configurable download concurrency and page download rate limiting.
- Added persistent library update error tracking (`M0070_AddLibraryUpdateErrors`).
- Added `readingStatsSummary` GraphQL query for reading statistics.
- Added manga migration and clear-history mutations and tests.
- Adjusted server defaults, Javalin/GraphQL schema wiring, and unit tests.

### Modified upstream files (50)
- `backend/AndroidCompat/src/main/java/android/graphics/Bitmap.java`
- `backend/AndroidCompat/src/main/java/androidx/preference/ListPreference.java`
- `backend/AndroidCompat/src/main/java/androidx/preference/MultiSelectListPreference.java`
- `backend/AndroidCompat/src/main/java/androidx/preference/Preference.java`
- `backend/AndroidCompat/src/main/java/androidx/preference/PreferenceScreen.java`
- `backend/AndroidCompat/src/main/java/androidx/preference/TwoStatePreference.java`
- `backend/docs/Configuring-Suwayomi‐Server.md`
- `backend/server/server-config/src/main/kotlin/suwayomi/tachidesk/server/ServerConfig.kt`
- `backend/server/src/main/kotlin/eu/kanade/tachiyomi/network/interceptor/CloudflareInterceptor.kt`
- `backend/server/src/main/kotlin/eu/kanade/tachiyomi/network/NetworkHelper.kt`
- `backend/server/src/main/kotlin/eu/kanade/tachiyomi/network/PersistentCookieStore.kt`
- `backend/server/src/main/kotlin/eu/kanade/tachiyomi/source/model/SChapter.kt`
- `backend/server/src/main/kotlin/eu/kanade/tachiyomi/source/model/SChapterImpl.kt`
- `backend/server/src/main/kotlin/eu/kanade/tachiyomi/source/model/SManga.kt`
- `backend/server/src/main/kotlin/eu/kanade/tachiyomi/source/model/SMangaImpl.kt`
- `backend/server/src/main/kotlin/eu/kanade/tachiyomi/source/online/HttpSource.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/graphql/mutations/ChapterMutation.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/graphql/mutations/ExtensionMutation.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/graphql/mutations/MangaMutation.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/graphql/mutations/SourceMutation.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/graphql/mutations/UpdateMutation.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/graphql/queries/ChapterQuery.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/graphql/queries/ExtensionQuery.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/graphql/queries/MangaQuery.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/graphql/queries/UpdateQuery.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/graphql/server/TachideskGraphQLSchema.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/graphql/types/SourceType.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/controller/ExtensionController.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/chapter/ChapterForDownload.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/ChapterDownloadHelper.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/download/Downloader.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/download/DownloadManager.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/download/fileProvider/ChaptersFilesProvider.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/download/fileProvider/impl/ArchiveProvider.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/extension/Extension.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/extension/ExtensionsList.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/extension/ExtensionStoreService.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/Manga.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/Page.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/Source.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/update/Updater.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/util/BytecodeEditor.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/util/PackageTools.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/util/source/GetSource.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/util/storage/ImageResponse.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/MangaAPI.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/server/JavalinSetup.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/server/ServerSetup.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/util/ConversionUtil.kt`
- `backend/server/src/test/kotlin/suwayomi/tachidesk/test/ApplicationTest.kt`

### Newly added files in `backend/` (20)
- `backend/server/src/main/kotlin/suwayomi/tachidesk/graphql/queries/ReadingStatsQuery.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/download/PageDownloadLimiter.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/extension/ExtensionJar.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/MangaAutoHydrator.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/update/LibraryUpdateErrors.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/impl/util/ConstructorRepairReader.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/manga/model/table/LibraryUpdateErrorTable.kt`
- `backend/server/src/main/kotlin/suwayomi/tachidesk/server/database/migration/M0070_AddLibraryUpdateErrors.kt`
- `backend/server/src/test/kotlin/suwayomi/tachidesk/graphql/ClearHistoryTest.kt`
- `backend/server/src/test/kotlin/suwayomi/tachidesk/graphql/ColdChapterPagesTest.kt`
- `backend/server/src/test/kotlin/suwayomi/tachidesk/graphql/DownloadSettingsTest.kt`
- `backend/server/src/test/kotlin/suwayomi/tachidesk/graphql/ExtensionJarQueryTest.kt`
- `backend/server/src/test/kotlin/suwayomi/tachidesk/graphql/ExtensionRefreshMutationTest.kt`
- `backend/server/src/test/kotlin/suwayomi/tachidesk/graphql/JarConversionTest.kt`
- `backend/server/src/test/kotlin/suwayomi/tachidesk/graphql/LibraryUpdateErrorsTest.kt`
- `backend/server/src/test/kotlin/suwayomi/tachidesk/graphql/MangaAutoHydrationTest.kt`
- `backend/server/src/test/kotlin/suwayomi/tachidesk/graphql/MigrateMangaTest.kt`
- `backend/server/src/test/kotlin/suwayomi/tachidesk/graphql/ReadingStatsQueryTest.kt`
- `backend/server/src/test/kotlin/suwayomi/tachidesk/graphql/SourcePreferencesAndCookiesTest.kt`
- `backend/server/src/test/kotlin/suwayomi/tachidesk/manga/impl/download/PageDownloadLimiterTest.kt`

---

## 2. Modifications to `PicaComic` (`frontend_flutter/`, MIT)

- **Base commit**: `a3bd13d2eb7f3e124a36e804c8a39251d9ef5ded`
- **Upstream**: https://github.com/bainiao0706/PicaComic (original `Copyright (c) 2023 Nyne`)
- **License**: **MIT License** (preserved at `frontend_flutter/LICENSE`)

### Major functional changes
- Rebranded application shell, icons, app data/download directories, and Windows
  build target to **Yomihime** (`windows/CMakeLists.txt`).
- Added full Suwayomi-Server desktop workspace under `lib/suwayomi/`
  (library, updates, update calendar, history, browse, global search with
  prioritized source picker, recommendations, migration, trackers, KoSync,
  WebDAV sync, `.tachibk` backup/restore, download queue, downloaded manga
  manager, reading statistics, privacy app lock & hidden locked categories,
  Windows native notifications, `Ctrl+K` quick switcher, unified desktop
  right-click context menus, About page with GitHub Releases update check,
  and local backend process lifecycle manager).
- Added customizable keyboard shortcuts and native Windows XInput Xbox gamepad
  support (`suwayomi_input_config.dart`, `xbox_gamepad_service.dart`,
  `suwayomi_input_settings_page.dart`).
- Replaced onboarding wizard with a 5-step Yomihime first-run guide
  (`lib/pages/welcome_page.dart`).
- Enhanced reader (`lib/pages/reader/`): per-comic reading settings, resize and
  aspect-ratio adaptation with scroll anchor preservation, portrait two-page
  auto-fallback, scoped `StateBuilder` rebuilds, `RepaintBoundary` isolation,
  desktop wheel/trackpad smoothing, smart preloading, visual filters/dimming,
  and 256 MiB desktop image cache tuning.
- Improved responsive window-size layout across `navigation_bar.dart`,
  `settings_page.dart`, `suwayomi_page.dart`, and
  `suwayomi_library_filter_sheet.dart`.
- Unified single-sidebar desktop Settings shell (`settings_page.dart`,
  `settings_search.dart`) and added root-level `AppLock` overlay (`main.dart`).
- Removed unreferenced legacy PicaComic workflows, documentation, icons,
  packaging scripts, dead Dart files, and `flutter_to_arch` dependency.

---

## 3. Adaptation / Derivation from `Komikku` (Apache-2.0)

- **Base commit**: `1cda457c90aa92fee885c73ecf4037641ca8e107`
- **Upstream**: https://github.com/komikku-app/komikku
- **License**: **Apache License 2.0** (preserved at `THIRD_PARTY_LICENSES/Komikku-Apache-2.0.txt`)

### Summary of changes & relationship
- An earlier Kotlin/Compose Desktop prototype derived from Komikku modules
  (`core-common`, `core-metadata`, `desktopApp`, `i18n*`, `presentation-core`,
  `suwayomi-client`) was replaced by the Flutter Windows client and removed
  from the repository root.
- Yomihime's Flutter frontend adapts and reimplements Komikku-inspired
  features, settings organization, UX workflows, and privacy/library behaviors
  (5-tab workspace structure, 4-column library filter/sort/display/group
  popover, update calendar, history & global search selection workflows,
  tracker/WebDAV/backup/privacy/advanced settings taxonomy, onboarding flow,
  and Komikku-style About page).

---

## 4. Yomihime v1.0.1 Summary of Changes

### Frontend (`frontend_flutter/`)
- Updated app version constant `kYomihimeVersion` to `1.0.1`.
- Fixed AI image translation pipeline (`llm_translator.dart`,
  `public_translator.dart`, `ort_ffi.dart`, `translation_models.dart`,
  `translation_pipeline.dart`, `translation_service.dart`,
  `translation_store.dart`, `translation_worker.dart`,
  `pre_translation_tasks.dart`, `page_renderer.dart`,
  `suwayomi_reading_data.dart`, reader refresh chain).
- Added saving translated images (single page & batch export for current
  chapter) in reader toolbar/context menu (`comic_reading_page.dart`,
  `touch_control.dart`, `tool_bar.dart`, `save_image.dart`).
- Added custom translation model settings (`translation_models_settings.dart`,
  `translation_models.dart`): custom HuggingFace mirror, model architecture
  details, copyable default URLs, per-file custom URL overrides, and local
  `.onnx`/`.txt` import.
- Fixed Windows/JDK 21 JVM proxy conflict causing `HTTP 502` /
  `SSLHandshakeException` in `suwayomi_process.dart` by omitting
  `-Djava.net.useSystemProxies=true` when passing explicit proxy flags.
- Fixed download queue synchronization (`STOPPED`/`PAUSED` no longer remove
  queued items; deterministic sort tie-breaking), fixed `查看队列` SnackBar
  navigation (`_showEnqueuedSnack` with eagerly captured `NavigatorState` and
  floating behavior), added indeterminate progress indicator at `0%`, and added
  batch retry for failed downloads (`suwayomi_client.dart`, `suwayomi_page.dart`,
  `suwayomi_more_pages.dart`).

### Backend (`backend/`)
- Fixed `keiyoushi-runtime-v1.6.3.jar` `VerifyError` in
  `ConstructorRepairReader.kt` and added shared runtime module
  install/init/unload lifecycle in `Extension.kt`.
- Implemented `Bitmap.hasAlpha()` and `Bitmap.createScaledBitmap()` in
  `AndroidCompat/src/main/java/android/graphics/Bitmap.java`.
- Fixed `Bundle.getInt` `ClassCastException` warnings in `Extension.kt`.
- Fixed extension download relative URLs, failed-response cleanup, temp-file
  isolation, stale update metadata, and APK conversion fallback
  (`ExtensionStoreService.kt`, `ExtensionsList.kt`, `Extension.kt`,
  `ServerSetup.kt`).
- Updated `JarConversionTest.kt` and added `ExtensionCompatibilityTest.kt`.
