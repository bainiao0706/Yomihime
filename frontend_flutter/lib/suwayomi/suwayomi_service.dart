import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_process.dart';
import 'package:pica_comic/suwayomi/suwayomi_webdav_sync.dart';
import 'package:pica_comic/suwayomi/suwayomi_win_notify.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SuwayomiExtensionActionResult {
  const SuwayomiExtensionActionResult({
    required this.installed,
    required this.refreshed,
    required this.message,
    this.refreshError,
  });

  final bool installed;
  final bool refreshed;
  final String message;
  final String? refreshError;

  bool get needsRefreshRetry => installed && !refreshed;
}

class SuwayomiService extends ChangeNotifier {
  SuwayomiService._();
  static final SuwayomiService instance = SuwayomiService._();

  final SuwayomiProcessManager processManager = SuwayomiProcessManager();

  String serverUrl = 'http://127.0.0.1:4567';
  SuwayomiAuthMode authMode = SuwayomiAuthMode.none;
  String username = '';
  String password = '';
  /// Empty means auto-resolve (bundled next to exe, then dev fallback).
  /// Non-empty means the user explicitly selected a custom JAR path (preserved verbatim).
  String jarPath = '';
  String customAppDataDir = '';

  bool get isLoopbackServer =>
      SuwayomiProcessManager.isLoopbackServerUrl(serverUrl);

  SuwayomiJarResolution get jarResolution =>
      SuwayomiProcessManager.resolveJar(customJarPath: jarPath);

  String get effectiveJarPath => jarResolution.path;

  String get defaultAppDataDir => p.dirname(
        SuwayomiProcessManager.defaultRootDir
            .replaceAll('\\', Platform.pathSeparator),
      );

  String get effectiveAppDataDir =>
      customAppDataDir.isEmpty ? defaultAppDataDir : customAppDataDir;

  String get effectiveServerRootDir => p.join(effectiveAppDataDir, 'Suwayomi');
  String get autoBackupsDir => p.join(effectiveAppDataDir, 'backups');

  Future<void> setCustomAppDataDir(String path) async {
    final trimmed = path.trim();
    final normalized = trimmed.isEmpty ? '' : p.normalize(trimmed);
    final value = p.equals(normalized, defaultAppDataDir) ? '' : normalized;
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString('suwayomi_app_data_dir', value)) {
      throw StateError('无法保存数据目录');
    }
    customAppDataDir = value;
    notifyListeners();
  }

  late SuwayomiClient client = SuwayomiClient(baseUrl: serverUrl);
  SuwayomiServerInfo status = SuwayomiServerInfo.disconnected;
  String? managedNotice;

  bool initialized = false;
  int _activeLoads = 0;
  bool get loading => _activeLoads > 0;
  String? lastError;
  String? lastStartupCacheClearWarning;
  LocalImageCacheClearResult? lastStartupLocalCacheClearResult;
  String? browseRefreshError;
  SuwayomiExtensionActionResult? lastExtensionActionResult;

  Timer? _progressTimer;
  bool _disposed = false;
  int _connectionEpoch = 0;

  int get connectionEpoch => _connectionEpoch;

  @visibleForTesting
  Future<LocalImageCacheClearResult> Function()? debugLocalCacheClearer;

  @visibleForTesting
  SuwayomiClient Function({
    required String baseUrl,
    required SuwayomiAuthMode authMode,
    required String username,
    required String password,
    required String customUserAgent,
  })? debugClientFactory;

  bool _isSessionCurrent(int epoch, SuwayomiClient activeClient) =>
      !_disposed && epoch == _connectionEpoch && identical(activeClient, client);

  void _requireConnected() {
    if (!status.connected) {
      throw StateError('未连接到服务器');
    }
  }

  void _cancelSessionBackgroundWork() {
    _progressTimer?.cancel();
    _progressTimer = null;
    _downloadSub?.cancel();
    _downloadSub = null;
    _downloadPollTimer?.cancel();
    _downloadPollTimer = null;
    _wsReconnectTimer?.cancel();
    _wsReconnectTimer = null;
    _updatePollTimer?.cancel();
    _updatePollTimer = null;
    _maintenanceTimer?.cancel();
    _maintenanceTimer = null;
  }

  void _resetSessionForServerSwitch({bool notify = true}) {
    _connectionEpoch++;
    _cancelSessionBackgroundWork();
    _activeLoads = 0;
    _downloadedChaptersInFlight = null;
    _downloadWsConnected = false;
    _wsFinishedPendingRefresh = false;
    status = SuwayomiServerInfo.disconnected;
    managedNotice = null;
    lastError = null;
    lastStartupCacheClearWarning = null;
    browseRefreshError = null;
    lastUserAgentSyncError = null;
    lastExtensionActionResult = null;
    categories = const [];
    libraryMangas = const [];
    updates = const [];
    updateErrors = [];
    libraryUpdating = false;
    _wasLibraryUpdating = false;
    _preUpdateChapterIds = {};
    libraryUpdateFinished = 0;
    libraryUpdateTotal = 0;
    _updatePollFailures = 0;
    history = const [];
    sources = const [];
    extensions = [];
    busyExtensionPkgs = {};
    stores = [];
    storeErrors = [];
    lastJarInstall = null;
    downloaderRunning = false;
    downloadQueue = [];
    downloadedChapters = [];
    backendDownloadsPath = '';
    backendDownloadAsCbz = false;
    downloadVersion++;
    if (notify) notifyListeners();
  }

  // A fixed window still delivers the latest state during a continuous stream.
  void _notifyProgress() {
    if (_disposed) return;
    _progressTimer ??= Timer(const Duration(milliseconds: 80), notifyListeners);
  }

  @override
  void notifyListeners() {
    // Immediate actions also publish any pending progress.
    _progressTimer?.cancel();
    _progressTimer = null;
    if (!_disposed) super.notifyListeners();
  }

  void _startRefresh() {
    final changed = !loading || lastError != null;
    _activeLoads++;
    lastError = null;
    if (changed) notifyListeners();
  }

  void _endLoad() {
    if (_activeLoads > 0) _activeLoads--;
  }

  static const String _secretPrefix = 'enc1:';
  static const List<int> _secretKey = <int>[
    0x59, 0x6F, 0x6D, 0x69, 0x68, 0x69, 0x6D, 0x65,
    0x53, 0x65, 0x63, 0x72, 0x65, 0x74, 0x56, 0x31,
  ];

  static String _encodeLocalSecret(String plain) {
    if (plain.isEmpty) return '';
    final bytes = utf8.encode(plain);
    final obfuscated = List<int>.generate(
      bytes.length,
      (i) => bytes[i] ^ _secretKey[i % _secretKey.length],
    );
    return '$_secretPrefix${base64Encode(obfuscated)}';
  }

  static String _decodeLocalSecret(String stored) {
    if (stored.isEmpty) return '';
    if (!stored.startsWith(_secretPrefix)) return stored;
    try {
      final raw = base64Decode(stored.substring(_secretPrefix.length));
      final bytes = List<int>.generate(
        raw.length,
        (i) => raw[i] ^ _secretKey[i % _secretKey.length],
      );
      return utf8.decode(bytes);
    } catch (_) {
      return '';
    }
  }

  // Publish new snapshots for each refresh so views can key caches by identity.
  List<SuwayomiCategory> _categories = const [];
  List<SuwayomiCategory> get categories => _categories;
  Set<int> _hiddenCategoryIds = const {};
  set categories(List<SuwayomiCategory> value) {
    _categories = List.unmodifiable(value);
    _hiddenCategoryIds = Set.unmodifiable(
      value.where((c) => c.isHidden).map((c) => c.id),
    );
  }

  List<SuwayomiManga> _libraryMangas = const [];
  List<SuwayomiManga> get libraryMangas => _libraryMangas;
  final _libraryById = <int, SuwayomiManga>{};
  set libraryMangas(List<SuwayomiManga> value) {
    _libraryMangas = List.unmodifiable(value);
    _libraryById.clear();
    for (final manga in value) {
      _libraryById[manga.id] ??= manga;
    }
  }

  List<SuwayomiChapter> _updates = const [];
  List<SuwayomiChapter> get updates => _updates;
  set updates(List<SuwayomiChapter> value) => _updates = List.unmodifiable(value);

  List<SuwayomiUpdateError> updateErrors = [];
  bool libraryUpdating = false;
  bool _wasLibraryUpdating = false;
  Set<int> _preUpdateChapterIds = {};
  int libraryUpdateFinished = 0;
  int libraryUpdateTotal = 0;
  int _updatePollFailures = 0;
  Timer? _updatePollTimer;
  Timer? _maintenanceTimer;
  Future<void>? _downloadedChaptersInFlight;
  bool _wsFinishedPendingRefresh = false;
  List<SuwayomiChapter> _history = const [];
  List<SuwayomiChapter> get history => _history;
  set history(List<SuwayomiChapter> value) => _history = List.unmodifiable(value);

  List<SuwayomiSource> _sources = const [];
  List<SuwayomiSource> get sources => _sources;
  set sources(List<SuwayomiSource> value) => _sources = List.unmodifiable(value);

  List<SuwayomiExtension> extensions = [];
  Set<String> busyExtensionPkgs = {};
  List<SuwayomiExtensionStore> stores = [];
  List<SuwayomiStoreError> storeErrors = [];
  bool panoramaCover = true;
  bool expandSearchFiltersDefault = false;
  bool compactCardDensity = false;
  bool showContinueReadingStrip = true;
  bool showNsfw = true;
  bool downloadedOnly = false;
  bool incognitoMode = false;
  Set<String> disabledSourceLangs = {};
  Set<String> disabledSourceIds = {};
  List<String> searchSourceOrder = [];
  Set<String> searchSelectedSourceIds = {};
  List<int> navTabOrder = [0, 1, 2, 3, 4];
  bool showHiddenLocked = false;
  bool enableUpdateNotifications = true;
  bool browseHideFeedTab = false;
  bool browseFeedTabFirst = false;
  bool browseHideInLibrarySources = false;
  bool browseShowRecommendations = true;
  int? libraryDefaultCategoryId;
  bool libraryAutoFetchOnAdd = true;
  bool libraryPerCategorySort = false;
  Map<String, String> categorySortPrefs = {};
  int downloadAutoDeleteMode = 0; // 0: off, 1: delete read, 2: keep 1, 3: keep 2
  bool downloadDeleteOnManualRead = false;
  bool downloadAllowDeleteBookmarked = false;
  int downloadReadAheadCount = 0;
  bool trackAutoOpenOnAdd = false;
  bool trackAutoSyncAfterRead = true;
  bool trackSyncOnManualRead = true;
  // WebDAV & Storage
  String webdavUrl = '';
  String webdavUsername = '';
  String webdavPassword = '';
  String webdavFolder = 'Yomihime';
  int webdavAutoSyncHours = 0;
  bool webdavShowProgress = true;
  int webdavLastSyncMs = 0;
  String? webdavLastStatus;
  bool webdavSyncing = false;
  int autoBackupHours = 0;
  int lastAutoBackupMs = 0;
  bool clearChapterCacheOnStart = false;
  // Privacy
  bool appLockEnabled = false;
  String appLockPinHash = '';
  bool appUnlocked = true;
  bool hideNotificationContent = false;
  bool privacySendCrashLogs = false;
  // Advanced
  String customUserAgent = '';
  bool forceOverrideUserAgent = false;
  String? lastUserAgentSyncError;
  bool cloudflareConservativeMode = false;
  int cloudflareMinIntervalMs = 800;
  bool cloudflareThrottleImages = false;
  String? lastCloudflarePolicySyncError;
  bool downloadCreateSourceFolder = true;
  bool downloadCreateMangaFolder = true;
  String downloadPathTemplate = '';
  bool downloadIncludeComicInfo = true;
  bool downloadNotifyOnComplete = true;
  String? lastDownloadPathPolicySyncError;
  Timer? _downloadCompleteNotifyTimer;
  int _pendingDownloadFinishedCount = 0;
  String dohProvider = 'none';
  int logLevel = 1;
  bool preloadCoverColors = false;
  bool updateTitlesFromSource = false;
  bool disableNonAsciiFilenames = false;
  bool includeChapterUrlHash = true;
  JarInstallResult? lastJarInstall;
  bool downloaderRunning = false;
  List<SuwayomiDownloadItem> downloadQueue = [];
  List<SuwayomiChapter> downloadedChapters = [];
  String backendDownloadsPath = '';
  bool backendDownloadAsCbz = false;
  bool _downloadWsConnected = false;
  int downloadVersion = 0;
  StreamSubscription<(bool, List<SuwayomiDownloadItem>)>? _downloadSub;
  Timer? _downloadPollTimer;
  Timer? _wsReconnectTimer;

  String get effectiveDownloadsPath {
    if (backendDownloadsPath.trim().isNotEmpty) {
      return backendDownloadsPath.trim();
    }
    return p.join(effectiveServerRootDir, 'downloads');
  }

  SuwayomiDownloadItem? downloadItemForChapter(int chapterId) {
    for (final item in downloadQueue) {
      if (item.chapterId == chapterId) return item;
    }
    return null;
  }

  bool _isLoopbackServerUrl(String url) =>
      SuwayomiProcessManager.isLoopbackServerUrl(url);

  int _serverPort() {
    final uri = Uri.tryParse(serverUrl);
    if (uri != null && uri.hasPort && uri.port > 0) return uri.port;
    return 4567;
  }

  Future<void> init() async {
    if (initialized) return;
    initialized = true;
    final prefs = await SharedPreferences.getInstance();
    serverUrl = prefs.getString('suwayomi_url') ?? serverUrl;
    authMode = SuwayomiAuthMode.fromWire(prefs.getString('suwayomi_auth_mode'));
    username = prefs.getString('suwayomi_username') ?? '';
    password = _decodeLocalSecret(prefs.getString('suwayomi_password') ?? '');
    final savedJar = prefs.getString('suwayomi_jar_path');
    jarPath = (savedJar != null && savedJar.trim().isNotEmpty)
        ? savedJar.trim()
        : '';
    customAppDataDir = prefs.getString('suwayomi_app_data_dir')?.trim() ?? '';
    panoramaCover =
        prefs.getBool('suwayomi_panorama_cover') ?? true;
    expandSearchFiltersDefault =
        prefs.getBool('suwayomi_expand_search_filters') ?? false;
    compactCardDensity =
        prefs.getBool('suwayomi_compact_card_density') ?? false;
    showContinueReadingStrip =
        prefs.getBool('suwayomi_show_continue_reading_strip') ?? true;
    showNsfw = prefs.getBool('suwayomi_show_nsfw') ?? true;
    downloadedOnly = prefs.getBool('suwayomi_downloaded_only') ?? false;
    incognitoMode = prefs.getBool('suwayomi_incognito_mode') ?? false;
    disabledSourceLangs =
        (prefs.getStringList('suwayomi_disabled_langs') ?? const []).toSet();
    disabledSourceIds =
        (prefs.getStringList('suwayomi_disabled_sources') ?? const []).toSet();
    searchSourceOrder = List<String>.from(
        prefs.getStringList('suwayomi_search_source_order') ?? const []);
    searchSelectedSourceIds =
        (prefs.getStringList('suwayomi_search_selected_sources') ?? const [])
            .toSet();
    final savedNav = prefs.getStringList('suwayomi_nav_tab_order');
    if (savedNav != null && savedNav.length == 5) {
      final parsed = savedNav.map(int.tryParse).whereType<int>().toList();
      if (parsed.length == 5 &&
          parsed.toSet().containsAll(const [0, 1, 2, 3, 4])) {
        navTabOrder = parsed;
      }
    }
    enableUpdateNotifications =
        prefs.getBool('suwayomi_win_notifications') ?? true;
    browseHideFeedTab = prefs.getBool('suwayomi_browse_hide_feed_tab') ?? false;
    browseFeedTabFirst =
        prefs.getBool('suwayomi_browse_feed_tab_first') ?? false;
    browseHideInLibrarySources =
        prefs.getBool('suwayomi_browse_hide_in_library_sources') ?? false;
    browseShowRecommendations =
        prefs.getBool('suwayomi_browse_show_recommendations') ?? true;
    final savedDefCat = prefs.getInt('suwayomi_lib_default_category_id');
    libraryDefaultCategoryId =
        (savedDefCat != null && savedDefCat >= 0) ? savedDefCat : null;
    libraryAutoFetchOnAdd =
        prefs.getBool('suwayomi_lib_auto_fetch_on_add') ?? true;
    libraryPerCategorySort =
        prefs.getBool('suwayomi_lib_per_category_sort') ?? false;
    final rawCatSorts = prefs.getString('suwayomi_lib_category_sorts');
    if (rawCatSorts != null && rawCatSorts.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawCatSorts);
        if (decoded is Map) {
          categorySortPrefs = decoded.map(
            (k, v) => MapEntry(k.toString(), v.toString()),
          );
        }
      } catch (_) {}
    }
    downloadAutoDeleteMode =
        (prefs.getInt('suwayomi_dl_auto_delete_mode') ?? 0).clamp(0, 3);
    downloadDeleteOnManualRead =
        prefs.getBool('suwayomi_dl_delete_on_manual_read') ?? false;
    downloadAllowDeleteBookmarked =
        prefs.getBool('suwayomi_dl_allow_delete_bookmarked') ?? false;
    downloadReadAheadCount =
        (prefs.getInt('suwayomi_dl_read_ahead_count') ?? 0).clamp(0, 5);
    trackAutoOpenOnAdd =
        prefs.getBool('suwayomi_track_auto_open_on_add') ?? false;
    trackAutoSyncAfterRead =
        prefs.getBool('suwayomi_track_auto_sync_after_read') ?? true;
    trackSyncOnManualRead =
        prefs.getBool('suwayomi_track_sync_on_manual_read') ?? true;
    webdavUrl = prefs.getString('suwayomi_webdav_url') ?? '';
    webdavUsername = prefs.getString('suwayomi_webdav_username') ?? '';
    webdavPassword = prefs.getString('suwayomi_webdav_password') ?? '';
    webdavFolder = prefs.getString('suwayomi_webdav_folder') ?? 'Yomihime';
    webdavAutoSyncHours = prefs.getInt('suwayomi_webdav_sync_hours') ?? 0;
    webdavShowProgress = prefs.getBool('suwayomi_webdav_show_progress') ?? true;
    webdavLastSyncMs = prefs.getInt('suwayomi_webdav_last_sync_ms') ?? 0;
    autoBackupHours = prefs.getInt('suwayomi_auto_backup_hours') ?? 0;
    lastAutoBackupMs = prefs.getInt('suwayomi_last_auto_backup_ms') ?? 0;
    clearChapterCacheOnStart =
        prefs.getBool('suwayomi_clear_cache_on_start') ?? false;
    appLockEnabled = prefs.getBool('suwayomi_app_lock_enabled') ?? false;
    appLockPinHash = prefs.getString('suwayomi_app_lock_pin_hash') ?? '';
    appUnlocked = !(appLockEnabled && appLockPinHash.isNotEmpty);
    hideNotificationContent =
        prefs.getBool('suwayomi_hide_notification_content') ?? false;
    privacySendCrashLogs =
        prefs.getBool('suwayomi_privacy_send_crash_logs') ?? false;
    customUserAgent =
        (prefs.getString('suwayomi_custom_user_agent') ?? '').trim();
    forceOverrideUserAgent =
        prefs.getBool('suwayomi_force_override_user_agent') ?? false;
    cloudflareConservativeMode =
        prefs.getBool('suwayomi_cf_conservative_mode') ?? false;
    cloudflareMinIntervalMs =
        (prefs.getInt('suwayomi_cf_min_interval_ms') ?? 800).clamp(0, 5000);
    cloudflareThrottleImages =
        prefs.getBool('suwayomi_cf_throttle_images') ?? false;
    downloadCreateSourceFolder =
        prefs.getBool('suwayomi_dl_create_source_folder') ?? true;
    downloadCreateMangaFolder =
        prefs.getBool('suwayomi_dl_create_manga_folder') ?? true;
    downloadPathTemplate =
        (prefs.getString('suwayomi_dl_path_template') ?? '').trim();
    downloadIncludeComicInfo =
        prefs.getBool('suwayomi_dl_include_comic_info') ?? true;
    downloadNotifyOnComplete =
        prefs.getBool('suwayomi_dl_notify_on_complete') ?? true;
    customGlobalUA = customUserAgent;
    dohProvider = prefs.getString('suwayomi_doh_provider') ?? 'none';
    logLevel = (prefs.getInt('suwayomi_log_level') ?? 1).clamp(0, 2);
    _applyLogLevel();
    preloadCoverColors =
        prefs.getBool('suwayomi_preload_cover_colors') ?? false;
    updateTitlesFromSource =
        prefs.getBool('suwayomi_update_titles_from_source') ?? false;
    disableNonAsciiFilenames =
        prefs.getBool('suwayomi_disable_non_ascii_filenames') ?? false;
    includeChapterUrlHash =
        prefs.getBool('suwayomi_include_chapter_url_hash') ?? true;
    _rebuildClient();
    final connected = await checkConnection();
    if (!connected &&
        Platform.isWindows &&
        _isLoopbackServerUrl(serverUrl)) {
      final resolvedJar = effectiveJarPath;
      if (resolvedJar.isNotEmpty && File(resolvedJar).existsSync()) {
        await startManagedServer(jarPath);
      } else {
        managedNotice = '未找到本地 Suwayomi-Server JAR，请在设置中选择 JAR 文件（需要 JDK 21+）';
        notifyListeners();
      }
    }
    if (clearChapterCacheOnStart) {
      _runStartupCacheClear();
    }
  }

  void _runStartupCacheClear() {
    lastStartupCacheClearWarning = null;
    lastStartupLocalCacheClearResult = null;
    final clearer =
        debugLocalCacheClearer ?? SuwayomiClient.clearDiskImageCacheDetailed;
    unawaited(
      clearer().then((res) {
        lastStartupLocalCacheClearResult = res;
        if (res.failedCount > 0 || res.skippedActiveTempCount > 0) {
          LogManager.addLog(
            LogLevel.warning,
            'Suwayomi',
            '启动清理本地图片缓存完成: removed=${res.removedCount}, failed=${res.failedCount}, skippedTmp=${res.skippedActiveTempCount}',
          );
        }
      }).catchError((Object e) {
        LogManager.addLog(
          LogLevel.warning,
          'Suwayomi',
          '启动清理本地图片缓存失败: $e',
        );
      }),
    );
    if (status.connected) {
      final epoch = _connectionEpoch;
      final activeClient = client;
      unawaited(
        activeClient
            .execute(
              'mutation { clearCachedImages(input: { cachedPages: true, cachedThumbnails: false }) { cachedPages } }',
            )
            .then((res) {
          if (!_isSessionCurrent(epoch, activeClient)) return;
          final cleared =
              (res['clearCachedImages'] as Map<String, dynamic>?)?['cachedPages'];
          if (cleared != true) {
            final detail = cleared == false
                ? '后端返回 cachedPages=false'
                : '后端响应缺少 cachedPages 确认字段';
            final msg = '启动清理后端章节缓存未确认成功：$detail';
            lastStartupCacheClearWarning = msg;
            lastError = msg;
            LogManager.addLog(LogLevel.warning, 'Suwayomi', msg);
            notifyListeners();
          }
        }).catchError((Object e) {
          if (!_isSessionCurrent(epoch, activeClient)) return;
          final msg = '启动清理后端章节缓存失败: $e';
          lastStartupCacheClearWarning = msg;
          lastError = msg;
          LogManager.addLog(LogLevel.warning, 'Suwayomi', msg);
          notifyListeners();
        }),
      );
    }
  }

  void _applyLogLevel() {
    LogManager.logLevelFilter = logLevel;
    LogManager.syncVerboseNetwork(logLevel >= 2);
    LogManager.ignoreLimitation = logLevel >= 2;
  }

  void _rebuildClient() {
    final factory = debugClientFactory;
    client = factory != null
        ? factory(
            baseUrl: serverUrl,
            authMode: authMode,
            username: username,
            password: password,
            customUserAgent: customUserAgent,
          )
        : SuwayomiClient(
            baseUrl: serverUrl,
            authMode: authMode,
            username: username,
            password: password,
            customUserAgent: customUserAgent,
          );
  }

  Future<void> setPanoramaCover(bool value) async {
    panoramaCover = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_panorama_cover', value);
    notifyListeners();
  }

  Future<void> setExpandSearchFiltersDefault(bool value) async {
    expandSearchFiltersDefault = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_expand_search_filters', value);
    notifyListeners();
  }

  Future<void> setCompactCardDensity(bool value) async {
    compactCardDensity = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_compact_card_density', value);
    notifyListeners();
  }

  Future<void> setShowContinueReadingStrip(bool value) async {
    showContinueReadingStrip = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_show_continue_reading_strip', value);
    notifyListeners();
  }

  Future<void> setShowNsfw(bool value) async {
    showNsfw = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_show_nsfw', value);
    notifyListeners();
  }

  Future<void> setDownloadedOnly(bool value) async {
    downloadedOnly = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_downloaded_only', value);
    notifyListeners();
  }

  Future<void> setIncognitoMode(bool value) async {
    incognitoMode = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_incognito_mode', value);
    notifyListeners();
  }

  Future<void> setSourceLangEnabled(String lang, bool enabled) async {
    final key = lang.toLowerCase().trim();
    if (enabled) {
      disabledSourceLangs.remove(key);
    } else {
      disabledSourceLangs.add(key);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        'suwayomi_disabled_langs', disabledSourceLangs.toList());
    notifyListeners();
  }

  Future<void> setSourceEnabled(String sourceId, bool enabled) async {
    if (enabled) {
      disabledSourceIds.remove(sourceId);
    } else {
      disabledSourceIds.add(sourceId);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        'suwayomi_disabled_sources', disabledSourceIds.toList());
    notifyListeners();
  }

  Future<void> setSourcesEnabledBulk(List<String> sourceIds, bool enabled) async {
    if (enabled) {
      disabledSourceIds.removeAll(sourceIds);
    } else {
      disabledSourceIds.addAll(sourceIds);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        'suwayomi_disabled_sources', disabledSourceIds.toList());
    notifyListeners();
  }

  Future<void> resetSourceFilters() async {
    disabledSourceLangs.clear();
    disabledSourceIds.clear();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('suwayomi_disabled_langs', const []);
    await prefs.setStringList('suwayomi_disabled_sources', const []);
    notifyListeners();
  }

  bool isSourceVisible(SuwayomiSource src) {
    if (src.id == '0') return false;
    if (!showNsfw && src.isNsfw) return false;
    final lang = src.lang.toLowerCase().trim().isEmpty
        ? 'all'
        : src.lang.toLowerCase().trim();
    if (disabledSourceLangs.contains(lang)) return false;
    if (disabledSourceIds.contains(src.id)) return false;
    return true;
  }

  Future<void> setSearchSourceOrder(List<String> order) async {
    searchSourceOrder = List<String>.from(order);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('suwayomi_search_source_order', searchSourceOrder);
    notifyListeners();
  }

  Future<void> setSearchSelectedSources(Set<String> ids) async {
    searchSelectedSourceIds = Set<String>.from(ids);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      'suwayomi_search_selected_sources',
      searchSelectedSourceIds.toList(),
    );
    notifyListeners();
  }

  List<SuwayomiSource> orderedSearchSources(List<SuwayomiSource> candidates) {
    final rank = <String, int>{
      for (var i = 0; i < searchSourceOrder.length; i++) searchSourceOrder[i]: i,
    };
    final list = List<SuwayomiSource>.from(candidates);
    list.sort((a, b) {
      final ra = rank[a.id];
      final rb = rank[b.id];
      if (ra != null && rb != null) return ra.compareTo(rb);
      if (ra != null) return -1;
      if (rb != null) return 1;
      if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
      return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
    });
    return list;
  }

  Future<void> setNavTabOrder(List<int> order) async {
    if (order.length != 5 || !order.toSet().containsAll(const [0, 1, 2, 3, 4])) {
      return;
    }
    navTabOrder = List<int>.from(order);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      'suwayomi_nav_tab_order',
      navTabOrder.map((e) => e.toString()).toList(),
    );
    notifyListeners();
  }

  void setShowHiddenLocked(bool value) {
    if (showHiddenLocked == value) return;
    showHiddenLocked = value;
    notifyListeners();
  }

  Future<void> setEnableUpdateNotifications(bool value) async {
    enableUpdateNotifications = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_win_notifications', value);
    notifyListeners();
  }

  Set<int> get hiddenCategoryIds => _hiddenCategoryIds;

  /// Returns true if this manga belongs to a hidden/locked category and hidden items are currently locked.
  bool isMangaHiddenLocked(int mangaId, [SuwayomiManga? manga]) {
    if (showHiddenLocked) return false;
    if (manga != null && manga.categories.any((c) => c.isHidden)) {
      return true;
    }
    final hiddenIds = hiddenCategoryIds;
    if (hiddenIds.isEmpty) return false;
    if (manga != null && manga.categoryIds.any(hiddenIds.contains)) {
      return true;
    }
    final libEntry = _libraryById[mangaId];
    if (libEntry != null &&
        (libEntry.categories.any((c) => c.isHidden) ||
            libEntry.categoryIds.any(hiddenIds.contains))) {
      return true;
    }
    return false;
  }

  Future<void> saveConnection({
    required String url,
    required SuwayomiAuthMode mode,
    required String user,
    required String pass,
  }) async {
    final nextUrl = url.trim().isEmpty ? 'http://127.0.0.1:4567' : url.trim();
    final nextUser = user.trim();
    final connectionChanged = nextUrl != serverUrl ||
        mode != authMode ||
        nextUser != username ||
        pass != password;
    serverUrl = nextUrl;
    authMode = mode;
    username = nextUser;
    password = pass;
    if (connectionChanged) {
      _rebuildClient();
      _resetSessionForServerSwitch();
    }
    final saveEpoch = _connectionEpoch;
    final saveClient = client;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('suwayomi_url', serverUrl);
    await prefs.setString('suwayomi_auth_mode', authMode.wireName);
    await prefs.setString('suwayomi_username', username);
    if (password.isEmpty) {
      await prefs.remove('suwayomi_password');
    } else {
      await prefs.setString('suwayomi_password', _encodeLocalSecret(password));
    }
    if (!_isSessionCurrent(saveEpoch, saveClient)) return;
    await checkConnection();
  }

  Future<void> startManagedServer(String customJarPath) async {
    jarPath = customJarPath.trim();
    final epoch = _connectionEpoch;
    final activeClient = client;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('suwayomi_jar_path', jarPath);
    if (!_isSessionCurrent(epoch, activeClient)) return;
    try {
      String? httpProxy;
      try {
        httpProxy = await getProxy();
      } catch (_) {}
      if (!_isSessionCurrent(epoch, activeClient)) return;
      await processManager.start(
        jarPath: effectiveJarPath,
        rootDir: effectiveServerRootDir,
        port: _serverPort(),
        httpProxy: httpProxy,
      );
      if (!_isSessionCurrent(epoch, activeClient)) return;
      managedNotice = '已启动，正在等待 Suwayomi-Server 就绪…';
      notifyListeners();
      for (var i = 0; i < 25; i++) {
        await Future.delayed(const Duration(seconds: 1));
        if (!_isSessionCurrent(epoch, activeClient)) return;
        if (!processManager.isRunning) {
          managedNotice = '进程已退出，请查看 yomihime-managed-server.log';
          notifyListeners();
          return;
        }
        final ok = await checkConnection();
        if (!_isSessionCurrent(epoch, activeClient)) return;
        if (ok) {
          managedNotice = '后端已就绪 (${status.version})';
          notifyListeners();
          return;
        }
      }
      managedNotice = '等待超时，可稍后点击「测试连接」';
      notifyListeners();
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) return;
      managedNotice = e.toString();
      notifyListeners();
    }
  }

  Future<void> stopManagedServer() async {
    final epoch = _connectionEpoch;
    final activeClient = client;
    if (processManager.isRunning) {
      managedNotice = '正在停止本地后端…';
      notifyListeners();
    }
    final result = await processManager.stop();
    if (!_isSessionCurrent(epoch, activeClient)) return;
    if (!result.succeeded) {
      final msg = result.message ??
          (result.outcome == SuwayomiStopOutcome.timedOut
              ? '停止本地后端超时，进程可能仍在运行，请重试停止'
              : '停止本地后端失败，进程可能仍在运行，请重试停止');
      managedNotice = msg;
      lastError = msg;
      notifyListeners();
      return;
    }
    _resetSessionForServerSwitch(notify: false);
    managedNotice = '已停止本地后端';
    status = SuwayomiServerInfo.disconnected;
    notifyListeners();
  }

  Future<bool> checkConnection() async {
    final epoch = _connectionEpoch;
    final activeClient = client;
    try {
      final info = await activeClient.bootstrap();
      if (!_isSessionCurrent(epoch, activeClient)) return false;
      status = info;
      lastError = null;
      notifyListeners();
      if (!status.connected) {
        _cancelSessionBackgroundWork();
        return false;
      }
      final shouldSyncUa =
          customUserAgent.isNotEmpty || forceOverrideUserAgent;
      if (!shouldSyncUa) {
        lastUserAgentSyncError = null;
      }
      final shouldSyncCf = cloudflareConservativeMode ||
          cloudflareMinIntervalMs != 800 ||
          cloudflareThrottleImages;
      if (!shouldSyncCf) {
        lastCloudflarePolicySyncError = null;
      }
      final shouldSyncDlPath = !downloadCreateSourceFolder ||
          !downloadCreateMangaFolder ||
          downloadPathTemplate.isNotEmpty ||
          !downloadIncludeComicInfo;
      if (!shouldSyncDlPath) {
        lastDownloadPathPolicySyncError = null;
      }
      await Future.wait([
        if (shouldSyncUa)
          _syncUserAgentToBackend(
            epoch: epoch,
            activeClient: activeClient,
          ),
        if (shouldSyncCf)
          _syncCloudflarePolicyToBackend(
            epoch: epoch,
            activeClient: activeClient,
          ),
        if (shouldSyncDlPath)
          _syncDownloadPathPolicyToBackend(
            epoch: epoch,
            activeClient: activeClient,
          ),
        refreshLibrary(),
        refreshUpdates(),
        refreshHistory(),
        refreshBrowse(),
        refreshDownloads(),
        refreshDownloadedChapters(),
        refreshDownloadSettings(),
      ]);
      if (!_isSessionCurrent(epoch, activeClient) || !status.connected) {
        return false;
      }
      _subscribeDownloads();
      _ensureDownloadPolling();
      _ensureMaintenanceScheduler();
      return true;
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) return false;
      status = SuwayomiServerInfo(
        name: '',
        version: '',
        buildType: '',
        username: '',
        connected: false,
        error: e.toString(),
      );
      lastError = e.toString();
      _cancelSessionBackgroundWork();
      notifyListeners();
      return false;
    }
  }

  void _ensureMaintenanceScheduler() {
    _maintenanceTimer?.cancel();
    _maintenanceTimer = null;
    if (!status.connected) return;
    final epoch = _connectionEpoch;
    final activeClient = client;
    _maintenanceTimer = Timer.periodic(const Duration(minutes: 30), (_) {
      if (!_isSessionCurrent(epoch, activeClient) || !status.connected) {
        _maintenanceTimer?.cancel();
        _maintenanceTimer = null;
        return;
      }
      unawaited(_runScheduledMaintenance(epoch, activeClient));
    });
  }

  Future<void> _runScheduledMaintenance(
    int epoch,
    SuwayomiClient activeClient,
  ) async {
    if (!_isSessionCurrent(epoch, activeClient) || !status.connected) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (autoBackupHours > 0) {
      final intervalMs = autoBackupHours * 3600 * 1000;
      if (lastAutoBackupMs <= 0 || nowMs - lastAutoBackupMs >= intervalMs) {
        try {
          await runLocalAutoBackup(force: false);
        } catch (e) {
          LogManager.addLog(LogLevel.warning, 'Suwayomi', '自动本地备份失败: $e');
        }
      }
    }
    if (!_isSessionCurrent(epoch, activeClient) || !status.connected) return;
    if (webdavAutoSyncHours > 0 &&
        webdavUrl.trim().isNotEmpty &&
        !webdavSyncing) {
      final intervalMs = webdavAutoSyncHours * 3600 * 1000;
      if (webdavLastSyncMs <= 0 || nowMs - webdavLastSyncMs >= intervalMs) {
        try {
          await SuwayomiWebDavSync.uploadBackup();
        } catch (e) {
          LogManager.addLog(
            LogLevel.warning,
            'Suwayomi',
            '自动 WebDAV 同步失败: $e',
          );
        }
      }
    }
  }

  // Most progress events only change a percentage. Avoid allocating ID sets
  // unless the queue membership or order could have changed.
  ({bool changed, bool removed}) _compareQueue(List<SuwayomiDownloadItem> next) {
    final old = downloadQueue;
    var changed = false;
    bool removed() {
      final ids = next.map((item) => item.chapterId).toSet();
      return old.any((item) => !ids.contains(item.chapterId));
    }

    if (old.length == next.length) {
      for (var i = 0; i < old.length; i++) {
        final a = old[i];
        final b = next[i];
        if (a.chapterId != b.chapterId) {
          return (changed: true, removed: removed());
        }
        if (a.progress != b.progress || a.state != b.state ||
            a.position != b.position || a.errorMessage != b.errorMessage ||
            a.mangaId != b.mangaId || a.mangaTitle != b.mangaTitle ||
            a.chapterName != b.chapterName) {
          changed = true;
        }
      }
      return (changed: changed, removed: false);
    }
    return (changed: true, removed: removed());
  }

  void _subscribeDownloads() {
    _wsReconnectTimer?.cancel();
    _wsReconnectTimer = null;
    _downloadSub?.cancel();
    _downloadSub = null;
    _downloadWsConnected = false;
    _wsFinishedPendingRefresh = false;
    if (!status.connected) return;
    final epoch = _connectionEpoch;
    final activeClient = client;
    _downloadSub = activeClient.observeDownloads(
      onFinished: (_) {
        if (!_isSessionCurrent(epoch, activeClient)) return;
        _wsFinishedPendingRefresh = true;
        downloadVersion++;
        unawaited(refreshDownloadedChapters());
        _scheduleDownloadFinishedNotification();
      },
    ).listen(
      (event) {
        if (!_isSessionCurrent(epoch, activeClient)) return;
        final diff = _compareQueue(event.$2);
        final publish = !_downloadWsConnected || _wsFinishedPendingRefresh ||
            downloaderRunning != event.$1 || diff.changed;
        _downloadWsConnected = true;
        downloaderRunning = event.$1;
        downloadQueue = event.$2;
        if (_wsFinishedPendingRefresh) {
          _wsFinishedPendingRefresh = false;
        } else if (diff.removed) {
          downloadVersion++;
          unawaited(refreshDownloadedChapters());
        }
        if (publish) _notifyProgress();
      },
      onError: (Object e) {
        if (!_isSessionCurrent(epoch, activeClient)) return;
        _downloadWsConnected = false;
        LogManager.addLog(
            LogLevel.warning, 'Suwayomi', '下载进度 WebSocket 断开，切换为轮询: $e');
        _scheduleWsReconnect();
      },
      onDone: () {
        if (!_isSessionCurrent(epoch, activeClient)) return;
        _downloadWsConnected = false;
        if (status.connected) {
          _scheduleWsReconnect();
        }
      },
    );
  }

  void _scheduleWsReconnect() {
    if (!status.connected) return;
    final epoch = _connectionEpoch;
    final activeClient = client;
    _wsReconnectTimer?.cancel();
    _wsReconnectTimer = Timer(const Duration(seconds: 5), () {
      _wsReconnectTimer = null;
      if (_isSessionCurrent(epoch, activeClient) &&
          status.connected &&
          !_downloadWsConnected) {
        _subscribeDownloads();
      }
    });
  }

  void _ensureDownloadPolling() {
    _downloadPollTimer?.cancel();
    _downloadPollTimer = null;
    if (!status.connected) return;
    final epoch = _connectionEpoch;
    final activeClient = client;
    _downloadPollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!_isSessionCurrent(epoch, activeClient) || !status.connected) {
        _downloadPollTimer?.cancel();
        _downloadPollTimer = null;
        return;
      }
      final hasActive = downloadQueue.any((e) => e.state != 'ERROR');
      if (!_downloadWsConnected && hasActive) {
        unawaited(refreshDownloads(background: true));
      }
    });
  }

  Future<void> refreshLibrary() async {
    final epoch = _connectionEpoch;
    final activeClient = client;
    _startRefresh();
    try {
      final results = await Future.wait([
        activeClient.getCategories(),
        activeClient.getLibraryMangas(),
      ]);
      if (!_isSessionCurrent(epoch, activeClient)) return;
      categories = results[0] as List<SuwayomiCategory>;
      libraryMangas = results[1] as List<SuwayomiManga>;
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) return;
      lastError = e.toString();
    } finally {
      if (_isSessionCurrent(epoch, activeClient)) {
        _endLoad();
        notifyListeners();
      }
    }
  }

  Future<void> refreshUpdates() async {
    final epoch = _connectionEpoch;
    final activeClient = client;
    _startRefresh();
    try {
      final nextUpdates = await activeClient.getRecentUpdates();
      if (!_isSessionCurrent(epoch, activeClient)) return;
      final nextErrors = await activeClient.getLibraryUpdateErrors();
      if (!_isSessionCurrent(epoch, activeClient)) return;
      updates = nextUpdates;
      updateErrors = nextErrors;
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) return;
      lastError = e.toString();
    } finally {
      if (_isSessionCurrent(epoch, activeClient)) {
        _endLoad();
        notifyListeners();
      }
    }
  }

  Future<void> clearUpdateErrors({List<int>? mangaIds}) async {
    if (!status.connected) {
      lastError = '未连接到服务器';
      notifyListeners();
      return;
    }
    final epoch = _connectionEpoch;
    final activeClient = client;
    try {
      await activeClient.clearLibraryUpdateErrors(mangaIds: mangaIds);
      if (!_isSessionCurrent(epoch, activeClient)) return;
      final nextErrors = await activeClient.getLibraryUpdateErrors();
      if (!_isSessionCurrent(epoch, activeClient)) return;
      updateErrors = nextErrors;
      notifyListeners();
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) return;
      lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> triggerLibraryUpdate() async {
    _requireConnected();
    final epoch = _connectionEpoch;
    final activeClient = client;
    _preUpdateChapterIds = updates.map((e) => e.id).toSet();
    _wasLibraryUpdating = true;
    _updatePollFailures = 0;
    await activeClient.triggerLibraryUpdate();
    if (!_isSessionCurrent(epoch, activeClient)) return;
    await pollLibraryUpdateStatus();
  }

  Future<void> triggerCategoryUpdate(int categoryId) async {
    _requireConnected();
    final epoch = _connectionEpoch;
    final activeClient = client;
    _preUpdateChapterIds = updates.map((e) => e.id).toSet();
    _wasLibraryUpdating = true;
    _updatePollFailures = 0;
    await activeClient.updateCategoryManga(categoryId);
    if (!_isSessionCurrent(epoch, activeClient)) return;
    await pollLibraryUpdateStatus();
  }

  Future<void> stopLibraryUpdate() async {
    _requireConnected();
    final epoch = _connectionEpoch;
    final activeClient = client;
    _updatePollTimer?.cancel();
    _updatePollTimer = null;
    _wasLibraryUpdating = false;
    _updatePollFailures = 0;
    await activeClient.stopLibraryUpdate();
    if (!_isSessionCurrent(epoch, activeClient)) return;
    libraryUpdating = false;
    notifyListeners();
  }

  Future<void> pollLibraryUpdateStatus() async {
    if (!status.connected) return;
    final epoch = _connectionEpoch;
    final activeClient = client;
    try {
      final res = await activeClient.getLibraryUpdateProgress();
      if (!_isSessionCurrent(epoch, activeClient)) return;
      _updatePollFailures = 0;
      final wasRunning = _wasLibraryUpdating;
      final changed = libraryUpdating != res.$1 ||
          libraryUpdateFinished != res.$2 ||
          libraryUpdateTotal != res.$3;
      libraryUpdating = res.$1;
      libraryUpdateFinished = res.$2;
      libraryUpdateTotal = res.$3;
      if (changed) notifyListeners();
      if (libraryUpdating) {
        _wasLibraryUpdating = true;
        _updatePollTimer?.cancel();
        _updatePollTimer = Timer(const Duration(seconds: 2), () {
          _updatePollTimer = null;
          if (!_isSessionCurrent(epoch, activeClient) || !status.connected) {
            return;
          }
          pollLibraryUpdateStatus();
        });
      } else {
        _updatePollTimer?.cancel();
        _updatePollTimer = null;
        if (wasRunning) {
          _wasLibraryUpdating = false;
          await Future.wait([refreshUpdates(), refreshLibrary()]);
          if (!_isSessionCurrent(epoch, activeClient)) return;
          if (enableUpdateNotifications && Platform.isWindows) {
            final newUpdates = updates
                .where((c) =>
                    !_preUpdateChapterIds.contains(c.id) &&
                    !isMangaHiddenLocked(c.mangaId, c.manga))
                .toList();
            final newTitles = <String>[];
            final seenTitles = <String>{};
            for (final ch in newUpdates) {
              final title = ch.manga?.title ?? '';
              if (title.isNotEmpty && seenTitles.add(title)) {
                newTitles.add(title);
              }
            }
            final visibleErrors = updateErrors
                .where((e) => !isMangaHiddenLocked(e.manga.id, e.manga))
                .toList();
            unawaited(
              SuwayomiWinNotify.showLibraryUpdateSummary(
                newChaptersCount: newUpdates.length,
                newMangaTitles: hideNotificationContent ? const [] : newTitles,
                errorCount: visibleErrors.length,
                hideDetails: hideNotificationContent,
              ),
            );
          }
        }
      }
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) return;
      _updatePollFailures++;
      if (_updatePollFailures >= 5) {
        _updatePollTimer?.cancel();
        _updatePollTimer = null;
        libraryUpdating = false;
        _wasLibraryUpdating = false;
        lastError = '检查书架更新进度连续失败：$e';
        notifyListeners();
      } else {
        _updatePollTimer?.cancel();
        _updatePollTimer = Timer(const Duration(seconds: 3), () {
          _updatePollTimer = null;
          if (!_isSessionCurrent(epoch, activeClient) || !status.connected) {
            return;
          }
          pollLibraryUpdateStatus();
        });
      }
    }
  }

  Future<int> clearHistory({List<int>? chapterIds, int? mangaId}) async {
    _requireConnected();
    final epoch = _connectionEpoch;
    final activeClient = client;
    final cleared = await activeClient.clearHistory(
      chapterIds: chapterIds,
      mangaId: mangaId,
    );
    if (!_isSessionCurrent(epoch, activeClient)) return cleared;
    await refreshHistory();
    return cleared;
  }

  Future<void> toggleSourcePinned(SuwayomiSource source) async {
    _requireConnected();
    final epoch = _connectionEpoch;
    final activeClient = client;
    final next = !source.isPinned;
    await activeClient.setSourcePinned(source.id, next);
    if (!_isSessionCurrent(epoch, activeClient)) return;
    sources = sources
        .map((s) => s.id == source.id ? s.copyWith(isPinned: next) : s)
        .toList();
    notifyListeners();
  }

  Future<SuwayomiExtensionActionResult> updateAllExtensionsResult() async {
    if (!status.connected) {
      lastError = '未连接到服务器';
      notifyListeners();
      return const SuwayomiExtensionActionResult(
        installed: false,
        refreshed: false,
        message: '批量更新失败：未连接到服务器',
      );
    }
    final targets =
        extensions.where((e) => e.hasUpdate).map((e) => e.pkgName).toList();
    if (targets.isEmpty) {
      return const SuwayomiExtensionActionResult(
        installed: false,
        refreshed: true,
        message: '没有可更新的扩展',
      );
    }
    final epoch = _connectionEpoch;
    final activeClient = client;
    _startRefresh();
    try {
      await activeClient.updateExtensionsBatch(targets);
      if (!_isSessionCurrent(epoch, activeClient)) {
        return const SuwayomiExtensionActionResult(
          installed: true,
          refreshed: false,
          message: '批量更新已取消：服务器连接已切换',
        );
      }
      final refreshed = await refreshBrowse();
      if (!_isSessionCurrent(epoch, activeClient)) {
        return const SuwayomiExtensionActionResult(
          installed: true,
          refreshed: false,
          message: '批量更新已取消：服务器连接已切换',
        );
      }
      if (!refreshed) {
        final err = browseRefreshError ?? lastError ?? '未知错误';
        final msg = '已安装 ${targets.length} 个扩展更新，但图源/扩展列表刷新失败：$err';
        lastError = msg;
        final result = SuwayomiExtensionActionResult(
          installed: true,
          refreshed: false,
          message: msg,
          refreshError: err,
        );
        lastExtensionActionResult = result;
        return result;
      }
      final result = SuwayomiExtensionActionResult(
        installed: true,
        refreshed: true,
        message: '已完成 ${targets.length} 个扩展批量更新',
      );
      lastExtensionActionResult = result;
      return result;
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) {
        return const SuwayomiExtensionActionResult(
          installed: false,
          refreshed: false,
          message: '批量更新已取消：服务器连接已切换',
        );
      }
      lastError = e.toString();
      final result = SuwayomiExtensionActionResult(
        installed: false,
        refreshed: false,
        message: '批量更新失败：$e',
      );
      lastExtensionActionResult = result;
      return result;
    } finally {
      if (_isSessionCurrent(epoch, activeClient)) {
        _endLoad();
        notifyListeners();
      }
    }
  }

  Future<void> updateAllExtensions() async {
    await updateAllExtensionsResult();
  }

  Future<void> refreshHistory() async {
    final epoch = _connectionEpoch;
    final activeClient = client;
    _startRefresh();
    try {
      final nextHistory = await activeClient.getHistory();
      if (!_isSessionCurrent(epoch, activeClient)) return;
      history = nextHistory;
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) return;
      lastError = e.toString();
    } finally {
      if (_isSessionCurrent(epoch, activeClient)) {
        _endLoad();
        notifyListeners();
      }
    }
  }

  Future<bool> refreshBrowse({bool fetchExtensions = false}) async {
    final epoch = _connectionEpoch;
    final activeClient = client;
    _startRefresh();
    try {
      final nextSources = await activeClient.getSources();
      if (!_isSessionCurrent(epoch, activeClient)) return false;
      sources = nextSources;
      if (fetchExtensions) {
        final res = await activeClient.fetchExtensionsWithErrors();
        if (!_isSessionCurrent(epoch, activeClient)) return false;
        extensions = res.$1;
        storeErrors = res.$2;
      } else {
        final nextExtensions = await activeClient.getExtensions(refresh: false);
        if (!_isSessionCurrent(epoch, activeClient)) return false;
        extensions = nextExtensions;
      }
      final nextStores = await activeClient.getExtensionStores();
      if (!_isSessionCurrent(epoch, activeClient)) return false;
      stores = nextStores;
      browseRefreshError = null;
      return true;
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) return false;
      final err = e.toString();
      browseRefreshError = err;
      lastError = err;
      return false;
    } finally {
      if (_isSessionCurrent(epoch, activeClient)) {
        _endLoad();
        notifyListeners();
      }
    }
  }

  String _formatRepoError(Object error) {
    final raw = error.toString();
    final lower = raw.toLowerCase();
    if (lower.contains('sslhandshakeexception') ||
        lower.contains('remote host terminated the handshake') ||
        lower.contains('ssl peer shut down')) {
      return '无法建立安全连接，请确认系统代理已开启并重启本地后端后重试';
    }
    if (lower.contains('http error 404') || lower.contains('status 404')) {
      return '仓库地址返回 404，请确认填写的是有效的 repo.json 或 index.min.json 地址';
    }
    if (lower.contains('unknownhostexception')) {
      return '域名解析失败，请检查网络连接或代理设置';
    }
    if (lower.contains('timeout') || lower.contains('timed out')) {
      return '连接仓库超时，请检查网络或代理设置';
    }
    return raw;
  }

  Future<String> addRepoAndFetch(String url) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return '请输入仓库地址';
    if (!status.connected) {
      lastError = '未连接到服务器';
      notifyListeners();
      return '添加/拉取失败：未连接到服务器';
    }
    final epoch = _connectionEpoch;
    final activeClient = client;
    _startRefresh();
    try {
      final res = await activeClient.addExtensionStoreAndFetch(trimmed);
      if (!_isSessionCurrent(epoch, activeClient)) {
        return '添加/拉取已取消：服务器连接已切换';
      }
      extensions = res.$1;
      storeErrors = res.$2;
      final nextStores = await activeClient.getExtensionStores();
      if (!_isSessionCurrent(epoch, activeClient)) {
        return '添加/拉取已取消：服务器连接已切换';
      }
      stores = nextStores;
      final nextSources = await activeClient.getSources();
      if (!_isSessionCurrent(epoch, activeClient)) {
        return '添加/拉取已取消：服务器连接已切换';
      }
      sources = nextSources;
      if (storeErrors.isNotEmpty) {
        final firstErr = _formatRepoError(storeErrors.first.message);
        return '已拉取 ${extensions.length} 个扩展，但有 ${storeErrors.length} 个仓库报错：$firstErr';
      }
      return '仓库已添加并拉取完成：共 ${extensions.length} 个扩展';
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) {
        return '添加/拉取已取消：服务器连接已切换';
      }
      lastError = e.toString();
      return '添加/拉取失败：${_formatRepoError(e)}';
    } finally {
      if (_isSessionCurrent(epoch, activeClient)) {
        _endLoad();
        notifyListeners();
      }
    }
  }

  Future<void> removeRepo(String indexUrl) async {
    _requireConnected();
    final epoch = _connectionEpoch;
    final activeClient = client;
    await activeClient.removeExtensionStore(indexUrl);
    if (!_isSessionCurrent(epoch, activeClient)) return;
    await refreshBrowse();
  }

  Future<SuwayomiExtensionActionResult> changeExtensionResult(
    String pkgName,
    String action,
  ) async {
    if (!status.connected) {
      lastError = '未连接到服务器';
      notifyListeners();
      return const SuwayomiExtensionActionResult(
        installed: false,
        refreshed: false,
        message: '操作失败：未连接到服务器',
      );
    }
    final epoch = _connectionEpoch;
    final activeClient = client;
    busyExtensionPkgs.add(pkgName);
    lastError = null;
    browseRefreshError = null;
    notifyListeners();
    try {
      final updated = await activeClient.changeExtension(pkgName, action);
      if (!_isSessionCurrent(epoch, activeClient)) {
        return const SuwayomiExtensionActionResult(
          installed: true,
          refreshed: false,
          message: '操作已取消：服务器连接已切换',
        );
      }
      final verb = switch (action) {
        'install' => '安装',
        'update' => '更新',
        'uninstall' => '卸载',
        _ => '操作',
      };
      final displayName = updated?.name ?? pkgName;
      String? refreshErr;
      try {
        if (updated != null) {
          final idx = extensions.indexWhere((e) => e.pkgName == pkgName);
          if (idx >= 0) {
            extensions = List<SuwayomiExtension>.from(extensions)
              ..[idx] = updated;
          }
        } else {
          final nextExtensions =
              await activeClient.getExtensions(refresh: false);
          if (!_isSessionCurrent(epoch, activeClient)) {
            return const SuwayomiExtensionActionResult(
              installed: true,
              refreshed: false,
              message: '操作已取消：服务器连接已切换',
            );
          }
          extensions = nextExtensions;
        }
        final nextSources = await activeClient.getSources();
        if (!_isSessionCurrent(epoch, activeClient)) {
          return const SuwayomiExtensionActionResult(
            installed: true,
            refreshed: false,
            message: '操作已取消：服务器连接已切换',
          );
        }
        sources = nextSources;
        browseRefreshError = null;
      } catch (e) {
        if (!_isSessionCurrent(epoch, activeClient)) {
          return const SuwayomiExtensionActionResult(
            installed: true,
            refreshed: false,
            message: '操作已取消：服务器连接已切换',
          );
        }
        refreshErr = e.toString();
        browseRefreshError = refreshErr;
        lastError = '已$verb $displayName，但图源/扩展列表刷新失败：$refreshErr';
      }
      busyExtensionPkgs.remove(pkgName);
      final result = refreshErr != null
          ? SuwayomiExtensionActionResult(
              installed: true,
              refreshed: false,
              message: '已$verb $displayName，但图源/扩展列表刷新失败：$refreshErr',
              refreshError: refreshErr,
            )
          : SuwayomiExtensionActionResult(
              installed: true,
              refreshed: true,
              message: '$displayName：$verb完成',
            );
      lastExtensionActionResult = result;
      notifyListeners();
      return result;
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) {
        return const SuwayomiExtensionActionResult(
          installed: false,
          refreshed: false,
          message: '操作已取消：服务器连接已切换',
        );
      }
      lastError = e.toString();
      busyExtensionPkgs.remove(pkgName);
      final result = SuwayomiExtensionActionResult(
        installed: false,
        refreshed: false,
        message: '操作失败：$e',
      );
      lastExtensionActionResult = result;
      notifyListeners();
      return result;
    }
  }

  Future<String?> changeExtension(String pkgName, String action) async {
    final result = await changeExtensionResult(pkgName, action);
    return result.installed ? result.message : null;
  }

  Future<SuwayomiExtensionActionResult> convertAndInstallApkResult(
    String apkPath,
  ) async {
    if (!status.connected) {
      lastError = '未连接到服务器';
      notifyListeners();
      return const SuwayomiExtensionActionResult(
        installed: false,
        refreshed: false,
        message: 'APK 转换失败：未连接到服务器',
      );
    }
    final epoch = _connectionEpoch;
    final activeClient = client;
    _startRefresh();
    try {
      final result = await activeClient.convertAndInstallApkAsJar(apkPath);
      if (!_isSessionCurrent(epoch, activeClient)) {
        return const SuwayomiExtensionActionResult(
          installed: true,
          refreshed: false,
          message: 'APK 转换已取消：服务器连接已切换',
        );
      }
      lastJarInstall = result;
      final refreshed = await refreshBrowse();
      if (!_isSessionCurrent(epoch, activeClient)) {
        return const SuwayomiExtensionActionResult(
          installed: true,
          refreshed: false,
          message: 'APK 转换已取消：服务器连接已切换',
        );
      }
      if (!refreshed) {
        final err = browseRefreshError ?? lastError ?? '未知错误';
        final msg = '已安装 ${result.jarFileName}，但图源/扩展列表刷新失败：$err';
        lastError = msg;
        final actionResult = SuwayomiExtensionActionResult(
          installed: true,
          refreshed: false,
          message: msg,
          refreshError: err,
        );
        lastExtensionActionResult = actionResult;
        return actionResult;
      }
      final actionResult = SuwayomiExtensionActionResult(
        installed: true,
        refreshed: true,
        message:
            '已转换并安装 ${result.jarFileName}（${result.sourceCount} 个图源，SHA-256 ${result.sha256.substring(0, result.sha256.length.clamp(0, 12))}…）',
      );
      lastExtensionActionResult = actionResult;
      return actionResult;
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) {
        return const SuwayomiExtensionActionResult(
          installed: false,
          refreshed: false,
          message: 'APK 转换已取消：服务器连接已切换',
        );
      }
      lastError = e.toString();
      final actionResult = SuwayomiExtensionActionResult(
        installed: false,
        refreshed: false,
        message: 'APK 转换失败：$e',
      );
      lastExtensionActionResult = actionResult;
      return actionResult;
    } finally {
      if (_isSessionCurrent(epoch, activeClient)) {
        _endLoad();
        notifyListeners();
      }
    }
  }

  Future<String> convertAndInstallApk(String apkPath) async {
    final result = await convertAndInstallApkResult(apkPath);
    return result.message;
  }

  Future<SuwayomiExtensionActionResult> installJarFileResult(
    String jarPath,
  ) async {
    if (!status.connected) {
      lastError = '未连接到服务器';
      notifyListeners();
      return const SuwayomiExtensionActionResult(
        installed: false,
        refreshed: false,
        message: 'JAR 安装失败：未连接到服务器',
      );
    }
    final epoch = _connectionEpoch;
    final activeClient = client;
    _startRefresh();
    try {
      final name = await activeClient.installExternalJar(jarPath);
      if (!_isSessionCurrent(epoch, activeClient)) {
        return const SuwayomiExtensionActionResult(
          installed: true,
          refreshed: false,
          message: 'JAR 安装已取消：服务器连接已切换',
        );
      }
      final refreshed = await refreshBrowse();
      if (!_isSessionCurrent(epoch, activeClient)) {
        return const SuwayomiExtensionActionResult(
          installed: true,
          refreshed: false,
          message: 'JAR 安装已取消：服务器连接已切换',
        );
      }
      if (!refreshed) {
        final err = browseRefreshError ?? lastError ?? '未知错误';
        final msg = '已安装 $name，但图源/扩展列表刷新失败：$err';
        lastError = msg;
        final actionResult = SuwayomiExtensionActionResult(
          installed: true,
          refreshed: false,
          message: msg,
          refreshError: err,
        );
        lastExtensionActionResult = actionResult;
        return actionResult;
      }
      final actionResult = SuwayomiExtensionActionResult(
        installed: true,
        refreshed: true,
        message: '已安装通用扩展 JAR：$name',
      );
      lastExtensionActionResult = actionResult;
      return actionResult;
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) {
        return const SuwayomiExtensionActionResult(
          installed: false,
          refreshed: false,
          message: 'JAR 安装已取消：服务器连接已切换',
        );
      }
      lastError = e.toString();
      final actionResult = SuwayomiExtensionActionResult(
        installed: false,
        refreshed: false,
        message: 'JAR 安装失败：$e',
      );
      lastExtensionActionResult = actionResult;
      return actionResult;
    } finally {
      if (_isSessionCurrent(epoch, activeClient)) {
        _endLoad();
        notifyListeners();
      }
    }
  }

  Future<String> installJarFile(String jarPath) async {
    final result = await installJarFileResult(jarPath);
    return result.message;
  }

  Future<JarExportResult> exportExtensionToJar(
    String pkgName, {
    String? savePath,
  }) async {
    _requireConnected();
    final epoch = _connectionEpoch;
    final activeClient = client;
    final exported = await activeClient.exportExtensionJar(pkgName);
    if (savePath != null &&
        savePath.isNotEmpty &&
        _isSessionCurrent(epoch, activeClient)) {
      await activeClient.downloadExtensionJar(exported.downloadUrl, savePath);
    }
    return exported;
  }

  Future<void> refreshDownloads({bool background = false}) async {
    final epoch = _connectionEpoch;
    final activeClient = client;
    try {
      final res = await activeClient.getDownloadStatus();
      if (!_isSessionCurrent(epoch, activeClient)) return;
      final diff = _compareQueue(res.$2);
      if (background && !diff.changed && downloaderRunning == res.$1) return;
      downloaderRunning = res.$1;
      downloadQueue = res.$2;
      if (diff.removed) {
        downloadVersion++;
        unawaited(refreshDownloadedChapters());
      }
      if (background) {
        _notifyProgress();
      } else {
        notifyListeners();
      }
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) return;
      lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> refreshDownloadedChapters() {
    final existing = _downloadedChaptersInFlight;
    if (existing != null) return existing;
    final epoch = _connectionEpoch;
    final activeClient = client;
    final future = _doRefreshDownloadedChapters(epoch, activeClient);
    _downloadedChaptersInFlight = future;
    return future.whenComplete(() {
      if (identical(_downloadedChaptersInFlight, future)) {
        _downloadedChaptersInFlight = null;
      }
    });
  }

  Future<void> _doRefreshDownloadedChapters(
    int epoch,
    SuwayomiClient activeClient,
  ) async {
    try {
      final chapters = await activeClient.getDownloadedChapters();
      if (!_isSessionCurrent(epoch, activeClient)) return;
      downloadedChapters = chapters;
      notifyListeners();
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) return;
      LogManager.addLog(LogLevel.warning, 'Suwayomi', '拉取已下载章节失败: $e');
    }
  }

  Future<void> refreshDownloadSettings() async {
    final epoch = _connectionEpoch;
    final activeClient = client;
    try {
      final res = await activeClient.getDownloadSettings();
      if (!_isSessionCurrent(epoch, activeClient)) return;
      backendDownloadsPath = res.$1;
      backendDownloadAsCbz = res.$2;
      notifyListeners();
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) return;
      LogManager.addLog(LogLevel.warning, 'Suwayomi', '读取下载设置失败: $e');
    }
  }

  Future<void> updateDownloadSettings({
    String? downloadsPath,
    bool? downloadAsCbz,
  }) async {
    _requireConnected();
    final epoch = _connectionEpoch;
    final activeClient = client;
    final res = await activeClient.updateDownloadSettings(
      downloadsPath: downloadsPath,
      downloadAsCbz: downloadAsCbz,
    );
    if (!_isSessionCurrent(epoch, activeClient)) return;
    backendDownloadsPath = res.$1;
    backendDownloadAsCbz = res.$2;
    notifyListeners();
  }

  Future<void> enqueueDownloads(List<int> chapterIds) async {
    _requireConnected();
    if (chapterIds.isEmpty) return;
    final epoch = _connectionEpoch;
    final activeClient = client;
    final res = await activeClient.enqueueDownloads(chapterIds);
    if (!_isSessionCurrent(epoch, activeClient)) return;
    downloaderRunning = res.$1;
    downloadQueue = res.$2;
    notifyListeners();
    _ensureDownloadPolling();
  }

  Future<void> dequeueDownload(int chapterId) async {
    _requireConnected();
    final epoch = _connectionEpoch;
    final activeClient = client;
    final res = await activeClient.dequeueDownload(chapterId);
    if (!_isSessionCurrent(epoch, activeClient)) return;
    downloaderRunning = res.$1;
    downloadQueue = res.$2;
    notifyListeners();
  }

  Future<void> reorderDownload(int chapterId, int to) async {
    _requireConnected();
    final epoch = _connectionEpoch;
    final activeClient = client;
    final res = await activeClient.reorderChapterDownload(chapterId, to);
    if (!_isSessionCurrent(epoch, activeClient)) return;
    downloaderRunning = res.$1;
    downloadQueue = res.$2;
    notifyListeners();
  }

  Future<void> deleteDownloadedChapters(List<int> chapterIds) async {
    _requireConnected();
    if (chapterIds.isEmpty) return;
    final epoch = _connectionEpoch;
    final activeClient = client;
    await activeClient.deleteDownloadedChapters(chapterIds);
    if (!_isSessionCurrent(epoch, activeClient)) return;
    downloadVersion++;
    await refreshDownloadedChapters();
  }

  Future<void> startDownloader() async {
    _requireConnected();
    final epoch = _connectionEpoch;
    final activeClient = client;
    final res = await activeClient.startDownloader();
    if (!_isSessionCurrent(epoch, activeClient)) return;
    downloaderRunning = res.$1;
    downloadQueue = res.$2;
    notifyListeners();
    _ensureDownloadPolling();
  }

  Future<void> stopDownloader() async {
    _requireConnected();
    final epoch = _connectionEpoch;
    final activeClient = client;
    final res = await activeClient.stopDownloader();
    if (!_isSessionCurrent(epoch, activeClient)) return;
    downloaderRunning = res.$1;
    downloadQueue = res.$2;
    notifyListeners();
  }

  Future<void> clearDownloader() async {
    _requireConnected();
    final epoch = _connectionEpoch;
    final activeClient = client;
    final res = await activeClient.clearDownloader();
    if (!_isSessionCurrent(epoch, activeClient)) return;
    downloaderRunning = res.$1;
    downloadQueue = res.$2;
    notifyListeners();
  }

  Future<void> setBrowseHideFeedTab(bool value) async {
    browseHideFeedTab = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_browse_hide_feed_tab', value);
    notifyListeners();
  }

  Future<void> setBrowseFeedTabFirst(bool value) async {
    browseFeedTabFirst = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_browse_feed_tab_first', value);
    notifyListeners();
  }

  Future<void> setBrowseHideInLibrarySources(bool value) async {
    browseHideInLibrarySources = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_browse_hide_in_library_sources', value);
    notifyListeners();
  }

  Future<void> setBrowseShowRecommendations(bool value) async {
    browseShowRecommendations = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_browse_show_recommendations', value);
    notifyListeners();
  }

  Future<void> setLibraryDefaultCategoryId(int? value) async {
    libraryDefaultCategoryId = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('suwayomi_lib_default_category_id', value ?? -1);
    notifyListeners();
  }

  Future<void> setLibraryAutoFetchOnAdd(bool value) async {
    libraryAutoFetchOnAdd = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_lib_auto_fetch_on_add', value);
    notifyListeners();
  }

  Future<void> setLibraryPerCategorySort(bool value) async {
    libraryPerCategorySort = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_lib_per_category_sort', value);
    notifyListeners();
  }

  (String, bool)? getCategorySortPref(int? catId) {
    final raw = categorySortPrefs[catId?.toString() ?? 'all'];
    if (raw == null || !raw.contains(':')) return null;
    final parts = raw.split(':');
    if (parts.length != 2 || parts[0].isEmpty) return null;
    return (parts[0], parts[1] == '1');
  }

  Future<void> setCategorySortPref(
    int? catId,
    String sortBy,
    bool desc,
  ) async {
    final key = catId?.toString() ?? 'all';
    categorySortPrefs[key] = '$sortBy:${desc ? '1' : '0'}';
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'suwayomi_lib_category_sorts',
      jsonEncode(categorySortPrefs),
    );
  }

  Future<void> setDownloadAutoDeleteMode(int value) async {
    downloadAutoDeleteMode = value.clamp(0, 3);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('suwayomi_dl_auto_delete_mode', downloadAutoDeleteMode);
    notifyListeners();
  }

  Future<void> setDownloadDeleteOnManualRead(bool value) async {
    downloadDeleteOnManualRead = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_dl_delete_on_manual_read', value);
    notifyListeners();
  }

  Future<void> setDownloadAllowDeleteBookmarked(bool value) async {
    downloadAllowDeleteBookmarked = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_dl_allow_delete_bookmarked', value);
    notifyListeners();
  }

  Future<void> setDownloadReadAheadCount(int value) async {
    downloadReadAheadCount = value.clamp(0, 5);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('suwayomi_dl_read_ahead_count', downloadReadAheadCount);
    notifyListeners();
  }

  Future<void> setTrackAutoOpenOnAdd(bool value) async {
    trackAutoOpenOnAdd = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_track_auto_open_on_add', value);
    notifyListeners();
  }

  Future<void> setTrackAutoSyncAfterRead(bool value) async {
    trackAutoSyncAfterRead = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_track_auto_sync_after_read', value);
    notifyListeners();
  }

  Future<void> setTrackSyncOnManualRead(bool value) async {
    trackSyncOnManualRead = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_track_sync_on_manual_read', value);
    notifyListeners();
  }

  Future<void> syncMangaTrackersProgress(
    int mangaId,
    double chapterNumber,
  ) async {
    if (!status.connected || incognitoMode || chapterNumber <= 0) return;
    if (isMangaHiddenLocked(mangaId)) return;
    final epoch = _connectionEpoch;
    final activeClient = client;
    try {
      final data = await activeClient.execute(
        '''
        query MangaTrackProgress(\$id: Int!) {
          manga(id: \$id) {
            trackRecords {
              nodes {
                id
                lastChapterRead
              }
            }
          }
        }
        ''',
        variables: {'id': mangaId},
      );
      if (!_isSessionCurrent(epoch, activeClient)) return;
      final nodes =
          ((data['manga'] as Map<String, dynamic>?)?['trackRecords']
                  as Map<String, dynamic>?)?['nodes'] as List<dynamic>? ??
              const [];
      for (final item in nodes) {
        if (!_isSessionCurrent(epoch, activeClient)) return;
        final record = item as Map<String, dynamic>;
        final id = (record['id'] as num?)?.toInt();
        final last = (record['lastChapterRead'] as num?)?.toDouble() ?? 0;
        if (id == null || chapterNumber <= last) continue;
        await activeClient.execute(
          '''
          mutation UpdateTrack(\$input: UpdateTrackInput!) {
            updateTrack(input: \$input) {
              trackRecord { id }
            }
          }
          ''',
          variables: {
            'input': {
              'recordId': id,
              'lastChapterRead': chapterNumber,
            },
          },
        );
      }
    } catch (_) {}
  }

  void reportProgressSaveFailure(Object error) {
    lastError = '阅读进度保存失败，翻页或退出阅读器时会再次提交。$error';
    notifyListeners();
  }

  void reportChapterSaveFailure(Object error) {
    lastError = '未确认已读状态，已保留下载。再次阅读末页可重试。$error';
    notifyListeners();
  }

  Future<void> handleChaptersMarkedRead(
    List<SuwayomiChapter> chapters, {
    required bool manual,
    List<SuwayomiChapter>? deleteTargetsOverride,
  }) async {
    if (!status.connected) return;
    if (chapters.isEmpty && (deleteTargetsOverride?.isEmpty ?? true)) return;
    final epoch = _connectionEpoch;
    final activeClient = client;
    final shouldDelete = (manual && downloadDeleteOnManualRead) ||
        (!manual && downloadAutoDeleteMode > 0);
    if (shouldDelete) {
      final targets = deleteTargetsOverride ?? chapters;
      final ids = targets
          .where((c) =>
              c.isDownloaded &&
              (downloadAllowDeleteBookmarked || !c.isBookmarked))
          .map((c) => c.id)
          .toList();
      if (ids.isNotEmpty) {
        try {
          await activeClient.deleteDownloadedChapters(ids);
          if (!_isSessionCurrent(epoch, activeClient)) return;
          downloadVersion++;
          await refreshDownloadedChapters();
        } catch (_) {}
      }
    }
    if (!_isSessionCurrent(epoch, activeClient)) return;
    final shouldSyncTrack = !incognitoMode &&
        ((manual && trackSyncOnManualRead) ||
            (!manual && trackAutoSyncAfterRead));
    if (shouldSyncTrack) {
      final maxByManga = <int, double>{};
      for (final ch in chapters) {
        if (ch.chapterNumber <= 0) continue;
        final prev = maxByManga[ch.mangaId] ?? 0;
        if (ch.chapterNumber > prev) maxByManga[ch.mangaId] = ch.chapterNumber;
      }
      for (final entry in maxByManga.entries) {
        if (!_isSessionCurrent(epoch, activeClient)) return;
        await syncMangaTrackersProgress(entry.key, entry.value);
      }
    }
  }

  Future<void> triggerReadAheadDownloads(
    List<SuwayomiChapter> sortedChapters,
    int currentIndex,
  ) async {
    if (!status.connected || downloadReadAheadCount <= 0 || incognitoMode) {
      return;
    }
    final ids = <int>[];
    for (var i = currentIndex + 1;
        i < sortedChapters.length && ids.length < downloadReadAheadCount;
        i++) {
      final ch = sortedChapters[i];
      if (!ch.isDownloaded && !ch.isRead) {
        ids.add(ch.id);
      }
    }
    if (ids.isEmpty) return;
    try {
      await enqueueDownloads(ids);
    } catch (_) {}
  }

  Future<void> applyPostAddToLibraryAutomation(int mangaId) async {
    if (!status.connected) return;
    final epoch = _connectionEpoch;
    final activeClient = client;
    final defaultCatId = libraryDefaultCategoryId;
    if (defaultCatId != null && categories.any((c) => c.id == defaultCatId)) {
      try {
        await activeClient.updateMangaCategories(mangaId, [defaultCatId]);
      } catch (_) {}
    }
    if (!_isSessionCurrent(epoch, activeClient)) return;
    if (libraryAutoFetchOnAdd) {
      try {
        await activeClient.getMangaDetail(mangaId, refreshFromSource: true);
      } catch (_) {}
    }
  }

  // ---- Privacy / App Lock ----
  static String hashAppPin(String pin) =>
      sha256.convert(utf8.encode('yomihime_lock_v1:$pin')).toString();

  Future<void> enableAppLock(String pin) async {
    appLockPinHash = hashAppPin(pin);
    appLockEnabled = true;
    appUnlocked = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_app_lock_enabled', true);
    await prefs.setString('suwayomi_app_lock_pin_hash', appLockPinHash);
    notifyListeners();
  }

  Future<void> disableAppLock() async {
    appLockEnabled = false;
    appLockPinHash = '';
    appUnlocked = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_app_lock_enabled', false);
    await prefs.remove('suwayomi_app_lock_pin_hash');
    notifyListeners();
  }

  bool verifyAppLockPin(String pin) {
    if (appLockPinHash.isEmpty) return false;
    return hashAppPin(pin) == appLockPinHash;
  }

  bool unlockAppWithPin(String pin) {
    if (!verifyAppLockPin(pin)) return false;
    appUnlocked = true;
    notifyListeners();
    return true;
  }

  void lockAppNow() {
    if (!appLockEnabled || appLockPinHash.isEmpty) return;
    appUnlocked = false;
    notifyListeners();
  }

  Future<void> setHideNotificationContent(bool value) async {
    hideNotificationContent = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_hide_notification_content', value);
    notifyListeners();
  }

  Future<void> setPrivacySendCrashLogs(bool value) async {
    privacySendCrashLogs = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_privacy_send_crash_logs', value);
    notifyListeners();
  }

  // ---- WebDAV & Storage ----
  Future<void> saveWebDavConfig({
    required String url,
    required String username,
    required String password,
    required String folder,
    int? autoSyncHours,
    bool? showProgress,
  }) async {
    webdavUrl = url.trim();
    webdavUsername = username.trim();
    webdavPassword = password;
    webdavFolder = folder.trim().isEmpty ? 'Yomihime' : folder.trim();
    if (autoSyncHours != null) webdavAutoSyncHours = autoSyncHours;
    if (showProgress != null) webdavShowProgress = showProgress;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('suwayomi_webdav_url', webdavUrl);
    await prefs.setString('suwayomi_webdav_username', webdavUsername);
    await prefs.setString('suwayomi_webdav_password', webdavPassword);
    await prefs.setString('suwayomi_webdav_folder', webdavFolder);
    await prefs.setInt('suwayomi_webdav_sync_hours', webdavAutoSyncHours);
    await prefs.setBool('suwayomi_webdav_show_progress', webdavShowProgress);
    notifyListeners();
  }

  void setWebDavSyncing(bool value, [String? status]) {
    webdavSyncing = value;
    if (status != null) webdavLastStatus = status;
    notifyListeners();
  }

  Future<void> recordWebDavSyncResult(
    String status, {
    required bool success,
  }) async {
    webdavLastStatus = status;
    if (success) {
      webdavLastSyncMs = DateTime.now().millisecondsSinceEpoch;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('suwayomi_webdav_last_sync_ms', webdavLastSyncMs);
    }
    notifyListeners();
  }

  Future<void> setAutoBackupHours(int hours) async {
    autoBackupHours = hours;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('suwayomi_auto_backup_hours', hours);
    notifyListeners();
  }

  Future<void> setClearChapterCacheOnStart(bool value) async {
    clearChapterCacheOnStart = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_clear_cache_on_start', value);
    notifyListeners();
  }

  Future<String> runLocalAutoBackup({bool force = false}) async {
    _requireConnected();
    final epoch = _connectionEpoch;
    final activeClient = client;
    final now = DateTime.now();
    if (!force && autoBackupHours > 0 && lastAutoBackupMs > 0) {
      final elapsedHours =
          now.millisecondsSinceEpoch - lastAutoBackupMs;
      if (elapsedHours < autoBackupHours * 3600 * 1000) {
        return '';
      }
    }
    final dir = await Directory(autoBackupsDir).create(recursive: true);
    String pad(int n) => n.toString().padLeft(2, '0');
    final fileName =
        'auto_${now.year}${pad(now.month)}${pad(now.day)}_${pad(now.hour)}${pad(now.minute)}${pad(now.second)}.tachibk';
    final savePath = '${dir.path}${Platform.pathSeparator}$fileName';
    final url = await activeClient.createBackupUrl();
    if (!_isSessionCurrent(epoch, activeClient)) {
      throw StateError('服务器连接已切换');
    }
    await activeClient.downloadBackupFile(url, savePath);
    if (!_isSessionCurrent(epoch, activeClient)) {
      throw StateError('服务器连接已切换');
    }
    // Keep only latest 5 auto backups
    final autoName = RegExp(r'^auto_\d{8}_\d{6}\.tachibk$');
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => autoName.hasMatch(p.basename(f.path)))
        .toList()
      ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    for (final old in files.skip(5)) {
      try {
        await old.delete();
      } catch (_) {}
    }
    lastAutoBackupMs = now.millisecondsSinceEpoch;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('suwayomi_last_auto_backup_ms', lastAutoBackupMs);
    notifyListeners();
    return savePath;
  }

  // ---- Advanced ----
  Future<void> _syncUserAgentToBackend({
    required int epoch,
    required SuwayomiClient activeClient,
    bool notify = true,
  }) async {
    try {
      await activeClient.setDefaultUserAgent(
        userAgent: customUserAgent,
        forceOverride: forceOverrideUserAgent,
      );
      if (!_isSessionCurrent(epoch, activeClient)) return;
      if (lastUserAgentSyncError != null) {
        lastUserAgentSyncError = null;
        if (notify) notifyListeners();
      }
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) return;
      lastUserAgentSyncError = e.toString();
      LogManager.addLog(
        LogLevel.warning,
        'Suwayomi',
        '同步自定义 User-Agent 到后端失败: $e',
      );
      if (notify) notifyListeners();
    }
  }

  Future<void> setCustomUserAgent(String value) async {
    customUserAgent = value.trim();
    customGlobalUA = customUserAgent;
    client.customUserAgent = customUserAgent;
    final epoch = _connectionEpoch;
    final activeClient = client;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('suwayomi_custom_user_agent', customUserAgent);
    if (!_isSessionCurrent(epoch, activeClient)) return;
    if (status.connected) {
      await _syncUserAgentToBackend(
        epoch: epoch,
        activeClient: activeClient,
        notify: false,
      );
      if (!_isSessionCurrent(epoch, activeClient)) return;
    } else {
      lastUserAgentSyncError = null;
    }
    notifyListeners();
  }

  Future<void> setForceOverrideUserAgent(bool value) async {
    forceOverrideUserAgent = value;
    final epoch = _connectionEpoch;
    final activeClient = client;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_force_override_user_agent', value);
    if (!_isSessionCurrent(epoch, activeClient)) return;
    if (status.connected) {
      await _syncUserAgentToBackend(
        epoch: epoch,
        activeClient: activeClient,
        notify: false,
      );
      if (!_isSessionCurrent(epoch, activeClient)) return;
    } else {
      lastUserAgentSyncError = null;
    }
    notifyListeners();
  }

  Future<void> _syncCloudflarePolicyToBackend({
    required int epoch,
    required SuwayomiClient activeClient,
    bool notify = true,
  }) async {
    try {
      await activeClient.setCloudflarePolicy(
        conservativeMode: cloudflareConservativeMode,
        minIntervalMs: cloudflareMinIntervalMs,
        throttleImages: cloudflareThrottleImages,
      );
      if (!_isSessionCurrent(epoch, activeClient)) return;
      if (lastCloudflarePolicySyncError != null) {
        lastCloudflarePolicySyncError = null;
        if (notify) notifyListeners();
      }
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) return;
      lastCloudflarePolicySyncError = e.toString();
      LogManager.addLog(
        LogLevel.warning,
        'Suwayomi',
        '同步 Cloudflare 保守请求策略到后端失败: $e',
      );
      if (notify) notifyListeners();
    }
  }

  Future<void> setCloudflarePolicy({
    bool? conservativeMode,
    int? minIntervalMs,
    bool? throttleImages,
  }) async {
    if (conservativeMode != null) {
      cloudflareConservativeMode = conservativeMode;
    }
    if (minIntervalMs != null) {
      cloudflareMinIntervalMs = minIntervalMs.clamp(0, 5000);
    }
    if (throttleImages != null) {
      cloudflareThrottleImages = throttleImages;
    }
    final epoch = _connectionEpoch;
    final activeClient = client;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(
      'suwayomi_cf_conservative_mode',
      cloudflareConservativeMode,
    );
    await prefs.setInt(
      'suwayomi_cf_min_interval_ms',
      cloudflareMinIntervalMs,
    );
    await prefs.setBool(
      'suwayomi_cf_throttle_images',
      cloudflareThrottleImages,
    );
    if (!_isSessionCurrent(epoch, activeClient)) return;
    if (status.connected) {
      await _syncCloudflarePolicyToBackend(
        epoch: epoch,
        activeClient: activeClient,
        notify: false,
      );
      if (!_isSessionCurrent(epoch, activeClient)) return;
    } else {
      lastCloudflarePolicySyncError = null;
    }
    notifyListeners();
  }

  void _scheduleDownloadFinishedNotification() {
    if (!Platform.isWindows || !downloadNotifyOnComplete) return;
    _pendingDownloadFinishedCount++;
    _downloadCompleteNotifyTimer?.cancel();
    _downloadCompleteNotifyTimer = Timer(const Duration(seconds: 3), () {
      final count = _pendingDownloadFinishedCount;
      _pendingDownloadFinishedCount = 0;
      if (count <= 0 || !downloadNotifyOnComplete) return;
      final remaining = downloadQueue
          .where((item) =>
              item.state.toUpperCase() != 'ERROR' &&
              !isMangaHiddenLocked(item.mangaId))
          .length;
      final body = remaining == 0
          ? '已完成 $count 个章节下载'
          : '已完成 $count 个章节下载，队列剩余 $remaining 项';
      unawaited(SuwayomiWinNotify.show(title: 'Yomihime 下载', body: body));
    });
  }

  /// Preview helper mirroring backend `DownloadPathSettings` rules.
  String previewDownloadPath({
    bool? createSourceFolder,
    bool? createMangaFolder,
    String? pathTemplate,
  }) {
    final useSource = createSourceFolder ?? downloadCreateSourceFolder;
    final useManga = createMangaFolder ?? downloadCreateMangaFolder;
    final tpl = (pathTemplate ?? downloadPathTemplate).trim();
    String sanitize(String raw) => raw
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .trim()
        .replaceAll(RegExp(r'^\.+|\.+$'), '')
        .trim();

    if (tpl.isNotEmpty) {
      final values = <String, String>{
        'source': 'ExampleSource',
        'sourceId': '123456',
        'manga': '示例漫画',
        'mangaId': '42',
        'author': '示例作者',
        'chapter': '第12话',
        'chapterId': '108',
        'chapterNumber': '12',
        'scanlator': '汉化组',
        'scanlatorPrefix': '汉化组_',
      };
      final segments = <String>[];
      for (final raw in tpl.replaceAll(r'\', '/').split('/')) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty || trimmed == '.' || trimmed == '..') continue;
        final replaced = trimmed.replaceAllMapped(
          RegExp(r'\{([a-zA-Z0-9_]+)\}'),
          (m) => values[m.group(1)] ?? '',
        );
        final withoutDrive = replaced.replaceFirst(RegExp(r'^[a-zA-Z]:'), '');
        final cleaned = sanitize(withoutDrive);
        if (cleaned.isNotEmpty && cleaned != '.' && cleaned != '..') {
          segments.add(cleaned);
        }
      }
      if (segments.isNotEmpty) return segments.join('/');
    }

    final segments = <String>[];
    if (useSource) segments.add('ExampleSource');
    if (useManga) segments.add('示例漫画');
    segments.add(useManga ? '汉化组_第12话' : '示例漫画 - 汉化组_第12话');
    return segments.join('/');
  }

  Future<void> _syncDownloadPathPolicyToBackend({
    required int epoch,
    required SuwayomiClient activeClient,
    bool notify = true,
  }) async {
    try {
      await activeClient.setDownloadPathPolicy(
        createSourceFolder: downloadCreateSourceFolder,
        createMangaFolder: downloadCreateMangaFolder,
        pathTemplate: downloadPathTemplate,
        includeComicInfo: downloadIncludeComicInfo,
      );
      if (!_isSessionCurrent(epoch, activeClient)) return;
      if (lastDownloadPathPolicySyncError != null) {
        lastDownloadPathPolicySyncError = null;
        if (notify) notifyListeners();
      }
    } catch (e) {
      if (!_isSessionCurrent(epoch, activeClient)) return;
      lastDownloadPathPolicySyncError = e.toString();
      LogManager.addLog(
        LogLevel.warning,
        'Suwayomi',
        '同步下载路径与命名规则到后端失败: $e',
      );
      if (notify) notifyListeners();
    }
  }

  Future<void> setDownloadPathPolicy({
    bool? createSourceFolder,
    bool? createMangaFolder,
    String? pathTemplate,
    bool? includeComicInfo,
  }) async {
    if (createSourceFolder != null) {
      downloadCreateSourceFolder = createSourceFolder;
    }
    if (createMangaFolder != null) {
      downloadCreateMangaFolder = createMangaFolder;
    }
    if (pathTemplate != null) {
      downloadPathTemplate = pathTemplate.trim();
    }
    if (includeComicInfo != null) {
      downloadIncludeComicInfo = includeComicInfo;
    }
    final epoch = _connectionEpoch;
    final activeClient = client;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(
      'suwayomi_dl_create_source_folder',
      downloadCreateSourceFolder,
    );
    await prefs.setBool(
      'suwayomi_dl_create_manga_folder',
      downloadCreateMangaFolder,
    );
    await prefs.setString(
      'suwayomi_dl_path_template',
      downloadPathTemplate,
    );
    await prefs.setBool(
      'suwayomi_dl_include_comic_info',
      downloadIncludeComicInfo,
    );
    if (!_isSessionCurrent(epoch, activeClient)) return;
    if (status.connected) {
      await _syncDownloadPathPolicyToBackend(
        epoch: epoch,
        activeClient: activeClient,
        notify: false,
      );
      if (!_isSessionCurrent(epoch, activeClient)) return;
    } else {
      lastDownloadPathPolicySyncError = null;
    }
    notifyListeners();
  }

  Future<void> setDownloadNotifyOnComplete(bool value) async {
    downloadNotifyOnComplete = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_dl_notify_on_complete', value);
    notifyListeners();
  }

  Future<void> setDohProvider(String value) async {
    dohProvider = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('suwayomi_doh_provider', value);
    notifyListeners();
  }

  Future<void> setLogLevel(int value) async {
    logLevel = value.clamp(0, 2);
    _applyLogLevel();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('suwayomi_log_level', logLevel);
    notifyListeners();
  }

  Future<void> setPreloadCoverColors(bool value) async {
    preloadCoverColors = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_preload_cover_colors', value);
    notifyListeners();
  }

  Future<void> setUpdateTitlesFromSource(bool value) async {
    updateTitlesFromSource = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_update_titles_from_source', value);
    notifyListeners();
  }

  Future<void> setDisableNonAsciiFilenames(bool value) async {
    disableNonAsciiFilenames = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_disable_non_ascii_filenames', value);
    notifyListeners();
  }

  Future<void> setIncludeChapterUrlHash(bool value) async {
    includeChapterUrlHash = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('suwayomi_include_chapter_url_hash', value);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelSessionBackgroundWork();
    super.dispose();
  }
}
