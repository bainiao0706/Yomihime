enum SuwayomiAuthMode {
  none('NONE', '无认证'),
  uiLogin('UI_LOGIN', 'UI 登录 (JWT)'),
  basicAuth('BASIC_AUTH', 'Basic Auth'),
  simpleLogin('SIMPLE_LOGIN', 'Simple Login');

  const SuwayomiAuthMode(this.wireName, this.label);
  final String wireName;
  final String label;

  static SuwayomiAuthMode fromWire(String? value) {
    return SuwayomiAuthMode.values.firstWhere(
      (e) => e.wireName == value,
      orElse: () => SuwayomiAuthMode.none,
    );
  }
}

class SuwayomiMetaKeys {
  static const hidden = 'yomihime.v1.hidden';
  static const notes = 'yomihime.v1.notes';
}

class SuwayomiServerInfo {
  const SuwayomiServerInfo({
    required this.name,
    required this.version,
    required this.buildType,
    required this.username,
    required this.connected,
    this.error,
  });

  final String name;
  final String version;
  final String buildType;
  final String username;
  final bool connected;
  final String? error;

  static const disconnected = SuwayomiServerInfo(
    name: '',
    version: '',
    buildType: '',
    username: '',
    connected: false,
  );
}

class SuwayomiCategory {
  const SuwayomiCategory({
    required this.id,
    required this.name,
    required this.order,
    required this.isDefault,
    required this.isHidden,
    this.autoAddDefault = false,
    this.includeInUpdate = 'UNSET',
  });

  final int id;
  final String name;
  final int order;
  final bool isDefault;
  final bool isHidden;
  final bool autoAddDefault;
  final String includeInUpdate;

  factory SuwayomiCategory.fromJson(Map<String, dynamic> json) {
    final metas = (json['meta'] as List?) ?? const [];
    final hiddenMeta = metas.whereType<Map<String, dynamic>>().firstWhere(
          (m) => m['key'] == SuwayomiMetaKeys.hidden,
          orElse: () => const {},
        );
    return SuwayomiCategory(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: json['name'] as String? ?? '',
      order: (json['order'] as num?)?.toInt() ?? 0,
      isDefault: json['isDefaultCategory'] as bool? ?? false,
      isHidden: hiddenMeta['value'] == 'true',
      autoAddDefault: json['default'] as bool? ?? false,
      includeInUpdate: json['includeInUpdate'] as String? ?? 'UNSET',
    );
  }

  SuwayomiCategory copyWith({
    bool? isHidden,
    String? name,
    bool? autoAddDefault,
    String? includeInUpdate,
  }) =>
      SuwayomiCategory(
        id: id,
        name: name ?? this.name,
        order: order,
        isDefault: isDefault,
        isHidden: isHidden ?? this.isHidden,
        autoAddDefault: autoAddDefault ?? this.autoAddDefault,
        includeInUpdate: includeInUpdate ?? this.includeInUpdate,
      );
}

class SuwayomiManga {
  const SuwayomiManga({
    required this.id,
    required this.title,
    required this.sourceId,
    required this.sourceName,
    required this.thumbnailUrl,
    required this.author,
    required this.artist,
    required this.description,
    required this.genres,
    required this.status,
    required this.inLibrary,
    required this.unreadCount,
    required this.downloadCount,
    required this.categoryIds,
    required this.note,
    this.categories = const [],
    this.realUrl,
    this.hasDuplicateChapters = false,
  });

  final int id;
  final String title;
  final String sourceId;
  final String sourceName;
  final String? thumbnailUrl;
  final String? author;
  final String? artist;
  final String? description;
  final List<String> genres;
  final String status;
  final bool inLibrary;
  final int unreadCount;
  final int downloadCount;
  final List<int> categoryIds;
  final List<SuwayomiCategory> categories;
  final String note;
  final String? realUrl;
  final bool hasDuplicateChapters;

  factory SuwayomiManga.fromJson(
    Map<String, dynamic> json,
    String Function(String?) resolveUrl,
  ) {
    final user = json['user'] as Map<String, dynamic>?;
    final source = json['source'] as Map<String, dynamic>?;
    final rawCats = json['categories'];
    final catNodes = rawCats is Map<String, dynamic>
        ? (rawCats['nodes'] as List?) ?? const []
        : (rawCats is List ? rawCats : const []);
    final parsedCategories = catNodes
        .whereType<Map<String, dynamic>>()
        .where((e) => e['id'] is num)
        .map(SuwayomiCategory.fromJson)
        .toList();
    final metas = (json['meta'] as List?) ?? const [];
    final noteMeta = metas.whereType<Map<String, dynamic>>().firstWhere(
          (m) => m['key'] == SuwayomiMetaKeys.notes,
          orElse: () => const {},
        );
    final parsedId = (json['id'] as num?)?.toInt();
    final rawThumb = json['thumbnailUrl'] as String?;
    final thumbCandidate = (rawThumb != null && rawThumb.isNotEmpty)
        ? rawThumb
        : (parsedId != null && parsedId > 0
            ? '/api/v1/manga/$parsedId/thumbnail'
            : null);
    final resolvedThumb =
        thumbCandidate == null ? null : resolveUrl(thumbCandidate);
    return SuwayomiManga(
      id: parsedId ?? 0,
      title: json['title'] as String? ?? '',
      sourceId: json['sourceId']?.toString() ?? '',
      sourceName: (source?['displayName'] as String?)?.trim().isNotEmpty == true
          ? source!['displayName'] as String
          : (source?['name'] as String? ?? ''),
      thumbnailUrl: (resolvedThumb != null && resolvedThumb.isNotEmpty)
          ? resolvedThumb
          : null,
      author: json['author'] as String?,
      artist: json['artist'] as String?,
      description: json['description'] as String?,
      genres: ((json['genre'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
      status: json['status'] as String? ?? 'UNKNOWN',
      inLibrary:
          (user?['inLibrary'] as bool?) ?? (json['inLibrary'] as bool?) ?? false,
      unreadCount: (user?['unreadCount'] as num?)?.toInt() ??
          (json['unreadCount'] as num?)?.toInt() ??
          0,
      downloadCount: (user?['downloadCount'] as num?)?.toInt() ??
          (json['downloadCount'] as num?)?.toInt() ??
          0,
      categoryIds: parsedCategories.map((c) => c.id).toList(),
      categories: parsedCategories,
      note: noteMeta['value'] as String? ?? '',
      realUrl: json['realUrl'] as String?,
      hasDuplicateChapters: json['hasDuplicateChapters'] as bool? ?? false,
    );
  }

  SuwayomiManga copyWith({
    bool? inLibrary,
    List<int>? categoryIds,
    List<SuwayomiCategory>? categories,
    String? note,
    String? realUrl,
    bool? hasDuplicateChapters,
  }) =>
      SuwayomiManga(
        id: id,
        title: title,
        sourceId: sourceId,
        sourceName: sourceName,
        thumbnailUrl: thumbnailUrl,
        author: author,
        artist: artist,
        description: description,
        genres: genres,
        status: status,
        inLibrary: inLibrary ?? this.inLibrary,
        unreadCount: unreadCount,
        downloadCount: downloadCount,
        categoryIds: categoryIds ?? this.categoryIds,
        categories: categories ?? this.categories,
        note: note ?? this.note,
        realUrl: realUrl ?? this.realUrl,
        hasDuplicateChapters:
            hasDuplicateChapters ?? this.hasDuplicateChapters,
      );
}

class SuwayomiChapter {
  const SuwayomiChapter({
    required this.id,
    required this.mangaId,
    required this.name,
    required this.chapterNumber,
    required this.scanlator,
    required this.uploadDateMs,
    required this.fetchedAtSec,
    required this.lastReadAtSec,
    required this.lastPageRead,
    required this.pageCount,
    required this.isRead,
    required this.isBookmarked,
    required this.isDownloaded,
    required this.sourceOrder,
    this.manga,
  });

  final int id;
  final int mangaId;
  final String name;
  final double chapterNumber;
  final String? scanlator;
  final int uploadDateMs;
  final int fetchedAtSec;
  final int lastReadAtSec;
  final int lastPageRead;
  final int pageCount;
  final bool isRead;
  final bool isBookmarked;
  final bool isDownloaded;
  final int sourceOrder;
  final SuwayomiManga? manga;

  factory SuwayomiChapter.fromJson(
    Map<String, dynamic> json,
    String Function(String?) resolveUrl,
  ) {
    final user = json['user'] as Map<String, dynamic>?;
    final mangaJson = json['manga'] as Map<String, dynamic>?;
    return SuwayomiChapter(
      id: (json['id'] as num?)?.toInt() ?? 0,
      mangaId: (json['mangaId'] as num?)?.toInt() ?? 0,
      name: json['name'] as String? ?? '',
      chapterNumber: (json['chapterNumber'] as num?)?.toDouble() ?? -1,
      scanlator: json['scanlator'] as String?,
      uploadDateMs: int.tryParse(json['uploadDate']?.toString() ?? '') ?? 0,
      fetchedAtSec: int.tryParse(json['fetchedAt']?.toString() ?? '') ?? 0,
      lastReadAtSec: int.tryParse(
            (user?['lastReadAt'] ?? json['lastReadAt'])?.toString() ?? '',
          ) ??
          0,
      lastPageRead: (user?['lastPageRead'] as num?)?.toInt() ??
          (json['lastPageRead'] as num?)?.toInt() ??
          0,
      pageCount: (json['pageCount'] as num?)?.toInt() ?? -1,
      isRead: (user?['isRead'] as bool?) ?? (json['isRead'] as bool?) ?? false,
      isBookmarked: (user?['isBookmarked'] as bool?) ??
          (json['isBookmarked'] as bool?) ??
          false,
      isDownloaded: (user?['isDownloaded'] as bool?) ??
          (json['isDownloaded'] as bool?) ??
          false,
      sourceOrder: (json['sourceOrder'] as num?)?.toInt() ?? 0,
      manga: mangaJson == null
          ? null
          : SuwayomiManga.fromJson(mangaJson, resolveUrl),
    );
  }

  SuwayomiChapter copyWith({
    bool? isRead,
    bool? isBookmarked,
    int? lastPageRead,
    bool? isDownloaded,
  }) =>
      SuwayomiChapter(
        id: id,
        mangaId: mangaId,
        name: name,
        chapterNumber: chapterNumber,
        scanlator: scanlator,
        uploadDateMs: uploadDateMs,
        fetchedAtSec: fetchedAtSec,
        lastReadAtSec: lastReadAtSec,
        lastPageRead: lastPageRead ?? this.lastPageRead,
        pageCount: pageCount,
        isRead: isRead ?? this.isRead,
        isBookmarked: isBookmarked ?? this.isBookmarked,
        isDownloaded: isDownloaded ?? this.isDownloaded,
        sourceOrder: sourceOrder,
        manga: manga,
      );
}

class SuwayomiSource {
  const SuwayomiSource({
    required this.id,
    required this.name,
    required this.displayName,
    required this.lang,
    required this.iconUrl,
    required this.supportsLatest,
    required this.isNsfw,
    this.isConfigurable = false,
    this.baseUrl,
    this.homeUrl,
    this.isPinned = false,
  });

  final String id;
  final String name;
  final String displayName;
  final String lang;
  final String iconUrl;
  final bool supportsLatest;
  final bool isNsfw;
  final bool isConfigurable;
  final String? baseUrl;
  final String? homeUrl;
  final bool isPinned;

  static const pinnedMetaKey = 'yomihime_pinned';

  String? get loginUrl {
    final h = homeUrl?.trim();
    if (h != null && (h.startsWith('http://') || h.startsWith('https://'))) {
      return h;
    }
    final b = baseUrl?.trim();
    if (b != null && (b.startsWith('http://') || b.startsWith('https://'))) {
      return b;
    }
    return null;
  }

  factory SuwayomiSource.fromJson(
    Map<String, dynamic> json,
    String Function(String?) resolveUrl,
  ) {
    final metas = (json['meta'] as List?) ?? const [];
    final pinned = metas.any((m) {
      if (m is! Map<String, dynamic>) return false;
      return m['key'] == pinnedMetaKey &&
          (m['value']?.toString() == '1' ||
              m['value']?.toString().toLowerCase() == 'true');
    });
    return SuwayomiSource(
      id: json['id']?.toString() ?? '',
      name: json['name'] as String? ?? '',
      displayName: json['displayName'] as String? ?? '',
      lang: json['lang'] as String? ?? '',
      iconUrl: resolveUrl(json['iconUrl'] as String?),
      supportsLatest: json['supportsLatest'] as bool? ?? false,
      isNsfw: json['isNsfw'] as bool? ?? false,
      isConfigurable: json['isConfigurable'] as bool? ?? false,
      baseUrl: json['baseUrl'] as String?,
      homeUrl: json['homeUrl'] as String?,
      isPinned: pinned,
    );
  }

  SuwayomiSource copyWith({bool? isPinned}) => SuwayomiSource(
        id: id,
        name: name,
        displayName: displayName,
        lang: lang,
        iconUrl: iconUrl,
        supportsLatest: supportsLatest,
        isNsfw: isNsfw,
        isConfigurable: isConfigurable,
        baseUrl: baseUrl,
        homeUrl: homeUrl,
        isPinned: isPinned ?? this.isPinned,
      );
}

class SuwayomiExtension {
  const SuwayomiExtension({
    required this.pkgName,
    required this.name,
    required this.versionName,
    required this.lang,
    required this.isInstalled,
    required this.hasUpdate,
    required this.isNsfw,
    required this.iconUrl,
    required this.repo,
  });

  final String pkgName;
  final String name;
  final String versionName;
  final String lang;
  final bool isInstalled;
  final bool hasUpdate;
  final bool isNsfw;
  final String iconUrl;
  final String? repo;

  factory SuwayomiExtension.fromJson(
    Map<String, dynamic> json,
    String Function(String?) resolveUrl,
  ) {
    final pkg = json['pkgName'] as String? ?? '';
    final rawIcon = json['iconUrl'] as String?;
    return SuwayomiExtension(
      pkgName: pkg,
      name: json['name'] as String? ?? pkg,
      versionName: json['versionName'] as String? ?? '',
      lang: json['lang'] as String? ?? '',
      isInstalled: json['isInstalled'] as bool? ?? false,
      hasUpdate: json['hasUpdate'] as bool? ?? false,
      isNsfw: json['isNsfw'] as bool? ?? false,
      iconUrl: resolveUrl(
        (rawIcon != null && rawIcon.isNotEmpty)
            ? rawIcon
            : '/api/v1/extension/icon/$pkg',
      ),
      repo: json['repo'] as String?,
    );
  }
}

class SuwayomiExtensionStore {
  const SuwayomiExtensionStore({
    required this.name,
    required this.indexUrl,
    required this.isLegacy,
  });

  final String name;
  final String indexUrl;
  final bool isLegacy;

  factory SuwayomiExtensionStore.fromJson(Map<String, dynamic> json) {
    return SuwayomiExtensionStore(
      name: json['name'] as String? ?? '',
      indexUrl: json['indexUrl'] as String? ?? '',
      isLegacy: json['isLegacy'] as bool? ?? false,
    );
  }
}

class SuwayomiStoreError {
  const SuwayomiStoreError({
    required this.indexUrl,
    required this.stage,
    required this.message,
  });

  final String indexUrl;
  final String stage;
  final String message;

  factory SuwayomiStoreError.fromJson(Map<String, dynamic> json) {
    return SuwayomiStoreError(
      indexUrl: json['indexUrl'] as String? ?? '',
      stage: json['stage'] as String? ?? '',
      message: json['message'] as String? ?? '',
    );
  }
}

class SuwayomiUpdateError {
  const SuwayomiUpdateError({
    required this.id,
    required this.manga,
    required this.message,
    required this.occurredAtMs,
  });

  final int id;
  final SuwayomiManga manga;
  final String message;
  final int occurredAtMs;

  factory SuwayomiUpdateError.fromJson(
    Map<String, dynamic> json,
    String Function(String?) resolveUrl,
  ) {
    final rawManga = json['manga'];
    final mangaMap = rawManga is Map<String, dynamic>
        ? Map<String, dynamic>.from(rawManga)
        : <String, dynamic>{};
    if (mangaMap['categories'] == null && json['categories'] != null) {
      mangaMap['categories'] = json['categories'];
    }
    return SuwayomiUpdateError(
      id: (json['id'] as num?)?.toInt() ?? 0,
      manga: SuwayomiManga.fromJson(mangaMap, resolveUrl),
      message: json['message'] as String? ?? '',
      occurredAtMs: int.tryParse(json['occurredAt']?.toString() ?? '') ?? 0,
    );
  }
}

class SuwayomiDownloadItem {
  const SuwayomiDownloadItem({
    required this.chapterId,
    required this.mangaId,
    required this.mangaTitle,
    required this.chapterName,
    required this.state,
    required this.progress,
    required this.position,
    this.errorMessage,
  });

  final int chapterId;
  final int mangaId;
  final String mangaTitle;
  final String chapterName;
  final String state;
  final double progress;
  final int position;
  final String? errorMessage;

  factory SuwayomiDownloadItem.fromJson(Map<String, dynamic> json) {
    final ch = json['chapter'] as Map<String, dynamic>?;
    final m = (json['manga'] as Map<String, dynamic>?) ??
        (ch?['manga'] as Map<String, dynamic>?);
    return SuwayomiDownloadItem(
      chapterId: (ch?['id'] as num?)?.toInt() ?? 0,
      mangaId: (m?['id'] as num?)?.toInt() ??
          (ch?['mangaId'] as num?)?.toInt() ??
          0,
      mangaTitle: m?['title'] as String? ?? '',
      chapterName: ch?['name'] as String? ?? '',
      state: json['state'] as String? ?? 'QUEUED',
      progress: (json['progress'] as num?)?.toDouble() ?? 0.0,
      position: (json['position'] as num?)?.toInt() ?? 0,
      errorMessage: json['errorMessage'] as String?,
    );
  }
}

class JarInstallResult {
  const JarInstallResult({
    required this.pkgName,
    required this.extensionName,
    required this.jarFileName,
    required this.jarPath,
    required this.sha256,
    required this.sourceCount,
    required this.diagnostics,
  });

  final String pkgName;
  final String extensionName;
  final String jarFileName;
  final String jarPath;
  final String sha256;
  final int sourceCount;
  final List<String> diagnostics;

  factory JarInstallResult.fromJson(Map<String, dynamic> json) {
    final ext = json['extension'] as Map<String, dynamic>?;
    return JarInstallResult(
      pkgName: ext?['pkgName'] as String? ?? '',
      extensionName: ext?['name'] as String? ?? (ext?['pkgName'] as String? ?? ''),
      jarFileName: json['jarFileName'] as String? ?? '',
      jarPath: json['jarPath'] as String? ?? '',
      sha256: json['sha256'] as String? ?? '',
      sourceCount: (json['sourceCount'] as num?)?.toInt() ?? 0,
      diagnostics: ((json['diagnostics'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }
}

class JarExportResult {
  const JarExportResult({
    required this.jarFileName,
    required this.downloadUrl,
    required this.sha256,
  });

  final String jarFileName;
  final String downloadUrl;
  final String sha256;

  factory JarExportResult.fromJson(
    Map<String, dynamic> json,
    String Function(String?) resolveUrl,
  ) {
    final rawUrl = json['downloadUrl'] as String? ?? '';
    return JarExportResult(
      jarFileName: json['jarFileName'] as String? ?? '',
      downloadUrl: resolveUrl(rawUrl),
      sha256: json['sha256'] as String? ?? '',
    );
  }
}

enum SuwayomiTriState {
  ignore('IGNORE', '忽略'),
  include('INCLUDE', '包含'),
  exclude('EXCLUDE', '排除');

  const SuwayomiTriState(this.wire, this.label);
  final String wire;
  final String label;

  static SuwayomiTriState fromWire(String? raw) {
    return SuwayomiTriState.values.firstWhere(
      (e) => e.wire == raw,
      orElse: () => SuwayomiTriState.ignore,
    );
  }

  SuwayomiTriState next() => switch (this) {
        SuwayomiTriState.ignore => SuwayomiTriState.include,
        SuwayomiTriState.include => SuwayomiTriState.exclude,
        SuwayomiTriState.exclude => SuwayomiTriState.ignore,
      };
}

class SuwayomiSortSelection {
  const SuwayomiSortSelection({required this.index, required this.ascending});

  final int index;
  final bool ascending;

  factory SuwayomiSortSelection.fromJson(Map<String, dynamic> json) {
    return SuwayomiSortSelection(
      index: (json['index'] as num?)?.toInt() ?? 0,
      ascending: json['ascending'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'index': index,
        'ascending': ascending,
      };

  @override
  bool operator ==(Object other) =>
      other is SuwayomiSortSelection &&
      other.index == index &&
      other.ascending == ascending;

  @override
  int get hashCode => Object.hash(index, ascending);
}

/// Mutable state & schema node for an APK CatalogueSource filter (categories, tags, sort, etc.).
class SuwayomiFilterItem {
  SuwayomiFilterItem({
    required this.position,
    required this.typeName,
    required this.name,
    this.values = const [],
    this.defaultSelect = 0,
    int? selectState,
    this.defaultText = '',
    String? textState,
    this.defaultCheckBox = false,
    bool? checkBoxState,
    this.defaultTriState = SuwayomiTriState.ignore,
    SuwayomiTriState? triState,
    this.defaultSort,
    SuwayomiSortSelection? sortState,
    this.children = const [],
  })  : selectState = selectState ?? defaultSelect,
        textState = textState ?? defaultText,
        checkBoxState = checkBoxState ?? defaultCheckBox,
        triState = triState ?? defaultTriState,
        sortState = sortState ?? defaultSort;

  final int position;
  final String typeName;
  final String name;
  final List<String> values;

  final int defaultSelect;
  int selectState;

  final String defaultText;
  String textState;

  final bool defaultCheckBox;
  bool checkBoxState;

  final SuwayomiTriState defaultTriState;
  SuwayomiTriState triState;

  final SuwayomiSortSelection? defaultSort;
  SuwayomiSortSelection? sortState;

  final List<SuwayomiFilterItem> children;

  bool get isModified {
    switch (typeName) {
      case 'SelectFilter':
        return selectState != defaultSelect;
      case 'TextFilter':
        return textState != defaultText;
      case 'CheckBoxFilter':
        return checkBoxState != defaultCheckBox;
      case 'TriStateFilter':
        return triState != defaultTriState;
      case 'SortFilter':
        return sortState != defaultSort;
      case 'GroupFilter':
        return children.any((c) => c.isModified);
      default:
        return false;
    }
  }

  int get modifiedCount {
    if (typeName == 'GroupFilter') {
      return children.where((c) => c.isModified).length;
    }
    return isModified ? 1 : 0;
  }

  void reset() {
    selectState = defaultSelect;
    textState = defaultText;
    checkBoxState = defaultCheckBox;
    triState = defaultTriState;
    sortState = defaultSort;
    for (final c in children) {
      c.reset();
    }
  }

  /// Emits Suwayomi GraphQL `FilterChange` entries for all modified states.
  List<Map<String, dynamic>> toFilterChanges() {
    switch (typeName) {
      case 'SelectFilter':
        if (selectState == defaultSelect) return const [];
        return [
          {'position': position, 'selectState': selectState},
        ];
      case 'TextFilter':
        if (textState == defaultText) return const [];
        return [
          {'position': position, 'textState': textState},
        ];
      case 'CheckBoxFilter':
        if (checkBoxState == defaultCheckBox) return const [];
        return [
          {'position': position, 'checkBoxState': checkBoxState},
        ];
      case 'TriStateFilter':
        if (triState == defaultTriState) return const [];
        return [
          {'position': position, 'triState': triState.wire},
        ];
      case 'SortFilter':
        if (sortState == null || sortState == defaultSort) return const [];
        return [
          {'position': position, 'sortState': sortState!.toJson()},
        ];
      case 'GroupFilter':
        final list = <Map<String, dynamic>>[];
        for (final child in children) {
          for (final childChange in child.toFilterChanges()) {
            list.add({
              'position': position,
              'groupChange': childChange,
            });
          }
        }
        return list;
      default:
        return const [];
    }
  }

  factory SuwayomiFilterItem.fromJson(int position, Map<String, dynamic> json) {
    final typeName = json['__typename'] as String? ?? 'HeaderFilter';
    final name = json['name'] as String? ?? '';
    switch (typeName) {
      case 'SelectFilter':
        final vals = ((json['values'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList();
        final rawDef = json['selectDefault'] ?? json['default'];
        final def = (rawDef as num?)?.toInt() ?? 0;
        return SuwayomiFilterItem(
          position: position,
          typeName: typeName,
          name: name,
          values: vals,
          defaultSelect: def,
        );
      case 'TextFilter':
        final rawDef = json['textDefault'] ?? json['default'];
        return SuwayomiFilterItem(
          position: position,
          typeName: typeName,
          name: name,
          defaultText: rawDef as String? ?? '',
        );
      case 'CheckBoxFilter':
        final rawDef = json['checkBoxDefault'] ?? json['default'];
        return SuwayomiFilterItem(
          position: position,
          typeName: typeName,
          name: name,
          defaultCheckBox: rawDef as bool? ?? false,
        );
      case 'TriStateFilter':
        final rawDef = json['triDefault'] ?? json['default'];
        return SuwayomiFilterItem(
          position: position,
          typeName: typeName,
          name: name,
          defaultTriState: SuwayomiTriState.fromWire(rawDef as String?),
        );
      case 'SortFilter':
        final vals = ((json['values'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList();
        final rawDef = json['sortDefault'] ?? json['default'];
        final defRaw = rawDef as Map<String, dynamic>?;
        return SuwayomiFilterItem(
          position: position,
          typeName: typeName,
          name: name,
          values: vals,
          defaultSort: defRaw == null
              ? null
              : SuwayomiSortSelection.fromJson(defRaw),
        );
      case 'GroupFilter':
        final rawChildren = (json['filters'] as List?) ?? const [];
        return SuwayomiFilterItem(
          position: position,
          typeName: typeName,
          name: name,
          children: [
            for (var i = 0; i < rawChildren.length; i++)
              SuwayomiFilterItem.fromJson(
                i,
                rawChildren[i] as Map<String, dynamic>,
              ),
          ],
        );
      default:
        return SuwayomiFilterItem(
          position: position,
          typeName: typeName,
          name: name,
        );
    }
  }
}

/// Represents a ConfigurableSource preference defined inside an extension APK.
class SuwayomiSourcePreference {
  const SuwayomiSourcePreference({
    required this.position,
    required this.typeName,
    required this.key,
    required this.title,
    required this.summary,
    required this.visible,
    required this.enabled,
    this.boolValue = false,
    this.defaultBool = false,
    this.stringValue,
    this.defaultString,
    this.dialogTitle,
    this.dialogMessage,
    this.entries = const [],
    this.entryValues = const [],
    this.multiValues = const [],
    this.defaultMultiValues = const [],
  });

  final int position;
  final String typeName;
  final String? key;
  final String title;
  final String? summary;
  final bool visible;
  final bool enabled;

  final bool boolValue;
  final bool defaultBool;

  final String? stringValue;
  final String? defaultString;
  final String? dialogTitle;
  final String? dialogMessage;

  final List<String> entries;
  final List<String> entryValues;

  final List<String> multiValues;
  final List<String> defaultMultiValues;

  static final _loginPattern = RegExp(
    r'login|auth|token|cookie|session|account|user|pass|pwd|secret|credential|登录|登入|账号|帳號|用户名|密码|密碼|凭证|憑證|会员|通行证',
    caseSensitive: false,
  );

  static final _secretPattern = RegExp(
    r'pass|pwd|token|cookie|secret|session|auth|密码|密碼|凭证|憑證',
    caseSensitive: false,
  );

  static final _multilinePattern = RegExp(
    r'一行一个|一行一個|每行一个|每行一個|多行|换行|換行|one per line|multiline|login_credentials|comment_block_regex|hide_default_continuous_chapter',
    caseSensitive: false,
  );

  bool get isLoginRelated {
    final hay = '${key ?? ''} $title ${summary ?? ''} ${dialogTitle ?? ''}';
    return _loginPattern.hasMatch(hay);
  }

  bool get isMultilineText {
    if (typeName != 'EditTextPreference') return false;
    final hay =
        '${key ?? ''} $title ${summary ?? ''} ${dialogMessage ?? ''} ${stringValue ?? ''}';
    return _multilinePattern.hasMatch(hay) ||
        (stringValue?.contains('\n') ?? false);
  }

  bool get isSensitiveText {
    // Multi-line credential boxes (e.g. CopyManga's "copy:user pass\nhot:user pass")
    // must remain multi-line and readable so users can type the required format.
    if (isMultilineText) return false;
    final hay = '${key ?? ''} $title ${dialogTitle ?? ''}';
    return _secretPattern.hasMatch(hay);
  }

  bool get isReadOnlyInfo {
    final k = (key ?? '').toLowerCase();
    return !enabled || k.endsWith('extension_update_link');
  }

  String _selectedListLabel() {
    final cur = stringValue ?? defaultString;
    if (cur != null) {
      final idx = entryValues.indexOf(cur);
      if (idx >= 0 && idx < entries.length) return entries[idx];
      return cur;
    }
    return '';
  }

  String get displaySubtitle {
    final rawSummary = summary?.trim() ?? '';
    if (rawSummary.isNotEmpty) {
      if (typeName == 'ListPreference' && rawSummary.contains('%s')) {
        return rawSummary.replaceAll('%s', _selectedListLabel());
      }
      if (typeName == 'EditTextPreference' && rawSummary.contains('%s')) {
        final cur = stringValue ?? defaultString ?? '';
        return rawSummary.replaceAll('%s', cur);
      }
      return rawSummary;
    }
    switch (typeName) {
      case 'ListPreference':
        final label = _selectedListLabel();
        return label.isNotEmpty ? label : '未选择';
      case 'MultiSelectListPreference':
        if (multiValues.isEmpty) return '未选择';
        final labels = multiValues.map((v) {
          final idx = entryValues.indexOf(v);
          return (idx >= 0 && idx < entries.length) ? entries[idx] : v;
        }).toList();
        return labels.join('、');
      case 'EditTextPreference':
        final cur = stringValue ?? '';
        if (cur.isEmpty) return '未设置';
        if (isSensitiveText) return '已配置 (${cur.length} 字符)';
        return cur;
      default:
        return '';
    }
  }

  factory SuwayomiSourcePreference.fromJson(
    int position,
    Map<String, dynamic> json,
  ) {
    final typeName = json['__typename'] as String? ?? 'EditTextPreference';
    final rawKey = json['key'] as String?;
    final rawTitle = (json['title'] as String?)?.trim();

    final boolVal = switch (typeName) {
      'SwitchPreference' => (json['switchValue'] ?? json['currentValue']) as bool? ??
          (json['switchDefault'] ?? json['default']) as bool? ??
          false,
      'CheckBoxPreference' =>
        (json['checkBoxValue'] ?? json['currentValue']) as bool? ??
            (json['checkBoxDefault'] ?? json['default']) as bool? ??
            false,
      _ => false,
    };
    final defBool = switch (typeName) {
      'SwitchPreference' =>
        (json['switchDefault'] ?? json['default']) as bool? ?? false,
      'CheckBoxPreference' =>
        (json['checkBoxDefault'] ?? json['default']) as bool? ?? false,
      _ => false,
    };

    final strVal = switch (typeName) {
      'EditTextPreference' =>
        ((json['editTextValue'] ?? json['currentValue']) as String?) ??
            (json['text'] as String?),
      'ListPreference' =>
        (json['listValue'] ?? json['currentValue']) as String?,
      _ => null,
    };
    final defStr = switch (typeName) {
      'EditTextPreference' =>
        (json['editTextDefault'] ?? json['default']) as String?,
      'ListPreference' =>
        (json['listDefault'] ?? json['default']) as String?,
      _ => null,
    };

    final rawMultiCur = typeName == 'MultiSelectListPreference'
        ? (json['multiSelectValue'] ?? json['currentValue'])
        : null;
    final rawMultiDef = typeName == 'MultiSelectListPreference'
        ? (json['multiSelectDefault'] ?? json['default'])
        : null;

    return SuwayomiSourcePreference(
      position: position,
      typeName: typeName,
      key: rawKey,
      title: (rawTitle != null && rawTitle.isNotEmpty)
          ? rawTitle
          : (rawKey ?? '选项 #${position + 1}'),
      summary: json['summary'] as String?,
      visible: json['visible'] as bool? ?? true,
      enabled: json['enabled'] as bool? ?? true,
      boolValue: boolVal,
      defaultBool: defBool,
      stringValue: strVal,
      defaultString: defStr,
      dialogTitle: json['dialogTitle'] as String?,
      dialogMessage: json['dialogMessage'] as String?,
      entries: ((json['entries'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
      entryValues: ((json['entryValues'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
      multiValues: ((rawMultiCur is List)
              ? rawMultiCur
              : ((rawMultiDef is List) ? rawMultiDef : const []))
          .map((e) => e.toString())
          .toList(),
      defaultMultiValues:
          ((rawMultiDef is List) ? rawMultiDef : const [])
              .map((e) => e.toString())
              .toList(),
    );
  }
}

class SuwayomiSourceCookie {
  const SuwayomiSourceCookie({
    required this.name,
    required this.domain,
    required this.path,
    this.httpOnly = false,
    this.secure = false,
  });

  final String name;
  final String domain;
  final String path;
  final bool httpOnly;
  final bool secure;

  factory SuwayomiSourceCookie.fromJson(Map<String, dynamic> json) {
    return SuwayomiSourceCookie(
      name: json['name'] as String? ?? '',
      domain: json['domain'] as String? ?? '',
      path: json['path'] as String? ?? '/',
      httpOnly: json['httpOnly'] as bool? ?? false,
      secure: json['secure'] as bool? ?? false,
    );
  }
}
