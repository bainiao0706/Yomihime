import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_process.dart';
import 'package:pica_comic/suwayomi/suwayomi_webdav_sync.dart';
import 'package:pica_comic/suwayomi/suwayomi_win_notify.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SuwayomiService extends ChangeNotifier {
  SuwayomiService._();
  static final SuwayomiService instance = SuwayomiService._();

  final SuwayomiProcessManager processManager = SuwayomiProcessManager();

  String serverUrl = 'http://127.0.0.1:4567';
  SuwayomiAuthMode authMode = SuwayomiAuthMode.none;
  String username = '';
  String password = '';
  String jarPath = SuwayomiProcessManager.defaultJarPath;
  String customAppDataDir = '';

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

  Timer? _progressTimer;
  bool _disposed = false;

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

  bool _isLoopbackServerUrl(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        host == '[::1]';
  }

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
    jarPath = prefs.getString('suwayomi_jar_path') ?? jarPath;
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
    customUserAgent = prefs.getString('suwayomi_custom_user_agent') ?? '';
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
        _isLoopbackServerUrl(serverUrl) &&
        File(jarPath).existsSync()) {
      await startManagedServer(jarPath);
    }
    if (status.connected && clearChapterCacheOnStart) {
      unawaited(
        client
            .execute(
              'mutation { clearCachedImages(input: { cachedPages: true, cachedThumbnails: false }) { cachedPages } }',
            )
            .catchError((_) => <String, dynamic>{}),
      );
    }
  }

  void _applyLogLevel() {
    LogManager.logLevelFilter = logLevel;
    LogManager.syncVerboseNetwork(logLevel >= 2);
    LogManager.ignoreLimitation = logLevel >= 2;
  }

  void _rebuildClient() {
    client = SuwayomiClient(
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
    serverUrl = url.trim().isEmpty ? 'http://127.0.0.1:4567' : url.trim();
    authMode = mode;
    username = user.trim();
    password = pass;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('suwayomi_url', serverUrl);
    await prefs.setString('suwayomi_auth_mode', authMode.wireName);
    await prefs.setString('suwayomi_username', username);
    if (password.isEmpty) {
      await prefs.remove('suwayomi_password');
    } else {
      await prefs.setString('suwayomi_password', _encodeLocalSecret(password));
    }
    _rebuildClient();
    await checkConnection();
  }

  Future<void> startManagedServer(String customJarPath) async {
    jarPath = customJarPath.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('suwayomi_jar_path', jarPath);
    try {
      String? httpProxy;
      try {
        httpProxy = await getProxy();
      } catch (_) {}
      await processManager.start(
        jarPath: jarPath,
        rootDir: effectiveServerRootDir,
        port: _serverPort(),
        httpProxy: httpProxy,
      );
      managedNotice = '已启动，正在等待 Suwayomi-Server 就绪…';
      notifyListeners();
      for (var i = 0; i < 25; i++) {
        await Future.delayed(const Duration(seconds: 1));
        if (!processManager.isRunning) {
          managedNotice = '进程已退出，请查看 yomihime-managed-server.log';
          notifyListeners();
          return;
        }
        final ok = await checkConnection();
        if (ok) {
          managedNotice = '后端已就绪 (${status.version})';
          notifyListeners();
          return;
        }
      }
      managedNotice = '等待超时，可稍后点击「测试连接」';
      notifyListeners();
    } catch (e) {
      managedNotice = e.toString();
      notifyListeners();
    }
  }

  Future<void> stopManagedServer() async {
    _maintenanceTimer?.cancel();
    _maintenanceTimer = null;
    await processManager.stop();
    managedNotice = '已停止本地后端';
    status = SuwayomiServerInfo.disconnected;
    notifyListeners();
  }

  Future<bool> checkConnection() async {
    try {
      final info = await client.bootstrap();
      status = info;
      lastError = null;
      notifyListeners();
      await Future.wait([
        refreshLibrary(),
        refreshUpdates(),
        refreshHistory(),
        refreshBrowse(),
        refreshDownloads(),
        refreshDownloadedChapters(),
        refreshDownloadSettings(),
      ]);
      _subscribeDownloads();
      _ensureDownloadPolling();
      _ensureMaintenanceScheduler();
      return true;
    } catch (e) {
      status = SuwayomiServerInfo(
        name: '',
        version: '',
        buildType: '',
        username: '',
        connected: false,
        error: e.toString(),
      );
      lastError = e.toString();
      _maintenanceTimer?.cancel();
      _maintenanceTimer = null;
      notifyListeners();
      return false;
    }
  }

  void _ensureMaintenanceScheduler() {
    _maintenanceTimer?.cancel();
    if (!status.connected) return;
    _maintenanceTimer = Timer.periodic(const Duration(minutes: 30), (_) {
      unawaited(_runScheduledMaintenance());
    });
  }

  Future<void> _runScheduledMaintenance() async {
    if (!status.connected) return;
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
    _downloadSub?.cancel();
    _downloadWsConnected = false;
    _wsFinishedPendingRefresh = false;
    _downloadSub = client.observeDownloads(
      onFinished: (_) {
        _wsFinishedPendingRefresh = true;
        downloadVersion++;
        unawaited(refreshDownloadedChapters());
      },
    ).listen(
      (event) {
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
        _downloadWsConnected = false;
        LogManager.addLog(
            LogLevel.warning, 'Suwayomi', '下载进度 WebSocket 断开，切换为轮询: $e');
        _scheduleWsReconnect();
      },
      onDone: () {
        _downloadWsConnected = false;
        if (status.connected) {
          _scheduleWsReconnect();
        }
      },
    );
  }

  void _scheduleWsReconnect() {
    if (!status.connected) return;
    _wsReconnectTimer?.cancel();
    _wsReconnectTimer = Timer(const Duration(seconds: 5), () {
      if (status.connected && !_downloadWsConnected) {
        _subscribeDownloads();
      }
    });
  }

  void _ensureDownloadPolling() {
    _downloadPollTimer?.cancel();
    _downloadPollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!status.connected) return;
      final hasActive = downloadQueue.any((e) => e.state != 'ERROR');
      if (!_downloadWsConnected && hasActive) {
        unawaited(refreshDownloads(background: true));
      }
    });
  }

  Future<void> refreshLibrary() async {
    _startRefresh();
    try {
      final results = await Future.wait([
        client.getCategories(),
        client.getLibraryMangas(),
      ]);
      categories = results[0] as List<SuwayomiCategory>;
      libraryMangas = results[1] as List<SuwayomiManga>;
    } catch (e) {
      lastError = e.toString();
    } finally {
      _endLoad();
      notifyListeners();
    }
  }

  Future<void> refreshUpdates() async {
    _startRefresh();
    try {
      updates = await client.getRecentUpdates();
      updateErrors = await client.getLibraryUpdateErrors();
    } catch (e) {
      lastError = e.toString();
    } finally {
      _endLoad();
      notifyListeners();
    }
  }

  Future<void> clearUpdateErrors({List<int>? mangaIds}) async {
    try {
      await client.clearLibraryUpdateErrors(mangaIds: mangaIds);
      updateErrors = await client.getLibraryUpdateErrors();
      notifyListeners();
    } catch (e) {
      lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> triggerLibraryUpdate() async {
    _preUpdateChapterIds = updates.map((e) => e.id).toSet();
    _wasLibraryUpdating = true;
    _updatePollFailures = 0;
    await client.triggerLibraryUpdate();
    await pollLibraryUpdateStatus();
  }

  Future<void> triggerCategoryUpdate(int categoryId) async {
    _preUpdateChapterIds = updates.map((e) => e.id).toSet();
    _wasLibraryUpdating = true;
    _updatePollFailures = 0;
    await client.updateCategoryManga(categoryId);
    await pollLibraryUpdateStatus();
  }

  Future<void> stopLibraryUpdate() async {
    _updatePollTimer?.cancel();
    _wasLibraryUpdating = false;
    _updatePollFailures = 0;
    await client.stopLibraryUpdate();
    libraryUpdating = false;
    notifyListeners();
  }

  Future<void> pollLibraryUpdateStatus() async {
    try {
      final res = await client.getLibraryUpdateProgress();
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
          pollLibraryUpdateStatus();
        });
      } else {
        _updatePollTimer?.cancel();
        if (wasRunning) {
          _wasLibraryUpdating = false;
          await Future.wait([refreshUpdates(), refreshLibrary()]);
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
      _updatePollFailures++;
      if (_updatePollFailures >= 5) {
        _updatePollTimer?.cancel();
        libraryUpdating = false;
        _wasLibraryUpdating = false;
        lastError = '检查书架更新进度连续失败：$e';
        notifyListeners();
      } else {
        _updatePollTimer?.cancel();
        _updatePollTimer = Timer(const Duration(seconds: 3), () {
          pollLibraryUpdateStatus();
        });
      }
    }
  }

  Future<int> clearHistory({List<int>? chapterIds, int? mangaId}) async {
    final cleared = await client.clearHistory(
      chapterIds: chapterIds,
      mangaId: mangaId,
    );
    await refreshHistory();
    return cleared;
  }

  Future<void> toggleSourcePinned(SuwayomiSource source) async {
    final next = !source.isPinned;
    await client.setSourcePinned(source.id, next);
    sources = sources
        .map((s) => s.id == source.id ? s.copyWith(isPinned: next) : s)
        .toList();
    notifyListeners();
  }

  Future<void> updateAllExtensions() async {
    final targets =
        extensions.where((e) => e.hasUpdate).map((e) => e.pkgName).toList();
    if (targets.isEmpty) return;
    _startRefresh();
    try {
      await client.updateExtensionsBatch(targets);
      await refreshBrowse();
    } catch (e) {
      lastError = e.toString();
    } finally {
      _endLoad();
      notifyListeners();
    }
  }

  Future<void> refreshHistory() async {
    _startRefresh();
    try {
      history = await client.getHistory();
    } catch (e) {
      lastError = e.toString();
    } finally {
      _endLoad();
      notifyListeners();
    }
  }

  Future<void> refreshBrowse({bool fetchExtensions = false}) async {
    _startRefresh();
    try {
      sources = await client.getSources();
      if (fetchExtensions) {
        final res = await client.fetchExtensionsWithErrors();
        extensions = res.$1;
        storeErrors = res.$2;
      } else {
        extensions = await client.getExtensions(refresh: false);
      }
      stores = await client.getExtensionStores();
    } catch (e) {
      lastError = e.toString();
    } finally {
      _endLoad();
      notifyListeners();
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
    _startRefresh();
    try {
      final res = await client.addExtensionStoreAndFetch(trimmed);
      extensions = res.$1;
      storeErrors = res.$2;
      stores = await client.getExtensionStores();
      sources = await client.getSources();
      if (storeErrors.isNotEmpty) {
        final firstErr = _formatRepoError(storeErrors.first.message);
        return '已拉取 ${extensions.length} 个扩展，但有 ${storeErrors.length} 个仓库报错：$firstErr';
      }
      return '仓库已添加并拉取完成：共 ${extensions.length} 个扩展';
    } catch (e) {
      lastError = e.toString();
      return '添加/拉取失败：${_formatRepoError(e)}';
    } finally {
      _endLoad();
      notifyListeners();
    }
  }

  Future<void> removeRepo(String indexUrl) async {
    await client.removeExtensionStore(indexUrl);
    await refreshBrowse();
  }

  Future<String?> changeExtension(String pkgName, String action) async {
    busyExtensionPkgs.add(pkgName);
    lastError = null;
    notifyListeners();
    try {
      final updated = await client.changeExtension(pkgName, action);
      if (updated != null) {
        final idx = extensions.indexWhere((e) => e.pkgName == pkgName);
        if (idx >= 0) {
          extensions = List<SuwayomiExtension>.from(extensions)
            ..[idx] = updated;
        }
      } else {
        extensions = await client.getExtensions(refresh: false);
      }
      sources = await client.getSources();
      busyExtensionPkgs.remove(pkgName);
      notifyListeners();
      final label = switch (action) {
        'install' => '安装完成',
        'update' => '更新完成',
        'uninstall' => '卸载完成',
        _ => '操作完成',
      };
      return '${updated?.name ?? pkgName}：$label';
    } catch (e) {
      lastError = e.toString();
      busyExtensionPkgs.remove(pkgName);
      notifyListeners();
      return null;
    }
  }

  Future<String> convertAndInstallApk(String apkPath) async {
    _startRefresh();
    try {
      final result = await client.convertAndInstallApkAsJar(apkPath);
      lastJarInstall = result;
      await refreshBrowse();
      return '已转换并安装 ${result.jarFileName}（${result.sourceCount} 个图源，SHA-256 ${result.sha256.substring(0, result.sha256.length.clamp(0, 12))}…）';
    } catch (e) {
      lastError = e.toString();
      return 'APK 转换失败：$e';
    } finally {
      _endLoad();
      notifyListeners();
    }
  }

  Future<String> installJarFile(String jarPath) async {
    _startRefresh();
    try {
      final name = await client.installExternalJar(jarPath);
      await refreshBrowse();
      return '已安装通用扩展 JAR：$name';
    } catch (e) {
      lastError = e.toString();
      return 'JAR 安装失败：$e';
    } finally {
      _endLoad();
      notifyListeners();
    }
  }

  Future<JarExportResult> exportExtensionToJar(
    String pkgName, {
    String? savePath,
  }) async {
    final exported = await client.exportExtensionJar(pkgName);
    if (savePath != null && savePath.isNotEmpty) {
      await client.downloadExtensionJar(exported.downloadUrl, savePath);
    }
    return exported;
  }

  Future<void> refreshDownloads({bool background = false}) async {
    try {
      final res = await client.getDownloadStatus();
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
      lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> refreshDownloadedChapters() {
    final existing = _downloadedChaptersInFlight;
    if (existing != null) return existing;
    final future = _doRefreshDownloadedChapters();
    _downloadedChaptersInFlight = future;
    return future.whenComplete(() {
      if (identical(_downloadedChaptersInFlight, future)) {
        _downloadedChaptersInFlight = null;
      }
    });
  }

  Future<void> _doRefreshDownloadedChapters() async {
    try {
      downloadedChapters = await client.getDownloadedChapters();
      notifyListeners();
    } catch (e) {
      LogManager.addLog(LogLevel.warning, 'Suwayomi', '拉取已下载章节失败: $e');
    }
  }

  Future<void> refreshDownloadSettings() async {
    try {
      final res = await client.getDownloadSettings();
      backendDownloadsPath = res.$1;
      backendDownloadAsCbz = res.$2;
      notifyListeners();
    } catch (e) {
      LogManager.addLog(LogLevel.warning, 'Suwayomi', '读取下载设置失败: $e');
    }
  }

  Future<void> updateDownloadSettings({
    String? downloadsPath,
    bool? downloadAsCbz,
  }) async {
    final res = await client.updateDownloadSettings(
      downloadsPath: downloadsPath,
      downloadAsCbz: downloadAsCbz,
    );
    backendDownloadsPath = res.$1;
    backendDownloadAsCbz = res.$2;
    notifyListeners();
  }

  Future<void> enqueueDownloads(List<int> chapterIds) async {
    if (chapterIds.isEmpty) return;
    final res = await client.enqueueDownloads(chapterIds);
    downloaderRunning = res.$1;
    downloadQueue = res.$2;
    notifyListeners();
    _ensureDownloadPolling();
  }

  Future<void> dequeueDownload(int chapterId) async {
    final res = await client.dequeueDownload(chapterId);
    downloaderRunning = res.$1;
    downloadQueue = res.$2;
    notifyListeners();
  }

  Future<void> reorderDownload(int chapterId, int to) async {
    final res = await client.reorderChapterDownload(chapterId, to);
    downloaderRunning = res.$1;
    downloadQueue = res.$2;
    notifyListeners();
  }

  Future<void> deleteDownloadedChapters(List<int> chapterIds) async {
    if (chapterIds.isEmpty) return;
    await client.deleteDownloadedChapters(chapterIds);
    downloadVersion++;
    await refreshDownloadedChapters();
  }

  Future<void> startDownloader() async {
    final res = await client.startDownloader();
    downloaderRunning = res.$1;
    downloadQueue = res.$2;
    notifyListeners();
    _ensureDownloadPolling();
  }

  Future<void> stopDownloader() async {
    final res = await client.stopDownloader();
    downloaderRunning = res.$1;
    downloadQueue = res.$2;
    notifyListeners();
  }

  Future<void> clearDownloader() async {
    final res = await client.clearDownloader();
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
    if (incognitoMode || chapterNumber <= 0) return;
    if (isMangaHiddenLocked(mangaId)) return;
    try {
      final data = await client.execute(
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
      final nodes =
          ((data['manga'] as Map<String, dynamic>?)?['trackRecords']
                  as Map<String, dynamic>?)?['nodes'] as List<dynamic>? ??
              const [];
      for (final item in nodes) {
        final record = item as Map<String, dynamic>;
        final id = (record['id'] as num?)?.toInt();
        final last = (record['lastChapterRead'] as num?)?.toDouble() ?? 0;
        if (id == null || chapterNumber <= last) continue;
        await client.execute(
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

  Future<void> handleChaptersMarkedRead(
    List<SuwayomiChapter> chapters, {
    required bool manual,
    List<SuwayomiChapter>? deleteTargetsOverride,
  }) async {
    if (chapters.isEmpty && (deleteTargetsOverride?.isEmpty ?? true)) return;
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
          await client.deleteDownloadedChapters(ids);
          downloadVersion++;
          await refreshDownloadedChapters();
        } catch (_) {}
      }
    }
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
        await syncMangaTrackersProgress(entry.key, entry.value);
      }
    }
  }

  Future<void> triggerReadAheadDownloads(
    List<SuwayomiChapter> sortedChapters,
    int currentIndex,
  ) async {
    if (downloadReadAheadCount <= 0 || incognitoMode) return;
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
    final defaultCatId = libraryDefaultCategoryId;
    if (defaultCatId != null && categories.any((c) => c.id == defaultCatId)) {
      try {
        await client.updateMangaCategories(mangaId, [defaultCatId]);
      } catch (_) {}
    }
    if (libraryAutoFetchOnAdd) {
      try {
        await client.getMangaDetail(mangaId, refreshFromSource: true);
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
    if (!status.connected) throw StateError('未连接后端');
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
    final url = await client.createBackupUrl();
    await client.downloadBackupFile(url, savePath);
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
  Future<void> setCustomUserAgent(String value) async {
    customUserAgent = value.trim();
    client.customUserAgent = customUserAgent;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('suwayomi_custom_user_agent', customUserAgent);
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
    _progressTimer?.cancel();
    _downloadSub?.cancel();
    _downloadPollTimer?.cancel();
    _wsReconnectTimer?.cancel();
    _updatePollTimer?.cancel();
    _maintenanceTimer?.cancel();
    super.dispose();
  }
}
