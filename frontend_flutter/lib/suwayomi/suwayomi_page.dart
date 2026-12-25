import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:pica_comic/components/components.dart' show showSideBar;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import 'package:pica_comic/suwayomi/suwayomi_calendar_page.dart';
import 'package:pica_comic/suwayomi/suwayomi_context_menu.dart';
import 'package:pica_comic/suwayomi/suwayomi_input_config.dart';
import 'package:pica_comic/suwayomi/suwayomi_kosync_page.dart';
import 'package:pica_comic/suwayomi/suwayomi_library_filter_sheet.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_more_pages.dart';
import 'package:pica_comic/suwayomi/suwayomi_quick_switcher.dart';
import 'package:pica_comic/suwayomi/suwayomi_reading_data.dart';
import 'package:pica_comic/suwayomi/suwayomi_recommendations_page.dart';
import 'package:pica_comic/suwayomi/suwayomi_search_source_picker.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:pica_comic/suwayomi/suwayomi_source_filter_page.dart';
import 'package:pica_comic/suwayomi/suwayomi_source_sheets.dart';
import 'package:pica_comic/suwayomi/suwayomi_stats_page.dart';
import 'package:pica_comic/suwayomi/suwayomi_tracker_page.dart';
import 'package:pica_comic/suwayomi/xbox_gamepad_service.dart';
import 'package:pica_comic/utils/show_blurred_dialog.dart';

Map<String, String> _sameOriginHeaders(SuwayomiService service, String url) =>
    service.client.authHeadersForUrl(url);

/// Resolution result when opening a specific Suwayomi chapter (e.g. from history).
class HistoryChapterResolution {
  const HistoryChapterResolution({
    required this.chapters,
    required this.refreshed,
    this.chapter,
    this.ep,
    this.initialPage,
  });

  final List<SuwayomiChapter> chapters;
  final bool refreshed;
  final SuwayomiChapter? chapter;
  final int? ep;
  final int? initialPage;

  bool get found => chapter != null && ep != null && ep! > 0;
}

int _clampChapterInitialPage(SuwayomiChapter chapter) {
  final page = chapter.lastPageRead + 1;
  if (page < 1) return 1;
  if (chapter.pageCount > 0 && page > chapter.pageCount) {
    return chapter.pageCount;
  }
  return page;
}

List<SuwayomiChapter> _sortChaptersBySourceOrder(
  List<SuwayomiChapter> chapters,
) {
  return List<SuwayomiChapter>.from(chapters)
    ..sort((a, b) => a.sourceOrder.compareTo(b.sourceOrder));
}

/// Resolves [targetChapterId] within [initialChapters] sorted by `sourceOrder`.
///
/// If the chapter is missing initially, [refreshChapters] is called exactly
/// once (typically with `refreshFromSource: true`) and searched again.
/// If it is still missing or the list is empty, returns a not-found result
/// (`found == false`) instead of silently falling back to chapter 1.
Future<HistoryChapterResolution> resolveHistoryChapterTarget({
  required int targetChapterId,
  required List<SuwayomiChapter> initialChapters,
  required Future<List<SuwayomiChapter>> Function() refreshChapters,
}) async {
  final initialSorted = _sortChaptersBySourceOrder(initialChapters);
  final initialIndex = initialSorted.indexWhere((e) => e.id == targetChapterId);
  if (initialIndex >= 0) {
    final matched = initialSorted[initialIndex];
    return HistoryChapterResolution(
      chapters: initialSorted,
      refreshed: false,
      chapter: matched,
      ep: initialIndex + 1,
      initialPage: _clampChapterInitialPage(matched),
    );
  }

  final refreshedChapters = await refreshChapters();
  final refreshedSorted = _sortChaptersBySourceOrder(refreshedChapters);
  final refreshedIndex =
      refreshedSorted.indexWhere((e) => e.id == targetChapterId);
  if (refreshedIndex >= 0) {
    final matched = refreshedSorted[refreshedIndex];
    return HistoryChapterResolution(
      chapters: refreshedSorted,
      refreshed: true,
      chapter: matched,
      ep: refreshedIndex + 1,
      initialPage: _clampChapterInitialPage(matched),
    );
  }

  return HistoryChapterResolution(
    chapters: refreshedSorted,
    refreshed: true,
  );
}

void _showSafeSnack(BuildContext context, String msg) {
  if (!context.mounted) return;
  if (Scaffold.maybeOf(context) != null) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(msg)),
    );
  }
}

void _showEnqueuedSnack(BuildContext context, String msg) {
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  // Capture NavigatorState eagerly: SnackBarAction can fire after the source
  // widget rebuilds or pops, making Navigator.of(context) unsafe/no-op.
  final capturedNavigator = Navigator.maybeOf(context);
  var navigated = false;
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 4),
      content: Text(msg),
      action: SnackBarAction(
        label: '查看队列',
        onPressed: () {
          if (navigated) return;
          navigated = true;
          messenger.hideCurrentSnackBar();
          final navigator = (capturedNavigator != null &&
                  capturedNavigator.mounted)
              ? capturedNavigator
              : (App.mainNavigatorKey?.currentState ??
                  App.navigatorKey.currentState);
          navigator?.push(
            MaterialPageRoute(
              builder: (_) => const SuwayomiDownloadQueuePage(),
            ),
          );
        },
      ),
    ),
  );
}

Future<void> _showBrowseMangaContextMenu({
  required BuildContext context,
  required SuwayomiService service,
  required SuwayomiManga manga,
  required Offset globalPosition,
  required bool inLibrary,
}) async {
  final realUrl = manga.realUrl?.trim() ?? '';
  final canOpenBrowser =
      realUrl.startsWith('http') && Uri.tryParse(realUrl) != null;
  final action = await showSuwayomiContextMenu<String>(
    context: context,
    globalPosition: globalPosition,
    items: [
      const SuwayomiMenuItem(
        value: 'detail',
        label: '打开详情',
        icon: Icons.info_outline_rounded,
      ),
      SuwayomiMenuItem(
        value: 'toggle_library',
        label: inLibrary ? '移出书架' : '加入书架',
        icon: inLibrary
            ? Icons.favorite_border_rounded
            : Icons.favorite_rounded,
        destructive: inLibrary,
      ),
      const SuwayomiMenuItem(
        value: 'copy_title',
        label: '复制标题',
        icon: Icons.copy_rounded,
        dividerBefore: true,
      ),
      if (canOpenBrowser)
        const SuwayomiMenuItem(
          value: 'open_browser',
          label: '在浏览器打开',
          icon: Icons.open_in_browser_rounded,
        ),
    ],
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case 'detail':
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SuwayomiMangaDetailPage(initialManga: manga),
        ),
      );
    case 'toggle_library':
      try {
        if (inLibrary) {
          await service.client.setMangaInLibrary(manga.id, false);
          await service.refreshLibrary();
          if (context.mounted) {
            _showSafeSnack(context, '已将「${manga.title}」移出书架');
          }
        } else {
          await service.client.setMangaInLibrary(manga.id, true);
          await service.applyPostAddToLibraryAutomation(manga.id);
          await service.refreshLibrary();
          if (context.mounted) {
            _showSafeSnack(context, '已将「${manga.title}」加入书架');
          }
        }
      } catch (e) {
        if (context.mounted) {
          _showSafeSnack(context, inLibrary ? '移出书架失败：$e' : '加入书架失败：$e');
        }
      }
    case 'copy_title':
      await copyMangaTitle(context, manga.title);
    case 'open_browser':
      final uri = Uri.tryParse(realUrl);
      if (uri != null) {
        try {
          await launchUrl(uri, mode: LaunchMode.externalApplication);
        } catch (e) {
          if (context.mounted) {
            _showSafeSnack(context, '打开浏览器失败：$e');
          }
        }
      }
  }
}

String _localizeMangaStatus(String status) {
  return switch (status.toUpperCase()) {
    'ONGOING' => '连载中',
    'COMPLETED' => '已完结',
    'HIATUS' => '休刊',
    'CANCELLED' => '已取消',
    'PUBLISHING_FINISHED' => '连载完结',
    'LICENSED' => '已授权',
    _ => '未知',
  };
}

bool _isAmoledSurface(BuildContext context) {
  final theme = Theme.of(context);
  return theme.brightness == Brightness.dark &&
      theme.scaffoldBackgroundColor == Colors.black;
}

Color _cardSurface(BuildContext context) {
  final cs = Theme.of(context).colorScheme;
  final isDark = Theme.of(context).brightness == Brightness.dark;
  if (_isAmoledSurface(context)) return const Color(0xFF0E0E12);
  return isDark ? cs.surfaceContainerLow : cs.surfaceContainerLowest;
}

Color _subtleBorder(BuildContext context, {double alpha = 1.0}) {
  final cs = Theme.of(context).colorScheme;
  final isDark = Theme.of(context).brightness == Brightness.dark;
  if (_isAmoledSurface(context)) {
    return Colors.white.withValues(alpha: 0.10 * alpha);
  }
  return isDark
      ? Colors.white.withValues(alpha: 0.08 * alpha)
      : cs.outlineVariant.withValues(alpha: 0.55 * alpha);
}

Widget _metaPill(
  BuildContext context,
  String text, {
  Color? color,
  Color? background,
  double fontSize = 10.5,
  FontWeight fontWeight = FontWeight.w600,
  EdgeInsetsGeometry padding =
      const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
  double radius = 6,
}) {
  final cs = Theme.of(context).colorScheme;
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final fg = color ?? cs.onSurfaceVariant;
  final bg = background ??
      (isDark
          ? Colors.white.withValues(alpha: 0.08)
          : cs.surfaceContainerHighest.withValues(alpha: 0.72));
  return Container(
    padding: padding,
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: color != null
            ? color.withValues(alpha: 0.25)
            : _subtleBorder(context, alpha: 0.8),
        width: 0.6,
      ),
    ),
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: fontWeight,
        height: 1.15,
        color: fg,
      ),
    ),
  );
}

Widget _sourceIconFrame(
  BuildContext context,
  SuwayomiService service,
  String iconUrl, {
  double size = 40,
  IconData fallbackIcon = Icons.extension_outlined,
}) {
  final cs = Theme.of(context).colorScheme;
  final isDark = Theme.of(context).brightness == Brightness.dark;
  return Container(
    width: size,
    height: size,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: isDark
          ? Colors.white.withValues(alpha: 0.06)
          : cs.surfaceContainerHighest.withValues(alpha: 0.65),
      borderRadius: BorderRadius.circular(size * 0.25),
      border: Border.all(color: _subtleBorder(context), width: 0.7),
    ),
    child: iconUrl.isNotEmpty
        ? Padding(
            padding: const EdgeInsets.all(3),
            child: Image.network(
              iconUrl,
              key: ValueKey(iconUrl),
              cacheWidth: (size * MediaQuery.devicePixelRatioOf(context))
                  .round()
                  .clamp(120, 720),
              gaplessPlayback: true,
              filterQuality: FilterQuality.medium,
              fit: BoxFit.contain,
              headers: _sameOriginHeaders(service, iconUrl),
              errorBuilder: (_, __, ___) =>
                  Icon(fallbackIcon, size: size * 0.5, color: cs.primary),
            ),
          )
        : Icon(fallbackIcon, size: size * 0.5, color: cs.primary),
  );
}

Widget _coverThumb(
  BuildContext context,
  SuwayomiService service,
  String? url, {
  double width = 44,
  double height = 60,
  double radius = 8,
  IconData fallbackIcon = Icons.menu_book_outlined,
}) {
  final cs = Theme.of(context).colorScheme;
  final isDark = Theme.of(context).brightness == Brightness.dark;
  return Container(
    width: width,
    height: height,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: isDark
          ? Colors.white.withValues(alpha: 0.06)
          : cs.surfaceContainerHighest.withValues(alpha: 0.7),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: _subtleBorder(context), width: 0.6),
    ),
    child: url != null && url.isNotEmpty
        ? Image.network(
            url,
            key: ValueKey(url),
            cacheWidth: (width * MediaQuery.devicePixelRatioOf(context))
                .round()
                .clamp(120, 720),
            gaplessPlayback: true,
            filterQuality: FilterQuality.medium,
            fit: BoxFit.cover,
            headers: _sameOriginHeaders(service, url),
            errorBuilder: (_, __, ___) => Center(
              child: Icon(fallbackIcon, size: 18, color: cs.outline),
            ),
          )
        : Center(
            child: Icon(fallbackIcon, size: 18, color: cs.outline),
          ),
  );
}

Widget _suwayomiEmptyState(
  BuildContext context, {
  required IconData icon,
  required String title,
  String? subtitle,
  Widget? action,
}) {
  final cs = Theme.of(context).colorScheme;
  final isDark = Theme.of(context).brightness == Brightness.dark;
  return Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: cs.primary.withValues(alpha: isDark ? 0.12 : 0.08),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: cs.primary.withValues(alpha: isDark ? 0.22 : 0.14),
                width: 1,
              ),
            ),
            child: Icon(icon, size: 32, color: cs.primary.withValues(alpha: 0.85)),
          ),
          const SizedBox(height: 16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
          ),
          if (subtitle != null && subtitle.isNotEmpty) ...[
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340),
              child: Text(
                subtitle,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.45,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
          ],
          if (action != null) ...[
            const SizedBox(height: 16),
            action,
          ],
        ],
      ),
    ),
  );
}

class SuwayomiPage extends StatefulWidget {
  const SuwayomiPage({
    super.key,
    this.initialTabIndex = 0,
    this.showInternalTabs = false,
  });

  final int initialTabIndex;
  final bool showInternalTabs;

  @override
  State<SuwayomiPage> createState() => _SuwayomiPageState();
}

class _SuwayomiPageState extends State<SuwayomiPage>
    with TickerProviderStateMixin {
  final service = SuwayomiService.instance;
  late final TabController _tabController;
  static const _tabTitles = ['书架', '更新', '历史', '浏览', '更多'];

  int? _selectedCategoryId;
  bool _librarySelectMode = false;
  final Set<int> _selectedMangaIds = {};
  String _librarySearch = '';
  bool _librarySearchExpanded = false;
  final _librarySearchCtrl = TextEditingController();
  final _libConfig = LibraryViewConfig();
  final _libFilterKey = GlobalKey();
  bool _updDownloaded = false;
  bool _updUnread = false;
  bool _updStarted = false;
  bool _updBookmarked = false;
  final Set<String> _updExcludedScanlators = {};
  String _historySearch = '';
  bool _historySearchExpanded = false;
  final _historySearchCtrl = TextEditingController();
  bool _historyFilterUnfinishedManga = false;
  bool _historyFilterUnfinishedChapter = false;
  bool _historyFilterNotInLibrary = false;
  bool _historySelectMode = false;
  final Set<int> _selectedHistoryMangaIds = {};
  String _sourceSearch = '';
  String _extSearch = '';
  String _extFilter = 'all'; // all | installed | update | available
  String _extLang = 'ALL';
  String _importMode = 'apk'; // apk | jar
  final _repoController = TextEditingController();
  final math.Random _rng = math.Random.secure();
  int? _lastRandomMangaId;
  String? _repoNotice;
  String? _jarNotice;

  Future<void> _pickAndConvertApk() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['apk'],
    );
    final path = res?.files.single.path;
    if (path == null || path.isEmpty) return;
    final result = await service.convertAndInstallApkResult(path);
    if (!mounted) return;
    setState(() => _jarNotice = result.message);
    if (result.needsRefreshRetry) {
      _showExtensionActionSnack(result);
    }
  }

  Future<void> _pickAndInstallJar() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jar'],
    );
    final path = res?.files.single.path;
    if (path == null || path.isEmpty) return;
    final result = await service.installJarFileResult(path);
    if (!mounted) return;
    setState(() => _jarNotice = result.message);
    if (result.needsRefreshRetry) {
      _showExtensionActionSnack(result);
    }
  }

  Future<void> _exportJar(String pkgName) async {
    try {
      final exported = await service.exportExtensionToJar(pkgName);
      final savePath = await FilePicker.platform.saveFile(
        dialogTitle: '导出通用扩展',
        fileName: exported.jarFileName,
        type: FileType.custom,
        allowedExtensions: ['jar'],
      );
      if (savePath == null || savePath.isEmpty) {
        if (!mounted) return;
        setState(() => _jarNotice = '后端已准备 ${exported.jarFileName}，已取消本地保存');
        return;
      }
      final finalPath =
          savePath.toLowerCase().endsWith('.jar') ? savePath : '$savePath.jar';
      await service.client.downloadExtensionJar(exported.downloadUrl, finalPath);
      if (!mounted) return;
      setState(() => _jarNotice = '已导出到 $finalPath');
    } catch (e) {
      if (!mounted) return;
      setState(() => _jarNotice = '导出 .jar 失败：$e');
    }
  }

  StreamSubscription<GamepadButton>? _gamepadBtnSub;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 5,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 4),
    );
    _tabController.addListener(_onTabChanged);
    service.addListener(_onServiceChanged);
    _gamepadBtnSub = XboxGamepadService.instance.onButton.listen((button) {
      if (!mounted ||
          ComicReadingPageLogic.isReaderActive ||
          XboxGamepadService.instance.isCapturing ||
          !InputControlConfig.instance.gamepadEnabled) {
        return;
      }
      final action = InputControlConfig.instance.matchGamepadButton(
        button,
        inReader: false,
      );
      if (action != null) {
        _handleGlobalInputAction(action);
      }
    });
    service.init().then((_) {
      if (!mounted) return;
      setState(() {});
    });
  }

  void _handleGlobalInputAction(InputAction action) {
    if (!mounted) return;
    switch (action) {
      case InputAction.quickSwitcher:
        _openQuickSwitcher();
      case InputAction.refreshCurrent:
        final tab = _tabController.index;
        if (tab == 0) {
          service.refreshLibrary();
        } else if (tab == 1) {
          service.refreshUpdates();
        } else if (tab == 2) {
          service.refreshHistory();
        } else if (tab == 3) {
          service.refreshBrowse(fetchExtensions: true);
        } else {
          service.refreshDownloads();
        }
      case InputAction.navigateBack:
        final nav = Navigator.maybeOf(context);
        if (nav != null && nav.canPop()) {
          nav.maybePop();
        }
      case InputAction.nextTab:
        final next = (_tabController.index + 1) % _tabController.length;
        _tabController.animateTo(next);
      case InputAction.prevTab:
        final prev = (_tabController.index - 1 + _tabController.length) %
            _tabController.length;
        _tabController.animateTo(prev);
      case InputAction.nextPage:
      case InputAction.prevPage:
      case InputAction.scrollDown:
      case InputAction.scrollUp:
      case InputAction.nextChapter:
      case InputAction.prevChapter:
      case InputAction.toggleToolbar:
      case InputAction.toggleFullscreen:
      case InputAction.zoomIn:
      case InputAction.zoomOut:
      case InputAction.resetZoom:
      case InputAction.openChapters:
      case InputAction.exitReader:
        break;
    }
  }

  bool _isTextInputFocused() {
    final focusCtx = FocusManager.instance.primaryFocus?.context;
    if (focusCtx == null) return false;
    return focusCtx.widget is EditableText ||
        focusCtx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  @override
  void didUpdateWidget(covariant SuwayomiPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextIndex = widget.initialTabIndex.clamp(0, 4);
    if (oldWidget.initialTabIndex != widget.initialTabIndex &&
        _tabController.index != nextIndex) {
      _tabController.index = nextIndex;
      if (nextIndex == 4 && service.status.connected) {
        service.refreshDownloads();
        service.refreshDownloadedChapters();
        service.refreshDownloadSettings();
      }
    }
  }

  void _onTabChanged() {
    if (_tabController.indexIsChanging) return;
    if (_tabController.index == 4 && service.status.connected) {
      service.refreshDownloads();
      service.refreshDownloadedChapters();
      service.refreshDownloadSettings();
    }
    if (mounted) setState(() {});
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    _showSafeSnack(context, msg);
  }

  void _showExtensionActionSnack(SuwayomiExtensionActionResult result) {
    if (!mounted) return;
    if (!result.needsRefreshRetry) {
      _showSnack(result.message);
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null || Scaffold.maybeOf(context) == null) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(result.message),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: '重试刷新',
          onPressed: () {
            unawaited(
              service.refreshBrowse().then((ok) {
                if (!mounted) return;
                _showSnack(
                  ok
                      ? '图源/扩展列表已刷新'
                      : '刷新失败：${service.browseRefreshError ?? service.lastError ?? '请稍后重试'}',
                );
              }),
            );
          },
        ),
      ),
    );
  }

  void _pruneSelections() {
    final visibleLibIds = service.libraryMangas
        .where((m) => !service.isMangaHiddenLocked(m.id, m))
        .map((m) => m.id)
        .toSet();
    _selectedMangaIds.retainAll(visibleLibIds);
    final visibleHistIds = service.history
        .where((ch) => !service.isMangaHiddenLocked(ch.mangaId, ch.manga))
        .map((ch) => ch.mangaId)
        .toSet();
    _selectedHistoryMangaIds.retainAll(visibleHistIds);
    if (!service.showHiddenLocked &&
        _selectedCategoryId != null &&
        service.hiddenCategoryIds.contains(_selectedCategoryId)) {
      _selectedCategoryId = null;
    }
  }

  void _onServiceChanged() {
    _pruneSelections();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _gamepadBtnSub?.cancel();
    _gamepadBtnSub = null;
    _tabController.removeListener(_onTabChanged);
    service.removeListener(_onServiceChanged);
    _tabController.dispose();
    _repoController.dispose();
    _librarySearchCtrl.dispose();
    _historySearchCtrl.dispose();
    super.dispose();
  }

  void _openManga(SuwayomiManga manga) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SuwayomiMangaDetailPage(initialManga: manga),
      ),
    );
  }

  void _openSource(SuwayomiSource source) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SuwayomiSourceBrowsePage(source: source),
      ),
    );
  }

  Future<void> _openSourceSettings(SuwayomiSource source) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => SuwayomiSourceSettingsPage(source: source),
      ),
    );
    if (changed == true) {
      await service.refreshBrowse();
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final activeTab = _tabController.index.clamp(0, 4);
    final activeTitle = _tabTitles[activeTab];
    final AppBar appBar;
    if (activeTab == 0 && _librarySelectMode) {
      final filteredLib = _getFilteredLibraryMangas();
      appBar = AppBar(
        backgroundColor: cs.surfaceContainerHigh,
        leading: IconButton(
          tooltip: '退出选择',
          icon: const Icon(Icons.close),
          onPressed: () => setState(() {
            _librarySelectMode = false;
            _selectedMangaIds.clear();
          }),
        ),
        title: Text('${_selectedMangaIds.length}'),
        actions: [
          IconButton(
            tooltip: '全选',
            icon: const Icon(Icons.select_all),
            onPressed: () => setState(() {
              _selectedMangaIds
                ..clear()
                ..addAll(filteredLib.map((e) => e.id));
            }),
          ),
          IconButton(
            tooltip: '反选',
            icon: const Icon(Icons.flip_to_back),
            onPressed: () => setState(() {
              final all = filteredLib.map((e) => e.id).toSet();
              final next = all.difference(_selectedMangaIds);
              _selectedMangaIds
                ..clear()
                ..addAll(next);
            }),
          ),
          IconButton(
            tooltip: '批量下载未读章节',
            icon: const Icon(Icons.download_outlined),
            onPressed: _selectedMangaIds.isEmpty
                ? null
                : () async {
                    _pruneSelections();
                    final visibleIds =
                        filteredLib.map((e) => e.id).toSet();
                    final ids = _selectedMangaIds
                        .where(visibleIds.contains)
                        .toList();
                    if (ids.isEmpty) {
                      _showSnack('没有可下载的可见作品');
                      return;
                    }
                    var queued = 0;
                    try {
                      for (final mid in ids) {
                        final detail = await service.client
                            .getMangaDetail(mid, refreshFromSource: false);
                        final chIds = detail.$2
                            .where((c) => !c.isRead && !c.isDownloaded)
                            .map((c) => c.id)
                            .toList();
                        if (chIds.isNotEmpty) {
                          await service.enqueueDownloads(chIds);
                          queued += chIds.length;
                        }
                      }
                      if (mounted) {
                        setState(() {
                          _selectedMangaIds.clear();
                          _librarySelectMode = false;
                        });
                      }
                      _showSnack('已将 $queued 话未读章节加入下载队列');
                    } catch (e) {
                      _showSnack('批量下载失败：$e');
                    }
                  },
          ),
          IconButton(
            tooltip: '批量分类',
            icon: const Icon(Icons.label_outline),
            onPressed: _selectedMangaIds.isEmpty
                ? null
                : () async {
                    _pruneSelections();
                    final visibleIds =
                        filteredLib.map((e) => e.id).toSet();
                    final ids = _selectedMangaIds
                        .where(visibleIds.contains)
                        .toList();
                    if (ids.isEmpty) {
                      _showSnack('没有可分类的可见作品');
                      return;
                    }
                    final picked = await _pickBatchCategories();
                    if (picked == null) return;
                    try {
                      await service.client.updateMangasCategories(
                        ids,
                        addToCategories: picked,
                        clearCategories: true,
                      );
                      await service.refreshLibrary();
                      if (mounted) {
                        setState(() {
                          _selectedMangaIds.clear();
                          _librarySelectMode = false;
                        });
                      }
                      _showSnack('已批量更新分类');
                    } catch (e) {
                      _showSnack('批量分类失败：$e');
                    }
                  },
          ),
          IconButton(
            tooltip: '移出书架',
            icon: const Icon(Icons.delete_outline),
            onPressed: _selectedMangaIds.isEmpty
                ? null
                : () async {
                    _pruneSelections();
                    final visibleIds =
                        filteredLib.map((e) => e.id).toSet();
                    final ids = _selectedMangaIds
                        .where(visibleIds.contains)
                        .toList();
                    if (ids.isEmpty) {
                      _showSnack('没有可移出的可见作品');
                      return;
                    }
                    final count = ids.length;
                    final ok = await showBlurredDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('批量移出书架'),
                        content: Text('确定将选中的 $count 本漫画移出书架？'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('取消'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('移出'),
                          ),
                        ],
                      ),
                    );
                    if (ok != true) return;
                    try {
                      await service.client.updateMangasInLibrary(
                        ids,
                        false,
                      );
                      await service.refreshLibrary();
                      if (mounted) {
                        setState(() {
                          _selectedMangaIds.clear();
                          _librarySelectMode = false;
                        });
                      }
                      _showSnack('已将 $count 本漫画移出书架');
                    } catch (e) {
                      _showSnack('批量移出失败：$e');
                    }
                  },
          ),
        ],
      );
    } else if (activeTab == 2 && _historySelectMode) {
      final filteredHist = _getFilteredHistory();
      appBar = AppBar(
        backgroundColor: cs.surfaceContainerHigh,
        leading: IconButton(
          tooltip: '退出选择',
          icon: const Icon(Icons.close),
          onPressed: () => setState(() {
            _historySelectMode = false;
            _selectedHistoryMangaIds.clear();
          }),
        ),
        title: Text('${_selectedHistoryMangaIds.length}'),
        actions: [
          IconButton(
            tooltip: '全选',
            icon: const Icon(Icons.select_all),
            onPressed: () => setState(() {
              _selectedHistoryMangaIds
                ..clear()
                ..addAll(filteredHist.map((e) => e.mangaId));
            }),
          ),
          IconButton(
            tooltip: '反选',
            icon: const Icon(Icons.flip_to_back),
            onPressed: () => setState(() {
              final all = filteredHist.map((e) => e.mangaId).toSet();
              final next = all.difference(_selectedHistoryMangaIds);
              _selectedHistoryMangaIds
                ..clear()
                ..addAll(next);
            }),
          ),
          IconButton(
            tooltip: '删除选中历史',
            icon: const Icon(Icons.delete_outline),
            onPressed: _selectedHistoryMangaIds.isEmpty
                ? null
                : () async {
                    _pruneSelections();
                    final visibleIds =
                        filteredHist.map((e) => e.mangaId).toSet();
                    final ids = _selectedHistoryMangaIds
                        .where(visibleIds.contains)
                        .toList();
                    if (ids.isEmpty) {
                      _showSnack('没有可删除的可见历史');
                      return;
                    }
                    try {
                      for (final mid in ids) {
                        await service.clearHistory(mangaId: mid);
                      }
                      if (mounted) {
                        setState(() {
                          _selectedHistoryMangaIds.clear();
                          _historySelectMode = false;
                        });
                      }
                      _showSnack('已移除 ${ids.length} 条历史记录');
                    } catch (e) {
                      _showSnack('批量删除失败：$e');
                    }
                  },
          ),
        ],
      );
    } else {
      final isDark = Theme.of(context).brightness == Brightness.dark;
      final isCompactWidth = MediaQuery.sizeOf(context).width < 680;
      final searchExpanded =
          (_tabController.index == 0 && _librarySearchExpanded) ||
              (_tabController.index == 2 && _historySearchExpanded);
      final hideOptionalChips = isCompactWidth && searchExpanded;
      appBar = AppBar(
        title: Row(
          children: [
            Flexible(
              child: Text(
                widget.showInternalTabs ? 'Yomihime' : activeTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (!hideOptionalChips) ...[
              const SizedBox(width: 8),
              Flexible(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: service.status.connected
                        ? (isDark
                            ? const Color(0xFF1B5E20).withValues(alpha: 0.45)
                            : const Color(0xFFE8F5E9))
                        : cs.errorContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    service.status.connected
                        ? (isCompactWidth
                            ? '已连接'
                            : '已连接 ${service.status.version}')
                        : '未连接',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: service.status.connected
                          ? (isDark
                              ? const Color(0xFFA5D6A7)
                              : const Color(0xFF1B5E20))
                          : cs.onErrorContainer,
                    ),
                  ),
                ),
              ),
            ],
            if (service.downloadedOnly && !isCompactWidth) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: cs.secondaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '仅已下载',
                  style: TextStyle(
                    fontSize: 11,
                    color: cs.onSecondaryContainer,
                  ),
                ),
              ),
            ],
            if (service.incognitoMode && !isCompactWidth) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: cs.tertiaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '无痕',
                  style: TextStyle(
                    fontSize: 11,
                    color: cs.onTertiaryContainer,
                  ),
                ),
              ),
            ],
          ],
        ),
        actions: _buildTabActions(cs),
        bottom: widget.showInternalTabs
            ? TabBar(
                controller: _tabController,
                isScrollable: true,
                tabs: [
                  Tab(
                    text:
                        '书架 (${service.libraryMangas.where((m) => !service.isMangaHiddenLocked(m.id, m)).length})',
                  ),
                  const Tab(text: '更新'),
                  const Tab(text: '历史'),
                  const Tab(text: '浏览'),
                  Tab(
                    text: service.downloadQueue.isEmpty
                        ? '更多'
                        : '更多 (${service.downloadQueue.length})',
                  ),
                ],
              )
            : null,
      );
    }
    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        if (ComicReadingPageLogic.isReaderActive ||
            XboxGamepadService.instance.isCapturing ||
            !InputControlConfig.instance.keyboardEnabled ||
            _isTextInputFocused()) {
          return KeyEventResult.ignored;
        }
        final action = InputControlConfig.instance.matchKeyEvent(
          event,
          inReader: false,
        );
        if (action == null) return KeyEventResult.ignored;
        _handleGlobalInputAction(action);
        return KeyEventResult.handled;
      },
      child: Scaffold(
      appBar: appBar,
      body: Column(
        children: [
          if (service.loading) const LinearProgressIndicator(minHeight: 2),
          if (service.lastError != null && service.lastError!.isNotEmpty)
            Container(
              width: double.infinity,
              color: cs.errorContainer,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                service.lastError!,
                style: TextStyle(color: cs.onErrorContainer, fontSize: 12),
              ),
            ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              physics: widget.showInternalTabs
                  ? null
                  : const NeverScrollableScrollPhysics(),
              children: [
                _buildLibraryTab(),
                _buildUpdatesTab(),
                _buildHistoryTab(),
                _buildBrowseHubTab(),
                _buildMoreHubTab(),
              ],
            ),
          ),
        ],
      ),
    ),
    );
  }

  void _openQuickSwitcher() {
    if (service.appLockEnabled && !service.appUnlocked) return;
    showSuwayomiQuickSwitcher(
      context: context,
      onOpenManga: _openManga,
      onOpenSource: _openSource,
      onAction: (actionId) async {
        switch (actionId) {
          case 'open_global_search':
            _openGlobalSearch();
          case 'update_library':
            try {
              await service.triggerLibraryUpdate();
              _showSnack('已触发书架检查更新');
            } catch (e) {
              _showSnack('检查更新失败：$e');
            }
          case 'random_manga':
            _openRandomLibraryManga(_getFilteredLibraryMangas());
          case 'open_calendar':
            if (!mounted) return;
            Navigator.of(context).push(
              buildUpdateCalendarRoute(onOpenManga: _openManga),
            );
          case 'open_stats':
            if (!mounted) return;
            Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SuwayomiStatsPage()),
            );
          case 'open_downloads':
            if (!mounted) return;
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => const SuwayomiDownloadQueuePage(),
              ),
            );
          case 'open_downloaded_mangas':
            if (!mounted) return;
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) =>
                    SuwayomiDownloadedMangasPage(onOpenManga: _openManga),
              ),
            );
          case 'open_update_errors':
            if (!mounted) return;
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) =>
                    SuwayomiUpdateErrorsPage(onOpenManga: _openManga),
              ),
            );
          case 'toggle_incognito':
            await service.setIncognitoMode(!service.incognitoMode);
            _showSnack(service.incognitoMode ? '已开启无痕模式' : '已关闭无痕模式');
          case 'toggle_downloaded_only':
            await service.setDownloadedOnly(!service.downloadedOnly);
            _showSnack(service.downloadedOnly ? '已开启仅限已下载' : '已关闭仅限已下载');
          case 'toggle_nsfw':
            await service.setShowNsfw(!service.showNsfw);
            _showSnack(service.showNsfw ? '已显示 18+ 内容' : '已隐藏 18+ 内容');
          case 'open_settings':
            if (!mounted) return;
            Navigator.of(context).push(SettingsPage.route());
        }
      },
    );
  }

  Widget _buildImportSplitButton() {
    final cs = Theme.of(context).colorScheme;
    final isApk = _importMode == 'apk';
    final disabled = service.loading;
    return Material(
      color: disabled ? cs.surfaceContainerHighest : cs.primary,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: disabled
                ? null
                : (isApk ? _pickAndConvertApk : _pickAndInstallJar),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isApk ? Icons.android : Icons.file_open_outlined,
                    size: 17,
                    color: disabled ? cs.outline : cs.onPrimary,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    isApk ? '导入 APK' : '导入 .jar',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: disabled ? cs.outline : cs.onPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Container(
            width: 1,
            height: 22,
            color: (disabled ? cs.outline : cs.onPrimary)
                .withValues(alpha: 0.3),
          ),
          PopupMenuButton<String>(
            tooltip: '切换导入格式',
            enabled: !disabled,
            padding: EdgeInsets.zero,
            onSelected: (mode) => setState(() => _importMode = mode),
            itemBuilder: (_) => [
              CheckedPopupMenuItem<String>(
                value: 'apk',
                checked: isApk,
                child: const Text('导入 APK'),
              ),
              CheckedPopupMenuItem<String>(
                value: 'jar',
                checked: !isApk,
                child: const Text('导入通用 .jar'),
              ),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
              child: Icon(
                Icons.arrow_drop_down,
                size: 18,
                color: disabled ? cs.outline : cs.onPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openCategoryManager() async {
    final nameCtrl = TextEditingController();
    try {
      await showBlurredDialog<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) {
            final visibleCats = service.showHiddenLocked
                ? service.categories
                : service.categories.where((c) => !c.isHidden).toList();
            final reorderable = visibleCats.where((c) => c.id != 0).toList();
            return AlertDialog(
              title: const Text('管理书架分类'),
              content: SizedBox(
                width: math.min(420.0, MediaQuery.sizeOf(ctx).width - 64.0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: nameCtrl,
                            decoration: const InputDecoration(
                              isDense: true,
                              labelText: '新建分类名称',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: () async {
                            final name = nameCtrl.text.trim();
                            if (name.isEmpty) return;
                            try {
                              await service.client.createCategory(name);
                              nameCtrl.clear();
                              await service.refreshLibrary();
                              if (ctx.mounted) setDialogState(() {});
                            } catch (e) {
                              _showSnack('创建分类失败：$e');
                            }
                          },
                          child: const Text('添加'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          for (var i = 0; i < visibleCats.length; i++) ...[
                            Builder(builder: (_) {
                              final cat = visibleCats[i];
                              final posInReorderable =
                                  reorderable.indexWhere((c) => c.id == cat.id);
                              final excludedUpdate =
                                  cat.includeInUpdate == 'EXCLUDE';
                              return ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(
                                  cat.isHidden
                                      ? Icons.lock_outline
                                      : Icons.label_outline,
                                ),
                                title: Text(cat.name),
                                subtitle: cat.id == 0
                                    ? const Text('默认分类',
                                        style: TextStyle(fontSize: 11))
                                    : (excludedUpdate
                                        ? const Text('已排除自动更新',
                                            style: TextStyle(fontSize: 11))
                                        : null),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (cat.id != 0 && posInReorderable > 0)
                                      IconButton(
                                        tooltip: '上移',
                                        visualDensity: VisualDensity.compact,
                                        icon: const Icon(Icons.arrow_upward,
                                            size: 16),
                                        onPressed: () async {
                                          try {
                                            await service.client
                                                .updateCategoryOrder(
                                                    cat.id, posInReorderable);
                                            await service.refreshLibrary();
                                            if (ctx.mounted) {
                                              setDialogState(() {});
                                            }
                                          } catch (e) {
                                            _showSnack('排序失败：$e');
                                          }
                                        },
                                      ),
                                    if (cat.id != 0 &&
                                        posInReorderable >= 0 &&
                                        posInReorderable <
                                            reorderable.length - 1)
                                      IconButton(
                                        tooltip: '下移',
                                        visualDensity: VisualDensity.compact,
                                        icon: const Icon(Icons.arrow_downward,
                                            size: 16),
                                        onPressed: () async {
                                          try {
                                            await service.client
                                                .updateCategoryOrder(cat.id,
                                                    posInReorderable + 2);
                                            await service.refreshLibrary();
                                            if (ctx.mounted) {
                                              setDialogState(() {});
                                            }
                                          } catch (e) {
                                            _showSnack('排序失败：$e');
                                          }
                                        },
                                      ),
                                    if (cat.id != 0)
                                      IconButton(
                                        tooltip: '重命名分类',
                                        visualDensity: VisualDensity.compact,
                                        icon: const Icon(
                                            Icons.drive_file_rename_outline,
                                            size: 17),
                                        onPressed: () async {
                                          final renameCtrl =
                                              TextEditingController(
                                                  text: cat.name);
                                          String? nextName;
                                          try {
                                            nextName =
                                                await showBlurredDialog<String>(
                                              context: ctx,
                                              builder: (dCtx) => AlertDialog(
                                                title: const Text('重命名分类'),
                                                content: TextField(
                                                  controller: renameCtrl,
                                                  autofocus: true,
                                                  decoration:
                                                      const InputDecoration(
                                                    labelText: '分类名称',
                                                    border:
                                                        OutlineInputBorder(),
                                                  ),
                                                ),
                                                actions: [
                                                  TextButton(
                                                    onPressed: () =>
                                                        Navigator.pop(dCtx),
                                                    child: const Text('取消'),
                                                  ),
                                                  FilledButton(
                                                    onPressed: () =>
                                                        Navigator.pop(
                                                            dCtx,
                                                            renameCtrl.text
                                                                .trim()),
                                                    child: const Text('保存'),
                                                  ),
                                                ],
                                              ),
                                            );
                                          } finally {
                                            renameCtrl.dispose();
                                          }
                                          if (nextName == null ||
                                              nextName.isEmpty ||
                                              nextName == cat.name) {
                                            return;
                                          }
                                          try {
                                            await service.client.updateCategory(
                                                id: cat.id, name: nextName);
                                            await service.refreshLibrary();
                                            if (ctx.mounted) {
                                              setDialogState(() {});
                                            }
                                          } catch (e) {
                                            _showSnack('重命名失败：$e');
                                          }
                                        },
                                      ),
                                    if (cat.id != 0)
                                      IconButton(
                                        tooltip: excludedUpdate
                                            ? '包含于书架更新'
                                            : '排除于书架更新',
                                        visualDensity: VisualDensity.compact,
                                        icon: Icon(
                                          excludedUpdate
                                              ? Icons.sync_disabled
                                              : Icons.sync,
                                          size: 17,
                                        ),
                                        onPressed: () async {
                                          try {
                                            await service.client.updateCategory(
                                              id: cat.id,
                                              includeInUpdate: excludedUpdate
                                                  ? 'INCLUDE'
                                                  : 'EXCLUDE',
                                            );
                                            await service.refreshLibrary();
                                            if (ctx.mounted) {
                                              setDialogState(() {});
                                            }
                                          } catch (e) {
                                            _showSnack('更新策略保存失败：$e');
                                          }
                                        },
                                      ),
                                    IconButton(
                                      tooltip: cat.isHidden ? '取消隐藏' : '设为隐藏分类',
                                      visualDensity: VisualDensity.compact,
                                      icon: Icon(
                                        cat.isHidden
                                            ? Icons.visibility_off
                                            : Icons.visibility,
                                        size: 17,
                                      ),
                                      onPressed: () async {
                                        try {
                                          await service.client
                                              .setCategoryHidden(
                                                  cat.id, !cat.isHidden);
                                          await service.refreshLibrary();
                                          if (ctx.mounted) {
                                            setDialogState(() {});
                                          }
                                        } catch (e) {
                                          _showSnack('更新隐藏状态失败：$e');
                                        }
                                      },
                                    ),
                                    if (cat.id != 0)
                                      IconButton(
                                        tooltip: '删除分类',
                                        visualDensity: VisualDensity.compact,
                                        icon: const Icon(Icons.delete_outline,
                                            size: 17),
                                        onPressed: () async {
                                          try {
                                            await service.client
                                                .deleteCategory(cat.id);
                                            if (_selectedCategoryId == cat.id) {
                                              _selectedCategoryId = null;
                                            }
                                            await service.refreshLibrary();
                                            if (ctx.mounted) {
                                              setDialogState(() {});
                                            }
                                          } catch (e) {
                                            _showSnack('删除分类失败：$e');
                                          }
                                        },
                                      ),
                                  ],
                                ),
                              );
                            }),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('完成'),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      nameCtrl.dispose();
    }
  }

  void _openGlobalSearch([String initialQuery = '']) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SuwayomiGlobalSearchPage(initialQuery: initialQuery),
      ),
    );
  }

  List<Widget> _buildTabActions(ColorScheme cs) {
    final tab = _tabController.index;
    if (tab == 0) {
      final filterCount = _libConfig.activeFilterCount;
      return [
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: _librarySearchExpanded
              ? SizedBox(
                  width: (MediaQuery.sizeOf(context).width - 260)
                      .clamp(110.0, 240.0),
                  height: 36,
                  child: TextField(
                    controller: _librarySearchCtrl,
                    autofocus: true,
                    decoration: InputDecoration(
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      hintText: '搜索书架…',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      suffixIcon: _librarySearch.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 16),
                              onPressed: () {
                                _librarySearchCtrl.clear();
                                setState(() => _librarySearch = '');
                              },
                            )
                          : null,
                    ),
                    onChanged: (v) => setState(() => _librarySearch = v),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        IconButton(
          tooltip: _librarySearchExpanded ? '收起搜索' : '搜索书架',
          icon: Icon(_librarySearchExpanded ? Icons.close : Icons.search),
          onPressed: () => setState(() {
            _librarySearchExpanded = !_librarySearchExpanded;
            if (!_librarySearchExpanded) {
              _librarySearchCtrl.clear();
              _librarySearch = '';
            }
          }),
        ),
        IconButton(
          key: _libFilterKey,
          tooltip: '筛选 / 排序 / 显示 / 分组',
          icon: Badge(
            isLabelVisible: filterCount > 0,
            label: Text('$filterCount'),
            child: const Icon(Icons.filter_list),
          ),
          onPressed: () {
            _libConfig.showHiddenCategories = service.showHiddenLocked;
            showLibraryFilterPopover(
              context: context,
              anchorKey: _libFilterKey,
              config: _libConfig,
              onChanged: () {
                if (service.showHiddenLocked !=
                    _libConfig.showHiddenCategories) {
                  service.setShowHiddenLocked(_libConfig.showHiddenCategories);
                }
                if (service.libraryPerCategorySort) {
                  unawaited(service.setCategorySortPref(
                    _selectedCategoryId,
                    _libConfig.sortBy,
                    _libConfig.sortDesc,
                  ));
                }
                if (mounted) setState(() {});
              },
              onNotice: _showSnack,
            );
          },
        ),
        PopupMenuButton<String>(
          tooltip: '更多操作',
          icon: const Icon(Icons.more_vert),
          onSelected: (action) async {
            switch (action) {
              case 'update_lib':
                try {
                  await service.triggerLibraryUpdate();
                  _showSnack('已触发书架检查更新');
                } catch (e) {
                  _showSnack('检查更新失败：$e');
                }
              case 'update_cat':
                final catId = _selectedCategoryId;
                try {
                  if (catId != null) {
                    await service.triggerCategoryUpdate(catId);
                    _showSnack('已触发当前分类检查更新');
                  } else {
                    await service.triggerLibraryUpdate();
                    _showSnack('未指定分类，已触发全部书架更新');
                  }
                } catch (e) {
                  _showSnack('分类更新失败：$e');
                }
              case 'random':
                _openRandomLibraryManga(_getFilteredLibraryMangas());
              case 'toggle_continue_strip':
                final next = !service.showContinueReadingStrip;
                await service.setShowContinueReadingStrip(next);
                _showSnack(next ? '已显示继续阅读栏' : '已隐藏继续阅读栏');
              case 'rebuild_download':
                await _rebuildDownloadAll();
              case 'sync':
                _showSyncPlaceholderDialog();
            }
          },
          itemBuilder: (_) => [
            const PopupMenuItem(
              value: 'update_lib',
              child: ListTile(
                dense: true,
                leading: Icon(Icons.sync, size: 18),
                title: Text('更新书架'),
              ),
            ),
            const PopupMenuItem(
              value: 'update_cat',
              child: ListTile(
                dense: true,
                leading: Icon(Icons.label_important_outline, size: 18),
                title: Text('更新分类'),
              ),
            ),
            const PopupMenuItem(
              value: 'random',
              child: ListTile(
                dense: true,
                leading: Icon(Icons.casino_outlined, size: 18),
                title: Text('随机打开作品'),
              ),
            ),
            PopupMenuItem(
              value: 'toggle_continue_strip',
              child: ListTile(
                dense: true,
                leading: Icon(
                  service.showContinueReadingStrip
                      ? Icons.history_toggle_off
                      : Icons.history,
                  size: 18,
                ),
                title: Text(
                  service.showContinueReadingStrip ? '隐藏继续阅读栏' : '显示继续阅读栏',
                ),
              ),
            ),
            const PopupMenuItem(
              value: 'rebuild_download',
              child: ListTile(
                dense: true,
                leading: Icon(Icons.download_for_offline_outlined, size: 18),
                title: Text('重建下载所有'),
              ),
            ),
            const PopupMenuItem(
              value: 'sync',
              child: ListTile(
                dense: true,
                leading: Icon(Icons.cloud_sync_outlined, size: 18),
                title: Text('同步书架'),
              ),
            ),
          ],
        ),
      ];
    }
    if (tab == 1) {
      final updCount = (_updDownloaded ? 1 : 0) +
          (_updUnread ? 1 : 0) +
          (_updStarted ? 1 : 0) +
          (_updBookmarked ? 1 : 0) +
          _updExcludedScanlators.length;
      return [
        IconButton(
          tooltip: '筛选更新',
          icon: Badge(
            isLabelVisible: updCount > 0,
            label: Text('$updCount'),
            child: const Icon(Icons.filter_list),
          ),
          onPressed: _openUpdatesFilterDialog,
        ),
        IconButton(
          tooltip: '更新日历',
          icon: const Icon(Icons.calendar_month_outlined),
          onPressed: () => Navigator.of(context).push(
            buildUpdateCalendarRoute(onOpenManga: _openManga),
          ),
        ),
        IconButton(
          tooltip: '刷新更新',
          icon: const Icon(Icons.refresh),
          onPressed: () => service.refreshUpdates(),
        ),
      ];
    }
    if (tab == 2) {
      final histFilterCount = (_historyFilterUnfinishedManga ? 1 : 0) +
          (_historyFilterUnfinishedChapter ? 1 : 0) +
          (_historyFilterNotInLibrary ? 1 : 0);
      return [
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: _historySearchExpanded
              ? SizedBox(
                  width: (MediaQuery.sizeOf(context).width - 260)
                      .clamp(110.0, 240.0),
                  height: 36,
                  child: TextField(
                    controller: _historySearchCtrl,
                    autofocus: true,
                    decoration: InputDecoration(
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      hintText: '搜索阅读历史…',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      suffixIcon: _historySearch.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 16),
                              onPressed: () {
                                _historySearchCtrl.clear();
                                setState(() => _historySearch = '');
                              },
                            )
                          : null,
                    ),
                    onChanged: (v) => setState(() => _historySearch = v),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        IconButton(
          tooltip: _historySearchExpanded ? '收起搜索' : '搜索历史',
          icon: Icon(_historySearchExpanded ? Icons.close : Icons.search),
          onPressed: () => setState(() {
            _historySearchExpanded = !_historySearchExpanded;
            if (!_historySearchExpanded) {
              _historySearchCtrl.clear();
              _historySearch = '';
            }
          }),
        ),
        IconButton(
          tooltip: '筛选历史',
          icon: Badge(
            isLabelVisible: histFilterCount > 0,
            label: Text('$histFilterCount'),
            child: const Icon(Icons.filter_list),
          ),
          onPressed: _openHistoryFilterDialog,
        ),
        IconButton(
          tooltip: _historySelectMode ? '退出选择' : '选择历史',
          icon: Icon(
            _historySelectMode ? Icons.close : Icons.checklist,
          ),
          onPressed: () => setState(() {
            _historySelectMode = !_historySelectMode;
            if (!_historySelectMode) _selectedHistoryMangaIds.clear();
          }),
        ),
      ];
    }
    if (tab == 3) {
      final srcFilterCount = service.disabledSourceLangs.length +
          service.disabledSourceIds.length;
      return [
        IconButton(
          tooltip: '聚合搜索',
          icon: const Icon(Icons.travel_explore),
          onPressed: () => _openGlobalSearch(),
        ),
        IconButton(
          tooltip: service.showNsfw ? '隐藏 18+ 插件' : '显示 18+ 插件',
          icon: Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(5),
              border: Border.all(
                color: service.showNsfw ? cs.primary : cs.outline,
                width: 1.5,
              ),
              color: service.showNsfw
                  ? cs.primary.withValues(alpha: 0.18)
                  : Colors.transparent,
            ),
            child: Text(
              '18',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: service.showNsfw ? cs.primary : cs.onSurfaceVariant,
              ),
            ),
          ),
          onPressed: () => service.setShowNsfw(!service.showNsfw),
        ),
        IconButton(
          tooltip: '图源筛选',
          icon: Badge(
            isLabelVisible: srcFilterCount > 0,
            label: Text('$srcFilterCount'),
            child: const Icon(Icons.filter_list),
          ),
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => const SuwayomiSourceFilterPage(),
            ),
          ),
        ),
      ];
    }
    return [
      IconButton(
        tooltip: '刷新当前数据',
        icon: const Icon(Icons.refresh),
        onPressed: () {
          service.refreshLibrary();
          service.refreshBrowse();
          service.refreshUpdates();
          service.refreshHistory();
          service.refreshDownloads();
          service.refreshDownloadedChapters();
          service.refreshDownloadSettings();
        },
      ),
    ];
  }

  bool _isMangaNsfw(SuwayomiManga m, Set<String> nsfwSourceIds) {
    if (nsfwSourceIds.contains(m.sourceId)) return true;
    const kw = [
      'nsfw',
      '18+',
      'r18',
      'hentai',
      'adult',
      'smut',
      'ecchi',
      '色情',
      '成人',
      '工口',
    ];
    for (final g in m.genres) {
      final low = g.toLowerCase();
      if (kw.any(low.contains)) return true;
    }
    return false;
  }

  Record? _visibilityKey;
  List<SuwayomiManga> _visibleLibrary = const [];
  final _categoryCounts = <int, int>{};
  Record? _filterKey;
  List<SuwayomiManga> _filteredLibrary = const [];

  List<SuwayomiManga> _getFilteredLibraryMangas() {
    final showHidden = service.showHiddenLocked;
    final visibility = (service.libraryMangas, service.categories, showHidden);
    if (_visibilityKey != visibility) {
      _visibleLibrary = showHidden
          ? service.libraryMangas
          : service.libraryMangas
              .where((m) => !service.isMangaHiddenLocked(m.id, m))
              .toList();
      _categoryCounts.clear();
      for (final manga in _visibleLibrary) {
        for (final id in manga.categoryIds) {
          _categoryCounts[id] = (_categoryCounts[id] ?? 0) + 1;
        }
      }
      _visibilityKey = visibility;
    }

    final q = _librarySearch.trim().toLowerCase();
    final c = _libConfig;
    // Service lists are replaced on refresh. The filter sheet edits its sets
    // in place, so snapshot their contents instead of keeping references.
    final key = (
      visibility, _selectedCategoryId, q,
      service.downloadedOnly, service.libraryPerCategorySort,
      service.history, service.updates, service.sources,
      c.downloaded, c.unread, c.started, c.bookmarked, c.completed,
      c.customUpdateFreq, c.nsfw, c.tracked, c.sortBy, c.sortDesc,
      c.includedCategories.join(','), c.excludedCategories.join(','),
    );
    if (_filterKey == key) return _filteredLibrary;

    final visibleCats = showHidden
        ? service.categories
        : service.categories.where((c) => !c.isHidden).toList();
    final visibleCatIds = visibleCats.map((c) => c.id).toSet();
    final excludedUpdateCatIds = service.categories
        .where((c) => c.includeInUpdate == 'EXCLUDE')
        .map((c) => c.id)
        .toSet();
    final nsfwSourceIds =
        service.sources.where((s) => s.isNsfw).map((s) => s.id).toSet();
    final historyMangaIds = <int>{};
    final lastReadByManga = <int, int>{};
    final latestFetchedByManga = <int, int>{};
    final bookmarkedMangaIds = <int>{};
    final needsFetched = const {'lastChecked', 'lastUpdated', 'latestFetched'}
        .contains(c.sortBy);
    if (c.started || c.tracked || c.bookmarked || c.sortBy == 'lastRead') {
      for (final ch in service.history) {
        if (c.started || c.tracked) historyMangaIds.add(ch.mangaId);
        if (c.bookmarked && ch.isBookmarked) bookmarkedMangaIds.add(ch.mangaId);
        if (c.sortBy == 'lastRead' &&
            ch.lastReadAtSec > (lastReadByManga[ch.mangaId] ?? 0)) {
          lastReadByManga[ch.mangaId] = ch.lastReadAtSec;
        }
      }
    }
    if (needsFetched || c.bookmarked) {
      for (final ch in service.updates) {
        if (c.bookmarked && ch.isBookmarked) bookmarkedMangaIds.add(ch.mangaId);
        if (needsFetched &&
            ch.fetchedAtSec > (latestFetchedByManga[ch.mangaId] ?? 0)) {
          latestFetchedByManga[ch.mangaId] = ch.fetchedAtSec;
        }
      }
    }

    final filtered = _visibleLibrary.where((m) {
      final catOk = _selectedCategoryId == null
          ? (showHidden ||
              m.categoryIds.isEmpty ||
              m.categoryIds.any(visibleCatIds.contains))
          : m.categoryIds.contains(_selectedCategoryId);
      final incOk = c.includedCategories.isEmpty ||
          m.categoryIds.any(c.includedCategories.contains);
      final excOk = c.excludedCategories.isEmpty ||
          !m.categoryIds.any(c.excludedCategories.contains);
      final textOk = q.isEmpty ||
          m.title.toLowerCase().contains(q) ||
          (m.author?.toLowerCase().contains(q) ?? false);
      final dlOnlyOk = !service.downloadedOnly || m.downloadCount > 0;
      if (!catOk || !incOk || !excOk || !textOk || !dlOnlyOk) return false;
      if (c.downloaded && m.downloadCount <= 0) return false;
      if (c.unread && m.unreadCount <= 0) return false;
      if (c.started && !historyMangaIds.contains(m.id)) return false;
      if (c.bookmarked && !bookmarkedMangaIds.contains(m.id)) return false;
      if (c.completed && m.status.toUpperCase() != 'COMPLETED') return false;
      if (c.customUpdateFreq &&
          !m.categoryIds.any(excludedUpdateCatIds.contains)) {
        return false;
      }
      if (c.nsfw && !_isMangaNsfw(m, nsfwSourceIds)) return false;
      if (c.tracked && !historyMangaIds.contains(m.id)) return false;
      return true;
    }).toList();

    if (c.sortBy == 'random') {
      filtered.shuffle(_rng);
    } else {
      filtered.sort((a, b) {
        final cmp = switch (c.sortBy) {
          'unread' => a.unreadCount.compareTo(b.unreadCount),
          'chapters' => (a.unreadCount + a.downloadCount)
              .compareTo(b.unreadCount + b.downloadCount),
          'lastRead' => (lastReadByManga[a.id] ?? 0)
              .compareTo(lastReadByManga[b.id] ?? 0),
          'lastChecked' || 'lastUpdated' || 'latestFetched' =>
            (latestFetchedByManga[a.id] ?? 0)
                .compareTo(latestFetchedByManga[b.id] ?? 0),
          'dateAdded' => a.id.compareTo(b.id),
          'download' => a.downloadCount.compareTo(b.downloadCount),
          'status' => a.status.compareTo(b.status),
          _ => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        };
        return c.sortDesc ? -cmp : cmp;
      });
    }
    _filterKey = key;
    _filteredLibrary = filtered;
    return filtered;
  }

  void _openRandomLibraryManga(List<SuwayomiManga> pool) {
    if (pool.isEmpty) {
      _showSnack('当前筛选下没有可随机打开的作品');
      return;
    }
    if (pool.length == 1) {
      _lastRandomMangaId = pool.first.id;
      _showSnack('当前筛选下仅 1 本作品');
      _openManga(pool.first);
      return;
    }
    final candidates =
        pool.where((m) => m.id != _lastRandomMangaId).toList();
    final activePool = candidates.isNotEmpty ? candidates : pool;
    final pick = activePool[_rng.nextInt(activePool.length)];
    _lastRandomMangaId = pick.id;
    _openManga(pick);
  }

  Future<void> _rebuildDownloadAll() async {
    final targets = _getFilteredLibraryMangas();
    if (targets.isEmpty) {
      _showSnack('当前书架没有可下载的作品');
      return;
    }
    final ok = await showBlurredDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重建下载所有'),
        content: Text(
          '将扫描当前筛选下的 ${targets.length} 部作品，并将全部未下载章节加入下载队列。确定继续？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('开始加入'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    var totalQueued = 0;
    try {
      for (final m in targets) {
        final detail =
            await service.client.getMangaDetail(m.id, refreshFromSource: false);
        final ids = detail.$2
            .where((ch) => !ch.isDownloaded)
            .map((ch) => ch.id)
            .toList();
        if (ids.isNotEmpty) {
          await service.enqueueDownloads(ids);
          totalQueued += ids.length;
        }
      }
      _showSnack('已加入 $totalQueued 话未下载章节到下载队列');
    } catch (e) {
      _showSnack('重建下载队列中断（已加入 $totalQueued 话）：$e');
    }
  }

  void _showSyncPlaceholderDialog() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const SuwayomiKoSyncPage()),
    );
  }

  Future<void> _openUpdatesFilterDialog() async {
    final scanlators = <String>{
      for (final ch in service.updates)
        if (!service.isMangaHiddenLocked(ch.mangaId, ch.manga) &&
            (ch.scanlator ?? '').trim().isNotEmpty)
          ch.scanlator!.trim(),
    }.toList()
      ..sort();
    await showBlurredDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('筛选更新'),
          content: SizedBox(
            width: math.min(360.0, MediaQuery.sizeOf(ctx).width - 64.0),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('已下载'),
                    value: _updDownloaded,
                    onChanged: (v) {
                      setD(() => _updDownloaded = v ?? false);
                      setState(() {});
                    },
                  ),
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('未读'),
                    value: _updUnread,
                    onChanged: (v) {
                      setD(() => _updUnread = v ?? false);
                      setState(() {});
                    },
                  ),
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('阅读过'),
                    value: _updStarted,
                    onChanged: (v) {
                      setD(() => _updStarted = v ?? false);
                      setState(() {});
                    },
                  ),
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('已添加书签'),
                    value: _updBookmarked,
                    onChanged: (v) {
                      setD(() => _updBookmarked = v ?? false);
                      setState(() {});
                    },
                  ),
                  if (scanlators.isNotEmpty) ...[
                    const Divider(),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        '排除翻译组',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    for (final s in scanlators)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(s, style: const TextStyle(fontSize: 13)),
                        value: _updExcludedScanlators.contains(s),
                        onChanged: (v) {
                          setD(() {
                            if (v == true) {
                              _updExcludedScanlators.add(s);
                            } else {
                              _updExcludedScanlators.remove(s);
                            }
                          });
                          setState(() {});
                        },
                      ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                setD(() {
                  _updDownloaded = false;
                  _updUnread = false;
                  _updStarted = false;
                  _updBookmarked = false;
                  _updExcludedScanlators.clear();
                });
                setState(() {});
              },
              child: const Text('重置'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
  }

  void _selectLibraryCategory(int? catId) {
    setState(() {
      _selectedCategoryId = catId;
      if (service.libraryPerCategorySort) {
        final saved = service.getCategorySortPref(catId);
        if (saved != null) {
          _libConfig.sortBy = saved.$1;
          _libConfig.sortDesc = saved.$2;
        }
      }
    });
  }

  Widget _buildLibraryTab() {
    final showHidden = service.showHiddenLocked;
    final visibleCats = showHidden
        ? service.categories
        : service.categories.where((c) => !c.isHidden).toList();
    final filtered = _getFilteredLibraryMangas();
    final catNameById = {for (final c in service.categories) c.id: c.name};
    final visibleLibraryMangas = _visibleLibrary;
    final catCountById = _categoryCounts;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(
                            _libConfig.showItemCount
                                ? '全部 (${visibleLibraryMangas.length})'
                                : '全部',
                          ),
                          selected: _selectedCategoryId == null,
                          onSelected: (_) => _selectLibraryCategory(null),
                        ),
                      ),
                      for (final cat in visibleCats)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            avatar: cat.isHidden
                                ? const Icon(Icons.lock_outline, size: 15)
                                : null,
                            label: Text(
                              '${cat.name}'
                              '${_libConfig.showItemCount ? ' (${catCountById[cat.id] ?? 0})' : ''}',
                            ),
                            selected: _selectedCategoryId == cat.id,
                            onSelected: (_) => _selectLibraryCategory(cat.id),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: service.showHiddenLocked ? '隐藏秘密分类' : '显示隐藏分类',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  service.showHiddenLocked
                      ? Icons.visibility
                      : Icons.visibility_off,
                  size: 18,
                ),
                onPressed: () {
                  final next = !service.showHiddenLocked;
                  _libConfig.showHiddenCategories = next;
                  service.setShowHiddenLocked(next);
                  if (!next &&
                      _selectedCategoryId != null &&
                      service.hiddenCategoryIds
                          .contains(_selectedCategoryId)) {
                    setState(() {
                      _selectedCategoryId = null;
                      _pruneSelections();
                    });
                  } else {
                    setState(_pruneSelections);
                  }
                },
              ),
              IconButton(
                tooltip: _librarySelectMode ? '退出多选' : '批量管理',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  _librarySelectMode
                      ? Icons.check_box
                      : Icons.check_box_outlined,
                  size: 18,
                ),
                onPressed: () => setState(() {
                  _librarySelectMode = !_librarySelectMode;
                  if (!_librarySelectMode) _selectedMangaIds.clear();
                }),
              ),
              IconButton(
                tooltip: '检测重复漫画',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.content_copy_outlined, size: 17),
                onPressed: visibleLibraryMangas.isEmpty
                    ? null
                    : _showDuplicateMangasDialog,
              ),
            ],
          ),
        ),
        if (service.libraryUpdating)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        service.libraryUpdateTotal > 0
                            ? '正在检查书架更新 (${service.libraryUpdateFinished}/${service.libraryUpdateTotal})'
                            : '正在检查书架更新…',
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () async {
                        try {
                          await service.stopLibraryUpdate();
                          _showSnack('已停止书架更新');
                        } catch (e) {
                          _showSnack('停止失败：$e');
                        }
                      },
                      child: const Text('停止'),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                LinearProgressIndicator(
                  minHeight: 2,
                  value: service.libraryUpdateTotal > 0
                      ? (service.libraryUpdateFinished /
                              service.libraryUpdateTotal)
                          .clamp(0.0, 1.0)
                      : null,
                ),
              ],
            ),
          ),
        if (!_librarySelectMode &&
            service.showContinueReadingStrip &&
            service.history.isNotEmpty)
          _buildContinueReadingStrip(),
        Expanded(
          child: filtered.isEmpty
              ? _suwayomiEmptyState(
                  context,
                  icon: service.status.connected
                      ? Icons.collections_bookmark_outlined
                      : Icons.cloud_off_outlined,
                  title: service.status.connected
                      ? '书架为空或无匹配漫画'
                      : '未连接 Suwayomi-Server',
                  subtitle: service.status.connected
                      ? '试试按 Ctrl+K 快速跳转，或前往「浏览」添加漫画'
                      : '请前往「设置 → 后端与同步」检查连接状态',
                  action: FilledButton.tonalIcon(
                    icon: Icon(
                      service.status.connected
                          ? Icons.explore_outlined
                          : Icons.settings_outlined,
                      size: 18,
                    ),
                    label: Text(
                      service.status.connected ? '去浏览图源' : '打开设置',
                    ),
                    onPressed: () {
                      if (service.status.connected) {
                        _tabController.animateTo(3);
                      } else {
                        Navigator.of(context).push(SettingsPage.route());
                      }
                    },
                  ),
                )
              : _buildLibraryContent(filtered, catNameById),
        ),
      ],
    );
  }

  Widget _buildContinueReadingStrip() {
    final seen = <int>{};
    final recent = <SuwayomiChapter>[];
    for (final ch in service.history) {
      if (ch.manga == null || ch.isRead) continue;
      if (service.isMangaHiddenLocked(ch.mangaId, ch.manga)) continue;
      if (seen.add(ch.mangaId)) recent.add(ch);
      if (recent.length >= 6) break;
    }
    if (recent.isEmpty) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 12, 2),
          child: Row(
            children: [
              Icon(
                Icons.play_circle_outline_rounded,
                size: 14,
                color: cs.primary,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  '继续阅读',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.3,
                      ),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                icon: Icon(Icons.close_rounded,
                    size: 15, color: cs.onSurfaceVariant),
                tooltip: '关闭继续阅读栏',
                onPressed: () {
                  unawaited(service.setShowContinueReadingStrip(false));
                  _showSnack('已隐藏继续阅读栏，可在书架右上角菜单或设置中重新开启');
                },
              ),
            ],
          ),
        ),
        SizedBox(
          height: 86,
          child: ListView.separated(
            scrollCacheExtent: const ScrollCacheExtent.pixels(600),
            addRepaintBoundaries: true,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
            itemCount: recent.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (_, i) {
              final ch = recent[i];
              final manga = ch.manga!;
              return _ContinueReadingCard(
                service: service,
                chapter: ch,
                manga: manga,
                onTap: () => _openHistoryChapterDirectly(ch, manga),
                onSecondaryTap: (pos) =>
                    _showContinueReadingContextMenu(ch, manga, pos),
              );
            },
          ),
        ),
      ],
    );
  }

  Future<void> _openHistoryChapterDirectly(
    SuwayomiChapter ch,
    SuwayomiManga manga,
  ) async {
    try {
      final detail = await service.client
          .getMangaDetail(manga.id, refreshFromSource: false);
      var latestManga = detail.$1;
      final resolution = await resolveHistoryChapterTarget(
        targetChapterId: ch.id,
        initialChapters: detail.$2,
        refreshChapters: () async {
          final refreshed = await service.client
              .getMangaDetail(manga.id, refreshFromSource: true);
          latestManga = refreshed.$1;
          return refreshed.$2;
        },
      );
      if (!mounted) return;
      if (!resolution.found) {
        _showSnack('该历史章节已不存在，已为你打开漫画目录');
        _openManga(latestManga);
        return;
      }
      final data = SuwayomiReadingData(
        manga: latestManga,
        chapters: resolution.chapters,
      );
      App.globalTo(
        () => ComicReadingPage(
          data,
          resolution.initialPage!,
          resolution.ep!,
        ),
      );
    } catch (e) {
      _showSnack('打开章节失败：$e');
    }
  }

  Future<void> _continueReadingManga(SuwayomiManga manga) async {
    try {
      final detail = await service.client
          .getMangaDetail(manga.id, refreshFromSource: false);
      final sorted = List<SuwayomiChapter>.from(detail.$2)
        ..sort((a, b) => a.sourceOrder.compareTo(b.sourceOrder));
      if (sorted.isEmpty) {
        _showSnack('暂无可阅读章节');
        return;
      }
      SuwayomiChapter target = sorted.last;
      for (final ch in sorted) {
        if (!ch.isRead) {
          target = ch;
          break;
        }
      }
      final ep = sorted.indexWhere((e) => e.id == target.id) + 1;
      final data = SuwayomiReadingData(manga: detail.$1, chapters: sorted);
      if (!mounted) return;
      App.globalTo(
        () => ComicReadingPage(data, target.lastPageRead + 1, ep > 0 ? ep : 1),
      );
    } catch (e) {
      _showSnack('打开章节失败：$e');
    }
  }

  Future<void> _editSingleMangaCategories(SuwayomiManga manga) async {
    try {
      if (service.categories.isEmpty) {
        await service.refreshLibrary();
      }
    } catch (e) {
      _showSnack('刷新分类失败：$e');
      return;
    }
    if (!mounted) return;
    final visibleCats = service.showHiddenLocked
        ? service.categories
        : service.categories.where((c) => !c.isHidden).toList();
    final selected = Set<int>.from(manga.categoryIds);
    final saved = await showBlurredDialog<List<int>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('修改分类 · ${manga.title}'),
          content: SizedBox(
            width: math.min(340.0, MediaQuery.sizeOf(ctx).width - 64.0),
            child: visibleCats.isEmpty
                ? const Text('暂无可见分类，请先创建分类。')
                : ListView(
                    shrinkWrap: true,
                    children: [
                      for (final cat in visibleCats)
                        CheckboxListTile(
                          dense: true,
                          title: Text(cat.name),
                          value: selected.contains(cat.id),
                          onChanged: (v) => setDialogState(() {
                            if (v == true) {
                              selected.add(cat.id);
                            } else {
                              selected.remove(cat.id);
                            }
                          }),
                        ),
                    ],
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, selected.toList()),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (saved == null) return;
    try {
      await service.client.updateMangaCategories(manga.id, saved);
      await service.refreshLibrary();
      _showSnack('已更新分类');
    } catch (e) {
      _showSnack('保存分类失败：$e');
    }
  }

  Future<void> _downloadUnreadChapters(SuwayomiManga manga,
      {int limit = 5}) async {
    try {
      final detail = await service.client
          .getMangaDetail(manga.id, refreshFromSource: false);
      final sorted = List<SuwayomiChapter>.from(detail.$2)
        ..sort((a, b) => a.sourceOrder.compareTo(b.sourceOrder));
      final ids = sorted
          .where((c) => !c.isRead && !c.isDownloaded)
          .take(limit)
          .map((c) => c.id)
          .toList();
      if (ids.isEmpty) {
        _showSnack('没有未读且未下载的章节');
        return;
      }
      await service.enqueueDownloads(ids);
      _showSnack('已将 ${ids.length} 话未读章节加入下载队列');
    } catch (e) {
      _showSnack('加入下载队列失败：$e');
    }
  }

  Future<void> _showLibraryMangaContextMenu(
    SuwayomiManga manga,
    Offset globalPosition,
  ) async {
    final action = await showSuwayomiContextMenu<String>(
      context: context,
      globalPosition: globalPosition,
      items: const [
        SuwayomiMenuItem(
          value: 'detail',
          label: '打开详情',
          icon: Icons.info_outline_rounded,
        ),
        SuwayomiMenuItem(
          value: 'continue',
          label: '继续阅读',
          icon: Icons.play_arrow_rounded,
        ),
        SuwayomiMenuItem(
          value: 'categories',
          label: '修改分类',
          icon: Icons.label_outline_rounded,
        ),
        SuwayomiMenuItem(
          value: 'refresh',
          label: '检查更新',
          icon: Icons.refresh_rounded,
        ),
        SuwayomiMenuItem(
          value: 'download_5',
          label: '下载未读 (5 话)',
          icon: Icons.download_rounded,
        ),
        SuwayomiMenuItem(
          value: 'migrate',
          label: '迁移作品',
          icon: Icons.swap_horiz_rounded,
        ),
        SuwayomiMenuItem(
          value: 'copy_title',
          label: '复制标题',
          icon: Icons.copy_rounded,
          dividerBefore: true,
        ),
        SuwayomiMenuItem(
          value: 'remove',
          label: '移出书架',
          icon: Icons.delete_outline_rounded,
          destructive: true,
        ),
      ],
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'detail':
        _openManga(manga);
      case 'continue':
        await _continueReadingManga(manga);
      case 'categories':
        await _editSingleMangaCategories(manga);
      case 'refresh':
        try {
          await service.client
              .getMangaDetail(manga.id, refreshFromSource: true);
          await service.refreshLibrary();
          _showSnack('已更新：${manga.title}');
        } catch (e) {
          _showSnack('检查更新失败：$e');
        }
      case 'download_5':
        await _downloadUnreadChapters(manga, limit: 5);
      case 'migrate':
        final migrated = await Navigator.of(context).push<SuwayomiManga>(
          MaterialPageRoute(
            builder: (_) => SuwayomiMigrateMangaPage(sourceManga: manga),
          ),
        );
        if (migrated != null && mounted) {
          _openManga(migrated);
        }
      case 'copy_title':
        await copyMangaTitle(context, manga.title);
      case 'remove':
        final ok = await showBlurredDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('移出书架'),
            content: Text('确定将「${manga.title}」移出书架？'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('移出'),
              ),
            ],
          ),
        );
        if (ok != true) return;
        try {
          await service.client.setMangaInLibrary(manga.id, false);
          await service.refreshLibrary();
          _showSnack('已将「${manga.title}」移出书架');
        } catch (e) {
          _showSnack('移出书架失败：$e');
        }
    }
  }

  Future<void> _showContinueReadingContextMenu(
    SuwayomiChapter ch,
    SuwayomiManga manga,
    Offset globalPosition,
  ) async {
    final action = await showSuwayomiContextMenu<String>(
      context: context,
      globalPosition: globalPosition,
      items: const [
        SuwayomiMenuItem(
          value: 'continue',
          label: '继续阅读',
          icon: Icons.play_arrow_rounded,
        ),
        SuwayomiMenuItem(
          value: 'detail',
          label: '打开漫画详情',
          icon: Icons.info_outline_rounded,
        ),
        SuwayomiMenuItem(
          value: 'copy_title',
          label: '复制标题',
          icon: Icons.copy_rounded,
          dividerBefore: true,
        ),
        SuwayomiMenuItem(
          value: 'clear_history',
          label: '清除该作历史',
          icon: Icons.delete_outline_rounded,
          destructive: true,
        ),
      ],
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'continue':
        await _openHistoryChapterDirectly(ch, manga);
      case 'detail':
        _openManga(manga);
      case 'copy_title':
        await copyMangaTitle(context, manga.title);
      case 'clear_history':
        try {
          await service.clearHistory(mangaId: ch.mangaId);
          _showSnack('已清除该作历史');
        } catch (e) {
          _showSnack('清除历史失败：$e');
        }
    }
  }

  Future<void> _showUpdateChapterContextMenu(
    SuwayomiChapter ch,
    Offset globalPosition,
  ) async {
    final manga = ch.manga;
    final action = await showSuwayomiContextMenu<String>(
      context: context,
      globalPosition: globalPosition,
      items: [
        SuwayomiMenuItem(
          value: 'read',
          label: '阅读此话',
          icon: Icons.menu_book_rounded,
          enabled: manga != null,
        ),
        SuwayomiMenuItem(
          value: 'detail',
          label: '打开漫画详情',
          icon: Icons.info_outline_rounded,
          enabled: manga != null,
        ),
        SuwayomiMenuItem(
          value: 'toggle_read',
          label: ch.isRead ? '标记为未读' : '标记为已读',
          icon: ch.isRead
              ? Icons.radio_button_unchecked_rounded
              : Icons.check_circle_outline_rounded,
        ),
        SuwayomiMenuItem(
          value: 'toggle_download',
          label: ch.isDownloaded ? '删除本地下载' : '下载此话',
          icon: ch.isDownloaded
              ? Icons.delete_outline_rounded
              : Icons.download_rounded,
          destructive: ch.isDownloaded,
        ),
        SuwayomiMenuItem(
          value: 'toggle_bookmark',
          label: ch.isBookmarked ? '取消书签' : '添加书签',
          icon: ch.isBookmarked
              ? Icons.bookmark_remove_outlined
              : Icons.bookmark_add_outlined,
        ),
        SuwayomiMenuItem(
          value: 'copy_title',
          label: '复制标题',
          icon: Icons.copy_rounded,
          dividerBefore: true,
          enabled: manga != null && manga.title.isNotEmpty,
        ),
      ],
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'read':
        if (manga != null) {
          await _openHistoryChapterDirectly(ch, manga);
        }
      case 'detail':
        if (manga != null) {
          _openManga(manga);
        }
      case 'toggle_read':
        final nextRead = !ch.isRead;
        try {
          await service.client.updateChapter(
            chapterId: ch.id,
            isRead: nextRead,
          );
          if (nextRead) {
            unawaited(
              service.handleChaptersMarkedRead([ch], manual: true),
            );
          }
          await service.refreshUpdates();
        } catch (e) {
          _showSnack('更新已读状态失败：$e');
        }
      case 'toggle_download':
        try {
          if (ch.isDownloaded) {
            await service.deleteDownloadedChapters([ch.id]);
            await service.refreshUpdates();
            _showSnack('已删除本地下载：${ch.name}');
          } else {
            await service.enqueueDownloads([ch.id]);
            if (mounted) _showEnqueuedSnack(context, '已加入下载队列：${ch.name}');
          }
        } catch (e) {
          _showSnack(ch.isDownloaded ? '删除失败：$e' : '加入下载失败：$e');
        }
      case 'toggle_bookmark':
        try {
          await service.client.updateChapter(
            chapterId: ch.id,
            isBookmarked: !ch.isBookmarked,
          );
          await service.refreshUpdates();
        } catch (e) {
          _showSnack('更新书签失败：$e');
        }
      case 'copy_title':
        if (manga != null) {
          await copyMangaTitle(context, manga.title);
        }
    }
  }

  Future<void> _showHistoryContextMenu(
    SuwayomiChapter ch,
    bool inLib,
    Offset globalPosition,
  ) async {
    final manga = ch.manga;
    final action = await showSuwayomiContextMenu<String>(
      context: context,
      globalPosition: globalPosition,
      items: [
        SuwayomiMenuItem(
          value: 'continue',
          label: '继续阅读',
          icon: Icons.play_arrow_rounded,
          enabled: manga != null,
        ),
        SuwayomiMenuItem(
          value: 'detail',
          label: '打开漫画详情',
          icon: Icons.info_outline_rounded,
          enabled: manga != null,
        ),
        if (!inLib && manga != null)
          const SuwayomiMenuItem(
            value: 'add_library',
            label: '加入书架',
            icon: Icons.favorite_border_rounded,
          ),
        SuwayomiMenuItem(
          value: 'copy_title',
          label: '复制标题',
          icon: Icons.copy_rounded,
          dividerBefore: true,
          enabled: manga != null && manga.title.isNotEmpty,
        ),
        const SuwayomiMenuItem(
          value: 'delete_history',
          label: '删除该作历史',
          icon: Icons.delete_outline_rounded,
          destructive: true,
        ),
      ],
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'continue':
        if (manga != null) {
          await _openHistoryChapterDirectly(ch, manga);
        }
      case 'detail':
        if (manga != null) {
          _openManga(manga);
        }
      case 'add_library':
        if (manga != null) {
          try {
            await service.client.setMangaInLibrary(manga.id, true);
            await service.applyPostAddToLibraryAutomation(manga.id);
            await service.refreshLibrary();
            _showSnack('已将「${manga.title}」加入书架');
          } catch (e) {
            _showSnack('加入书架失败：$e');
          }
        }
      case 'copy_title':
        if (manga != null) {
          await copyMangaTitle(context, manga.title);
        }
      case 'delete_history':
        try {
          await service.clearHistory(mangaId: ch.mangaId);
          _showSnack('已移除历史记录');
        } catch (e) {
          _showSnack('删除失败：$e');
        }
    }
  }

  Widget _buildLibraryContent(
    List<SuwayomiManga> items,
    Map<int, String> catNameById,
  ) {
    final c = _libConfig;
    if (c.groupBy == 'none') {
      return _buildLibraryItemsBlock(items, catNameById, shrinkWrap: false);
    }
    final groups = <String, List<SuwayomiManga>>{};
    for (final m in items) {
      if (c.groupBy == 'source') {
        final key = m.sourceName.isNotEmpty ? m.sourceName : '图源 #${m.sourceId}';
        groups.putIfAbsent(key, () => []).add(m);
      } else if (c.groupBy == 'tracked') {
        final tracked = service.history.any((h) => h.mangaId == m.id);
        groups.putIfAbsent(tracked ? '有阅读/追踪记录' : '未记录', () => []).add(m);
      } else if (c.groupBy == 'status') {
        final key = switch (m.status.toUpperCase()) {
          'ONGOING' => '连载中',
          'COMPLETED' => '已完结',
          'HIATUS' => '休刊',
          'CANCELLED' => '已取消',
          _ => '未知',
        };
        groups.putIfAbsent(key, () => []).add(m);
      } else {
        if (m.categoryIds.isEmpty) {
          groups.putIfAbsent('未分类', () => []).add(m);
        } else {
          for (final id in m.categoryIds) {
            final name = catNameById[id] ?? '分类 #$id';
            groups.putIfAbsent(name, () => []).add(m);
          }
        }
      }
    }
    final entries = groups.entries.toList();
    return ListView(
      scrollCacheExtent: const ScrollCacheExtent.pixels(600),
      padding: const EdgeInsets.only(bottom: 20),
      children: [
        for (final entry in entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Row(
              children: [
                Text(
                  entry.key,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: Theme.of(context).colorScheme.primary,
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(width: 8),
                _metaPill(context, '${entry.value.length}'),
                const SizedBox(width: 10),
                Expanded(
                  child: Divider(
                    height: 1,
                    color: _subtleBorder(context, alpha: 0.7),
                  ),
                ),
              ],
            ),
          ),
          _buildLibraryItemsBlock(entry.value, catNameById, shrinkWrap: true),
        ],
      ],
    );
  }

  Widget _buildLibraryItemsBlock(
    List<SuwayomiManga> list,
    Map<int, String> catNameById, {
    required bool shrinkWrap,
  }) {
    final c = _libConfig;
    if (c.viewMode == 'list') {
      return ListView.separated(
        scrollCacheExtent: shrinkWrap ? null : const ScrollCacheExtent.pixels(600),
        addRepaintBoundaries: true,
        shrinkWrap: shrinkWrap,
        physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        itemCount: list.length,
        separatorBuilder: (_, __) => Divider(
          height: 1,
          indent: 68,
          endIndent: 12,
          color: _subtleBorder(context, alpha: 0.65),
        ),
        itemBuilder: (_, idx) {
          final m = list[idx];
          final selected = _selectedMangaIds.contains(m.id);
          final catTag = c.showCategoryTags && m.categoryIds.isNotEmpty
              ? m.categoryIds
                  .map((id) => catNameById[id])
                  .whereType<String>()
                  .join('、')
              : '';
          final cs = Theme.of(context).colorScheme;
          return GestureDetector(
            behavior: HitTestBehavior.translucent,
            onSecondaryTapUp: _librarySelectMode
                ? null
                : (d) => _showLibraryMangaContextMenu(m, d.globalPosition),
            child: ListTile(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              hoverColor: cs.primary.withValues(alpha: 0.06),
              leading: _coverThumb(
                context,
                service,
                m.thumbnailUrl,
                width: 40,
                height: 56,
                radius: 7,
              ),
              title: Text(
                m.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
              ),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  [
                    if (m.sourceName.isNotEmpty) m.sourceName,
                    if (c.showUnreadBadge && m.unreadCount > 0)
                      '未读 ${m.unreadCount}',
                    if (c.showDownloadBadge && m.downloadCount > 0)
                      '已下载 ${m.downloadCount}',
                    if (catTag.isNotEmpty) catTag,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ),
              trailing: _librarySelectMode
                  ? Icon(
                      selected
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      color: selected ? cs.primary : cs.outline,
                    )
                  : Icon(Icons.chevron_right_rounded,
                      size: 20, color: cs.outline),
              onTap: () {
                if (_librarySelectMode) {
                  setState(() {
                    if (selected) {
                      _selectedMangaIds.remove(m.id);
                    } else {
                      _selectedMangaIds.add(m.id);
                    }
                  });
                } else {
                  _openManga(m);
                }
              },
            ),
          );
        },
      );
    }
    final compact = service.compactCardDensity;
    final spacing = compact ? 6.0 : (c.viewMode == 'compact' ? 8.0 : 12.0);
    final tileWidth = switch (c.viewMode) {
      'compact' => 132.0,
      'panorama' => 235.0,
      'cover' => 155.0,
      _ => 175.0,
    };
    final ratio = switch (c.viewMode) {
      'cover' => 0.7,
      'panorama' => 0.85,
      'compact' => 0.64,
      _ => 0.66,
    };
    final srcById = {for (final s in service.sources) s.id: s};
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxAllowed =
            (constraints.maxWidth / (compact ? 115 : 135)).floor().clamp(2, 10);
        final gridDelegate = c.gridColumns > 0
            ? SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: c.gridColumns.clamp(1, maxAllowed),
                childAspectRatio: ratio,
                mainAxisSpacing: spacing,
                crossAxisSpacing: spacing,
              )
            : SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: tileWidth * (compact ? 0.85 : 1.0),
                childAspectRatio: ratio,
                mainAxisSpacing: spacing,
                crossAxisSpacing: spacing,
              );
        return GridView.builder(
          scrollCacheExtent: shrinkWrap ? null : const ScrollCacheExtent.pixels(600),
          addRepaintBoundaries: true,
          shrinkWrap: shrinkWrap,
          physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          gridDelegate: gridDelegate,
          itemCount: list.length,
          itemBuilder: (_, idx) {
            final m = list[idx];
            final src = srcById[m.sourceId];
            final selected = _selectedMangaIds.contains(m.id);
            final catLabel = c.showCategoryTags && m.categoryIds.isNotEmpty
                ? (catNameById[m.categoryIds.first] ?? '')
                : null;
            return Stack(
              fit: StackFit.expand,
              children: [
                _SuwayomiMangaCard(
                  manga: m,
                  showUnreadBadge: c.showUnreadBadge,
                  showDownloadBadge: c.showDownloadBadge,
                  showLocalBadge: c.showLocalBadge && m.sourceId == '0',
                  langBadge:
                      c.showLangBadge ? (src?.lang.toUpperCase() ?? '') : null,
                  sourceIconUrl: c.showSourceIcon ? src?.iconUrl : null,
                  showTitleOverlay: c.viewMode != 'cover',
                  onContinue: _librarySelectMode
                      ? null
                      : (c.showContinueButton ? () => _openManga(m) : null),
                  categoryLabel: catLabel,
                  onTap: () {
                    if (_librarySelectMode) {
                      setState(() {
                        if (selected) {
                          _selectedMangaIds.remove(m.id);
                        } else {
                          _selectedMangaIds.add(m.id);
                        }
                      });
                    } else {
                      _openManga(m);
                    }
                  },
                  onSecondaryTap: _librarySelectMode
                      ? null
                      : (pos) => _showLibraryMangaContextMenu(m, pos),
                ),
                if (_librarySelectMode)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: Container(
                        decoration: BoxDecoration(
                          color: selected
                              ? Theme.of(context)
                                  .colorScheme
                                  .primary
                                  .withValues(alpha: 0.22)
                              : Colors.black26,
                          borderRadius: BorderRadius.circular(12),
                          border: selected
                              ? Border.all(
                                  color: Theme.of(context).colorScheme.primary,
                                  width: 2.5,
                                )
                              : null,
                        ),
                        alignment: Alignment.bottomRight,
                        padding: const EdgeInsets.all(6),
                        child: Icon(
                          selected
                              ? Icons.check_circle
                              : Icons.radio_button_unchecked,
                          color: selected
                              ? Theme.of(context).colorScheme.primary
                              : Colors.white,
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  String _normalizeTitleForDup(String title) {
    return title
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\-_:：·・,，.。!！?？()（）\[\]【】]'), '');
  }

  void _showDuplicateMangasDialog() {
    final groups = <String, List<SuwayomiManga>>{};
    for (final m in service.libraryMangas) {
      if (service.isMangaHiddenLocked(m.id, m)) continue;
      final key = _normalizeTitleForDup(m.title);
      if (key.isEmpty) continue;
      groups.putIfAbsent(key, () => []).add(m);
    }
    final dups = groups.values.where((g) => g.length > 1).toList();
    showBlurredDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('重复漫画检测（${dups.length} 组）'),
        content: SizedBox(
          width: math.min(460.0, MediaQuery.sizeOf(ctx).width - 64.0),
          height: 360,
          child: dups.isEmpty
              ? const Center(child: Text('未在书架中发现疑似重复漫画。'))
              : ListView.builder(
                  scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                  addRepaintBoundaries: true,
                  itemCount: dups.length,
                  itemBuilder: (_, i) {
                    final group = dups[i];
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              group.first.title,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            for (final m in group)
                              ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                title: Text(m.sourceName.isNotEmpty
                                    ? m.sourceName
                                    : '图源 #${m.sourceId}'),
                                subtitle: Text(
                                    '未读 ${m.unreadCount} · 已下载 ${m.downloadCount}'),
                                trailing: TextButton(
                                  onPressed: () {
                                    Navigator.pop(ctx);
                                    _openManga(m);
                                  },
                                  child: const Text('查看'),
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  String _updateDayLabel(int fetchedAtSec) {
    if (fetchedAtSec <= 0) return '更早';
    final dt = DateTime.fromMillisecondsSinceEpoch(fetchedAtSec * 1000);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(dt.year, dt.month, dt.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return '今天';
    if (diff == 1) return '昨天';
    return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
  }

  Widget _buildUpdatesTab() {
    final visibleUpdates = service.updates
        .where((ch) => !service.isMangaHiddenLocked(ch.mangaId, ch.manga))
        .toList();
    final visibleUpdateErrors = service.updateErrors
        .where((err) => !service.isMangaHiddenLocked(err.manga.id, err.manga))
        .toList();
    if (visibleUpdates.isEmpty && visibleUpdateErrors.isEmpty) {
      return _suwayomiEmptyState(
        context,
        icon: Icons.update_outlined,
        title: '暂无最近更新',
        subtitle: '点击下方按钮拉取书架的最新章节与更新错误记录',
        action: FilledButton.icon(
          onPressed: () => service.refreshUpdates(),
          icon: const Icon(Icons.refresh),
          label: const Text('拉取最近更新与错误'),
        ),
      );
    }
    final filteredUpdates = visibleUpdates.where((ch) {
      if (_updDownloaded && !ch.isDownloaded) return false;
      if (_updUnread && ch.isRead) return false;
      if (_updStarted && !ch.isRead && ch.lastPageRead <= 0) return false;
      if (_updBookmarked && !ch.isBookmarked) return false;
      final scan = (ch.scanlator ?? '').trim();
      if (scan.isNotEmpty && _updExcludedScanlators.contains(scan)) {
        return false;
      }
      return true;
    }).toList();
    final grouped = <String, List<SuwayomiChapter>>{};
    for (final ch in filteredUpdates) {
      final label = _updateDayLabel(ch.fetchedAtSec);
      grouped.putIfAbsent(label, () => []).add(ch);
    }
    return ListView(
      scrollCacheExtent: const ScrollCacheExtent.pixels(600),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (filteredUpdates.any((c) => !c.isRead))
                OutlinedButton.icon(
                  icon: const Icon(Icons.done_all, size: 16),
                  label: Text(
                    '全部标记已读 (${filteredUpdates.where((c) => !c.isRead).length})',
                  ),
                  onPressed: () async {
                    final markedChapters =
                        filteredUpdates.where((c) => !c.isRead).toList();
                    final ids = markedChapters.map((c) => c.id).toList();
                    try {
                      await service.client
                          .updateChapters(chapterIds: ids, isRead: true);
                      unawaited(service.handleChaptersMarkedRead(
                        markedChapters,
                        manual: true,
                      ));
                      await service.refreshUpdates();
                      _showSnack('已标记 ${ids.length} 话为已读');
                    } catch (e) {
                      _showSnack('批量标记已读失败：$e');
                    }
                  },
                ),
              if (filteredUpdates.any((c) => !c.isDownloaded))
                FilledButton.tonalIcon(
                  icon: const Icon(Icons.download, size: 16),
                  label: Text(
                    '下载未下载 (${filteredUpdates.where((c) => !c.isDownloaded).length})',
                  ),
                  onPressed: () async {
                    final ids = filteredUpdates
                        .where((c) => !c.isDownloaded)
                        .map((c) => c.id)
                        .toList();
                    try {
                      await service.enqueueDownloads(ids);
                      _showSnack('已将 ${ids.length} 话加入下载队列');
                    } catch (e) {
                      _showSnack('批量下载失败：$e');
                    }
                  },
                ),
            ],
          ),
        ),
        if (service.libraryUpdating)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        service.libraryUpdateTotal > 0
                            ? '正在检查书架更新 (${service.libraryUpdateFinished}/${service.libraryUpdateTotal})'
                            : '正在检查书架更新…',
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () async {
                        try {
                          await service.stopLibraryUpdate();
                          _showSnack('已停止书架更新');
                        } catch (e) {
                          _showSnack('停止失败：$e');
                        }
                      },
                      child: const Text('停止'),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                LinearProgressIndicator(
                  minHeight: 2,
                  value: service.libraryUpdateTotal > 0
                      ? (service.libraryUpdateFinished /
                              service.libraryUpdateTotal)
                          .clamp(0.0, 1.0)
                      : null,
                ),
              ],
            ),
          ),
        if (visibleUpdateErrors.isNotEmpty)
          Container(
            margin: const EdgeInsets.fromLTRB(16, 8, 16, 6),
            decoration: BoxDecoration(
              color: Theme.of(context)
                  .colorScheme
                  .errorContainer
                  .withValues(alpha: Theme.of(context).brightness == Brightness.dark ? 0.28 : 0.45),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: Theme.of(context)
                    .colorScheme
                    .error
                    .withValues(alpha: 0.28),
                width: 0.9,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 10, 4),
                  child: Row(
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 16,
                        color: Theme.of(context).colorScheme.error,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '更新失败记录 (${visibleUpdateErrors.length})',
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                      const Spacer(),
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => service.clearUpdateErrors(
                          mangaIds:
                              visibleUpdateErrors.length ==
                                      service.updateErrors.length
                                  ? null
                                  : visibleUpdateErrors
                                      .map((e) => e.manga.id)
                                      .toList(),
                        ),
                        child: const Text('全部清除'),
                      ),
                    ],
                  ),
                ),
                for (final err in visibleUpdateErrors)
                  ListTile(
                    dense: true,
                    leading: Icon(
                      Icons.warning_amber_rounded,
                      size: 18,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    title: Text(
                      err.manga.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w500),
                    ),
                    subtitle: Text(
                      err.message,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.close_rounded, size: 17),
                      onPressed: () =>
                          service.clearUpdateErrors(mangaIds: [err.manga.id]),
                    ),
                    onTap: () => _openManga(err.manga),
                  ),
              ],
            ),
          ),
        for (final entry in grouped.entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
            child: Row(
              children: [
                Text(
                  entry.key,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: Theme.of(context).colorScheme.primary,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.2,
                      ),
                ),
                const SizedBox(width: 8),
                _metaPill(context, '${entry.value.length}'),
                const SizedBox(width: 10),
                Expanded(
                  child: Divider(
                    height: 1,
                    color: _subtleBorder(context, alpha: 0.75),
                  ),
                ),
              ],
            ),
          ),
          for (final ch in entry.value) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onSecondaryTapUp: (d) =>
                    _showUpdateChapterContextMenu(ch, d.globalPosition),
                child: ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                hoverColor: Theme.of(context)
                    .colorScheme
                    .primary
                    .withValues(alpha: 0.055),
                leading: _coverThumb(
                  context,
                  service,
                  ch.manga?.thumbnailUrl,
                  width: 42,
                  height: 58,
                  radius: 8,
                ),
                title: Text(
                  ch.manga?.title ?? '#${ch.mangaId}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: ch.isRead ? FontWeight.w400 : FontWeight.w600,
                    color: ch.isRead
                        ? Theme.of(context)
                            .colorScheme
                            .onSurface
                            .withValues(alpha: 0.48)
                        : null,
                  ),
                ),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    ch.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: ch.isRead
                          ? Theme.of(context)
                              .colorScheme
                              .outline
                              .withValues(alpha: 0.7)
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: ch.isRead ? '标记未读' : '标记已读',
                      visualDensity: VisualDensity.compact,
                      constraints:
                          const BoxConstraints(minWidth: 34, minHeight: 34),
                      icon: Icon(
                        ch.isRead
                            ? Icons.check_circle_rounded
                            : Icons.radio_button_unchecked_rounded,
                        size: 19,
                        color: ch.isRead
                            ? Theme.of(context)
                                .colorScheme
                                .primary
                                .withValues(alpha: 0.75)
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      onPressed: () async {
                        final nextRead = !ch.isRead;
                        try {
                          await service.client.updateChapter(
                            chapterId: ch.id,
                            isRead: nextRead,
                          );
                          if (nextRead) {
                            unawaited(service.handleChaptersMarkedRead([ch],
                                manual: true));
                          }
                          await service.refreshUpdates();
                        } catch (e) {
                          _showSnack('更新已读状态失败：$e');
                        }
                      },
                    ),
                    IconButton(
                      tooltip: ch.isDownloaded ? '已下载' : '下载此话',
                      visualDensity: VisualDensity.compact,
                      constraints:
                          const BoxConstraints(minWidth: 34, minHeight: 34),
                      icon: Icon(
                        ch.isDownloaded
                            ? Icons.download_done_rounded
                            : Icons.download_rounded,
                        size: 19,
                        color: ch.isDownloaded
                            ? (Theme.of(context).brightness == Brightness.dark
                                ? const Color(0xFF81C784)
                                : const Color(0xFF1B5E20))
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      onPressed: ch.isDownloaded
                          ? null
                          : () async {
                              try {
                                await service.enqueueDownloads([ch.id]);
                                if (mounted) {
                                  _showEnqueuedSnack(
                                      context, '已加入下载队列：${ch.name}');
                                }
                              } catch (e) {
                                _showSnack('加入下载失败：$e');
                              }
                            },
                    ),
                  ],
                ),
                onTap: ch.manga == null ? null : () => _openManga(ch.manga!),
                ),
              ),
            ),
            Divider(
              height: 1,
              indent: 72,
              endIndent: 18,
              color: _subtleBorder(context, alpha: 0.55),
            ),
          ],
        ],
      ],
    );
  }

  Future<List<int>?> _pickBatchCategories() async {
    if (service.categories.isEmpty) {
      await service.refreshLibrary();
    }
    if (!mounted) return null;
    final chosen = <int>{};
    final visibleCats = service.showHiddenLocked
        ? service.categories
        : service.categories.where((c) => !c.isHidden).toList();
    return showBlurredDialog<List<int>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('批量分配分类'),
          content: SizedBox(
            width: math.min(340.0, MediaQuery.sizeOf(ctx).width - 64.0),
            child: visibleCats.isEmpty
                ? const Text('暂无可见分类，请先创建分类。')
                : ListView(
                    shrinkWrap: true,
                    children: [
                      for (final cat in visibleCats)
                        CheckboxListTile(
                          dense: true,
                          title: Text(cat.name),
                          value: chosen.contains(cat.id),
                          onChanged: (v) => setDialogState(() {
                            if (v == true) {
                              chosen.add(cat.id);
                            } else {
                              chosen.remove(cat.id);
                            }
                          }),
                        ),
                    ],
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, chosen.toList()),
              child: const Text('应用'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openHistoryFilterDialog() async {
    await showBlurredDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('筛选阅读历史'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('未读完漫画'),
                value: _historyFilterUnfinishedManga,
                onChanged: (v) {
                  setD(() => _historyFilterUnfinishedManga = v ?? false);
                  setState(() {});
                },
              ),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('未读完章节'),
                value: _historyFilterUnfinishedChapter,
                onChanged: (v) {
                  setD(() => _historyFilterUnfinishedChapter = v ?? false);
                  setState(() {});
                },
              ),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('不在书架的作品'),
                value: _historyFilterNotInLibrary,
                onChanged: (v) {
                  setD(() => _historyFilterNotInLibrary = v ?? false);
                  setState(() {});
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                setD(() {
                  _historyFilterUnfinishedManga = false;
                  _historyFilterUnfinishedChapter = false;
                  _historyFilterNotInLibrary = false;
                });
                setState(() {});
              },
              child: const Text('重置'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
  }

  List<SuwayomiChapter> _getFilteredHistory() {
    final libraryIds = service.libraryMangas.map((m) => m.id).toSet();
    final unreadByManga = {
      for (final m in service.libraryMangas) m.id: m.unreadCount,
    };
    final q = _historySearch.trim().toLowerCase();
    return service.history.where((ch) {
      if (service.isMangaHiddenLocked(ch.mangaId, ch.manga)) return false;
      final title = (ch.manga?.title ?? '').toLowerCase();
      if (q.isNotEmpty &&
          !title.contains(q) &&
          !ch.name.toLowerCase().contains(q)) {
        return false;
      }
      final inLib =
          libraryIds.contains(ch.mangaId) || (ch.manga?.inLibrary ?? false);
      if (_historyFilterNotInLibrary && inLib) return false;
      if (_historyFilterUnfinishedChapter && ch.isRead) return false;
      if (_historyFilterUnfinishedManga) {
        final unread = unreadByManga[ch.mangaId] ?? (ch.isRead ? 0 : 1);
        if (unread <= 0) return false;
      }
      return true;
    }).toList();
  }

  Widget _buildHistoryTab() {
    final libraryIds = service.libraryMangas.map((m) => m.id).toSet();
    final filtered = _getFilteredHistory();

    return Column(
      children: [
        Expanded(
          child: filtered.isEmpty
              ? _suwayomiEmptyState(
                  context,
                  icon: Icons.history_outlined,
                  title: service.history.isEmpty ? '暂无阅读历史' : '无匹配的历史记录',
                  subtitle: service.history.isEmpty
                      ? '开始阅读任意章节后会自动记录在这里'
                      : '尝试清除搜索关键词或调整右上角筛选条件',
                )
              : ListView.separated(
                  scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                  addRepaintBoundaries: true,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  itemCount: filtered.length,
                  separatorBuilder: (_, __) => Divider(
                    height: 1,
                    indent: 72,
                    endIndent: 12,
                    color: _subtleBorder(context, alpha: 0.55),
                  ),
                  itemBuilder: (_, i) {
                    final ch = filtered[i];
                    final manga = ch.manga;
                    final inLib = libraryIds.contains(ch.mangaId) ||
                        (manga?.inLibrary ?? false);
                    final isSelected =
                        _selectedHistoryMangaIds.contains(ch.mangaId);
                    final readTime = ch.lastReadAtSec > 0
                        ? DateTime.fromMillisecondsSinceEpoch(
                            ch.lastReadAtSec * 1000)
                        : null;
                    final timeStr = readTime == null
                        ? ''
                        : '${readTime.hour.toString().padLeft(2, '0')}:${readTime.minute.toString().padLeft(2, '0')}';
                    final cs = Theme.of(context).colorScheme;
                    return GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onSecondaryTapUp: _historySelectMode
                          ? null
                          : (d) => _showHistoryContextMenu(
                                ch,
                                inLib,
                                d.globalPosition,
                              ),
                      child: ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      hoverColor: cs.primary.withValues(alpha: 0.055),
                      leading: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_historySelectMode)
                            Checkbox(
                              value: isSelected,
                              onChanged: (_) => setState(() {
                                if (isSelected) {
                                  _selectedHistoryMangaIds.remove(ch.mangaId);
                                } else {
                                  _selectedHistoryMangaIds.add(ch.mangaId);
                                }
                              }),
                            ),
                          _coverThumb(
                            context,
                            service,
                            manga?.thumbnailUrl,
                            width: 46,
                            height: 64,
                            radius: 8,
                            fallbackIcon: Icons.history_rounded,
                          ),
                        ],
                      ),
                      title: Text(
                        manga?.title ?? '#${ch.mangaId}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          [
                            ch.name,
                            if (timeStr.isNotEmpty) timeStr,
                            '第 ${ch.lastPageRead + 1} 页',
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      trailing: _historySelectMode
                          ? null
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (!inLib && manga != null)
                                  IconButton(
                                    tooltip: '加入书架',
                                    visualDensity: VisualDensity.compact,
                                    constraints: const BoxConstraints(
                                        minWidth: 34, minHeight: 34),
                                    icon: Icon(
                                      Icons.favorite_border_rounded,
                                      size: 19,
                                      color: cs.primary,
                                    ),
                                    onPressed: () async {
                                      try {
                                        await service.client.setMangaInLibrary(
                                            manga.id, true);
                                        await service
                                            .applyPostAddToLibraryAutomation(
                                                manga.id);
                                        await service.refreshLibrary();
                                        _showSnack('已将「${manga.title}」加入书架');
                                      } catch (e) {
                                        _showSnack('加入书架失败：$e');
                                      }
                                    },
                                  ),
                                IconButton(
                                  tooltip: '删除此条历史',
                                  visualDensity: VisualDensity.compact,
                                  constraints: const BoxConstraints(
                                      minWidth: 34, minHeight: 34),
                                  icon: Icon(
                                    Icons.delete_outline_rounded,
                                    size: 19,
                                    color: cs.onSurfaceVariant,
                                  ),
                                  onPressed: () async {
                                    try {
                                      await service.clearHistory(
                                          mangaId: ch.mangaId);
                                      _showSnack('已移除历史记录');
                                    } catch (e) {
                                      _showSnack('删除失败：$e');
                                    }
                                  },
                                ),
                              ],
                            ),
                      onTap: () {
                        if (_historySelectMode) {
                          setState(() {
                            if (isSelected) {
                              _selectedHistoryMangaIds.remove(ch.mangaId);
                            } else {
                              _selectedHistoryMangaIds.add(ch.mangaId);
                            }
                          });
                        } else if (manga != null) {
                          _openManga(manga);
                        }
                      },
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildBrowseHubTab() {
    final tabs = service.browseHideFeedTab
        ? <(String, Widget)>[
            ('图源', _buildSourcesTab()),
            ('插件', _buildExtensionsTab()),
            ('迁移', _buildMigrationHubTab()),
          ]
        : service.browseFeedTabFirst
            ? <(String, Widget)>[
                ('订阅', _buildSubscribedSourcesTab()),
                ('图源', _buildSourcesTab()),
                ('插件', _buildExtensionsTab()),
                ('迁移', _buildMigrationHubTab()),
              ]
            : <(String, Widget)>[
                ('图源', _buildSourcesTab()),
                ('订阅', _buildSubscribedSourcesTab()),
                ('插件', _buildExtensionsTab()),
                ('迁移', _buildMigrationHubTab()),
              ];
    return DefaultTabController(
      key: ValueKey(
        'browse_${service.browseHideFeedTab}_${service.browseFeedTabFirst}',
      ),
      length: tabs.length,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            child: TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [for (final t in tabs) Tab(text: t.$1)],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: TabBarView(
              children: [for (final t in tabs) t.$2],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSubscribedSourcesTab() {
    final pinned = service.sources
        .where((s) => s.id != '0' && s.isPinned && (service.showNsfw || !s.isNsfw))
        .toList();
    if (pinned.isEmpty) {
      return _suwayomiEmptyState(
        context,
        icon: Icons.push_pin_outlined,
        title: '暂无订阅/置顶图源',
        subtitle: '请在「图源」标签页点击图源右侧的置顶图标添加常用图源',
      );
    }
    return ListView.separated(
      scrollCacheExtent: const ScrollCacheExtent.pixels(600),
      addRepaintBoundaries: true,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemCount: pinned.length,
      separatorBuilder: (_, __) => Divider(
        height: 1,
        indent: 66,
        endIndent: 12,
        color: _subtleBorder(context, alpha: 0.6),
      ),
      itemBuilder: (_, i) {
        final src = pinned[i];
        final cs = Theme.of(context).colorScheme;
        return ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          hoverColor: cs.primary.withValues(alpha: 0.055),
          leading: _sourceIconFrame(context, service, src.iconUrl),
          title: Text(
            src.displayName.isNotEmpty ? src.displayName : src.name,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Wrap(
              spacing: 5,
              runSpacing: 4,
              children: [
                _metaPill(context, src.lang.toUpperCase()),
                if (src.isNsfw)
                  _metaPill(
                    context,
                    '18+',
                    color: cs.error,
                    background: cs.error.withValues(alpha: 0.12),
                  ),
                if (src.supportsLatest)
                  _metaPill(context, '支持最新', color: cs.primary),
              ],
            ),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: '取消订阅/置顶',
                icon: Icon(
                  Icons.push_pin_rounded,
                  size: 18,
                  color: cs.primary,
                ),
                onPressed: () => service.toggleSourcePinned(src),
              ),
              FilledButton.tonal(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => _openSource(src),
                child: const Text('浏览'),
              ),
            ],
          ),
          onTap: () => _openSource(src),
        );
      },
    );
  }

  Widget _buildMigrationHubTab() {
    final bySource = <String, List<SuwayomiManga>>{};
    for (final m in service.libraryMangas) {
      if (service.isMangaHiddenLocked(m.id, m)) continue;
      bySource.putIfAbsent(m.sourceId, () => []).add(m);
    }
    if (bySource.isEmpty) {
      return _suwayomiEmptyState(
        context,
        icon: Icons.swap_horiz_outlined,
        title: '书架暂无可迁移的漫画',
        subtitle: '将漫画加入书架后，可在此一键迁移到其他图源',
      );
    }
    final entries = bySource.entries.toList()
      ..sort((a, b) => b.value.length.compareTo(a.value.length));
    return ListView.separated(
      scrollCacheExtent: const ScrollCacheExtent.pixels(600),
      addRepaintBoundaries: true,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      itemCount: entries.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, i) {
        final entry = entries[i];
        final sample = entry.value.first;
        final src = service.sources
            .where((s) => s.id == entry.key)
            .firstOrNull;
        final name = src != null && src.displayName.isNotEmpty
            ? src.displayName
            : (sample.sourceName.isNotEmpty
                ? sample.sourceName
                : '图源 #${entry.key}');
        return Container(
          decoration: BoxDecoration(
            color: _cardSurface(context),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _subtleBorder(context), width: 0.8),
          ),
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            shape: const Border(),
            collapsedShape: const Border(),
            leading: _sourceIconFrame(
              context,
              service,
              src?.iconUrl ?? '',
              size: 36,
              fallbackIcon: Icons.swap_horiz_rounded,
            ),
            title: Text(
              name,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            subtitle: Text(
              '书架中 ${entry.value.length} 本漫画',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            children: [
              Divider(height: 1, color: _subtleBorder(context, alpha: 0.65)),
              for (final manga in entry.value)
                ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.only(left: 58, right: 12),
                  title: Text(
                    manga.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  ),
                  trailing: TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                    label: const Text('迁移'),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            SuwayomiMigrateMangaPage(sourceManga: manga),
                      ),
                    ),
                  ),
                  onTap: () => _openManga(manga),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildMoreHubTab() {
    final visibleDownloadedChapters = service.downloadedChapters
        .where((e) => !service.isMangaHiddenLocked(e.mangaId, e.manga))
        .toList();
    final downloadedMangaCount =
        visibleDownloadedChapters.map((e) => e.mangaId).toSet().length;
    final errorCount = service.updateErrors
        .where((e) => !service.isMangaHiddenLocked(e.manga.id, e.manga))
        .length;
    final queueCount = service.downloadQueue.length;
    final visibleCatCount = service.showHiddenLocked
        ? service.categories.length
        : service.categories.where((c) => !c.isHidden).length;
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    Widget iconBadge(IconData icon, {Color? color}) {
      final tint = color ?? cs.primary;
      return Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: tint.withValues(alpha: isDark ? 0.14 : 0.09),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: tint.withValues(alpha: isDark ? 0.22 : 0.14),
            width: 0.7,
          ),
        ),
        child: Icon(icon, size: 19, color: tint),
      );
    }

    Widget groupCard(List<Widget> children) {
      return Container(
        decoration: BoxDecoration(
          color: _cardSurface(context),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _subtleBorder(context), width: 0.9),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0)
                Divider(
                  height: 1,
                  indent: 66,
                  endIndent: 16,
                  color: _subtleBorder(context, alpha: 0.7),
                ),
              children[i],
            ],
          ],
        ),
      );
    }

    Widget groupHeader(String label) => Padding(
          padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: cs.primary,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.4,
                ),
          ),
        );

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
          children: [
            groupHeader('隐私与离线'),
            groupCard([
              SwitchListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                secondary: iconBadge(Icons.offline_pin_outlined),
                title: const Text(
                  '仅限已下载内容',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
                ),
                subtitle: Text(
                  '开启后仅在书架显示已下载章节的作品',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                value: service.downloadedOnly,
                onChanged: (v) => service.setDownloadedOnly(v),
              ),
              SwitchListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                secondary: iconBadge(
                  Icons.visibility_off_outlined,
                  color: service.incognitoMode ? cs.tertiary : cs.primary,
                ),
                title: const Text(
                  '无痕模式',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
                ),
                subtitle: Text(
                  '开启后暂停向后端记录阅读历史与进度',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                value: service.incognitoMode,
                onChanged: (v) => service.setIncognitoMode(v),
              ),
            ]),
            const SizedBox(height: 18),
            groupHeader('下载管理'),
            groupCard([
              ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                leading: iconBadge(Icons.downloading_outlined),
                title: const Text(
                  '下载队列',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
                ),
                subtitle: Text(
                  queueCount == 0
                      ? '当前队列为空'
                      : '${service.downloaderRunning ? '下载中' : '已暂停'} · 共 $queueCount 项任务',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (queueCount > 0) ...[
                      _metaPill(
                        context,
                        '$queueCount',
                        color: cs.primary,
                        background: cs.primary.withValues(alpha: 0.14),
                        radius: 99,
                      ),
                      const SizedBox(width: 6),
                    ],
                    Icon(Icons.chevron_right_rounded,
                        size: 20, color: cs.outline),
                  ],
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const SuwayomiDownloadQueuePage(),
                  ),
                ),
              ),
              ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                leading: iconBadge(Icons.download_done_outlined),
                title: const Text(
                  '已下载漫画',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
                ),
                subtitle: Text(
                  '$downloadedMangaCount 部作品 · ${visibleDownloadedChapters.length} 话',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                trailing: Icon(Icons.chevron_right_rounded,
                    size: 20, color: cs.outline),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => SuwayomiDownloadedMangasPage(
                      onOpenManga: _openManga,
                    ),
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 18),
            groupHeader('书架工具'),
            groupCard([
              ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                leading: iconBadge(Icons.label_outline),
                title: const Text(
                  '分类',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
                ),
                subtitle: Text(
                  '管理 $visibleCatCount 个书架分类',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                trailing: Icon(Icons.chevron_right_rounded,
                    size: 20, color: cs.outline),
                onTap: service.status.connected ? _openCategoryManager : null,
              ),
              ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                leading: iconBadge(Icons.bar_chart_outlined),
                title: const Text(
                  '统计',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
                ),
                subtitle: Text(
                  '藏书概览、阅读进度、分类与出版状态分布',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                trailing: Icon(Icons.chevron_right_rounded,
                    size: 20, color: cs.outline),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const SuwayomiStatsPage()),
                ),
              ),
              ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                leading: iconBadge(
                  Icons.error_outline_rounded,
                  color: errorCount > 0 ? cs.error : cs.primary,
                ),
                title: const Text(
                  '库更新错误',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
                ),
                subtitle: Text(
                  errorCount == 0 ? '暂无更新失败记录' : '有 $errorCount 部作品更新失败',
                  style: TextStyle(
                    fontSize: 12,
                    color: errorCount > 0 ? cs.error : cs.onSurfaceVariant,
                  ),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (errorCount > 0) ...[
                      _metaPill(
                        context,
                        '$errorCount',
                        color: cs.error,
                        background: cs.error.withValues(alpha: 0.14),
                        radius: 99,
                      ),
                      const SizedBox(width: 6),
                    ],
                    Icon(Icons.chevron_right_rounded,
                        size: 20, color: cs.outline),
                  ],
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => SuwayomiUpdateErrorsPage(
                      onOpenManga: _openManga,
                    ),
                  ),
                ),
              ),
            ]),
          ],
        ),
      ),
    );
  }

  Widget _buildSourcesTab() {
    final visibleSources =
        service.sources.where(service.isSourceVisible).toList();
    if (visibleSources.isEmpty) {
      return _suwayomiEmptyState(
        context,
        icon: Icons.explore_outlined,
        title: service.sources.isEmpty ? '暂无已安装图源' : '当前筛选下没有可见图源',
        subtitle: service.sources.isEmpty
            ? '请先前往「浏览 → 插件」添加仓库并安装扩展'
            : '请点击右上角「18」或「筛选」图标调整可见范围',
      );
    }
    final q = _sourceSearch.trim().toLowerCase();
    final filtered = visibleSources.where((s) {
      return q.isEmpty ||
          s.displayName.toLowerCase().contains(q) ||
          s.name.toLowerCase().contains(q) ||
          s.lang.toLowerCase().contains(q);
    }).toList()
      ..sort((a, b) {
        if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
        return a.displayName
            .toLowerCase()
            .compareTo(b.displayName.toLowerCase());
      });

    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
          child: TextField(
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: isDark
                  ? Colors.white.withValues(alpha: 0.05)
                  : cs.surfaceContainerHighest.withValues(alpha: 0.55),
              hintText: '搜索源…',
              prefixIcon: const Icon(Icons.search_rounded, size: 19),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: _subtleBorder(context)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: _subtleBorder(context)),
              ),
            ),
            onChanged: (v) => setState(() => _sourceSearch = v),
          ),
        ),
        Divider(height: 1, color: _subtleBorder(context, alpha: 0.65)),
        Expanded(
          child: ListView.separated(
            scrollCacheExtent: const ScrollCacheExtent.pixels(600),
            addRepaintBoundaries: true,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            itemCount: filtered.length,
            separatorBuilder: (_, __) => Divider(
              height: 1,
              indent: 66,
              endIndent: 12,
              color: _subtleBorder(context, alpha: 0.55),
            ),
            itemBuilder: (_, i) {
              final src = filtered[i];
              return ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                hoverColor: cs.primary.withValues(alpha: 0.055),
                leading: _sourceIconFrame(context, service, src.iconUrl),
                title: Text(
                  src.displayName.isNotEmpty ? src.displayName : src.name,
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 14),
                ),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Wrap(
                    spacing: 5,
                    runSpacing: 4,
                    children: [
                      _metaPill(context, src.lang.toUpperCase()),
                      if (src.isNsfw)
                        _metaPill(
                          context,
                          '18+',
                          color: cs.error,
                          background: cs.error.withValues(alpha: 0.12),
                        ),
                      if (src.supportsLatest)
                        _metaPill(context, '支持最新', color: cs.primary),
                      if (src.isConfigurable)
                        _metaPill(context, '可配置'),
                    ],
                  ),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (src.id != '0')
                      IconButton(
                        tooltip: src.isPinned ? '取消置顶' : '置顶图源',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          src.isPinned
                              ? Icons.push_pin_rounded
                              : Icons.push_pin_outlined,
                          size: 18,
                          color: src.isPinned
                              ? cs.primary
                              : cs.onSurfaceVariant,
                        ),
                        onPressed: () async {
                          try {
                            await service.toggleSourcePinned(src);
                          } catch (e) {
                            _showSnack('置顶操作失败：$e');
                          }
                        },
                      ),
                    if (src.id != '0' &&
                        (src.isConfigurable || src.loginUrl != null))
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          icon: const Icon(Icons.tune_rounded, size: 15),
                          label: const Text('设置'),
                          onPressed: () => _openSourceSettings(src),
                        ),
                      ),
                    FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: () => _openSource(src),
                      child: const Text('打开'),
                    ),
                  ],
                ),
                onTap: () => _openSource(src),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildExtensionsTab() {
    final q = _extSearch.trim().toLowerCase();
    final visibleExts = service.extensions
        .where((e) => service.showNsfw || !e.isNsfw)
        .toList();
    final langs = <String>{
      for (final e in visibleExts) e.lang.toUpperCase(),
    }.toList()
      ..sort();
    final effectiveLang =
        _extLang == 'ALL' || langs.contains(_extLang) ? _extLang : 'ALL';

    final installedCount = visibleExts.where((e) => e.isInstalled).length;
    final updateCount = visibleExts.where((e) => e.hasUpdate).length;

    final filteredExts = visibleExts.where((e) {
      final textOk = q.isEmpty ||
          e.name.toLowerCase().contains(q) ||
          e.pkgName.toLowerCase().contains(q) ||
          e.lang.toLowerCase().contains(q);
      final langOk =
          effectiveLang == 'ALL' || e.lang.toUpperCase() == effectiveLang;
      final stateOk = switch (_extFilter) {
        'installed' => e.isInstalled,
        'update' => e.hasUpdate,
        'available' => !e.isInstalled,
        _ => true,
      };
      return textOk && langOk && stateOk;
    }).toList()
      ..sort((a, b) {
        int rank(SuwayomiExtension e) =>
            e.hasUpdate ? 0 : (e.isInstalled ? 1 : 2);
        final r = rank(a).compareTo(rank(b));
        if (r != 0) return r;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _repoController,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: '插件仓库地址',
                    hintText: 'https://example.com/extensions/index.json',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                icon: const Icon(Icons.add, size: 18),
                label: const Text('添加'),
                onPressed: service.loading
                    ? null
                    : () async {
                        final msg = await service
                            .addRepoAndFetch(_repoController.text);
                        if (!mounted) return;
                        setState(() => _repoNotice = msg);
                        if (!msg.startsWith('添加/拉取失败') &&
                            !msg.startsWith('请输入')) {
                          _repoController.clear();
                        }
                      },
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.update, size: 18),
                label: const Text('检测插件更新'),
                onPressed: service.loading
                    ? null
                    : () async {
                        await service.refreshBrowse(fetchExtensions: true);
                        final n = service.extensions
                            .where((e) => e.hasUpdate)
                            .length;
                        _showSnack(
                          n > 0 ? '检测到 $n 个插件有可用更新' : '所有已安装插件均为最新版本',
                        );
                      },
              ),
              const SizedBox(width: 8),
              _buildImportSplitButton(),
            ],
          ),
        ),
        if (_jarNotice != null ||
            _repoNotice != null ||
            (service.lastJarInstall != null &&
                service.lastJarInstall!.diagnostics.isNotEmpty))
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Theme.of(context)
                    .colorScheme
                    .surfaceContainerHighest
                    .withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (_jarNotice != null)
                          Text(
                            _jarNotice!,
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        if (_repoNotice != null)
                          Text(
                            _repoNotice!,
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        if (service.lastJarInstall != null &&
                            service.lastJarInstall!.diagnostics.isNotEmpty)
                          Text(
                            '最近转换诊断：${service.lastJarInstall!.diagnostics.take(3).join('；')}',
                            style: TextStyle(
                              fontSize: 11,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 16),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() {
                      _jarNotice = null;
                      _repoNotice = null;
                    }),
                  ),
                ],
              ),
            ),
          ),
        if (service.storeErrors.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final err in service.storeErrors)
                  Text(
                    '仓库异常 [${err.stage}] ${err.indexUrl}: ${err.message}',
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 38,
                  child: TextField(
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: Theme.of(context).brightness == Brightness.dark
                          ? Colors.white.withValues(alpha: 0.05)
                          : Theme.of(context)
                              .colorScheme
                              .surfaceContainerHighest
                              .withValues(alpha: 0.55),
                      hintText: '搜索扩展名 / 包名 / 语言…',
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: _subtleBorder(context)),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: _subtleBorder(context)),
                      ),
                    ),
                    onChanged: (v) => setState(() => _extSearch = v),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (langs.length > 1)
                DropdownButton<String>(
                  value: effectiveLang,
                  underline: const SizedBox.shrink(),
                  items: [
                    const DropdownMenuItem(value: 'ALL', child: Text('全部语言')),
                    for (final l in langs)
                      DropdownMenuItem(value: l, child: Text(l)),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _extLang = v);
                  },
                ),
              const SizedBox(width: 8),
              FilledButton.tonalIcon(
                icon: const Icon(Icons.system_update_alt, size: 16),
                label: Text('全部更新 ($updateCount)'),
                onPressed: service.loading || updateCount == 0
                    ? null
                    : () async {
                        final result =
                            await service.updateAllExtensionsResult();
                        _showExtensionActionSnack(result);
                      },
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final entry in [
                        ('all', '全部 (${visibleExts.length})'),
                        ('installed', '已安装 ($installedCount)'),
                        ('update', '有更新 ($updateCount)'),
                        (
                          'available',
                          '未安装 (${visibleExts.length - installedCount})'
                        ),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(entry.$2,
                                style: const TextStyle(fontSize: 12)),
                            selected: _extFilter == entry.$1,
                            onSelected: (_) =>
                                setState(() => _extFilter = entry.$1),
                          ),
                        ),
                      if (service.stores.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        for (final store in service.stores)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: InputChip(
                              visualDensity: VisualDensity.compact,
                              avatar: const Icon(Icons.cloud_outlined, size: 14),
                              label: Text(
                                store.name.isNotEmpty
                                    ? store.name
                                    : store.indexUrl,
                                style: const TextStyle(fontSize: 12),
                                overflow: TextOverflow.ellipsis,
                              ),
                              onDeleted: () =>
                                  service.removeRepo(store.indexUrl),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: filteredExts.isEmpty
              ? _suwayomiEmptyState(
                  context,
                  icon: Icons.extension_outlined,
                  title: '暂无匹配扩展',
                  subtitle: '请在上方添加仓库地址或调整搜索/筛选条件后重试',
                )
              : ListView.separated(
                  scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                  addRepaintBoundaries: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  itemCount: filteredExts.length,
                  separatorBuilder: (_, __) => Divider(
                    height: 1,
                    indent: 66,
                    endIndent: 12,
                    color: _subtleBorder(context, alpha: 0.55),
                  ),
                  itemBuilder: (_, i) {
                    final ext = filteredExts[i];
                    final cs = Theme.of(context).colorScheme;
                    return ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      hoverColor: cs.primary.withValues(alpha: 0.05),
                      leading: _sourceIconFrame(context, service, ext.iconUrl),
                      title: Text(
                        ext.name,
                        style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 14),
                      ),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Wrap(
                          spacing: 5,
                          runSpacing: 4,
                          children: [
                            _metaPill(context, ext.lang.toUpperCase()),
                            _metaPill(context, 'v${ext.versionName}'),
                            if (ext.isNsfw)
                              _metaPill(
                                context,
                                '18+',
                                color: cs.error,
                                background: cs.error.withValues(alpha: 0.12),
                              ),
                            if (ext.hasUpdate)
                              _metaPill(
                                context,
                                '有更新',
                                color: cs.tertiary,
                                background: cs.tertiary.withValues(alpha: 0.14),
                              )
                            else if (ext.isInstalled)
                              _metaPill(
                                context,
                                '已安装',
                                color: cs.primary,
                                background: cs.primary.withValues(alpha: 0.12),
                              ),
                          ],
                        ),
                      ),
                      trailing: service.busyExtensionPkgs.contains(ext.pkgName)
                          ? const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 12),
                              child: SizedBox(
                                width: 20,
                                height: 20,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              ),
                            )
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (ext.hasUpdate)
                                  FilledButton(
                                    style: FilledButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                    ),
                                    onPressed: () async {
                                      final result =
                                          await service.changeExtensionResult(
                                              ext.pkgName, 'update');
                                      _showExtensionActionSnack(result);
                                    },
                                    child: const Text('更新'),
                                  ),
                                if (ext.isInstalled) ...[
                                  Padding(
                                    padding: const EdgeInsets.only(left: 6),
                                    child: OutlinedButton(
                                      style: OutlinedButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                      ),
                                      onPressed: () => _exportJar(ext.pkgName),
                                      child: const Text('导出 .jar'),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.only(left: 6),
                                    child: OutlinedButton(
                                      style: OutlinedButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        foregroundColor: cs.error,
                                        side: BorderSide(
                                            color: cs.error
                                                .withValues(alpha: 0.35)),
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                      ),
                                      onPressed: () async {
                                        final result =
                                            await service.changeExtensionResult(
                                                ext.pkgName, 'uninstall');
                                        _showExtensionActionSnack(result);
                                      },
                                      child: const Text('卸载'),
                                    ),
                                  ),
                                ] else
                                  FilledButton(
                                    style: FilledButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                    ),
                                    onPressed: () async {
                                      final result =
                                          await service.changeExtensionResult(
                                              ext.pkgName, 'install');
                                      _showExtensionActionSnack(result);
                                    },
                                    child: const Text('安装'),
                                  ),
                              ],
                            ),
                    );
                  },
                ),
        ),
      ],
    );
  }

}

class _SuwayomiMangaCard extends StatefulWidget {
  const _SuwayomiMangaCard({
    required this.manga,
    required this.onTap,
    this.onSecondaryTap,
    this.showUnreadBadge = true,
    this.showDownloadBadge = true,
    this.showLocalBadge = false,
    this.langBadge,
    this.sourceIconUrl,
    this.showTitleOverlay = true,
    this.onContinue,
    this.categoryLabel,
  });
  final SuwayomiManga manga;
  final VoidCallback onTap;
  final ValueChanged<Offset>? onSecondaryTap;
  final bool showUnreadBadge;
  final bool showDownloadBadge;
  final bool showLocalBadge;
  final String? langBadge;
  final String? sourceIconUrl;
  final bool showTitleOverlay;
  final VoidCallback? onContinue;
  final String? categoryLabel;

  @override
  State<_SuwayomiMangaCard> createState() => _SuwayomiMangaCardState();
}

class _ContinueReadingCard extends StatefulWidget {
  const _ContinueReadingCard({
    required this.service,
    required this.chapter,
    required this.manga,
    required this.onTap,
    this.onSecondaryTap,
  });

  final SuwayomiService service;
  final SuwayomiChapter chapter;
  final SuwayomiManga manga;
  final VoidCallback onTap;
  final ValueChanged<Offset>? onSecondaryTap;

  @override
  State<_ContinueReadingCard> createState() => _ContinueReadingCardState();
}

class _ContinueReadingCardState extends State<_ContinueReadingCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ch = widget.chapter;
    final manga = widget.manga;
    final total = ch.pageCount > 0 ? ch.pageCount : 0;
    final pct =
        total > 0 ? ((ch.lastPageRead + 1) / total).clamp(0.0, 1.0) : 0.0;

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapUp: widget.onSecondaryTap == null
          ? null
          : (d) => widget.onSecondaryTap!(d.globalPosition),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          width: math.min(
            256.0,
            math.max(0.0, MediaQuery.sizeOf(context).width - 40),
          ),
          decoration: BoxDecoration(
            color: _cardSurface(context),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _hovered
                  ? cs.primary.withValues(alpha: 0.48)
                  : _subtleBorder(context),
              width: _hovered ? 1.1 : 0.8,
            ),
            boxShadow: [
              if (_hovered)
                BoxShadow(
                  color: cs.primary.withValues(alpha: isDark ? 0.14 : 0.08),
                  blurRadius: 12,
                  offset: const Offset(0, 3),
                )
              else if (!isDark)
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: widget.onTap,
              hoverColor: cs.primary.withValues(alpha: 0.04),
              child: Row(
                children: [
                  RepaintBoundary(
                    child: SizedBox(
                      width: 56,
                      height: double.infinity,
                      child: manga.thumbnailUrl != null &&
                              manga.thumbnailUrl!.isNotEmpty
                          ? Image.network(
                              manga.thumbnailUrl!,
                              key: ValueKey(manga.thumbnailUrl!),
                              cacheWidth: (56 * MediaQuery.devicePixelRatioOf(context))
                                  .round()
                                  .clamp(120, 720),
                              gaplessPlayback: true,
                              filterQuality: FilterQuality.medium,
                              fit: BoxFit.cover,
                              headers: _sameOriginHeaders(
                                  widget.service, manga.thumbnailUrl!),
                              errorBuilder: (_, __, ___) => Center(
                                child: Icon(Icons.menu_book_outlined,
                                    size: 20, color: cs.outline),
                              ),
                            )
                          : Center(
                              child: Icon(Icons.menu_book_outlined,
                                  size: 20, color: cs.outline),
                            ),
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 11, vertical: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            manga.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${ch.name} · P${ch.lastPageRead + 1}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 7),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(99),
                            child: LinearProgressIndicator(
                              minHeight: 3.5,
                              backgroundColor: isDark
                                  ? Colors.white.withValues(alpha: 0.10)
                                  : cs.surfaceContainerHighest,
                              value: total > 0 ? pct : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: cs.primary.withValues(
                          alpha: _hovered
                              ? (isDark ? 0.28 : 0.18)
                              : (isDark ? 0.14 : 0.09),
                        ),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.play_arrow_rounded,
                        color: cs.primary,
                        size: 17,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SuwayomiMangaCardState extends State<_SuwayomiMangaCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final manga = widget.manga;
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final service = SuwayomiService.instance;
    final thumbUrl = manga.thumbnailUrl ?? '';
    final iconUrl = widget.sourceIconUrl ?? '';
    const dlGreen = Color(0xFF1F6F36);
    const duration = Duration(milliseconds: 180);
    final hasLeftBadge = (widget.showUnreadBadge && manga.unreadCount > 0) ||
        (widget.showDownloadBadge && manga.downloadCount > 0);
    final hasRightBadge = widget.showLocalBadge ||
        (widget.langBadge != null && widget.langBadge!.isNotEmpty) ||
        iconUrl.isNotEmpty;

    Widget pill(String text, Color background, Color foreground) {
      return Container(
        height: 19,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: background,
          shape: StadiumBorder(
            side: BorderSide(
              color: Colors.white.withValues(alpha: 0.22),
              width: 0.6,
            ),
          ),
          shadows: const [
            BoxShadow(color: Colors.black38, blurRadius: 4, offset: Offset(0, 1))
          ],
        ),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: foreground,
            fontSize: 10.5,
            height: 1.05,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapUp: widget.onSecondaryTap == null
          ? null
          : (d) => widget.onSecondaryTap!(d.globalPosition),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedScale(
        scale: _hovered ? 1.016 : 1.0,
        duration: duration,
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            color: _cardSurface(context),
            borderRadius: BorderRadius.circular(12),
            boxShadow: [
              if (_hovered) ...[
                BoxShadow(
                  color: cs.primary.withValues(alpha: isDark ? 0.24 : 0.16),
                  blurRadius: 16,
                  spreadRadius: -1,
                ),
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.55 : 0.18),
                  blurRadius: 14,
                  offset: const Offset(0, 6),
                ),
              ] else if (!isDark)
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.08),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (thumbUrl.isNotEmpty)
                  RepaintBoundary(
                    child: LayoutBuilder(
                      builder: (context, constraints) => Image.network(
                        thumbUrl,
                        key: ValueKey(thumbUrl),
                        cacheWidth: (constraints.maxWidth * MediaQuery.devicePixelRatioOf(context))
                            .round()
                            .clamp(120, 720),
                        gaplessPlayback: true,
                        filterQuality: FilterQuality.medium,
                        fit: BoxFit.cover,
                        headers: _sameOriginHeaders(service, thumbUrl),
                        errorBuilder: (_, __, ___) => Center(
                          child: Icon(Icons.broken_image_outlined,
                              color: cs.outline, size: 28),
                        ),
                      ),
                    ),
                  )
                else
                  Center(
                    child: Icon(Icons.menu_book_outlined,
                        color: cs.outline, size: 30),
                  ),
                if (widget.showTitleOverlay)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(9, 44, 9, 9),
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: [0.0, 0.34, 0.68, 1.0],
                          colors: [
                            Colors.transparent,
                            Color(0x28000000),
                            Color(0x9C000000),
                            Color(0xE8000000),
                          ],
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.categoryLabel != null &&
                              widget.categoryLabel!.isNotEmpty)
                            Container(
                              margin: const EdgeInsets.only(bottom: 4),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 5.5, vertical: 1.5),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.55),
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.16),
                                  width: 0.5,
                                ),
                              ),
                              child: Text(
                                widget.categoryLabel!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Expanded(
                                child: Text(
                                  manga.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12.2,
                                    height: 1.28,
                                    fontWeight: FontWeight.w600,
                                    shadows: [
                                      Shadow(
                                        color: Colors.black54,
                                        blurRadius: 4,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (widget.onContinue != null)
                                Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: Material(
                                    color: Colors.black.withValues(alpha: 0.52),
                                    shape: CircleBorder(
                                      side: BorderSide(
                                        color: Colors.white
                                            .withValues(alpha: 0.28),
                                        width: 0.7,
                                      ),
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: InkWell(
                                      onTap: widget.onContinue,
                                      child: const SizedBox(
                                        width: 26,
                                        height: 26,
                                        child: Icon(
                                          Icons.play_arrow_rounded,
                                          color: Colors.white,
                                          size: 16,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                if (hasLeftBadge || hasRightBadge)
                  Positioned(
                    top: 6,
                    left: 6,
                    right: 6,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (hasLeftBadge)
                          Flexible(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (widget.showUnreadBadge &&
                                    manga.unreadCount > 0)
                                  pill('${manga.unreadCount}', cs.primary,
                                      cs.onPrimary),
                                if (widget.showUnreadBadge &&
                                    manga.unreadCount > 0 &&
                                    widget.showDownloadBadge &&
                                    manga.downloadCount > 0)
                                  const SizedBox(width: 3),
                                if (widget.showDownloadBadge &&
                                    manga.downloadCount > 0)
                                  pill('${manga.downloadCount}', dlGreen,
                                      Colors.white),
                              ],
                            ),
                          ),
                        const Spacer(),
                        if (hasRightBadge)
                          Flexible(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (widget.showLocalBadge)
                                  Flexible(
                                    child: pill(
                                      '本地',
                                      const Color(0xCC121216),
                                      Colors.white,
                                    ),
                                  ),
                                if (widget.showLocalBadge &&
                                    widget.langBadge != null &&
                                    widget.langBadge!.isNotEmpty)
                                  const SizedBox(width: 3),
                                if (widget.langBadge != null &&
                                    widget.langBadge!.isNotEmpty)
                                  Flexible(
                                    child: pill(
                                      widget.langBadge!,
                                      const Color(0xCC121216),
                                      Colors.white,
                                    ),
                                  ),
                                if (iconUrl.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 3),
                                    child: Container(
                                      width: 19,
                                      height: 19,
                                      clipBehavior: Clip.antiAlias,
                                      decoration: BoxDecoration(
                                        color: const Color(0xCC121216),
                                        borderRadius: BorderRadius.circular(5),
                                        border: Border.all(
                                          color: Colors.white
                                              .withValues(alpha: 0.24),
                                          width: 0.6,
                                        ),
                                      ),
                                      child: Image.network(
                                        iconUrl,
                                        key: ValueKey(iconUrl),
                                        cacheWidth: (19 * MediaQuery.devicePixelRatioOf(context))
                                            .round()
                                            .clamp(120, 720),
                                        gaplessPlayback: true,
                                        filterQuality: FilterQuality.medium,
                                        fit: BoxFit.contain,
                                        headers: _sameOriginHeaders(
                                            service, iconUrl),
                                        errorBuilder: (_, __, ___) =>
                                            const SizedBox.shrink(),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                Positioned.fill(
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      onTap: widget.onTap,
                      splashColor: cs.primary.withValues(alpha: 0.16),
                      hoverColor: Colors.white.withValues(alpha: 0.04),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: IgnorePointer(
                    child: AnimatedContainer(
                      duration: duration,
                      curve: Curves.easeOutCubic,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: _hovered
                              ? cs.primary.withValues(alpha: 0.45)
                              : _subtleBorder(context, alpha: 0.9),
                          width: _hovered ? 1.4 : 0.7,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      ),
    );
  }
}

class SuwayomiGlobalSearchPage extends StatefulWidget {
  const SuwayomiGlobalSearchPage({
    super.key,
    this.initialQuery = '',
    this.embedded = false,
  });
  final String initialQuery;
  final bool embedded;

  @override
  State<SuwayomiGlobalSearchPage> createState() =>
      _SuwayomiGlobalSearchPageState();
}

class _SuwayomiGlobalSearchPageState extends State<SuwayomiGlobalSearchPage> {
  final service = SuwayomiService.instance;
  late final TextEditingController _queryController =
      TextEditingController(text: widget.initialQuery);
  final Map<String, List<SuwayomiManga>> _results = {};
  final Map<String, String> _errors = {};
  final Set<String> _loadingIds = {};
  bool _searching = false;
  String _scopeFilter = 'all'; // pinned | all | withResults
  bool _selectMode = false;
  final Set<int> _selectedIds = {};

  @override
  void initState() {
    super.initState();
    service.addListener(_onServiceChanged);
    if (widget.initialQuery.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _runSearch());
    }
  }

  void _onServiceChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    service.removeListener(_onServiceChanged);
    _queryController.dispose();
    super.dispose();
  }

  List<SuwayomiSource> _orderedTargetSources() {
    final visible = service.sources.where(service.isSourceVisible).toList();
    final selectedIds = service.searchSelectedSourceIds;
    final filtered = selectedIds.isEmpty
        ? visible
        : visible.where((s) => selectedIds.contains(s.id)).toList();
    return service.orderedSearchSources(filtered);
  }

  Future<void> _runSearch() async {
    final q = _queryController.text.trim();
    if (q.isEmpty) return;
    final targets = _orderedTargetSources()
        .where((s) => _scopeFilter != 'pinned' || s.isPinned)
        .toList();
    setState(() {
      _searching = true;
      _results.clear();
      _errors.clear();
      _selectedIds.clear();
      _loadingIds
        ..clear()
        ..addAll(targets.map((e) => e.id));
    });
    await Future.wait(targets.map((src) async {
      try {
        final res = await service.client.fetchSourceManga(
          sourceId: src.id,
          type: 'SEARCH',
          page: 1,
          query: q,
        );
        if (!mounted) return;
        setState(() {
          _results[src.id] = res.$1;
          _loadingIds.remove(src.id);
        });
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _errors[src.id] = e.toString();
          _loadingIds.remove(src.id);
        });
      }
    }));
    if (mounted) setState(() => _searching = false);
  }

  Future<void> _applyBulkLibrary(
    List<SuwayomiManga> allVisible,
    Set<int> libraryIds,
  ) async {
    final selected =
        allVisible.where((m) => _selectedIds.contains(m.id)).toList();
    if (selected.isEmpty) return;
    final hasNotInLib =
        selected.any((m) => !libraryIds.contains(m.id) && !m.inLibrary);
    final addToLib = hasNotInLib;
    final addedIds = addToLib
        ? selected
            .where((m) => !libraryIds.contains(m.id) && !m.inLibrary)
            .map((m) => m.id)
            .toList()
        : const <int>[];
    try {
      await service.client.updateMangasInLibrary(
        selected.map((m) => m.id).toList(),
        addToLib,
      );
      for (final id in addedIds) {
        await service.applyPostAddToLibraryAutomation(id);
      }
      await service.refreshLibrary();
      if (!mounted) return;
      setState(() {
        _selectedIds.clear();
        _selectMode = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            addToLib
                ? '已将 ${selected.length} 部作品加入书架'
                : '已将 ${selected.length} 部作品移出书架',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('批量操作失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final libraryIds = service.libraryMangas.map((m) => m.id).toSet();
    final hideInLib = service.browseHideInLibrarySources;
    List<SuwayomiManga> visibleFor(String sourceId) {
      final raw = _results[sourceId] ?? const <SuwayomiManga>[];
      if (!hideInLib) return raw;
      return raw
          .where((m) => !libraryIds.contains(m.id) && !m.inLibrary)
          .toList();
    }
    final baseSources = _orderedTargetSources();
    final selectedCount = service.searchSelectedSourceIds.length;
    final targets = baseSources.where((s) {
      if (_scopeFilter == 'pinned') return s.isPinned;
      if (_scopeFilter == 'withResults') {
        return visibleFor(s.id).isNotEmpty;
      }
      return true;
    }).toList();
    final allVisibleMangas = <SuwayomiManga>[
      for (final s in targets) ...visibleFor(s.id),
    ];
    final selectedVisible =
        allVisibleMangas.where((m) => _selectedIds.contains(m.id)).toList();
    final willAdd = selectedVisible.isEmpty ||
        selectedVisible.any((m) => !libraryIds.contains(m.id) && !m.inLibrary);

    final body = Column(
      children: [
        if (widget.embedded && _selectMode)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            color: Theme.of(context).colorScheme.surfaceContainerHigh,
            child: Row(
              children: [
                IconButton(
                  tooltip: '退出选择',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => setState(() {
                    _selectMode = false;
                    _selectedIds.clear();
                  }),
                ),
                const SizedBox(width: 4),
                Text(
                  '已选 ${_selectedIds.length}',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const Spacer(),
                IconButton(
                  tooltip: '全选',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.select_all, size: 18),
                  onPressed: () => setState(() {
                    _selectedIds
                      ..clear()
                      ..addAll(allVisibleMangas.map((m) => m.id));
                  }),
                ),
                IconButton(
                  tooltip: '反选',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.flip_to_back, size: 18),
                  onPressed: () => setState(() {
                    final all = allVisibleMangas.map((m) => m.id).toSet();
                    final next = all.difference(_selectedIds);
                    _selectedIds
                      ..clear()
                      ..addAll(next);
                  }),
                ),
                const SizedBox(width: 4),
                FilledButton.tonalIcon(
                  icon: Icon(
                    willAdd ? Icons.favorite : Icons.favorite_border,
                    size: 16,
                  ),
                  label: Text(willAdd ? '加入书架' : '移出书架'),
                  onPressed: _selectedIds.isEmpty
                      ? null
                      : () => _applyBulkLibrary(allVisibleMangas, libraryIds),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _queryController,
                  autofocus: widget.initialQuery.isEmpty,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '跨图源搜索漫画名 / 作者…',
                    prefixIcon: Icon(Icons.search, size: 18),
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _runSearch(),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                icon: const Icon(Icons.search, size: 18),
                label: const Text('搜索'),
                onPressed: _searching ? null : _runSearch,
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                icon: Icon(_selectMode ? Icons.close : Icons.checklist,
                    size: 18),
                label: Text(_selectMode ? '取消' : '选择'),
                onPressed: () => setState(() {
                  _selectMode = !_selectMode;
                  if (!_selectMode) _selectedIds.clear();
                }),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Row(
            children: [
              for (final chip in const [
                ('pinned', '已置顶'),
                ('all', '全部'),
                ('withResults', '有结果'),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(chip.$2, style: const TextStyle(fontSize: 12)),
                    selected: _scopeFilter == chip.$1,
                    onSelected: (_) => setState(() => _scopeFilter = chip.$1),
                  ),
                ),
              const Spacer(),
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.tune, size: 16),
                label: Text(
                  selectedCount == 0
                      ? '来源顺序 / 筛选'
                      : '来源顺序 / 筛选 ($selectedCount)',
                  style: const TextStyle(fontSize: 12),
                ),
                onPressed: () async {
                  await showSearchSourcePrioritySheet(context);
                  if (mounted) setState(() {});
                },
              ),
            ],
          ),
        ),
        if (_searching) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: _results.isEmpty && _errors.isEmpty && !_searching
              ? const Center(child: Text('输入关键词即可在已启用图源中并发搜索。'))
              : ListView.builder(
                  scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                  addRepaintBoundaries: true,
                  itemCount: targets.length,
                  itemBuilder: (_, idx) {
                    final src = targets[idx];
                    final isLoading = _loadingIds.contains(src.id);
                    final list = visibleFor(src.id);
                    final err = _errors[src.id];
                    if (!isLoading && list.isEmpty && err == null) {
                      return const SizedBox.shrink();
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ListTile(
                          dense: true,
                          title: Text(
                            '${src.displayName.isNotEmpty ? src.displayName : src.name} (${src.lang.toUpperCase()})',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          trailing: isLoading
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : TextButton(
                                  onPressed: () => Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) =>
                                          SuwayomiSourceBrowsePage(source: src),
                                    ),
                                  ),
                                  child: Text(err != null
                                      ? '失败'
                                      : '${list.length} 条 · 进入'),
                                ),
                        ),
                        if (err != null)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                            child: Text(
                              err,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          )
                        else if (list.isNotEmpty)
                          SizedBox(
                            height: 205,
                            child: ListView.separated(
                              scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                              addRepaintBoundaries: true,
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                              itemCount: list.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(width: 10),
                              itemBuilder: (_, i) {
                                final m = list[i];
                                final isSelected = _selectedIds.contains(m.id);
                                return SizedBox(
                                  width: 132,
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      _SuwayomiMangaCard(
                                        manga: m,
                                        onSecondaryTap: _selectMode
                                            ? null
                                            : (pos) =>
                                                _showBrowseMangaContextMenu(
                                                  context: context,
                                                  service: service,
                                                  manga: m,
                                                  globalPosition: pos,
                                                  inLibrary:
                                                      libraryIds.contains(m.id) ||
                                                          m.inLibrary,
                                                ),
                                        onTap: () {
                                          if (_selectMode) {
                                            setState(() {
                                              if (isSelected) {
                                                _selectedIds.remove(m.id);
                                              } else {
                                                _selectedIds.add(m.id);
                                              }
                                            });
                                          } else {
                                            Navigator.of(context).push(
                                              MaterialPageRoute(
                                                builder: (_) =>
                                                    SuwayomiMangaDetailPage(
                                                        initialManga: m),
                                              ),
                                            );
                                          }
                                        },
                                      ),
                                      if (_selectMode)
                                        Positioned(
                                          top: 6,
                                          right: 6,
                                          child: IgnorePointer(
                                            child: DecoratedBox(
                                              decoration: BoxDecoration(
                                                color: isSelected
                                                    ? Theme.of(context)
                                                        .colorScheme
                                                        .surface
                                                    : Colors.black54,
                                                shape: BoxShape.circle,
                                              ),
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.all(2),
                                                child: Icon(
                                                  isSelected
                                                      ? Icons.check_circle
                                                      : Icons
                                                          .radio_button_unchecked,
                                                  size: 20,
                                                  color: isSelected
                                                      ? Theme.of(context)
                                                          .colorScheme
                                                          .primary
                                                      : Colors.white,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                        const Divider(height: 1),
                      ],
                    );
                  },
                ),
        ),
      ],
    );
    if (widget.embedded) return body;
    return Scaffold(
      appBar: _selectMode
          ? AppBar(
              leading: IconButton(
                tooltip: '退出选择',
                icon: const Icon(Icons.close),
                onPressed: () => setState(() {
                  _selectMode = false;
                  _selectedIds.clear();
                }),
              ),
              title: Text('${_selectedIds.length}'),
              actions: [
                IconButton(
                  tooltip: '全选',
                  icon: const Icon(Icons.select_all),
                  onPressed: () => setState(() {
                    _selectedIds
                      ..clear()
                      ..addAll(allVisibleMangas.map((m) => m.id));
                  }),
                ),
                IconButton(
                  tooltip: '反选',
                  icon: const Icon(Icons.flip_to_back),
                  onPressed: () => setState(() {
                    final all = allVisibleMangas.map((m) => m.id).toSet();
                    final next = all.difference(_selectedIds);
                    _selectedIds
                      ..clear()
                      ..addAll(next);
                  }),
                ),
                IconButton(
                  tooltip: willAdd ? '添加进书架' : '移出书架',
                  icon: Icon(
                    willAdd ? Icons.favorite : Icons.favorite_border,
                  ),
                  onPressed: _selectedIds.isEmpty
                      ? null
                      : () => _applyBulkLibrary(allVisibleMangas, libraryIds),
                ),
              ],
            )
          : AppBar(title: const Text('全局搜索')),
      body: body,
    );
  }
}

class SuwayomiMigrateMangaPage extends StatefulWidget {
  const SuwayomiMigrateMangaPage({super.key, required this.sourceManga});
  final SuwayomiManga sourceManga;

  @override
  State<SuwayomiMigrateMangaPage> createState() =>
      _SuwayomiMigrateMangaPageState();
}

class _SuwayomiMigrateMangaPageState extends State<SuwayomiMigrateMangaPage> {
  final service = SuwayomiService.instance;
  late final TextEditingController _queryCtrl =
      TextEditingController(text: widget.sourceManga.title);
  final Map<String, List<SuwayomiManga>> _results = {};
  final Set<String> _loadingIds = {};
  bool _searching = false;
  bool _migrating = false;

  bool _copyCategories = true;
  bool _copyNote = true;
  bool _copyRead = true;
  bool _copyBookmarks = true;
  bool _copyTracks = true;
  bool _removeSource = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _search());
  }

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final q = _queryCtrl.text.trim();
    if (q.isEmpty) return;
    final targets = service.sources
        .where((s) =>
            service.isSourceVisible(s) && s.id != widget.sourceManga.sourceId)
        .toList();
    setState(() {
      _searching = true;
      _results.clear();
      _loadingIds
        ..clear()
        ..addAll(targets.map((e) => e.id));
    });
    await Future.wait(targets.map((src) async {
      try {
        final res = await service.client.fetchSourceManga(
          sourceId: src.id,
          type: 'SEARCH',
          page: 1,
          query: q,
        );
        if (!mounted) return;
        setState(() {
          _results[src.id] = res.$1;
          _loadingIds.remove(src.id);
        });
      } catch (_) {
        if (!mounted) return;
        setState(() => _loadingIds.remove(src.id));
      }
    }));
    if (mounted) setState(() => _searching = false);
  }

  Future<void> _confirmAndMigrate(SuwayomiManga target) async {
    var copyCategories = _copyCategories;
    var copyNote = _copyNote;
    var copyRead = _copyRead;
    var copyBookmarks = _copyBookmarks;
    var copyTracks = _copyTracks;
    var removeSource = _removeSource;
    final ok = await showBlurredDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('确认迁移漫画'),
          content: SizedBox(
            width: math.min(380.0, MediaQuery.sizeOf(ctx).width - 64.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('从「${widget.sourceManga.sourceName}」迁移到「${target.sourceName}」'),
                const SizedBox(height: 6),
                Text('目标：${target.title}',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                const Divider(height: 20),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('迁移书架分类'),
                  value: copyCategories,
                  onChanged: (v) =>
                      setDialogState(() => copyCategories = v ?? true),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('迁移阅读进度与已读状态'),
                  value: copyRead,
                  onChanged: (v) =>
                      setDialogState(() => copyRead = v ?? true),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('迁移章节书签'),
                  value: copyBookmarks,
                  onChanged: (v) =>
                      setDialogState(() => copyBookmarks = v ?? true),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('迁移备注笔记'),
                  value: copyNote,
                  onChanged: (v) =>
                      setDialogState(() => copyNote = v ?? true),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('迁移追踪记录'),
                  value: copyTracks,
                  onChanged: (v) =>
                      setDialogState(() => copyTracks = v ?? true),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('将原图源漫画移出书架'),
                  value: removeSource,
                  onChanged: (v) =>
                      setDialogState(() => removeSource = v ?? true),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('开始迁移'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    _copyCategories = copyCategories;
    _copyNote = copyNote;
    _copyRead = copyRead;
    _copyBookmarks = copyBookmarks;
    _copyTracks = copyTracks;
    _removeSource = removeSource;
    setState(() => _migrating = true);
    try {
      final client = service.client;
      var missing = const <String>[];
      final res = await client.migrateManga(
        sourceMangaId: widget.sourceManga.id,
        targetMangaId: target.id,
        copyCategories: copyCategories,
        copyNote: copyNote,
        copyReadProgress: copyRead,
        copyBookmarks: copyBookmarks,
        copyTrackRecords: copyTracks,
        removeSourceFromLibrary: removeSource,
        onUnmatchedChapters: (names) => missing = names,
      );
      if (!mounted) return;
      if (!identical(client, service.client)) {
        Navigator.pop(context);
        return;
      }
      var summary = '迁移完成：分类 ${res.$2} 个 · 章节 ${res.$3} 话 · 追踪 ${res.$4} 条';
      if (missing.isNotEmpty) {
        final remove = await showBlurredDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('有 ${missing.length} 话未迁移'),
            content: SizedBox(
              width: 400,
              child: SingleChildScrollView(
                child: Text('已复制 ${res.$3} 话。以下章节的阅读进度或书签仅保留在原书中。\n\n'
                    '${missing.join('\n')}'),
              ),
            ),
            actions: [
              if (removeSource)
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('仍将原书移出书架'),
                ),
              FilledButton(
                autofocus: true,
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('保留原书'),
              ),
            ],
          ),
        );
        if (!mounted) return;
        if (!identical(client, service.client)) {
          Navigator.pop(context);
          return;
        }
        summary = '部分迁移完成，原书已保留';
        if (remove == true && removeSource) {
          try {
            await client.setMangaInLibrary(widget.sourceManga.id, false);
            summary = '部分迁移完成，原书已移出书架';
          } catch (e) {
            summary = '部分迁移完成，无法确认原书是否已移出：$e';
          }
        }
      }
      await service.refreshLibrary();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(summary)));
      Navigator.pop(context, res.$1);
    } catch (e) {
      if (!mounted) return;
      setState(() => _migrating = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('迁移失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final targets = service.sources
        .where((s) =>
            service.isSourceVisible(s) && s.id != widget.sourceManga.sourceId)
        .toList();
    return Scaffold(
      appBar: AppBar(title: Text('迁移「${widget.sourceManga.title}」')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _queryCtrl,
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: '在其他图源中搜索候选漫画',
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _search(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  icon: const Icon(Icons.search, size: 18),
                  label: const Text('搜索'),
                  onPressed: _searching || _migrating ? null : _search,
                ),
              ],
            ),
          ),
          if (_searching || _migrating)
            const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: ListView.builder(
              scrollCacheExtent: const ScrollCacheExtent.pixels(600),
              addRepaintBoundaries: true,
              itemCount: targets.length,
              itemBuilder: (_, idx) {
                final src = targets[idx];
                final list = _results[src.id] ?? const <SuwayomiManga>[];
                if (!_loadingIds.contains(src.id) && list.isEmpty) {
                  return const SizedBox.shrink();
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ListTile(
                      dense: true,
                      title: Text(
                        '${src.displayName.isNotEmpty ? src.displayName : src.name} (${src.lang.toUpperCase()})',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      trailing: _loadingIds.contains(src.id)
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text('${list.length} 条'),
                    ),
                    if (list.isNotEmpty)
                      SizedBox(
                        height: 205,
                        child: ListView.separated(
                          scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                          addRepaintBoundaries: true,
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          itemCount: list.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(width: 10),
                          itemBuilder: (_, i) => SizedBox(
                            width: 132,
                            child: _SuwayomiMangaCard(
                              manga: list[i],
                              onTap: _migrating
                                  ? () {}
                                  : () => _confirmAndMigrate(list[i]),
                            ),
                          ),
                        ),
                      ),
                    const Divider(height: 1),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class SuwayomiSourceBrowsePage extends StatefulWidget {
  const SuwayomiSourceBrowsePage({super.key, required this.source});
  final SuwayomiSource source;

  @override
  State<SuwayomiSourceBrowsePage> createState() =>
      _SuwayomiSourceBrowsePageState();
}

class _SuwayomiSourceBrowsePageState extends State<SuwayomiSourceBrowsePage> {
  final service = SuwayomiService.instance;
  final _searchController = TextEditingController();
  List<SuwayomiManga> _mangas = [];
  List<SuwayomiFilterItem> _filters = [];
  late bool _filtersExpanded;
  int _requestId = 0;
  bool _hasNext = false;
  int _page = 1;
  String _type = 'POPULAR';
  bool _loading = false;
  String? _error;

  int get _activeFilterCount =>
      _filters.fold<int>(0, (sum, f) => sum + f.modifiedCount);

  List<Map<String, dynamic>> _collectFilterChanges() {
    final changes = <Map<String, dynamic>>[];
    for (final f in _filters) {
      changes.addAll(f.toFilterChanges());
    }
    return changes;
  }

  @override
  void initState() {
    super.initState();
    _filtersExpanded = service.expandSearchFiltersDefault;
    service.addListener(_onServiceChanged);
    _loadFilters();
    _load(reset: true);
  }

  void _onServiceChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    service.removeListener(_onServiceChanged);
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadFilters() async {
    try {
      final list = await service.client.getSourceFilters(widget.source.id);
      if (mounted) setState(() => _filters = list);
    } catch (_) {}
  }

  Future<void> _load({required bool reset}) async {
    final nextPage = reset ? 1 : _page + 1;
    final requestId = ++_requestId;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final filterChanges =
          _type == 'SEARCH' ? _collectFilterChanges() : null;
      final res = await service.client.fetchSourceManga(
        sourceId: widget.source.id,
        type: _type,
        page: nextPage,
        query: _type == 'SEARCH' ? _searchController.text.trim() : null,
        filters: filterChanges,
      );
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _page = nextPage;
        _hasNext = res.$2;
        _mangas = reset ? res.$1 : [..._mangas, ...res.$1];
      });
    } catch (e) {
      if (mounted && requestId == _requestId) {
        setState(() => _error = e.toString());
      }
    }
    if (mounted && requestId == _requestId) setState(() => _loading = false);
  }

  Future<void> _openFilterDrawer() async {
    final needsRefresh = _filters.any(
      (f) => f.typeName == 'SelectFilter' && f.values.length <= 1,
    );
    if (needsRefresh) {
      await _loadFilters();
      if (!mounted) return;
    }
    showSideBar(
      context,
      SuwayomiSourceFilterDrawer(
        sourceName: widget.source.displayName.isNotEmpty
            ? widget.source.displayName
            : widget.source.name,
        filters: _filters,
        onApply: () {
          setState(() => _type = 'SEARCH');
          _load(reset: true);
        },
        onReset: () {
          setState(() {
            if (_searchController.text.trim().isEmpty) {
              _type = 'POPULAR';
            }
          });
          _load(reset: true);
        },
      ),
      width: math.min(
        430.0,
        math.max(0.0, MediaQuery.sizeOf(context).width - 64.0),
      ),
      addTopPadding: true,
    );
  }

  Future<void> _openSettings() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => SuwayomiSourceSettingsPage(source: widget.source),
      ),
    );
    if (changed == true && mounted) {
      await _loadFilters();
      await _load(reset: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final compact = service.compactCardDensity;
    final quickSelectFilters = _filters.where(
      (f) => f.typeName == 'SelectFilter' && f.values.isNotEmpty,
    );
    final sortFilters = _filters.where(
      (f) => f.typeName == 'SortFilter' && f.values.isNotEmpty,
    );
    final allLibraryIds = service.libraryMangas.map((m) => m.id).toSet();
    final visibleMangas = service.browseHideInLibrarySources
        ? _mangas
            .where((m) => !allLibraryIds.contains(m.id) && !m.inLibrary)
            .toList()
        : _mangas;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.source.displayName.isNotEmpty
            ? widget.source.displayName
            : widget.source.name),
        actions: [
          if (_filters.isNotEmpty)
            TextButton.icon(
              icon: const Icon(Icons.filter_list, size: 18),
              label: Text(
                _activeFilterCount > 0
                    ? '分类 / 筛选 ($_activeFilterCount)'
                    : '分类 / 筛选',
              ),
              onPressed: _openFilterDrawer,
            ),
          if (widget.source.id != '0')
            IconButton(
              tooltip: '插件设置与登录',
              icon: const Icon(Icons.tune),
              onPressed: _openSettings,
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: Row(
              children: [
                ChoiceChip(
                  label: const Text('热门'),
                  selected: _type == 'POPULAR',
                  onSelected: (_) {
                    _type = 'POPULAR';
                    _load(reset: true);
                  },
                ),
                if (widget.source.supportsLatest) ...[
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: const Text('最新'),
                    selected: _type == 'LATEST',
                    onSelected: (_) {
                      _type = 'LATEST';
                      _load(reset: true);
                    },
                  ),
                ],
                if (_filters.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('筛选与排序'),
                    selected: _filtersExpanded,
                    onSelected: (value) =>
                        setState(() => _filtersExpanded = value),
                  ),
                ],
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _searchController,
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: '搜索图源…',
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) {
                      _type = (_searchController.text.trim().isEmpty &&
                              _activeFilterCount == 0)
                          ? 'POPULAR'
                          : 'SEARCH';
                      _load(reset: true);
                    },
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () {
                    _type = (_searchController.text.trim().isEmpty &&
                            _activeFilterCount == 0)
                        ? 'POPULAR'
                        : 'SEARCH';
                    _load(reset: true);
                  },
                  child: const Text('搜索'),
                ),
              ],
            ),
          ),
          if (_filtersExpanded && _filters.isNotEmpty)
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: ActionChip(
                      label: const Text('全部筛选'),
                      onPressed: _openFilterDrawer,
                    ),
                  ),
                  for (final filter in sortFilters)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: DropdownButton<SuwayomiSortSelection>(
                        hint: Text(filter.name.isEmpty ? '排序' : filter.name),
                        value: filter.sortState != null &&
                                filter.sortState!.index >= 0 &&
                                filter.sortState!.index < filter.values.length
                            ? filter.sortState
                            : null,
                        items: [
                          for (var i = 0; i < filter.values.length; i++)
                            for (final ascending in [true, false])
                              DropdownMenuItem(
                                value: SuwayomiSortSelection(
                                  index: i,
                                  ascending: ascending,
                                ),
                                child: Text(
                                  '${filter.values[i]} · ${ascending ? "升序" : "降序"}',
                                ),
                              ),
                        ],
                        onChanged: (value) {
                          if (value == null) return;
                          filter.sortState = value;
                          _type = 'SEARCH';
                          _load(reset: true);
                        },
                      ),
                    ),
                  for (final sf in quickSelectFilters)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: sf.isModified
                                ? Theme.of(context).colorScheme.primary
                                : Theme.of(context).colorScheme.outlineVariant,
                          ),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<int>(
                            isDense: true,
                            value:
                                sf.selectState.clamp(0, sf.values.length - 1),
                            items: [
                              for (var i = 0; i < sf.values.length; i++)
                                DropdownMenuItem<int>(
                                  value: i,
                                  child: Text(
                                    '${sf.name}: ${sf.values[i]}',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                            ],
                            onChanged: (v) {
                              if (v == null) return;
                              setState(() {
                                sf.selectState = v;
                                _type = 'SEARCH';
                              });
                              _load(reset: true);
                            },
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final maxAllowed =
                    (constraints.maxWidth / (compact ? 115 : 135))
                        .floor()
                        .clamp(2, 10);
                final effectiveColumns =
                    ((constraints.maxWidth - 32) / (compact ? 149 : 175))
                        .ceil()
                        .clamp(2, maxAllowed);
                return GridView.builder(
                  scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                  addRepaintBoundaries: true,
                  padding: const EdgeInsets.all(16),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: effectiveColumns,
                    childAspectRatio: 0.66,
                    mainAxisSpacing: compact ? 6 : 12,
                    crossAxisSpacing: compact ? 6 : 12,
                  ),
                  itemCount: visibleMangas.length,
                  itemBuilder: (_, i) => _SuwayomiMangaCard(
                    manga: visibleMangas[i],
                    onSecondaryTap: (pos) => _showBrowseMangaContextMenu(
                      context: context,
                      service: service,
                      manga: visibleMangas[i],
                      globalPosition: pos,
                      inLibrary: allLibraryIds.contains(visibleMangas[i].id) ||
                          visibleMangas[i].inLibrary,
                    ),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => SuwayomiMangaDetailPage(
                            initialManga: visibleMangas[i]),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          if (_hasNext)
            Padding(
              padding: const EdgeInsets.all(12),
              child: FilledButton.tonal(
                onPressed: _loading ? null : () => _load(reset: false),
                child: const Text('加载更多'),
              ),
            ),
        ],
      ),
    );
  }
}

class SuwayomiMangaDetailPage extends StatefulWidget {
  const SuwayomiMangaDetailPage({super.key, required this.initialManga});
  final SuwayomiManga initialManga;

  @override
  State<SuwayomiMangaDetailPage> createState() =>
      _SuwayomiMangaDetailPageState();
}

class _SuwayomiMangaDetailPageState extends State<SuwayomiMangaDetailPage> {
  final service = SuwayomiService.instance;
  late SuwayomiManga _manga = widget.initialManga;
  List<SuwayomiChapter> _chapters = [];
  bool _loading = false;
  String? _error;
  int _lastDownloadVersion = 0;
  bool _chapterSortDesc = true;
  String _chapterSortBy = 'source'; // source | number | date
  String _chapterFilter = 'all'; // all | unread | downloaded | bookmarked
  String _chapterScanlator = 'ALL';
  bool _chapterSelectMode = false;
  final Set<int> _selectedChapterIds = {};

  @override
  void initState() {
    super.initState();
    _lastDownloadVersion = service.downloadVersion;
    service.addListener(_onServiceChanged);
    _initialLoad();
  }

  @override
  void dispose() {
    service.removeListener(_onServiceChanged);
    super.dispose();
  }

  void _onServiceChanged() {
    if (!mounted) return;
    if (_lastDownloadVersion != service.downloadVersion) {
      _lastDownloadVersion = service.downloadVersion;
      _load(refresh: false);
      return;
    }
    setState(() {});
  }

  Future<void> _enqueueChapters(List<SuwayomiChapter> targets) async {
    if (targets.isEmpty) return;
    try {
      await service.enqueueDownloads(targets.map((e) => e.id).toList());
      if (!mounted) return;
      _showEnqueuedSnack(
        context,
        targets.length == 1
            ? '已加入下载队列：${targets.first.name}'
            : '已将 ${targets.length} 话加入下载队列',
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('加入下载队列失败：$e')),
      );
    }
  }

  Widget _buildChapterDownloadAction(SuwayomiChapter ch) {
    final item = service.downloadItemForChapter(ch.id);
    if (item != null) {
      final state = item.state.toUpperCase();
      if (state == 'ERROR') {
        return IconButton(
          tooltip: '下载失败，点击重试\n${item.errorMessage ?? ''}',
          icon: Icon(Icons.error_outline,
              color: Theme.of(context).colorScheme.error),
          onPressed: () => _enqueueChapters([ch]),
        );
      }
      final pct = (item.progress.clamp(0.0, 1.0) * 100).round();
      return IconButton(
        tooltip: state == 'DOWNLOADING'
            ? '下载中 $pct%，点击取消'
            : '排队中，点击取消',
        icon: SizedBox(
          width: 22,
          height: 22,
          child: Stack(
            alignment: Alignment.center,
            children: [
              CircularProgressIndicator(
                strokeWidth: 2.2,
                value: state == 'DOWNLOADING' && item.progress > 0
                    ? item.progress.clamp(0.0, 1.0)
                    : null,
              ),
              const Icon(Icons.close, size: 12),
            ],
          ),
        ),
        onPressed: () async {
          try {
            await service.dequeueDownload(ch.id);
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('已取消下载：${ch.name}')),
            );
          } catch (e) {
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('取消下载失败：$e')),
            );
          }
        },
      );
    }
    if (ch.isDownloaded) {
      return IconButton(
        tooltip: '已下载，点击删除',
        icon: Icon(
          Icons.download_done,
          color: Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF81C784)
              : const Color(0xFF1B5E20),
        ),
        onPressed: () => _confirmAndDeleteDownloadedChapter(ch),
      );
    }
    return IconButton(
      tooltip: '下载此话',
      icon: const Icon(Icons.download),
      onPressed: () => _enqueueChapters([ch]),
    );
  }

  Future<void> _initialLoad() async {
    await _load(refresh: false);
    if (!mounted) return;
    if (_chapters.isEmpty ||
        _manga.status == 'UNKNOWN' ||
        (_manga.description ?? '').isEmpty) {
      await _load(refresh: true);
    }
  }

  Future<void> _load({required bool refresh}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await service.client
          .getMangaDetail(_manga.id, refreshFromSource: refresh);
      if (!mounted) return;
      setState(() {
        _manga = res.$1;
        _chapters = res.$2;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _openInNativeReader(SuwayomiChapter chapter) async {
    try {
      var latestManga = _manga;
      final resolution = await resolveHistoryChapterTarget(
        targetChapterId: chapter.id,
        initialChapters: _chapters,
        refreshChapters: () async {
          final refreshed = await service.client
              .getMangaDetail(_manga.id, refreshFromSource: true);
          latestManga = refreshed.$1;
          return refreshed.$2;
        },
      );
      if (!mounted) return;
      if (resolution.refreshed) {
        setState(() {
          _manga = latestManga;
          _chapters = resolution.chapters;
        });
      }
      if (!resolution.found) {
        _showSafeSnack(context, '该历史章节已不存在');
        return;
      }
      final data = SuwayomiReadingData(
        manga: latestManga,
        chapters: resolution.chapters,
      );
      App.globalTo(
        () => ComicReadingPage(
          data,
          resolution.initialPage!,
          resolution.ep!,
        ),
      );
    } catch (e) {
      if (mounted) {
        _showSafeSnack(context, '打开章节失败：$e');
      }
    }
  }

  Future<void> _editNote() async {
    final ctrl = TextEditingController(text: _manga.note);
    String? saved;
    try {
      saved = await showBlurredDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('漫画笔记'),
          content: TextField(
            controller: ctrl,
            maxLines: 5,
            decoration: const InputDecoration(border: OutlineInputBorder()),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, ctrl.text),
                child: const Text('保存')),
          ],
        ),
      );
    } finally {
      ctrl.dispose();
    }
    if (saved != null) {
      try {
        await service.client.saveMangaNote(_manga.id, saved);
        if (mounted) setState(() => _manga = _manga.copyWith(note: saved));
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('保存笔记失败：$e')),
          );
        }
      }
    }
  }

  Future<void> _editCategories() async {
    try {
      if (service.categories.isEmpty) {
        await service.refreshLibrary();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('刷新分类失败：$e')),
        );
      }
      return;
    }
    if (!mounted) return;
    final visibleCats = service.showHiddenLocked
        ? service.categories
        : service.categories.where((c) => !c.isHidden).toList();
    final selected = Set<int>.from(_manga.categoryIds);
    final saved = await showBlurredDialog<List<int>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('设置书架分类'),
          content: SizedBox(
            width: math.min(340.0, MediaQuery.sizeOf(ctx).width - 64.0),
            child: visibleCats.isEmpty
                ? const Text('暂无可见分类，请先在书架页点击「管理分类」创建。')
                : ListView(
                    shrinkWrap: true,
                    children: [
                      for (final cat in visibleCats)
                        CheckboxListTile(
                          dense: true,
                          title: Text(cat.name),
                          value: selected.contains(cat.id),
                          onChanged: (v) => setDialogState(() {
                            if (v == true) {
                              selected.add(cat.id);
                            } else {
                              selected.remove(cat.id);
                            }
                          }),
                        ),
                    ],
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, selected.toList()),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (saved != null) {
      try {
        await service.client.updateMangaCategories(_manga.id, saved);
        await service.refreshLibrary();
        if (mounted) {
          setState(() => _manga = _manga.copyWith(categoryIds: saved));
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('保存分类失败：$e')),
          );
        }
      }
    }
  }

  SuwayomiChapter? _nextChapterToRead(List<SuwayomiChapter> asc) {
    if (asc.isEmpty) return null;
    for (final ch in asc) {
      if (!ch.isRead) return ch;
    }
    return asc.last;
  }

  Future<void> _markChaptersRead(List<SuwayomiChapter> targets, bool read) async {
    final toUpdate = targets.where((c) => c.isRead != read).toList();
    final ids = toUpdate.map((c) => c.id).toList();
    if (ids.isEmpty) return;
    try {
      final updatedList =
          await service.client.updateChapters(chapterIds: ids, isRead: read);
      if (read) {
        unawaited(service.handleChaptersMarkedRead(toUpdate, manual: true));
      }
      if (mounted) {
        final byId = {for (final u in updatedList) u.id: u};
        setState(() {
          _chapters = _chapters.map((e) => byId[e.id] ?? e).toList();
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('更新章节状态失败：$e')),
        );
      }
    }
  }

  Future<void> _confirmAndDeleteDownloadedChapter(SuwayomiChapter ch) async {
    final ok = await showBlurredDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除已下载章节'),
        content: Text('确定删除「${ch.name}」的本地下载文件？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await service.deleteDownloadedChapters([ch.id]);
      if (!mounted) return;
      setState(() {
        _chapters = _chapters
            .map((e) => e.id == ch.id ? e.copyWith(isDownloaded: false) : e)
            .toList();
      });
      _showSafeSnack(context, '已删除：${ch.name}');
    } catch (e) {
      if (!mounted) return;
      _showSafeSnack(context, '删除失败：$e');
    }
  }

  Future<void> _toggleChapterBookmark(SuwayomiChapter ch) async {
    try {
      final updated = await service.client.updateChapter(
        chapterId: ch.id,
        isBookmarked: !ch.isBookmarked,
      );
      if (mounted) {
        setState(() {
          _chapters =
              _chapters.map((e) => e.id == updated.id ? updated : e).toList();
        });
      }
    } catch (e) {
      if (mounted) {
        _showSafeSnack(context, '更新书签失败：$e');
      }
    }
  }

  Future<void> _showChapterContextMenu(
    SuwayomiChapter ch,
    List<SuwayomiChapter> asc,
    Offset globalPosition,
  ) async {
    final idx = asc.indexWhere((e) => e.id == ch.id);
    final action = await showSuwayomiContextMenu<String>(
      context: context,
      globalPosition: globalPosition,
      items: [
        const SuwayomiMenuItem(
          value: 'read',
          label: '阅读此话',
          icon: Icons.menu_book_rounded,
        ),
        SuwayomiMenuItem(
          value: 'toggle_read',
          label: ch.isRead ? '标记未读' : '标记已读',
          icon: ch.isRead
              ? Icons.radio_button_unchecked_rounded
              : Icons.check_circle_outline_rounded,
        ),
        SuwayomiMenuItem(
          value: 'prev_all_read',
          label: '标记之前全部已读',
          icon: Icons.done_all_rounded,
          enabled: idx > 0,
        ),
        SuwayomiMenuItem(
          value: 'toggle_download',
          label: ch.isDownloaded ? '删除本地下载' : '下载此话',
          icon: ch.isDownloaded
              ? Icons.delete_outline_rounded
              : Icons.download_rounded,
          destructive: ch.isDownloaded,
        ),
        SuwayomiMenuItem(
          value: 'toggle_bookmark',
          label: ch.isBookmarked ? '取消书签' : '添加书签',
          icon: ch.isBookmarked
              ? Icons.bookmark_remove_outlined
              : Icons.bookmark_add_outlined,
        ),
        const SuwayomiMenuItem(
          value: 'copy_name',
          label: '复制章节名',
          icon: Icons.copy_rounded,
          dividerBefore: true,
        ),
      ],
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'read':
        await _openInNativeReader(ch);
      case 'toggle_read':
        await _markChaptersRead([ch], !ch.isRead);
      case 'prev_all_read':
        if (idx > 0) {
          await _markChaptersRead(asc.sublist(0, idx), true);
        }
      case 'toggle_download':
        if (ch.isDownloaded) {
          await _confirmAndDeleteDownloadedChapter(ch);
        } else {
          await _enqueueChapters([ch]);
        }
      case 'toggle_bookmark':
        await _toggleChapterBookmark(ch);
      case 'copy_name':
        await Clipboard.setData(ClipboardData(text: ch.name));
        if (mounted) {
          _showSafeSnack(context, '已复制章节名：${ch.name}');
        }
    }
  }

  Future<void> _openMigrate() async {
    final migrated = await Navigator.of(context).push<SuwayomiManga>(
      MaterialPageRoute(
        builder: (_) => SuwayomiMigrateMangaPage(sourceManga: _manga),
      ),
    );
    if (migrated != null && mounted) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => SuwayomiMangaDetailPage(initialManga: migrated),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).scaffoldBackgroundColor;
    final cover = _manga.thumbnailUrl;
    final coverHeaders =
        cover != null && cover.isNotEmpty ? _sameOriginHeaders(service, cover) : const <String, String>{};
    final panorama = service.panoramaCover && cover != null && cover.isNotEmpty;
    final asc = List<SuwayomiChapter>.from(_chapters)
      ..sort((a, b) => switch (_chapterSortBy) {
            'number' => a.chapterNumber.compareTo(b.chapterNumber),
            'date' => a.uploadDateMs.compareTo(b.uploadDateMs),
            _ => a.sourceOrder.compareTo(b.sourceOrder),
          });
    final scanlators = <String>{
      for (final ch in _chapters)
        (ch.scanlator?.trim().isNotEmpty == true)
            ? ch.scanlator!.trim()
            : '未标注',
    }.toList()
      ..sort();
    final numCounts = <int, int>{};
    for (final ch in _chapters) {
      if (ch.chapterNumber >= 0) {
        final k = (ch.chapterNumber * 1000).round();
        numCounts[k] = (numCounts[k] ?? 0) + 1;
      }
    }
    bool isDupChapter(SuwayomiChapter ch) =>
        ch.chapterNumber >= 0 &&
        (numCounts[(ch.chapterNumber * 1000).round()] ?? 0) > 1;
    final hasAnyDup =
        _manga.hasDuplicateChapters || _chapters.any(isDupChapter);
    final dupCount = _chapters.where(isDupChapter).length;
    final effectiveScanlator =
        _chapterScanlator == 'ALL' || scanlators.contains(_chapterScanlator)
            ? _chapterScanlator
            : 'ALL';
    final unreadCount = _chapters.where((c) => !c.isRead).length;
    final downloadedCount = _chapters.where((c) => c.isDownloaded).length;
    final resumeCh = _nextChapterToRead(
      List<SuwayomiChapter>.from(_chapters)
        ..sort((a, b) => a.sourceOrder.compareTo(b.sourceOrder)),
    );
    final ordered = _chapterSortDesc ? asc.reversed.toList() : asc;
    final sorted = ordered.where((ch) {
      final stateOk = switch (_chapterFilter) {
        'unread' => !ch.isRead,
        'downloaded' => ch.isDownloaded,
        'bookmarked' => ch.isBookmarked,
        'dup' => isDupChapter(ch),
        _ => true,
      };
      final chScanlator = (ch.scanlator?.trim().isNotEmpty == true)
          ? ch.scanlator!.trim()
          : '未标注';
      final scanlatorOk =
          effectiveScanlator == 'ALL' || chScanlator == effectiveScanlator;
      return stateOk && scanlatorOk;
    }).toList();

    return Scaffold(
      appBar: _chapterSelectMode
          ? AppBar(
              backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
              leading: IconButton(
                tooltip: '退出选择',
                icon: const Icon(Icons.close),
                onPressed: () => setState(() {
                  _chapterSelectMode = false;
                  _selectedChapterIds.clear();
                }),
              ),
              title: Text('${_selectedChapterIds.length}'),
              actions: [
                IconButton(
                  tooltip: '全选',
                  icon: const Icon(Icons.select_all),
                  onPressed: () => setState(() {
                    _selectedChapterIds
                      ..clear()
                      ..addAll(sorted.map((c) => c.id));
                  }),
                ),
                IconButton(
                  tooltip: '反选',
                  icon: const Icon(Icons.flip_to_back),
                  onPressed: () => setState(() {
                    final all = sorted.map((c) => c.id).toSet();
                    final next = all.difference(_selectedChapterIds);
                    _selectedChapterIds
                      ..clear()
                      ..addAll(next);
                  }),
                ),
                IconButton(
                  tooltip: '标记已读',
                  icon: const Icon(Icons.done_all),
                  onPressed: _selectedChapterIds.isEmpty
                      ? null
                      : () async {
                          final list = _chapters
                              .where((c) => _selectedChapterIds.contains(c.id))
                              .toList();
                          await _markChaptersRead(list, true);
                          if (mounted) {
                            setState(() {
                              _selectedChapterIds.clear();
                              _chapterSelectMode = false;
                            });
                          }
                        },
                ),
                IconButton(
                  tooltip: '标记未读',
                  icon: const Icon(Icons.remove_done),
                  onPressed: _selectedChapterIds.isEmpty
                      ? null
                      : () async {
                          final list = _chapters
                              .where((c) => _selectedChapterIds.contains(c.id))
                              .toList();
                          await _markChaptersRead(list, false);
                          if (mounted) {
                            setState(() {
                              _selectedChapterIds.clear();
                              _chapterSelectMode = false;
                            });
                          }
                        },
                ),
                IconButton(
                  tooltip: '下载选中章节',
                  icon: const Icon(Icons.download_outlined),
                  onPressed: _selectedChapterIds.isEmpty
                      ? null
                      : () async {
                          final list = _chapters
                              .where((c) =>
                                  _selectedChapterIds.contains(c.id) &&
                                  !c.isDownloaded)
                              .toList();
                          if (list.isNotEmpty) await _enqueueChapters(list);
                          if (mounted) {
                            setState(() {
                              _selectedChapterIds.clear();
                              _chapterSelectMode = false;
                            });
                          }
                        },
                ),
                IconButton(
                  tooltip: '删除选中下载',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: _selectedChapterIds.isEmpty
                      ? null
                      : () async {
                          final ids = _chapters
                              .where((c) =>
                                  _selectedChapterIds.contains(c.id) &&
                                  c.isDownloaded)
                              .map((c) => c.id)
                              .toList();
                          if (ids.isEmpty) return;
                          final messenger = ScaffoldMessenger.of(context);
                          try {
                            await service.deleteDownloadedChapters(ids);
                            await _load(refresh: false);
                            if (mounted) {
                              setState(() {
                                _selectedChapterIds.clear();
                                _chapterSelectMode = false;
                              });
                            }
                          } catch (e) {
                            if (mounted) {
                              messenger.showSnackBar(
                                SnackBar(content: Text('删除下载失败：$e')),
                              );
                            }
                          }
                        },
                ),
              ],
            )
          : AppBar(
              title: Text(_manga.title),
              actions: [
                IconButton(
                  tooltip: '复制标题',
                  icon: const Icon(Icons.copy_outlined),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: _manga.title));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已复制标题')),
                    );
                  },
                ),
                IconButton(
                  tooltip: '章节多选',
                  icon: const Icon(Icons.checklist),
                  onPressed: _chapters.isEmpty
                      ? null
                      : () => setState(() => _chapterSelectMode = true),
                ),
                IconButton(
                  tooltip: '全局搜索相似作品',
                  icon: const Icon(Icons.travel_explore),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) =>
                          SuwayomiGlobalSearchPage(initialQuery: _manga.title),
                    ),
                  ),
                ),
                if (_manga.realUrl != null && _manga.realUrl!.startsWith('http'))
                  IconButton(
                    tooltip: '在浏览器打开原网页',
                    icon: const Icon(Icons.open_in_browser),
                    onPressed: () async {
                      final uri = Uri.tryParse(_manga.realUrl!);
                      if (uri != null) {
                        await launchUrl(uri,
                            mode: LaunchMode.externalApplication);
                      }
                    },
                  ),
                IconButton(
                  tooltip: '从图源刷新',
                  icon: const Icon(Icons.refresh),
                  onPressed: () => _load(refresh: true),
                ),
              ],
            ),
      body: ListView(
        children: [
          Stack(
            children: [
              if (panorama)
                Positioned.fill(
                  child: ClipRect(
                    child: DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: const [0.0, 0.35, 0.72, 1.0],
                          colors: [
                            bg.withValues(
                              alpha: Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? 0.42
                                  : 0.46,
                            ),
                            bg.withValues(
                              alpha: Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? 0.62
                                  : 0.68,
                            ),
                            bg.withValues(alpha: 0.90),
                            bg,
                          ],
                        ),
                      ),
                      child: RepaintBoundary(
                        child: ImageFiltered(
                          imageFilter: ImageFilter.blur(
                            sigmaX: 26,
                            sigmaY: 26,
                            tileMode: TileMode.clamp,
                          ),
                          child: Image.network(
                            cover,
                            key: ValueKey(cover),
                            cacheWidth: 160,
                            gaplessPlayback: true,
                            filterQuality: FilterQuality.medium,
                            fit: BoxFit.cover,
                            headers: coverHeaders,
                            errorBuilder: (_, __, ___) => const SizedBox(),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1120),
                  child: LayoutBuilder(
                    builder: (headerCtx, headerConstraints) {
                      final maxW = headerConstraints.maxWidth;
                      final isStacked = maxW < 400;
                      final isCompactHeader = maxW < 540;
                      final coverWidth = isStacked
                          ? 80.0
                          : (isCompactHeader
                              ? 96.0
                              : (panorama ? 142.0 : 104.0));
                      final coverHeight = isStacked
                          ? 118.0
                          : (isCompactHeader
                              ? 140.0
                              : (panorama ? 208.0 : 152.0));
                      final headerPadding = isCompactHeader
                          ? const EdgeInsets.all(16)
                          : (panorama
                              ? const EdgeInsets.fromLTRB(24, 34, 24, 24)
                              : const EdgeInsets.fromLTRB(20, 20, 20, 18));
                      final coverWidget = Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(
                                alpha: panorama ? 0.48 : 0.22,
                              ),
                              blurRadius: panorama ? 24 : 12,
                              offset: const Offset(0, 8),
                            ),
                          ],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Container(
                            width: coverWidth,
                            height: coverHeight,
                            decoration: BoxDecoration(
                              color: _cardSurface(headerCtx),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: Colors.white.withValues(
                                  alpha: Theme.of(headerCtx).brightness ==
                                          Brightness.dark
                                      ? 0.14
                                      : 0.55,
                                ),
                                width: 0.9,
                              ),
                            ),
                            child: cover != null && cover.isNotEmpty
                                ? ClipRRect(
                                    borderRadius: BorderRadius.circular(11),
                                    child: Image.network(
                                      cover,
                                      key: ValueKey(cover),
                                      cacheWidth: (coverWidth * MediaQuery.devicePixelRatioOf(context))
                                          .round()
                                          .clamp(120, 720),
                                      gaplessPlayback: true,
                                      filterQuality: FilterQuality.medium,
                                      fit: BoxFit.cover,
                                      headers: coverHeaders,
                                      errorBuilder: (_, __, ___) => const Icon(
                                          Icons.menu_book_outlined,
                                          size: 44),
                                    ),
                                  )
                                : const Icon(Icons.menu_book_outlined,
                                    size: 44),
                          ),
                        ),
                      );
                      final metaColumn = Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _manga.title,
                            style: Theme.of(headerCtx)
                                .textTheme
                                .headlineSmall
                                ?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.2,
                                ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (_manga.author != null &&
                                  _manga.author!.isNotEmpty)
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.person_outline_rounded,
                                      size: 14,
                                      color: Theme.of(headerCtx)
                                          .colorScheme
                                          .onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 3),
                                    Text(
                                      _manga.author!,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                        color: Theme.of(headerCtx)
                                            .colorScheme
                                            .onSurface
                                            .withValues(alpha: 0.88),
                                      ),
                                    ),
                                  ],
                                ),
                              if (_manga.sourceName.isNotEmpty)
                                _metaPill(
                                  headerCtx,
                                  _manga.sourceName,
                                  fontSize: 11,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 3),
                                ),
                              _metaPill(
                                headerCtx,
                                _localizeMangaStatus(_manga.status),
                                color: Theme.of(headerCtx).colorScheme.primary,
                                background: Theme.of(headerCtx)
                                    .colorScheme
                                    .primary
                                    .withValues(alpha: 0.14),
                                fontSize: 11,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                              ),
                            ],
                          ),
                          if (_chapters.isNotEmpty)
                            Builder(builder: (_) {
                              final est = estimateMangaUpdate(_chapters);
                              return Padding(
                                padding: const EdgeInsets.only(top: 7),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: Theme.of(headerCtx)
                                        .colorScheme
                                        .primary
                                        .withValues(alpha: 0.10),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: Theme.of(headerCtx)
                                          .colorScheme
                                          .primary
                                          .withValues(alpha: 0.22),
                                      width: 0.6,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.calendar_today_outlined,
                                        size: 12,
                                        color: Theme.of(headerCtx)
                                            .colorScheme
                                            .primary,
                                      ),
                                      const SizedBox(width: 5),
                                      Text(
                                        est.label,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w500,
                                          color: Theme.of(headerCtx)
                                              .colorScheme
                                              .primary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            }),
                          const SizedBox(height: 14),
                          Builder(builder: (btnCtx) {
                            final cs = Theme.of(btnCtx).colorScheme;
                            final isDark =
                                Theme.of(btnCtx).brightness == Brightness.dark;
                            final tonalStyle = OutlinedButton.styleFrom(
                              backgroundColor: isDark
                                  ? Colors.white.withValues(alpha: 0.07)
                                  : Colors.white.withValues(alpha: 0.72),
                              foregroundColor: cs.onSurface,
                              side: BorderSide(
                                color: _subtleBorder(btnCtx, alpha: 1.25),
                                width: 0.85,
                              ),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 13, vertical: 8),
                              visualDensity: VisualDensity.compact,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            );
                            final inLibStyle = OutlinedButton.styleFrom(
                              backgroundColor:
                                  cs.primary.withValues(alpha: 0.14),
                              foregroundColor: cs.primary,
                              side: BorderSide(
                                color: cs.primary.withValues(alpha: 0.4),
                                width: 0.9,
                              ),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 13, vertical: 8),
                              visualDensity: VisualDensity.compact,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            );
                            return Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                if (resumeCh != null)
                                  FilledButton.icon(
                                    style: FilledButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 16, vertical: 8),
                                      visualDensity: VisualDensity.compact,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                    ),
                                    icon: const Icon(Icons.play_arrow_rounded,
                                        size: 19),
                                    label: Text(
                                      resumeCh.lastPageRead > 0 &&
                                              !resumeCh.isRead
                                          ? '继续阅读'
                                          : '开始阅读',
                                    ),
                                    onPressed: () =>
                                        _openInNativeReader(resumeCh),
                                  ),
                                OutlinedButton.icon(
                                  style: _manga.inLibrary
                                      ? inLibStyle
                                      : tonalStyle,
                                  icon: Icon(
                                    _manga.inLibrary
                                        ? Icons.favorite_rounded
                                        : Icons.favorite_border_rounded,
                                    size: 17,
                                  ),
                                  label: Text(
                                      _manga.inLibrary ? '已在书架' : '加入书架'),
                                  onPressed: () async {
                                    final adding = !_manga.inLibrary;
                                    final messenger =
                                        ScaffoldMessenger.of(context);
                                    final navigator = Navigator.of(context);
                                    try {
                                      final updated = await service.client
                                          .setMangaInLibrary(_manga.id, adding);
                                      if (adding) {
                                        await service
                                            .applyPostAddToLibraryAutomation(
                                                _manga.id);
                                      }
                                      await service.refreshLibrary();
                                      if (!mounted) return;
                                      setState(() => _manga = updated);
                                      if (adding &&
                                          service.trackAutoOpenOnAdd &&
                                          service.status.connected) {
                                        navigator.push(
                                          MaterialPageRoute(
                                            builder: (_) =>
                                                SuwayomiMangaTrackPage(
                                              mangaId: _manga.id,
                                              mangaTitle: _manga.title,
                                            ),
                                          ),
                                        );
                                      }
                                    } catch (e) {
                                      if (!mounted) return;
                                      messenger.showSnackBar(
                                        SnackBar(
                                          content: Text(adding
                                              ? '加入书架失败：$e'
                                              : '移出书架失败：$e'),
                                        ),
                                      );
                                    }
                                  },
                                ),
                                OutlinedButton.icon(
                                  style: tonalStyle,
                                  icon: const Icon(Icons.label_outline,
                                      size: 16),
                                  label: const Text('分类'),
                                  onPressed: _editCategories,
                                ),
                                OutlinedButton.icon(
                                  style: tonalStyle,
                                  icon: const Icon(Icons.edit_note_rounded,
                                      size: 17),
                                  label: const Text('笔记'),
                                  onPressed: _editNote,
                                ),
                                OutlinedButton.icon(
                                  style: tonalStyle,
                                  icon: const Icon(
                                      Icons.track_changes_outlined,
                                      size: 16),
                                  label: const Text('追踪'),
                                  onPressed: () => Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => SuwayomiMangaTrackPage(
                                        mangaId: _manga.id,
                                        mangaTitle: _manga.title,
                                      ),
                                    ),
                                  ),
                                ),
                                OutlinedButton.icon(
                                  style: tonalStyle,
                                  icon: const Icon(Icons.swap_horiz_rounded,
                                      size: 17),
                                  label: const Text('迁移'),
                                  onPressed: _openMigrate,
                                ),
                                if (service.browseShowRecommendations)
                                  OutlinedButton.icon(
                                    style: tonalStyle,
                                    icon: const Icon(
                                        Icons.auto_awesome_outlined,
                                        size: 16),
                                    label: const Text('相关推荐'),
                                    onPressed: () => Navigator.of(context).push(
                                      MaterialPageRoute(
                                        builder: (_) =>
                                            SuwayomiRecommendationsPage(
                                          sourceManga: _manga,
                                          onOpenManga: (m) =>
                                              Navigator.of(context).push(
                                            MaterialPageRoute(
                                              builder: (_) =>
                                                  SuwayomiMangaDetailPage(
                                                      initialManga: m),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                if (_manga.realUrl != null &&
                                    _manga.realUrl!.startsWith('http'))
                                  OutlinedButton.icon(
                                    style: tonalStyle,
                                    icon: const Icon(Icons.public_rounded,
                                        size: 16),
                                    label: const Text('网页'),
                                    onPressed: () async {
                                      final uri = Uri.tryParse(_manga.realUrl!);
                                      if (uri != null) {
                                        await launchUrl(uri,
                                            mode:
                                                LaunchMode.externalApplication);
                                      }
                                    },
                                  ),
                              ],
                            );
                          }),
                        ],
                      );
                      return Padding(
                        padding: headerPadding,
                        child: isStacked
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  coverWidget,
                                  const SizedBox(height: 12),
                                  metaColumn,
                                ],
                              )
                            : Row(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  coverWidget,
                                  SizedBox(
                                      width: isCompactHeader
                                          ? 12
                                          : (panorama ? 22 : 16)),
                                  Expanded(child: metaColumn),
                                ],
                              ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          if (_manga.description != null && _manga.description!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
              child: Text(
                _manga.description!,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.55,
                  color: Theme.of(context)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.88),
                ),
              ),
            ),
          if (_manga.genres.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final g in _manga.genres)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 9, vertical: 4),
                      decoration: BoxDecoration(
                        color: Theme.of(context).brightness == Brightness.dark
                            ? Colors.white.withValues(alpha: 0.06)
                            : Theme.of(context)
                                .colorScheme
                                .surfaceContainerHighest
                                .withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: _subtleBorder(context),
                          width: 0.7,
                        ),
                      ),
                      child: Text(
                        g,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (_manga.note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Container(
                decoration: BoxDecoration(
                  color: _cardSurface(context),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: _subtleBorder(context), width: 0.8),
                ),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  leading: Icon(Icons.edit_note_rounded,
                      color: Theme.of(context).colorScheme.primary),
                  title: const Text(
                    '笔记',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    _manga.note,
                    style: const TextStyle(fontSize: 12.5, height: 1.4),
                  ),
                  onTap: _editNote,
                ),
              ),
            ),
          Divider(height: 1, color: _subtleBorder(context, alpha: 0.75)),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                Text('${sorted.length}/${_chapters.length} 话',
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(width: 8),
                Text(
                  '未读 $unreadCount · 已下载 $downloadedCount',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: _chapterSortDesc ? '切换为正序' : '切换为倒序',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    _chapterSortDesc
                        ? Icons.arrow_downward
                        : Icons.arrow_upward,
                    size: 18,
                  ),
                  onPressed: () =>
                      setState(() => _chapterSortDesc = !_chapterSortDesc),
                ),
                PopupMenuButton<String>(
                  tooltip: '排序字段',
                  initialValue: _chapterSortBy,
                  icon: const Icon(Icons.sort, size: 18),
                  onSelected: (v) => setState(() => _chapterSortBy = v),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'source', child: Text('按图源顺序')),
                    PopupMenuItem(value: 'number', child: Text('按章节编号')),
                    PopupMenuItem(value: 'date', child: Text('按上传时间')),
                  ],
                ),
                const Spacer(),
                if (_chapters.isNotEmpty)
                  Builder(builder: (_) {
                    final undownloaded =
                        _chapters.where((c) => !c.isDownloaded).toList();
                    final unreadUndownloaded = _chapters
                        .where((c) => !c.isRead && !c.isDownloaded)
                        .toList()
                      ..sort((a, b) => a.sourceOrder.compareTo(b.sourceOrder));
                    if (undownloaded.isEmpty) {
                      return TextButton.icon(
                        icon: const Icon(Icons.download_done, size: 16),
                        label: const Text('已全部下载'),
                        onPressed: null,
                      );
                    }
                    return PopupMenuButton<String>(
                      tooltip: '批量下载章节',
                      onSelected: (mode) {
                        final list = switch (mode) {
                          'unread5' =>
                            unreadUndownloaded.take(5).toList(),
                          'unread10' =>
                            unreadUndownloaded.take(10).toList(),
                          'unreadAll' => unreadUndownloaded,
                          _ => undownloaded,
                        };
                        if (list.isEmpty) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('没有符合条件的未下载章节')),
                          );
                          return;
                        }
                        _enqueueChapters(list);
                      },
                      itemBuilder: (_) => [
                        if (unreadUndownloaded.isNotEmpty)
                          PopupMenuItem(
                            value: 'unread5',
                            child: Text(
                                '下载未读前 5 话 (${unreadUndownloaded.length < 5 ? unreadUndownloaded.length : 5})'),
                          ),
                        if (unreadUndownloaded.isNotEmpty)
                          PopupMenuItem(
                            value: 'unread10',
                            child: Text(
                                '下载未读前 10 话 (${unreadUndownloaded.length < 10 ? unreadUndownloaded.length : 10})'),
                          ),
                        if (unreadUndownloaded.isNotEmpty)
                          PopupMenuItem(
                            value: 'unreadAll',
                            child: Text(
                                '下载全部未读 (${unreadUndownloaded.length})'),
                          ),
                        PopupMenuItem(
                          value: 'all',
                          child: Text('下载全部未下载 (${undownloaded.length})'),
                        ),
                      ],
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color:
                              Theme.of(context).colorScheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 7),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.download,
                                size: 16,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSecondaryContainer,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                '批量下载 (${undownloaded.length})',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSecondaryContainer,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                Icons.arrow_drop_down,
                                size: 18,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSecondaryContainer,
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
                if (_chapters.isEmpty && !_loading)
                  TextButton.icon(
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('从图源拉取章节'),
                    onPressed: () => _load(refresh: true),
                  ),
              ],
            ),
          ),
          if (_chapters.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 2, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: LinearProgressIndicator(
                        minHeight: 5,
                        backgroundColor:
                            Theme.of(context).brightness == Brightness.dark
                                ? Colors.white.withValues(alpha: 0.08)
                                : Theme.of(context)
                                    .colorScheme
                                    .surfaceContainerHighest,
                        value: ((_chapters.length - unreadCount) /
                                _chapters.length)
                            .clamp(0.0, 1.0),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  _metaPill(
                    context,
                    '已读 ${((_chapters.length - unreadCount) / _chapters.length * 100).round()}%',
                    color: Theme.of(context).colorScheme.primary,
                    background: Theme.of(context)
                        .colorScheme
                        .primary
                        .withValues(alpha: 0.12),
                    radius: 99,
                  ),
                ],
              ),
            ),
          if (hasAnyDup)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Theme.of(context)
                      .colorScheme
                      .tertiaryContainer
                      .withValues(
                          alpha: Theme.of(context).brightness == Brightness.dark
                              ? 0.35
                              : 0.55),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: Theme.of(context)
                        .colorScheme
                        .tertiary
                        .withValues(alpha: 0.25),
                    width: 0.8,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(Icons.warning_amber_rounded,
                        size: 16,
                        color:
                            Theme.of(context).colorScheme.onTertiaryContainer),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        scanlators.length > 1
                            ? '检测到 $dupCount 条重复章节，可点击「仅重复」或按汉化组筛选查看。'
                            : '检测到 $dupCount 条重复章节（当前图源未标注多个汉化组），可点击「仅重复」对比处理。',
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context)
                              .colorScheme
                              .onTertiaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (_chapters.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final entry in [
                      ('all', '全部'),
                      ('unread', '未读'),
                      ('downloaded', '已下载'),
                      ('bookmarked', '已书签'),
                      if (hasAnyDup) ('dup', '仅重复 ($dupCount)'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(entry.$2,
                              style: const TextStyle(fontSize: 12)),
                          selected: _chapterFilter == entry.$1,
                          onSelected: (_) =>
                              setState(() => _chapterFilter = entry.$1),
                        ),
                      ),
                    if (scanlators.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      PopupMenuButton<String>(
                        tooltip: '按汉化组筛选',
                        initialValue: effectiveScanlator,
                        onSelected: (v) =>
                            setState(() => _chapterScanlator = v),
                        itemBuilder: (_) => [
                          const PopupMenuItem(
                            value: 'ALL',
                            child: Text('全部汉化组'),
                          ),
                          for (final sc in scanlators)
                            PopupMenuItem(
                              value: sc,
                              child: Text(sc),
                            ),
                        ],
                        child: Chip(
                          visualDensity: VisualDensity.compact,
                          avatar: const Icon(Icons.groups_outlined, size: 15),
                          label: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                effectiveScanlator == 'ALL'
                                    ? '汉化组：全部 (${scanlators.length})'
                                    : '汉化组：$effectiveScanlator',
                                style: const TextStyle(fontSize: 12),
                              ),
                              const SizedBox(width: 2),
                              const Icon(Icons.arrow_drop_down, size: 16),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          for (final ch in sorted)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onSecondaryTapUp: _chapterSelectMode
                    ? null
                    : (d) => _showChapterContextMenu(
                          ch,
                          asc,
                          d.globalPosition,
                        ),
                child: ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                contentPadding: const EdgeInsets.fromLTRB(12, 2, 6, 2),
                hoverColor: Theme.of(context)
                    .colorScheme
                    .primary
                    .withValues(alpha: 0.055),
                selected: _chapterSelectMode &&
                    _selectedChapterIds.contains(ch.id),
                selectedTileColor: Theme.of(context)
                    .colorScheme
                    .primary
                    .withValues(alpha: 0.12),
                leading: _chapterSelectMode
                    ? Checkbox(
                        value: _selectedChapterIds.contains(ch.id),
                        onChanged: (_) => setState(() {
                          if (!_selectedChapterIds.remove(ch.id)) {
                            _selectedChapterIds.add(ch.id);
                          }
                        }),
                      )
                    : null,
                title: Row(
                  children: [
                    if (ch.isBookmarked)
                      Padding(
                        padding: const EdgeInsets.only(right: 5),
                        child: Icon(
                          Icons.bookmark_rounded,
                          size: 16,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    Expanded(
                      child: Text(
                        ch.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.8,
                          fontWeight:
                              ch.isRead ? FontWeight.w400 : FontWeight.w600,
                          color: ch.isRead
                              ? Theme.of(context)
                                  .colorScheme
                                  .onSurface
                                  .withValues(alpha: 0.45)
                              : Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
                subtitle: ch.lastPageRead > 0 && !ch.isRead
                    ? Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          '读至第 ${ch.lastPageRead + 1} 页',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: Theme.of(context)
                                .colorScheme
                                .primary
                                .withValues(alpha: 0.9),
                          ),
                        ),
                      )
                    : null,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: ch.isBookmarked ? '取消书签' : '添加书签',
                      visualDensity: VisualDensity.compact,
                      constraints:
                          const BoxConstraints(minWidth: 34, minHeight: 34),
                      icon: Icon(
                        ch.isBookmarked
                            ? Icons.bookmark_rounded
                            : Icons.bookmark_border_rounded,
                        size: 19,
                        color: ch.isBookmarked
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant
                                .withValues(alpha: ch.isRead ? 0.55 : 0.9),
                      ),
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        try {
                          final updated = await service.client.updateChapter(
                              chapterId: ch.id, isBookmarked: !ch.isBookmarked);
                          if (mounted) {
                            setState(() {
                              _chapters = _chapters
                                  .map((e) => e.id == updated.id ? updated : e)
                                  .toList();
                            });
                          }
                        } catch (e) {
                          if (mounted) {
                            messenger.showSnackBar(
                              SnackBar(content: Text('更新书签失败：$e')),
                            );
                          }
                        }
                      },
                    ),
                    IconButton(
                      tooltip: ch.isRead ? '标记为未读' : '标记为已读',
                      visualDensity: VisualDensity.compact,
                      constraints:
                          const BoxConstraints(minWidth: 34, minHeight: 34),
                      icon: Icon(
                        ch.isRead
                            ? Icons.check_circle_rounded
                            : Icons.radio_button_unchecked_rounded,
                        size: 19,
                        color: ch.isRead
                            ? Theme.of(context)
                                .colorScheme
                                .primary
                                .withValues(alpha: 0.72)
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      onPressed: () async {
                        final nextRead = !ch.isRead;
                        final messenger = ScaffoldMessenger.of(context);
                        try {
                          final updated = await service.client.updateChapter(
                              chapterId: ch.id, isRead: nextRead);
                          if (nextRead) {
                            unawaited(
                              service.handleChaptersMarkedRead([ch],
                                  manual: true),
                            );
                          }
                          if (mounted) {
                            setState(() {
                              _chapters = _chapters
                                  .map((e) => e.id == updated.id ? updated : e)
                                  .toList();
                            });
                          }
                        } catch (e) {
                          if (mounted) {
                            messenger.showSnackBar(
                              SnackBar(content: Text('更新已读状态失败：$e')),
                            );
                          }
                        }
                      },
                    ),
                    _buildChapterDownloadAction(ch),
                    PopupMenuButton<String>(
                      tooltip: '更多',
                      icon: Icon(
                        Icons.more_vert_rounded,
                        size: 18,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      onSelected: (action) {
                        final idx = asc.indexWhere((e) => e.id == ch.id);
                        if (idx < 0) return;
                        if (action == 'prev_read') {
                          _markChaptersRead(asc.sublist(0, idx + 1), true);
                        } else if (action == 'prev_unread') {
                          _markChaptersRead(asc.sublist(0, idx + 1), false);
                        } else if (action == 'next_read') {
                          _markChaptersRead(asc.sublist(idx), true);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'prev_read',
                          child: Text('标记此话及之前已读'),
                        ),
                        PopupMenuItem(
                          value: 'prev_unread',
                          child: Text('标记此话及之前未读'),
                        ),
                        PopupMenuItem(
                          value: 'next_read',
                          child: Text('标记此话及之后已读'),
                        ),
                      ],
                    ),
                  ],
                ),
                onTap: () {
                  if (_chapterSelectMode) {
                    setState(() {
                      if (!_selectedChapterIds.remove(ch.id)) {
                        _selectedChapterIds.add(ch.id);
                      }
                    });
                  } else {
                    _openInNativeReader(ch);
                  }
                },
                ),
              ),
            ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
