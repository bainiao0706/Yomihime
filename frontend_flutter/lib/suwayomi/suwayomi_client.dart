import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/painting.dart';
import 'package:pica_comic/foundation/image_loader/base_image_provider.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';

class LocalImageCacheClearResult {
  const LocalImageCacheClearResult({
    required this.removedCount,
    required this.failedCount,
    required this.skippedActiveTempCount,
  });

  final int removedCount;
  final int failedCount;
  final int skippedActiveTempCount;
}

class _ProgressWrite {
  _ProgressWrite(this.page, this.markRead);

  int page;
  final bool markRead;
  final result = Completer<SuwayomiChapter>();
}

class SuwayomiClient {
  SuwayomiClient({
    required String baseUrl,
    this.authMode = SuwayomiAuthMode.none,
    this.username = '',
    this.password = '',
    this.accessToken,
    this.refreshToken,
    this.customUserAgent,
  }) : baseUrl = _normalizeBaseUrl(baseUrl) {
    _dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 90),
        sendTimeout: const Duration(seconds: 30),
        validateStatus: (status) => status != null && status < 500,
      ),
    );
  }

  final String baseUrl;
  final SuwayomiAuthMode authMode;
  final String username;
  final String password;
  String? accessToken;
  String? refreshToken;
  String? customUserAgent;
  String? _sessionCookie;
  Future<void>? _refreshingFuture;
  static int _tmpFileSeq = 0;
  static int _imageCacheGeneration = 0;
  static int get imageCacheGeneration => _imageCacheGeneration;

  @visibleForTesting
  static Directory? debugImageCacheDirOverride;

  @visibleForTesting
  static void resetImageCacheGenerationForTesting() {
    _imageCacheGeneration = 0;
  }

  late final Dio _dio;

  String get normalizedOrigin {
    final uri = Uri.tryParse(baseUrl);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return baseUrl.toLowerCase();
    }
    return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}:${_effectivePort(uri)}';
  }

  String get accountScope {
    final normalizedUser = username.trim().toLowerCase();
    final secret = switch (authMode) {
      SuwayomiAuthMode.none => '',
      SuwayomiAuthMode.basicAuth => password,
      SuwayomiAuthMode.uiLogin =>
        (accessToken != null && accessToken!.isNotEmpty)
            ? accessToken!
            : password,
      SuwayomiAuthMode.simpleLogin =>
        (_sessionCookie != null && _sessionCookie!.isNotEmpty)
            ? _sessionCookie!
            : password,
    };
    final secretHash = secret.isEmpty
        ? ''
        : sha256.convert(utf8.encode(secret)).toString().substring(0, 16);
    return '${authMode.name}:$normalizedUser:$secretHash';
  }

  String buildDefaultImageCacheKey(
    String url, {
    bool includeGeneration = false,
  }) {
    final resolved = resolveUrl(url);
    final base = 'origin=$normalizedOrigin|acct=$accountScope|url=$resolved';
    return includeGeneration ? '$base|gen=$_imageCacheGeneration' : base;
  }

  String buildPageCacheKey({
    required int mangaId,
    required int chapterId,
    required int page,
    required String url,
    String? revision,
    bool includeGeneration = false,
  }) {
    final resolved = resolveUrl(url);
    final base =
        'origin=$normalizedOrigin|acct=$accountScope|manga=$mangaId|ch=$chapterId|page=$page|rev=${revision ?? ''}|url=$resolved';
    return includeGeneration ? '$base|gen=$_imageCacheGeneration' : base;
  }

  static String _normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 'http://127.0.0.1:4567';
    return trimmed.replaceAll(RegExp(r'/+$'), '');
  }

  String resolveUrl(String? path) {
    if (path == null || path.isEmpty) return '';
    if (path.startsWith('http://') || path.startsWith('https://')) return path;
    final clean = path.startsWith('/') ? path : '/$path';
    return '$baseUrl$clean';
  }

  Map<String, String> _userAgentHeader() {
    final ua = customUserAgent?.trim();
    if (ua == null || ua.isEmpty) return const {};
    return {'User-Agent': ua};
  }

  int _effectivePort(Uri uri) {
    if (uri.hasPort && uri.port > 0) return uri.port;
    return uri.scheme.toLowerCase() == 'https' ? 443 : 80;
  }

  bool _isSameOrigin(Uri target) {
    final base = Uri.tryParse(baseUrl);
    if (base == null || !base.hasScheme || base.host.isEmpty) return false;
    if (!target.hasScheme || target.host.isEmpty) return false;
    return base.scheme.toLowerCase() == target.scheme.toLowerCase() &&
        base.host.toLowerCase() == target.host.toLowerCase() &&
        _effectivePort(base) == _effectivePort(target);
  }

  Map<String, String> authHeadersForUrl(String url) {
    final resolved = resolveUrl(url);
    final target = Uri.tryParse(resolved);
    if (target == null || !_isSameOrigin(target)) {
      return const {};
    }
    return authHeaders();
  }

  dynamic _decodeResponseBody(dynamic raw, int status) {
    if (raw is! String) return raw;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const <String, dynamic>{};
    try {
      return jsonDecode(trimmed);
    } on FormatException {
      final preview =
          trimmed.length > 120 ? '${trimmed.substring(0, 120)}…' : trimmed;
      final hint =
          trimmed.startsWith('<') ? '（收到 HTML 响应，可能是认证拦截或反代错误）' : '';
      throw Exception('HTTP $status: 服务端返回非 JSON 内容$hint: $preview');
    }
  }

  Map<String, String> authHeaders() {
    final headers = <String, String>{};
    switch (authMode) {
      case SuwayomiAuthMode.none:
        break;
      case SuwayomiAuthMode.basicAuth:
        final token = base64Encode(utf8.encode('$username:$password'));
        headers['Authorization'] = 'Basic $token';
        break;
      case SuwayomiAuthMode.uiLogin:
        if (accessToken != null && accessToken!.isNotEmpty) {
          headers['Authorization'] = 'Bearer $accessToken';
        }
        break;
      case SuwayomiAuthMode.simpleLogin:
        if (_sessionCookie != null && _sessionCookie!.isNotEmpty) {
          headers['Cookie'] = _sessionCookie!;
        }
        break;
    }
    return headers;
  }

  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    bool allowRefresh = true,
  }) async {
    final response = await _dio.post<dynamic>(
      '$baseUrl/api/graphql',
      data: {
        'query': query,
        if (variables != null) 'variables': variables,
      },
      options: Options(
        headers: {
          'Content-Type': 'application/json',
          ..._userAgentHeader(),
          ...authHeaders(),
        },
      ),
    );
    if (response.statusCode == 401 &&
        allowRefresh &&
        authMode == SuwayomiAuthMode.uiLogin &&
        refreshToken != null &&
        refreshToken!.isNotEmpty) {
      await _refreshAccessToken();
      return execute(query, variables: variables, allowRefresh: false);
    }
    final status = response.statusCode ?? 0;
    final body = _decodeResponseBody(response.data, status);
    if (status < 200 || status >= 300) {
      throw Exception('HTTP $status: $body');
    }
    if (body is! Map<String, dynamic>) {
      throw Exception('Invalid GraphQL response: $body');
    }
    final errors = body['errors'] as List?;
    if (errors != null && errors.isNotEmpty) {
      final msgs = errors
          .map((e) => (e is Map ? e['message'] : e).toString())
          .join('; ');
      throw Exception(msgs);
    }
    return (body['data'] as Map<String, dynamic>?) ?? const {};
  }

  static void _mergeSetCookies(Map<String, String> target, List<String>? list) {
    if (list == null) return;
    for (final raw in list) {
      final pair = raw.split(';').first.trim();
      final eq = pair.indexOf('=');
      if (eq <= 0) continue;
      final name = pair.substring(0, eq).trim();
      final value = pair.substring(eq + 1).trim();
      if (value.isEmpty) {
        target.remove(name);
      } else {
        target[name] = value;
      }
    }
  }

  static String _formatCookieHeader(Map<String, String> cookies) =>
      cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');

  Future<void> login() async {
    if (authMode == SuwayomiAuthMode.uiLogin) {
      final data = await execute(
        r'''
        mutation Login($input: LoginInput!) {
          login(input: $input) { accessToken refreshToken }
        }
        ''',
        variables: {
          'input': {'username': username, 'password': password},
        },
        allowRefresh: false,
      );
      final loginData = data['login'];
      if (loginData is! Map<String, dynamic>) {
        throw Exception('登录失败：用户名或密码错误（服务端未返回登录令牌）');
      }
      final nextAccess = loginData['accessToken'] as String?;
      if (nextAccess == null || nextAccess.isEmpty) {
        throw Exception('登录失败：服务端未返回 accessToken');
      }
      accessToken = nextAccess;
      refreshToken = loginData['refreshToken'] as String?;
    } else if (authMode == SuwayomiAuthMode.simpleLogin) {
      final pageRes = await _dio.get<String>(
        '$baseUrl/login.html',
        options: Options(headers: _userAgentHeader()),
      );
      final pageStatus = pageRes.statusCode ?? 0;
      if (pageStatus >= 400) {
        throw Exception('Simple Login 获取登录页失败 (HTTP $pageStatus)');
      }
      final cookieMap = <String, String>{};
      _mergeSetCookies(cookieMap, pageRes.headers.map['set-cookie']);
      final cookieStr = _formatCookieHeader(cookieMap);
      final csrfMatch = RegExp(r'name="csrf-token"\s+value="([^"]+)"')
          .firstMatch(pageRes.data ?? '');
      final loginRes = await _dio.post<String>(
        '$baseUrl/login.html',
        data: {
          'user': username,
          'pass': password,
          if (csrfMatch != null) 'csrf-token': csrfMatch.group(1),
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          headers: {
            ..._userAgentHeader(),
            if (cookieStr.isNotEmpty) 'Cookie': cookieStr,
          },
          followRedirects: false,
        ),
      );
      final loginStatus = loginRes.statusCode ?? 0;
      if (loginStatus >= 400) {
        throw Exception('Simple Login 失败 (HTTP $loginStatus)：请检查用户名或密码');
      }
      final newCookies = loginRes.headers.map['set-cookie'];
      _mergeSetCookies(cookieMap, newCookies);
      final bodyText = loginRes.data ?? '';
      final isRedirect = loginStatus >= 300 && loginStatus < 400;
      if (!isRedirect &&
          (newCookies == null || newCookies.isEmpty) &&
          bodyText.contains('type="password"')) {
        throw Exception('Simple Login 失败：用户名或密码错误');
      }
      final merged = _formatCookieHeader(cookieMap);
      _sessionCookie = merged.isNotEmpty ? merged : null;
    }
  }

  Future<void> _refreshAccessToken() {
    final existing = _refreshingFuture;
    if (existing != null) return existing;
    final future = _doRefreshAccessToken();
    _refreshingFuture = future;
    return future.whenComplete(() {
      if (identical(_refreshingFuture, future)) {
        _refreshingFuture = null;
      }
    });
  }

  Future<void> _doRefreshAccessToken() async {
    final data = await execute(
      r'''
      mutation Refresh($input: RefreshTokenInput!) {
        refreshToken(input: $input) { accessToken }
      }
      ''',
      variables: {
        'input': {'refreshToken': refreshToken},
      },
      allowRefresh: false,
    );
    final refreshData = data['refreshToken'];
    if (refreshData is! Map<String, dynamic>) {
      throw Exception('会话刷新失败：服务端未返回令牌');
    }
    final nextAccess = refreshData['accessToken'] as String?;
    if (nextAccess == null || nextAccess.isEmpty) {
      throw Exception('会话刷新失败：accessToken 为空');
    }
    accessToken = nextAccess;
  }

  Future<SuwayomiServerInfo> bootstrap() async {
    if ((authMode == SuwayomiAuthMode.uiLogin ||
            authMode == SuwayomiAuthMode.simpleLogin) &&
        username.isNotEmpty &&
        password.isNotEmpty &&
        (accessToken == null || accessToken!.isEmpty) &&
        (_sessionCookie == null || _sessionCookie!.isEmpty)) {
      await login();
    }
    final data = await execute('''
      query Bootstrap {
        aboutServer { name version buildType }
        user { id username }
      }
    ''');
    final info = data['aboutServer'] as Map<String, dynamic>? ?? const {};
    final user = data['user'] as Map<String, dynamic>? ?? const {};
    return SuwayomiServerInfo(
      name: info['name'] as String? ?? 'Suwayomi-Server',
      version: info['version'] as String? ?? '',
      buildType: info['buildType'] as String? ?? '',
      username: user['username'] as String? ?? '',
      connected: true,
    );
  }

  static const _categoryFields =
      'id order name default includeInUpdate isDefaultCategory meta { key value categoryId }';
  static const _chapterFields =
      'id url name uploadDate chapterNumber scanlator mangaId sourceOrder fetchedAt pageCount isDownloaded user { isRead isBookmarked lastPageRead lastReadAt isDownloaded }';
  static const _mangaFields =
      'id sourceId url title thumbnailUrl artist author description genre status realUrl hasDuplicateChapters inLibrary user { inLibrary unreadCount downloadCount } categories { nodes { $_categoryFields } } source { id name displayName } meta { key value mangaId }';
  static const _extFields =
      'pkgName name versionName lang isInstalled hasUpdate isNsfw iconUrl repo';

  Future<List<SuwayomiCategory>> getCategories() async {
    final data = await execute('''
      query Categories {
        categories(order: [{by: ORDER, byType: ASC}], first: 200) {
          nodes { $_categoryFields }
        }
      }
    ''');
    final nodes =
        ((data['categories'] as Map<String, dynamic>)['nodes'] as List?) ??
            const [];
    return nodes
        .map((e) => SuwayomiCategory.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<SuwayomiCategory> createCategory(String name) async {
    final data = await execute(
      '''
      mutation CreateCategory(\$input: CreateCategoryInput!) {
        createCategory(input: \$input) { category { $_categoryFields } }
      }
      ''',
      variables: {
        'input': {'name': name},
      },
    );
    return SuwayomiCategory.fromJson(
      (data['createCategory'] as Map<String, dynamic>)['category']
          as Map<String, dynamic>,
    );
  }

  Future<void> deleteCategory(int id) async {
    await execute(
      r'''
      mutation DeleteCategory($input: DeleteCategoryInput!) {
        deleteCategory(input: $input) { category { id } }
      }
      ''',
      variables: {
        'input': {'categoryId': id},
      },
    );
  }

  Future<void> setCategoryHidden(int categoryId, bool hidden) async {
    await execute(
      r'''
      mutation SetCatMeta($input: SetCategoryMetaInput!) {
        setCategoryMeta(input: $input) { meta { key value categoryId } }
      }
      ''',
      variables: {
        'input': {
          'meta': {
            'categoryId': categoryId,
            'key': SuwayomiMetaKeys.hidden,
            'value': hidden.toString(),
          },
        },
      },
    );
  }

  Future<SuwayomiCategory> updateCategory({
    required int id,
    String? name,
    bool? isDefault,
    String? includeInUpdate,
  }) async {
    final patch = <String, dynamic>{};
    if (name != null) patch['name'] = name;
    if (isDefault != null) patch['default'] = isDefault;
    if (includeInUpdate != null) patch['includeInUpdate'] = includeInUpdate;
    final data = await execute(
      '''
      mutation UpdateCategory(\$input: UpdateCategoryInput!) {
        updateCategory(input: \$input) { category { $_categoryFields } }
      }
      ''',
      variables: {
        'input': {'id': id, 'patch': patch},
      },
    );
    return SuwayomiCategory.fromJson(
      (data['updateCategory'] as Map<String, dynamic>)['category']
          as Map<String, dynamic>,
    );
  }

  Future<void> updateCategoryOrder(int id, int position) async {
    await execute(
      r'''
      mutation UpdateCategoryOrder($input: UpdateCategoryOrderInput!) {
        updateCategoryOrder(input: $input) {
          categories { id order }
        }
      }
      ''',
      variables: {
        'input': {'id': id, 'position': position},
      },
    );
  }

  Future<List<SuwayomiManga>> getLibraryMangas() async {
    final all = <SuwayomiManga>[];
    String? cursor;
    do {
      final data = await execute(
        '''
        query Library(\$first: Int!, \$after: Cursor) {
          mangas(condition: {inLibrary: true}, order: [{by: TITLE, byType: ASC}], first: \$first, after: \$after) {
            nodes { $_mangaFields }
            pageInfo { hasNextPage endCursor }
          }
        }
        ''',
        variables: {'first': 100, 'after': cursor},
      );
      final conn = data['mangas'] as Map<String, dynamic>;
      final nodes = (conn['nodes'] as List?) ?? const [];
      all.addAll(nodes.map(
        (e) => SuwayomiManga.fromJson(e as Map<String, dynamic>, resolveUrl),
      ));
      final pageInfo = conn['pageInfo'] as Map<String, dynamic>?;
      final hasNext = pageInfo != null && pageInfo['hasNextPage'] == true;
      final nextCursor = hasNext ? pageInfo['endCursor'] as String? : null;
      if (nextCursor == null || nextCursor == cursor) break;
      cursor = nextCursor;
    } while (true);
    return all;
  }

  Future<(SuwayomiManga, List<SuwayomiChapter>)> getMangaDetail(
    int mangaId, {
    bool refreshFromSource = false,
  }) async {
    if (refreshFromSource) {
      final data = await execute(
        '''
        mutation Refresh(\$input: FetchMangaAndChaptersInput!) {
          fetchMangaAndChapters(input: \$input) {
            manga { $_mangaFields }
            chapters { $_chapterFields }
          }
        }
        ''',
        variables: {
          'input': {
            'id': mangaId,
            'fetchManga': true,
            'fetchChapters': true,
          },
        },
      );
      final res = data['fetchMangaAndChapters'] as Map<String, dynamic>;
      return (
        SuwayomiManga.fromJson(res['manga'] as Map<String, dynamic>, resolveUrl),
        ((res['chapters'] as List?) ?? const [])
            .map((e) =>
                SuwayomiChapter.fromJson(e as Map<String, dynamic>, resolveUrl))
            .toList(),
      );
    }

    final chNodes = <Map<String, dynamic>>[];
    Map<String, dynamic>? mangaJson;
    String? cursor;
    do {
      final data = await execute(
        '''
        query Detail(\$id: Int!, \$first: Int!, \$after: Cursor) {
          manga(id: \$id) { $_mangaFields }
          chapters(condition: {mangaId: \$id}, order: [{by: SOURCE_ORDER, byType: ASC}], first: \$first, after: \$after) {
            nodes { $_chapterFields }
            pageInfo { hasNextPage endCursor }
          }
        }
        ''',
        variables: {'id': mangaId, 'first': 500, 'after': cursor},
      );
      mangaJson ??= data['manga'] as Map<String, dynamic>;
      final conn = data['chapters'] as Map<String, dynamic>;
      final nodes = (conn['nodes'] as List?) ?? const [];
      chNodes.addAll(nodes.whereType<Map<String, dynamic>>());
      final pageInfo = conn['pageInfo'] as Map<String, dynamic>?;
      final hasNext = pageInfo != null && pageInfo['hasNextPage'] == true;
      final nextCursor = hasNext ? pageInfo['endCursor'] as String? : null;
      if (nextCursor == null || nextCursor == cursor) break;
      cursor = nextCursor;
    } while (true);
    return (
      SuwayomiManga.fromJson(mangaJson, resolveUrl),
      chNodes
          .map((e) => SuwayomiChapter.fromJson(e, resolveUrl))
          .toList(),
    );
  }

  Future<SuwayomiManga> setMangaInLibrary(int mangaId, bool inLibrary) async {
    final data = await execute(
      '''
      mutation UpdateManga(\$input: UpdateMangaInput!) {
        updateManga(input: \$input) { manga { $_mangaFields } }
      }
      ''',
      variables: {
        'input': {
          'id': mangaId,
          'patch': {'inLibrary': inLibrary},
        },
      },
    );
    return SuwayomiManga.fromJson(
      (data['updateManga'] as Map<String, dynamic>)['manga']
          as Map<String, dynamic>,
      resolveUrl,
    );
  }

  Future<void> updateMangaCategories(int mangaId, List<int> categoryIds) async {
    await execute(
      r'''
      mutation UpdateCats($input: UpdateMangaCategoriesInput!) {
        updateMangaCategories(input: $input) { manga { id } }
      }
      ''',
      variables: {
        'input': {
          'id': mangaId,
          'patch': {
            'clearCategories': true,
            'addToCategories': categoryIds,
          },
        },
      },
    );
  }

  Future<void> saveMangaNote(int mangaId, String note) async {
    if (note.trim().isEmpty) {
      await execute(
        r'''
        mutation DelNote($input: DeleteMangaMetaInput!) {
          deleteMangaMeta(input: $input) { meta { key } }
        }
        ''',
        variables: {
          'input': {'mangaId': mangaId, 'key': SuwayomiMetaKeys.notes},
        },
      );
    } else {
      await execute(
        r'''
        mutation SetNote($input: SetMangaMetaInput!) {
          setMangaMeta(input: $input) { meta { key value mangaId } }
        }
        ''',
        variables: {
          'input': {
            'meta': {
              'mangaId': mangaId,
              'key': SuwayomiMetaKeys.notes,
              'value': note,
            },
          },
        },
      );
    }
  }

  // Share ordering across readers of the same chapter on this connection.
  final _progress = <int, List<_ProgressWrite>>{};

  Future<SuwayomiChapter> saveReadingProgress({
    required int chapterId,
    required int lastPageRead,
    bool isRead = false,
  }) {
    final queue = _progress.putIfAbsent(chapterId, () => []);
    // Never replace the in-flight request or discard a completion event.
    if (!isRead && queue.length > 1 && !queue.last.markRead) {
      queue.last.page = lastPageRead;
      return queue.last.result.future;
    }
    final write = _ProgressWrite(lastPageRead, isRead);
    queue.add(write);
    if (queue.length == 1) unawaited(_drainProgress(chapterId, queue));
    return write.result.future;
  }

  Future<void> _drainProgress(int id, List<_ProgressWrite> queue) async {
    while (queue.isNotEmpty) {
      final write = queue.first;
      try {
        write.result.complete(await updateChapter(
          chapterId: id,
          lastPageRead: write.page,
          isRead: write.markRead ? true : null,
        ));
      } catch (error, stack) {
        write.result.completeError(error, stack);
      }
      queue.removeAt(0);
    }
    _progress.remove(id);
  }

  Future<void> waitForReadingProgress(int id) async {
    while (_progress.containsKey(id)) {
      await _progress[id]!.last.result.future;
    }
  }

  Future<SuwayomiChapter> updateChapter({
    required int chapterId,
    bool? isRead,
    bool? isBookmarked,
    int? lastPageRead,
  }) async {
    final patch = <String, dynamic>{
      if (isRead != null) 'isRead': isRead,
      if (isBookmarked != null) 'isBookmarked': isBookmarked,
      if (lastPageRead != null) 'lastPageRead': lastPageRead,
    };
    final data = await execute(
      '''
      mutation UpdateCh(\$input: UpdateChapterInput!) {
        updateChapter(input: \$input) { chapter { $_chapterFields } }
      }
      ''',
      variables: {
        'input': {'id': chapterId, 'patch': patch},
      },
    );
    return SuwayomiChapter.fromJson(
      (data['updateChapter'] as Map<String, dynamic>)['chapter']
          as Map<String, dynamic>,
      resolveUrl,
    );
  }

  Future<List<SuwayomiChapter>> updateChapters({
    required List<int> chapterIds,
    bool? isRead,
    bool? isBookmarked,
    int? lastPageRead,
  }) async {
    if (chapterIds.isEmpty) return const [];
    final patch = <String, dynamic>{
      if (isRead != null) 'isRead': isRead,
      if (isBookmarked != null) 'isBookmarked': isBookmarked,
      if (lastPageRead != null) 'lastPageRead': lastPageRead,
    };
    final data = await execute(
      '''
      mutation UpdateChs(\$input: UpdateChaptersInput!) {
        updateChapters(input: \$input) { chapters { $_chapterFields } }
      }
      ''',
      variables: {
        'input': {'ids': chapterIds, 'patch': patch},
      },
    );
    final list =
        ((data['updateChapters'] as Map<String, dynamic>?)?['chapters']
                as List?) ??
            const [];
    return list
        .map((e) =>
            SuwayomiChapter.fromJson(e as Map<String, dynamic>, resolveUrl))
        .toList();
  }

  Future<void> updateMangasInLibrary(List<int> mangaIds, bool inLibrary) async {
    if (mangaIds.isEmpty) return;
    await execute(
      r'''
      mutation UpdateMangas($input: UpdateMangasInput!) {
        updateMangas(input: $input) { mangas { id } }
      }
      ''',
      variables: {
        'input': {
          'ids': mangaIds,
          'patch': {'inLibrary': inLibrary},
        },
      },
    );
  }

  Future<void> updateMangasCategories(
    List<int> mangaIds, {
    List<int>? addToCategories,
    List<int>? removeFromCategories,
    bool clearCategories = false,
  }) async {
    if (mangaIds.isEmpty) return;
    await execute(
      r'''
      mutation UpdateMangasCats($input: UpdateMangasCategoriesInput!) {
        updateMangasCategories(input: $input) { mangas { id } }
      }
      ''',
      variables: {
        'input': {
          'ids': mangaIds,
          'patch': {
            'clearCategories': clearCategories,
            if (addToCategories != null) 'addToCategories': addToCategories,
            if (removeFromCategories != null)
              'removeFromCategories': removeFromCategories,
          },
        },
      },
    );
  }

  Future<int> clearHistory({List<int>? chapterIds, int? mangaId}) async {
    final data = await execute(
      r'''
      mutation ClearHistory($input: ClearHistoryInput!) {
        clearHistory(input: $input) { clearedCount }
      }
      ''',
      variables: {
        'input': {
          if (chapterIds != null) 'chapterIds': chapterIds,
          if (mangaId != null) 'mangaId': mangaId,
        },
      },
    );
    return ((data['clearHistory'] as Map<String, dynamic>?)?['clearedCount']
                as num?)
            ?.toInt() ??
        0;
  }

  Future<(SuwayomiManga, int, int, int)> migrateManga({
    required int sourceMangaId,
    required int targetMangaId,
    bool copyCategories = true,
    bool copyNote = true,
    bool copyReadProgress = true,
    bool copyBookmarks = true,
    bool copyTrackRecords = true,
    bool removeSourceFromLibrary = true,
    void Function(List<String>)? onUnmatchedChapters,
  }) async {
    final data = await execute(
      '''
      mutation MigrateManga(\$input: MigrateMangaInput!) {
        migrateManga(input: \$input) {
          targetManga { $_mangaFields }
          copiedCategoriesCount
          copiedChaptersCount
          copiedTrackRecordsCount
          ${onUnmatchedChapters == null ? '' : 'unmatchedChapterNames'}
        }
      }
      ''',
      variables: {
        'input': {
          'sourceMangaId': sourceMangaId,
          'targetMangaId': targetMangaId,
          'copyCategories': copyCategories,
          'copyNote': copyNote,
          'copyReadProgress': copyReadProgress,
          'copyBookmarks': copyBookmarks,
          'copyTrackRecords': copyTrackRecords,
          'removeSourceFromLibrary': removeSourceFromLibrary,
        },
      },
    );
    final payload = data['migrateManga'] as Map<String, dynamic>;
    onUnmatchedChapters?.call(
      List<String>.from(payload['unmatchedChapterNames'] as List),
    );
    final target = SuwayomiManga.fromJson(
      payload['targetManga'] as Map<String, dynamic>,
      resolveUrl,
    );
    return (
      target,
      (payload['copiedCategoriesCount'] as num?)?.toInt() ?? 0,
      (payload['copiedChaptersCount'] as num?)?.toInt() ?? 0,
      (payload['copiedTrackRecordsCount'] as num?)?.toInt() ?? 0,
    );
  }

  Future<(bool, int, int)> getLibraryUpdateProgress() async {
    final data = await execute('''
      query LibUpdateStatus {
        libraryUpdateStatus {
          jobsInfo { isRunning totalJobs finishedJobs }
        }
      }
    ''');
    final info = (data['libraryUpdateStatus'] as Map<String, dynamic>?)?['jobsInfo']
        as Map<String, dynamic>?;
    return (
      info?['isRunning'] as bool? ?? false,
      (info?['finishedJobs'] as num?)?.toInt() ?? 0,
      (info?['totalJobs'] as num?)?.toInt() ?? 0,
    );
  }

  Future<void> setSourcePinned(String sourceId, bool pinned) async {
    if (pinned) {
      await execute(
        r'''
        mutation PinSource($input: SetSourceMetaInput!) {
          setSourceMeta(input: $input) { meta { key value } }
        }
        ''',
        variables: {
          'input': {
            'meta': {
              'sourceId': sourceId,
              'key': SuwayomiSource.pinnedMetaKey,
              'value': '1',
            },
          },
        },
      );
    } else {
      await execute(
        r'''
        mutation UnpinSource($input: DeleteSourceMetaInput!) {
          deleteSourceMeta(input: $input) { meta { key } }
        }
        ''',
        variables: {
          'input': {
            'sourceId': sourceId,
            'key': SuwayomiSource.pinnedMetaKey,
          },
        },
      );
    }
  }

  Future<void> updateExtensionsBatch(List<String> pkgNames) async {
    if (pkgNames.isEmpty) return;
    await execute(
      r'''
      mutation UpdateExts($input: UpdateExtensionsInput!) {
        updateExtensions(input: $input) { extensions { pkgName } }
      }
      ''',
      variables: {
        'input': {
          'ids': pkgNames,
          'patch': {'update': true},
        },
      },
    );
  }

  Future<List<String>> fetchChapterPages(int chapterId) async =>
      (await fetchReaderChapter(chapterId)).pages;

  Future<({
    List<String> pages,
    SuwayomiChapter chapter,
    ({int remotePage, String device})? conflict,
  })> fetchReaderChapter(int chapterId, {bool skipProgressSync = false}) async {
    await waitForReadingProgress(chapterId);
    LogManager.addLog(
      LogLevel.info,
      'Suwayomi',
      'fetchChapterPages(chapterId=$chapterId)',
    );
    final data = await execute(
      '''
      mutation Pages(\$input: FetchChapterPagesInput!) {
        fetchChapterPages(input: \$input) {
          pages
          chapter { $_chapterFields }
          syncConflict { remotePage deviceName }
        }
      }
      ''',
      variables: {
        'input': {
          'chapterId': chapterId,
          if (skipProgressSync) 'skipProgressSync': true,
        },
      },
    );
    final payload = data['fetchChapterPages'] as Map<String, dynamic>;
    final pages = payload['pages'] as List? ?? const [];
    final chapter = SuwayomiChapter.fromJson(
        payload['chapter'] as Map<String, dynamic>, resolveUrl);
    if (chapter.id != chapterId) throw StateError('章节进度与请求不符');
    final conflict = payload['syncConflict'] as Map<String, dynamic>?;
    final resolved = pages.map((e) => resolveUrl(e.toString())).toList();
    LogManager.addLog(
      LogLevel.info,
      'Suwayomi',
      'fetchChapterPages(chapterId=$chapterId) -> ${resolved.length} pages',
    );
    return (
      pages: resolved,
      chapter: chapter,
      conflict: conflict == null ? null : (
        remotePage: (conflict['remotePage'] as num).toInt(),
        device: conflict['deviceName'] as String,
      ),
    );
  }

  Future<List<SuwayomiChapter>> getRecentUpdates({int first = 80}) async {
    final data = await execute(
      '''
      query Updates(\$first: Int!) {
        chapters(filter: {inLibrary: {equalTo: true}}, order: [{by: FETCHED_AT, byType: DESC}], first: \$first) {
          nodes { $_chapterFields manga { $_mangaFields } }
        }
      }
      ''',
      variables: {'first': first},
    );
    final nodes =
        ((data['chapters'] as Map<String, dynamic>)['nodes'] as List?) ??
            const [];
    return nodes
        .map((e) =>
            SuwayomiChapter.fromJson(e as Map<String, dynamic>, resolveUrl))
        .toList();
  }

  Future<List<SuwayomiChapter>> getHistory({int first = 200}) async {
    final data = await execute(
      '''
      query History(\$first: Int!) {
        chapters(filter: {lastReadAt: {greaterThan: "0"}}, order: [{by: LAST_READ_AT, byType: DESC}], first: \$first) {
          nodes { $_chapterFields manga { $_mangaFields } }
        }
      }
      ''',
      variables: {'first': first},
    );
    final nodes =
        ((data['chapters'] as Map<String, dynamic>)['nodes'] as List?) ??
            const [];
    final seen = <int>{};
    final result = <SuwayomiChapter>[];
    for (final raw in nodes) {
      final ch =
          SuwayomiChapter.fromJson(raw as Map<String, dynamic>, resolveUrl);
      if (ch.manga != null && seen.add(ch.manga!.id)) {
        result.add(ch);
      }
    }
    return result;
  }

  Future<void> triggerLibraryUpdate() async {
    await execute(
      r'''
      mutation UpdateLib {
        updateLibrary(input: {categories: null}) {
          updateStatus { jobsInfo { isRunning totalJobs } }
        }
      }
      ''',
    );
  }

  Future<void> updateCategoryManga(int categoryId) async {
    await execute(
      r'''
      mutation UpdateCatLib($input: UpdateCategoryMangaInput!) {
        updateCategoryManga(input: $input) {
          updateStatus { isRunning }
        }
      }
      ''',
      variables: {
        'input': {
          'categories': [categoryId],
        },
      },
    );
  }

  Future<void> stopLibraryUpdate() async {
    await execute(
      r'''
      mutation StopLibUpdate {
        updateStop(input: {}) { clientMutationId }
      }
      ''',
    );
  }

  Future<List<SuwayomiUpdateError>> getLibraryUpdateErrors() async {
    final data = await execute('''
      query UpdateErrors {
        libraryUpdateErrors {
          id
          message
          occurredAt
          manga {
            id
            title
            thumbnailUrl
            sourceId
            categories { nodes { id meta { key value } } }
          }
        }
      }
    ''');
    final list = (data['libraryUpdateErrors'] as List?) ?? const [];
    return list
        .map((e) => SuwayomiUpdateError.fromJson(
              e as Map<String, dynamic>,
              resolveUrl,
            ))
        .toList();
  }

  Future<int> clearLibraryUpdateErrors({List<int>? mangaIds}) async {
    final data = await execute(
      r'''
      mutation ClearUpdateErrors($input: ClearLibraryUpdateErrorsInput!) {
        clearLibraryUpdateErrors(input: $input) { clearedCount }
      }
      ''',
      variables: {
        'input': {
          if (mangaIds != null) 'mangaIds': mangaIds,
        },
      },
    );
    return ((data['clearLibraryUpdateErrors']
            as Map<String, dynamic>)['clearedCount'] as num?)
        ?.toInt() ??
        0;
  }

  Future<List<SuwayomiSource>> getSources() async {
    final all = <SuwayomiSource>[];
    String? cursor;
    do {
      final data = await execute(
        '''
        query Sources(\$first: Int!, \$after: Cursor) {
          sources(first: \$first, after: \$after) {
            nodes {
              id
              name
              displayName
              lang
              iconUrl
              supportsLatest
              isNsfw
              isConfigurable
              baseUrl
              homeUrl
              meta { key value }
            }
            pageInfo { hasNextPage endCursor }
          }
        }
        ''',
        variables: {'first': 200, 'after': cursor},
      );
      final conn = data['sources'] as Map<String, dynamic>;
      final nodes = (conn['nodes'] as List?) ?? const [];
      all.addAll(nodes.map(
        (e) => SuwayomiSource.fromJson(e as Map<String, dynamic>, resolveUrl),
      ));
      final pageInfo = conn['pageInfo'] as Map<String, dynamic>?;
      final hasNext = pageInfo != null && pageInfo['hasNextPage'] == true;
      final nextCursor = hasNext ? pageInfo['endCursor'] as String? : null;
      if (nextCursor == null || nextCursor == cursor) break;
      cursor = nextCursor;
    } while (true);
    return all;
  }

  static const _leafFilterFields = '''
    __typename
    ... on HeaderFilter { name }
    ... on SeparatorFilter { name }
    ... on SelectFilter { name values selectDefault: default }
    ... on TextFilter { name textDefault: default }
    ... on CheckBoxFilter { name checkBoxDefault: default }
    ... on TriStateFilter { name triDefault: default }
    ... on SortFilter { name values sortDefault: default { index ascending } }
  ''';

  static const _preferenceFields = '''
    __typename
    ... on SwitchPreference {
      key title summary visible enabled switchValue: currentValue switchDefault: default
    }
    ... on CheckBoxPreference {
      key title summary visible enabled checkBoxValue: currentValue checkBoxDefault: default
    }
    ... on EditTextPreference {
      key title summary visible enabled editTextValue: currentValue editTextDefault: default dialogTitle dialogMessage text
    }
    ... on ListPreference {
      key title summary visible enabled listValue: currentValue listDefault: default entries entryValues
    }
    ... on MultiSelectListPreference {
      key title summary visible enabled multiSelectValue: currentValue multiSelectDefault: default dialogTitle dialogMessage entries entryValues
    }
  ''';

  Future<List<SuwayomiFilterItem>> getSourceFilters(String sourceId) async {
    final data = await execute(
      '''
      query SourceFilters(\$id: LongString!) {
        source(id: \$id) {
          filters {
            $_leafFilterFields
            ... on GroupFilter {
              name
              filters {
                $_leafFilterFields
              }
            }
          }
        }
      }
      ''',
      variables: {'id': sourceId},
    );
    final src = data['source'] as Map<String, dynamic>?;
    final raw = (src?['filters'] as List?) ?? const [];
    return [
      for (var i = 0; i < raw.length; i++)
        SuwayomiFilterItem.fromJson(i, raw[i] as Map<String, dynamic>),
    ];
  }

  Future<(SuwayomiSource, List<SuwayomiSourcePreference>)>
      getSourcePreferences(String sourceId) async {
    final data = await execute(
      '''
      query SourcePrefs(\$id: LongString!) {
        source(id: \$id) {
          id name displayName lang iconUrl supportsLatest isNsfw isConfigurable baseUrl homeUrl
          preferences {
            $_preferenceFields
          }
        }
      }
      ''',
      variables: {'id': sourceId},
    );
    final srcJson = data['source'] as Map<String, dynamic>;
    final source = SuwayomiSource.fromJson(srcJson, resolveUrl);
    final rawPrefs = (srcJson['preferences'] as List?) ?? const [];
    final prefs = [
      for (var i = 0; i < rawPrefs.length; i++)
        SuwayomiSourcePreference.fromJson(
          i,
          rawPrefs[i] as Map<String, dynamic>,
        ),
    ];
    return (source, prefs);
  }

  Future<List<SuwayomiSourcePreference>> updateSourcePreference({
    required String sourceId,
    required int position,
    String? key,
    String? preferenceType,
    bool? switchState,
    bool? checkBoxState,
    String? editTextState,
    String? listState,
    List<String>? multiSelectState,
  }) async {
    final trimmedPreferenceType = preferenceType?.trim();
    final change = <String, dynamic>{
      'position': position,
      if (key != null && key.isNotEmpty) 'key': key,
      if (trimmedPreferenceType != null && trimmedPreferenceType.isNotEmpty)
        'preferenceType': trimmedPreferenceType,
      if (switchState != null) 'switchState': switchState,
      if (checkBoxState != null) 'checkBoxState': checkBoxState,
      if (editTextState != null) 'editTextState': editTextState,
      if (listState != null) 'listState': listState,
      if (multiSelectState != null) 'multiSelectState': multiSelectState,
    };
    final data = await execute(
      '''
      mutation UpdateSourcePref(\$input: UpdateSourcePreferenceInput!) {
        updateSourcePreference(input: \$input) {
          preferences {
            $_preferenceFields
          }
        }
      }
      ''',
      variables: {
        'input': {
          'source': sourceId,
          'change': change,
        },
      },
    );
    final rawPrefs = ((data['updateSourcePreference']
            as Map<String, dynamic>?)?['preferences'] as List?) ??
        const [];
    return [
      for (var i = 0; i < rawPrefs.length; i++)
        SuwayomiSourcePreference.fromJson(
          i,
          rawPrefs[i] as Map<String, dynamic>,
        ),
    ];
  }

  Future<List<SuwayomiSourceCookie>> getSourceCookies(String sourceId) async {
    try {
      final data = await execute(
        r'''
        query SourceCookies($id: LongString!) {
          source(id: $id) {
            cookies { name domain path httpOnly secure }
          }
        }
        ''',
        variables: {'id': sourceId},
      );
      final raw = ((data['source'] as Map<String, dynamic>?)?['cookies']
              as List?) ??
          const [];
      return raw
          .map((e) => SuwayomiSourceCookie.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<List<SuwayomiSourceCookie>> setSourceCookies({
    required String sourceId,
    String? url,
    String? cookieHeader,
    List<Map<String, dynamic>>? cookies,
    String? userAgent,
  }) async {
    final data = await execute(
      r'''
      mutation SetSourceCookies($input: SetSourceCookiesInput!) {
        setSourceCookies(input: $input) {
          cookieCount
          cookies { name domain path httpOnly secure }
        }
      }
      ''',
      variables: {
        'input': {
          'sourceId': sourceId,
          if (url != null && url.isNotEmpty) 'url': url,
          if (cookieHeader != null && cookieHeader.isNotEmpty)
            'cookieHeader': cookieHeader,
          if (cookies != null && cookies.isNotEmpty) 'cookies': cookies,
          if (userAgent != null && userAgent.isNotEmpty) 'userAgent': userAgent,
        },
      },
    );
    final raw = ((data['setSourceCookies'] as Map<String, dynamic>?)?['cookies']
            as List?) ??
        const [];
    return raw
        .map((e) => SuwayomiSourceCookie.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<({String userAgent, String customUserAgent, bool forceOverride})>
      setDefaultUserAgent({
    required String userAgent,
    bool? forceOverride,
  }) async {
    final input = <String, dynamic>{
      'userAgent': userAgent.trim(),
      if (forceOverride != null) 'forceOverride': forceOverride,
    };
    final data = await execute(
      r'''
      mutation SetDefaultUserAgent($input: SetDefaultUserAgentInput!) {
        setDefaultUserAgent(input: $input) {
          userAgent
          customUserAgent
          forceOverride
        }
      }
      ''',
      variables: {'input': input},
    );
    final raw = data['setDefaultUserAgent'] as Map<String, dynamic>?;
    if (raw == null) {
      throw Exception('后端未返回 setDefaultUserAgent 结果');
    }
    return (
      userAgent: (raw['userAgent'] as String?) ?? '',
      customUserAgent: (raw['customUserAgent'] as String?) ?? '',
      forceOverride: raw['forceOverride'] == true,
    );
  }

  Future<({bool conservativeMode, int minIntervalMs, bool throttleImages})>
      setCloudflarePolicy({
    required bool conservativeMode,
    int? minIntervalMs,
    bool? throttleImages,
  }) async {
    final input = <String, dynamic>{
      'conservativeMode': conservativeMode,
      if (minIntervalMs != null) 'minIntervalMs': minIntervalMs,
      if (throttleImages != null) 'throttleImages': throttleImages,
    };
    final data = await execute(
      r'''
      mutation SetCloudflarePolicy($input: SetCloudflarePolicyInput!) {
        setCloudflarePolicy(input: $input) {
          conservativeMode
          minIntervalMs
          throttleImages
        }
      }
      ''',
      variables: {'input': input},
    );
    final raw = data['setCloudflarePolicy'] as Map<String, dynamic>?;
    if (raw == null) {
      throw Exception('后端未返回 setCloudflarePolicy 结果');
    }
    return (
      conservativeMode: raw['conservativeMode'] == true,
      minIntervalMs: (raw['minIntervalMs'] as num?)?.toInt() ?? 800,
      throttleImages: raw['throttleImages'] == true,
    );
  }

  Future<int> clearSourceCookies(String sourceId) async {
    final data = await execute(
      r'''
      mutation ClearSourceCookies($input: ClearSourceCookiesInput!) {
        clearSourceCookies(input: $input) { clearedCount }
      }
      ''',
      variables: {
        'input': {'sourceId': sourceId},
      },
    );
    return ((data['clearSourceCookies']
                as Map<String, dynamic>?)?['clearedCount'] as num?)
            ?.toInt() ??
        0;
  }

  Future<(List<SuwayomiManga>, bool)> fetchSourceManga({
    required String sourceId,
    String type = 'POPULAR',
    int page = 1,
    String? query,
    List<Map<String, dynamic>>? filters,
  }) async {
    final data = await execute(
      '''
      mutation Browse(\$input: FetchSourceMangaInput!) {
        fetchSourceManga(input: \$input) {
          mangas { $_mangaFields }
          hasNextPage
        }
      }
      ''',
      variables: {
        'input': {
          'source': sourceId,
          'type': type,
          'page': page,
          if (query != null && query.isNotEmpty) 'query': query,
          if (filters != null && filters.isNotEmpty) 'filters': filters,
        },
      },
    );
    final res = data['fetchSourceManga'] as Map<String, dynamic>;
    final mangas = ((res['mangas'] as List?) ?? const [])
        .map((e) =>
            SuwayomiManga.fromJson(e as Map<String, dynamic>, resolveUrl))
        .toList();
    return (mangas, res['hasNextPage'] as bool? ?? false);
  }

  Future<(List<SuwayomiExtension>, List<SuwayomiStoreError>)> fetchExtensionsWithErrors() async {
    final data = await execute('''
      mutation FetchExts {
        fetchExtensions(input: {}) {
          extensions { $_extFields }
          storeErrors { indexUrl stage message }
        }
      }
    ''');
    final payload = data['fetchExtensions'] as Map<String, dynamic>;
    final list = (payload['extensions'] as List?) ?? const [];
    final errors = (payload['storeErrors'] as List?) ?? const [];
    return (
      list
          .map((e) =>
              SuwayomiExtension.fromJson(e as Map<String, dynamic>, resolveUrl))
          .toList(),
      errors
          .map((e) => SuwayomiStoreError.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  Future<List<SuwayomiExtension>> getExtensions({bool refresh = false}) async {
    if (refresh) {
      final res = await fetchExtensionsWithErrors();
      return res.$1;
    }
    final all = <SuwayomiExtension>[];
    String? cursor;
    do {
      final data = await execute(
        '''
        query Extensions(\$first: Int!, \$after: Cursor) {
          extensions(first: \$first, after: \$after) {
            nodes { $_extFields }
            pageInfo { hasNextPage endCursor }
          }
        }
        ''',
        variables: {'first': 500, 'after': cursor},
      );
      final conn = data['extensions'] as Map<String, dynamic>;
      final nodes = (conn['nodes'] as List?) ?? const [];
      all.addAll(nodes.map(
        (e) => SuwayomiExtension.fromJson(e as Map<String, dynamic>, resolveUrl),
      ));
      final pageInfo = conn['pageInfo'] as Map<String, dynamic>?;
      final hasNext = pageInfo != null && pageInfo['hasNextPage'] == true;
      final nextCursor = hasNext ? pageInfo['endCursor'] as String? : null;
      if (nextCursor == null || nextCursor == cursor) break;
      cursor = nextCursor;
    } while (true);
    return all;
  }

  Future<SuwayomiExtension?> changeExtension(
      String pkgName, String action) async {
    final data = await execute(
      '''
      mutation ChangeExt(\$input: UpdateExtensionInput!) {
        updateExtension(input: \$input) {
          extension { $_extFields }
        }
      }
      ''',
      variables: {
        'input': {
          'id': pkgName,
          'patch': {action: true},
        },
      },
    );
    final extJson = (data['updateExtension']
        as Map<String, dynamic>?)?['extension'] as Map<String, dynamic>?;
    return extJson == null
        ? null
        : SuwayomiExtension.fromJson(extJson, resolveUrl);
  }

  Future<List<SuwayomiExtensionStore>> getExtensionStores() async {
    final data = await execute('''
      query Stores {
        extensionStores(first: 100) {
          nodes { name indexUrl isLegacy }
        }
      }
    ''');
    final nodes =
        ((data['extensionStores'] as Map<String, dynamic>)['nodes'] as List?) ??
            const [];
    return nodes
        .map((e) => SuwayomiExtensionStore.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Adds an extension store AND immediately triggers fetchExtensions so users get real feedback.
  Future<(List<SuwayomiExtension>, List<SuwayomiStoreError>)>
      addExtensionStoreAndFetch(
    String indexUrl,
  ) async {
    await execute(
      r'''
      mutation AddStore($input: AddExtensionStoreInput!) {
        addExtensionStore(input: $input) {
          extensionStore { name indexUrl isLegacy }
        }
      }
      ''',
      variables: {
        'input': {'indexUrl': indexUrl},
      },
    );
    return fetchExtensionsWithErrors();
  }

  Future<void> removeExtensionStore(String indexUrl) async {
    await execute(
      r'''
      mutation RemoveStore($input: RemoveExtensionStoreInput!) {
        removeExtensionStore(input: $input) {
          extensionStore { indexUrl }
        }
      }
      ''',
      variables: {
        'input': {'indexUrl': indexUrl},
      },
    );
  }

  static const _downloadStatusFields = '''
    state
    queue {
      state progress position errorMessage
      chapter { id mangaId name }
      manga { id title }
    }
  ''';

  (bool, List<SuwayomiDownloadItem>) _parseDownloadStatus(
      Map<String, dynamic>? st) {
    if (st == null) return (false, const <SuwayomiDownloadItem>[]);
    final queue = ((st['queue'] as List?) ?? const [])
        .map((e) => SuwayomiDownloadItem.fromJson(e as Map<String, dynamic>))
        .toList()
      ..sort((a, b) {
        final byPos = a.position.compareTo(b.position);
        return byPos != 0 ? byPos : a.chapterId.compareTo(b.chapterId);
      });
    return (st['state'] == 'STARTED', queue);
  }

  Future<(bool, List<SuwayomiDownloadItem>)> getDownloadStatus() async {
    final data = await execute('''
      query Downloads {
        downloadStatus { $_downloadStatusFields }
      }
    ''');
    return _parseDownloadStatus(data['downloadStatus'] as Map<String, dynamic>?);
  }

  Future<(bool, List<SuwayomiDownloadItem>)> enqueueDownloads(
      List<int> chapterIds) async {
    if (chapterIds.isEmpty) return getDownloadStatus();
    final data = await execute(
      '''
      mutation Enqueue(\$input: EnqueueChapterDownloadsInput!) {
        enqueueChapterDownloads(input: \$input) {
          downloadStatus { $_downloadStatusFields }
        }
      }
      ''',
      variables: {
        'input': {'ids': chapterIds},
      },
    );
    final payload = data['enqueueChapterDownloads'] as Map<String, dynamic>?;
    return _parseDownloadStatus(
        payload?['downloadStatus'] as Map<String, dynamic>?);
  }

  Future<(bool, List<SuwayomiDownloadItem>)> dequeueDownload(
      int chapterId) async {
    final data = await execute(
      '''
      mutation Dequeue(\$input: DequeueChapterDownloadInput!) {
        dequeueChapterDownload(input: \$input) {
          downloadStatus { $_downloadStatusFields }
        }
      }
      ''',
      variables: {
        'input': {'id': chapterId},
      },
    );
    final payload = data['dequeueChapterDownload'] as Map<String, dynamic>?;
    return _parseDownloadStatus(
        payload?['downloadStatus'] as Map<String, dynamic>?);
  }

  Future<(bool, List<SuwayomiDownloadItem>)> reorderChapterDownload(
      int chapterId, int to) async {
    final data = await execute(
      '''
      mutation ReorderDownload(\$input: ReorderChapterDownloadInput!) {
        reorderChapterDownload(input: \$input) {
          downloadStatus { $_downloadStatusFields }
        }
      }
      ''',
      variables: {
        'input': {'chapterId': chapterId, 'to': to},
      },
    );
    final payload = data['reorderChapterDownload'] as Map<String, dynamic>?;
    return _parseDownloadStatus(
        payload?['downloadStatus'] as Map<String, dynamic>?);
  }

  Future<void> deleteDownloadedChapters(List<int> chapterIds) async {
    if (chapterIds.isEmpty) return;
    await execute(
      r'''
      mutation DeleteDownloaded($input: DeleteDownloadedChaptersInput!) {
        deleteDownloadedChapters(input: $input) {
          chapters { id isDownloaded }
        }
      }
      ''',
      variables: {
        'input': {'ids': chapterIds},
      },
    );
  }

  Future<List<SuwayomiChapter>> getDownloadedChapters({
    int first = 200,
    int maxTotal = 2000,
  }) async {
    final pageSize = first.clamp(1, 500);
    final all = <SuwayomiChapter>[];
    String? cursor;
    do {
      final data = await execute(
        '''
        query DownloadedChapters(\$first: Int!, \$after: Cursor) {
          chapters(
            filter: {isDownloaded: {equalTo: true}}
            order: [{by: FETCHED_AT, byType: DESC}]
            first: \$first
            after: \$after
          ) {
            nodes { $_chapterFields manga { $_mangaFields } }
            pageInfo { hasNextPage endCursor }
          }
        }
        ''',
        variables: {'first': pageSize, 'after': cursor},
      );
      final conn = data['chapters'] as Map<String, dynamic>?;
      final nodes = (conn?['nodes'] as List?) ?? const [];
      all.addAll(
        nodes.whereType<Map<String, dynamic>>().map(
              (e) => SuwayomiChapter.fromJson(e, resolveUrl),
            ),
      );
      if (all.length >= maxTotal) break;
      final pageInfo = conn?['pageInfo'] as Map<String, dynamic>?;
      final hasNext = pageInfo != null && pageInfo['hasNextPage'] == true;
      final nextCursor = hasNext ? pageInfo['endCursor'] as String? : null;
      if (nextCursor == null || nextCursor == cursor) break;
      cursor = nextCursor;
    } while (true);
    return all;
  }

  Future<(String, bool)> getDownloadSettings() async {
    final data = await execute('''
      query DownloadSettings {
        settings {
          downloadsPath
          downloadAsCbz
        }
      }
    ''');
    final s = data['settings'] as Map<String, dynamic>?;
    return (
      s?['downloadsPath'] as String? ?? '',
      s?['downloadAsCbz'] as bool? ?? false,
    );
  }

  Future<(String, bool)> updateDownloadSettings({
    String? downloadsPath,
    bool? downloadAsCbz,
  }) async {
    final patch = <String, dynamic>{
      if (downloadsPath != null) 'downloadsPath': downloadsPath,
      if (downloadAsCbz != null) 'downloadAsCbz': downloadAsCbz,
    };
    final data = await execute(
      r'''
      mutation SetDownloadSettings($input: SetSettingsInput!) {
        setSettings(input: $input) {
          settings {
            downloadsPath
            downloadAsCbz
          }
        }
      }
      ''',
      variables: {
        'input': {'settings': patch},
      },
    );
    final s = (data['setSettings'] as Map<String, dynamic>?)?['settings']
        as Map<String, dynamic>?;
    return (
      s?['downloadsPath'] as String? ?? '',
      s?['downloadAsCbz'] as bool? ?? false,
    );
  }

  Future<
      ({
        bool createSourceFolder,
        bool createMangaFolder,
        String pathTemplate,
        bool includeComicInfo,
        String previewPath,
      })> getDownloadPathPolicy() async {
    final data = await execute('''
      query DownloadPathPolicy {
        downloadPathPolicy {
          createSourceFolder
          createMangaFolder
          pathTemplate
          includeComicInfo
          previewPath
        }
      }
    ''');
    final raw = data['downloadPathPolicy'] as Map<String, dynamic>?;
    return (
      createSourceFolder: raw?['createSourceFolder'] as bool? ?? true,
      createMangaFolder: raw?['createMangaFolder'] as bool? ?? true,
      pathTemplate: raw?['pathTemplate'] as String? ?? '',
      includeComicInfo: raw?['includeComicInfo'] as bool? ?? true,
      previewPath: raw?['previewPath'] as String? ?? '',
    );
  }

  Future<
      ({
        bool createSourceFolder,
        bool createMangaFolder,
        String pathTemplate,
        bool includeComicInfo,
        String previewPath,
      })> setDownloadPathPolicy({
    bool? createSourceFolder,
    bool? createMangaFolder,
    String? pathTemplate,
    bool? includeComicInfo,
  }) async {
    final input = <String, dynamic>{
      if (createSourceFolder != null) 'createSourceFolder': createSourceFolder,
      if (createMangaFolder != null) 'createMangaFolder': createMangaFolder,
      if (pathTemplate != null) 'pathTemplate': pathTemplate.trim(),
      if (includeComicInfo != null) 'includeComicInfo': includeComicInfo,
    };
    final data = await execute(
      r'''
      mutation SetDownloadPathPolicy($input: SetDownloadPathPolicyInput!) {
        setDownloadPathPolicy(input: $input) {
          createSourceFolder
          createMangaFolder
          pathTemplate
          includeComicInfo
          previewPath
        }
      }
      ''',
      variables: {'input': input},
    );
    final raw = data['setDownloadPathPolicy'] as Map<String, dynamic>?;
    if (raw == null) {
      throw Exception('后端未返回 setDownloadPathPolicy 结果');
    }
    return (
      createSourceFolder: raw['createSourceFolder'] as bool? ?? true,
      createMangaFolder: raw['createMangaFolder'] as bool? ?? true,
      pathTemplate: raw['pathTemplate'] as String? ?? '',
      includeComicInfo: raw['includeComicInfo'] as bool? ?? true,
      previewPath: raw['previewPath'] as String? ?? '',
    );
  }

  Future<(bool, List<SuwayomiDownloadItem>)> startDownloader() async {
    final data = await execute('''
      mutation Start {
        startDownloader(input: {}) { downloadStatus { $_downloadStatusFields } }
      }
    ''');
    final payload = data['startDownloader'] as Map<String, dynamic>?;
    return _parseDownloadStatus(
        payload?['downloadStatus'] as Map<String, dynamic>?);
  }

  Future<(bool, List<SuwayomiDownloadItem>)> stopDownloader() async {
    final data = await execute('''
      mutation Stop {
        stopDownloader(input: {}) { downloadStatus { $_downloadStatusFields } }
      }
    ''');
    final payload = data['stopDownloader'] as Map<String, dynamic>?;
    return _parseDownloadStatus(
        payload?['downloadStatus'] as Map<String, dynamic>?);
  }

  Future<(bool, List<SuwayomiDownloadItem>)> clearDownloader() async {
    final data = await execute('''
      mutation Clear {
        clearDownloader(input: {}) { downloadStatus { $_downloadStatusFields } }
      }
    ''');
    final payload = data['clearDownloader'] as Map<String, dynamic>?;
    return _parseDownloadStatus(
        payload?['downloadStatus'] as Map<String, dynamic>?);
  }

  bool _isLoopbackBaseUrl() {
    final host = Uri.tryParse(baseUrl)?.host.toLowerCase() ?? '';
    return host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        host == '[::1]' ||
        host.startsWith('127.');
  }

  /// Streams download progress updates using graphql-transport-ws.
  /// UI_LOGIN sends raw access JWT (NO Bearer prefix) inside connection_init.
  Stream<(bool, List<SuwayomiDownloadItem>)> observeDownloads({
    void Function(List<int> finishedChapterIds)? onFinished,
  }) {
    final controller = StreamController<(bool, List<SuwayomiDownloadItem>)>();
    WebSocket? ws;
    HttpClient? customClient;
    var cancelled = false;
    final items = <int, SuwayomiDownloadItem>{};

    Future<void> connect() async {
      HttpClient? localClient;
      try {
        if (cancelled) return;
        final wsUrl = baseUrl
            .replaceFirst('https://', 'wss://')
            .replaceFirst('http://', 'ws://');
        if (_isLoopbackBaseUrl()) {
          localClient = HttpClient()..findProxy = (_) => 'DIRECT';
          customClient = localClient;
        }
        final connectedWs = await WebSocket.connect(
          '$wsUrl/api/graphql',
          protocols: ['graphql-transport-ws'],
          headers: {
            ..._userAgentHeader(),
            ...authHeaders(),
          },
          customClient: localClient,
        );
        if (cancelled) {
          try {
            await connectedWs.close();
          } catch (_) {}
          localClient?.close(force: true);
          return;
        }
        ws = connectedWs;
        final initPayload = <String, dynamic>{
          if (authMode == SuwayomiAuthMode.uiLogin &&
              accessToken != null &&
              accessToken!.isNotEmpty)
            'Authorization': accessToken,
        };
        connectedWs
            .add(jsonEncode({'type': 'connection_init', 'payload': initPayload}));
        connectedWs.listen(
          (raw) {
            if (cancelled) return;
            final Map<String, dynamic> msg;
            try {
              final decoded = jsonDecode(raw as String);
              if (decoded is! Map<String, dynamic>) return;
              msg = decoded;
            } catch (e) {
              LogManager.addLog(
                LogLevel.warning,
                'Suwayomi',
                '忽略无效的 WS 消息: $e',
              );
              return;
            }
            switch (msg['type']) {
              case 'connection_ack':
                try {
                  connectedWs.add(jsonEncode({
                    'id': 'dl1',
                    'type': 'subscribe',
                    'payload': {
                      'query': '''
                        subscription Downloads {
                          downloadStatusChanged(input: {maxUpdates: null}) {
                            state
                            initial { state progress position errorMessage chapter { id mangaId name } manga { id title } }
                            updates { type download { state progress position errorMessage chapter { id mangaId name } manga { id title } } }
                          }
                        }
                      ''',
                    },
                  }));
                } catch (_) {}
                break;
              case 'ping':
                try {
                  connectedWs.add(jsonEncode({'type': 'pong'}));
                } catch (_) {}
                break;
              case 'next':
                final data = (msg['payload'] as Map<String, dynamic>?)?['data']
                    as Map<String, dynamic>?;
                final delta =
                    data?['downloadStatusChanged'] as Map<String, dynamic>?;
                if (delta == null) return;
                final initial = delta['initial'] as List?;
                if (initial != null) {
                  items.clear();
                  for (final rawItem in initial) {
                    if (rawItem is! Map<String, dynamic>) continue;
                    final item = SuwayomiDownloadItem.fromJson(rawItem);
                    if (item.chapterId != 0) items[item.chapterId] = item;
                  }
                }
                final finishedIds = <int>[];
                final updates = delta['updates'] as List?;
                if (updates != null) {
                  for (final u in updates) {
                    if (u is! Map<String, dynamic>) continue;
                    final downloadMap = u['download'];
                    if (downloadMap is! Map<String, dynamic>) continue;
                    final type = (u['type'] as String? ?? '').toUpperCase();
                    final item = SuwayomiDownloadItem.fromJson(downloadMap);
                    if (type == 'FINISHED') {
                      items.remove(item.chapterId);
                      if (item.chapterId != 0) {
                        finishedIds.add(item.chapterId);
                      }
                    } else if (type == 'DEQUEUED') {
                      items.remove(item.chapterId);
                    } else if (item.chapterId != 0) {
                      // STOPPED / PAUSED keep the item in queue with QUEUED state.
                      items[item.chapterId] = item;
                    }
                  }
                }
                if (finishedIds.isNotEmpty) {
                  onFinished?.call(finishedIds);
                }
                final sorted = items.values.toList()
                  ..sort((a, b) {
                    final byPos = a.position.compareTo(b.position);
                    return byPos != 0
                        ? byPos
                        : a.chapterId.compareTo(b.chapterId);
                  });
                if (!controller.isClosed) {
                  controller.add((delta['state'] == 'STARTED', sorted));
                }
                break;
              case 'error':
                if (!controller.isClosed) {
                  controller.addError(Exception('WS error: ${msg['payload']}'));
                }
                break;
            }
          },
          onError: (Object e, StackTrace s) {
            if (!controller.isClosed) controller.addError(e, s);
          },
          onDone: () {
            if (!controller.isClosed) controller.close();
          },
        );
      } catch (e, s) {
        if (!cancelled && !controller.isClosed) controller.addError(e, s);
      }
    }

    controller.onListen = connect;
    controller.onCancel = () async {
      cancelled = true;
      try {
        ws?.add(jsonEncode({'id': 'dl1', 'type': 'complete'}));
      } catch (_) {}
      try {
        await ws?.close();
      } catch (_) {}
      ws = null;
      customClient?.close(force: true);
      customClient = null;
    };
    return controller.stream;
  }

  static Directory _imageCacheDir() =>
      debugImageCacheDirOverride ??
      Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}yomihime_suwayomi_img_cache',
      );

  static String get imageCacheDirPath => _imageCacheDir().path;

  static bool _isActiveTempCacheFile(String fileName) {
    final lower = fileName.toLowerCase();
    return lower.contains('.tmp.') ||
        lower.endsWith('.tmp') ||
        lower.endsWith('.part') ||
        lower.endsWith('.download') ||
        lower.endsWith('.staging');
  }

  static void evictMemoryImageCache() {
    BaseImageProvider.clearCache();
    try {
      final imageCache = PaintingBinding.instance.imageCache;
      imageCache.clear();
      imageCache.clearLiveImages();
    } catch (_) {
      // Headless/non-widget test environments may not initialize PaintingBinding.
    }
  }

  static Future<LocalImageCacheClearResult> clearDiskImageCacheDetailed({
    Directory? cacheDirOverride,
    Future<void> Function(File file)? deleteFile,
    bool evictMemory = true,
  }) async {
    _imageCacheGeneration++;
    if (evictMemory) {
      evictMemoryImageCache();
    }
    final cacheDir = cacheDirOverride ?? _imageCacheDir();
    if (!await cacheDir.exists()) {
      return const LocalImageCacheClearResult(
        removedCount: 0,
        failedCount: 0,
        skippedActiveTempCount: 0,
      );
    }
    var removed = 0;
    var failed = 0;
    var skippedActiveTemp = 0;
    await for (final entity in cacheDir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.path.split(RegExp(r'[\\/]')).last;
      if (_isActiveTempCacheFile(name)) {
        skippedActiveTemp++;
        continue;
      }
      try {
        if (deleteFile != null) {
          await deleteFile(entity);
        } else {
          await entity.delete();
        }
        removed++;
      } on FileSystemException catch (e) {
        failed++;
        LogManager.addLog(
          LogLevel.warning,
          'Suwayomi',
          '清除本地图片缓存文件失败: ${entity.path} ($e)',
        );
      } catch (e) {
        failed++;
        LogManager.addLog(
          LogLevel.warning,
          'Suwayomi',
          '清除本地图片缓存文件异常: ${entity.path} ($e)',
        );
      }
    }
    return LocalImageCacheClearResult(
      removedCount: removed,
      failedCount: failed,
      skippedActiveTempCount: skippedActiveTemp,
    );
  }

  static Future<int> clearDiskImageCache() async =>
      (await clearDiskImageCacheDetailed()).removedCount;

  /// Downloads an authenticated page image into a short SHA-256 cached temp file
  /// and also yields in-memory bytes for PicaComic's StreamImageProvider.
  Stream<DownloadProgress> loadAuthenticatedImage(
    String url, {
    String? cacheKey,
    Directory? cacheDirOverride,
  }) async* {
    final resolved = resolveUrl(url);
    final effectiveKey = (cacheKey != null && cacheKey.isNotEmpty)
        ? 'origin=$normalizedOrigin|acct=$accountScope|key=$cacheKey'
        : buildDefaultImageCacheKey(resolved);
    final digest = sha256.convert(utf8.encode(effectiveKey)).toString();
    final cacheDir = cacheDirOverride ?? _imageCacheDir();
    if (!cacheDir.existsSync()) cacheDir.createSync(recursive: true);
    final file = File('${cacheDir.path}${Platform.pathSeparator}$digest.img');
    if (file.existsSync() && file.lengthSync() > 0) {
      final cached = await file.readAsBytes();
      yield DownloadProgress(cached.length, cached.length, resolved, file.path, cached);
      return;
    }
    final startGen = imageCacheGeneration;
    final res = await _dio.get<List<int>>(
      resolved,
      options: Options(
        responseType: ResponseType.bytes,
        headers: {
          ..._userAgentHeader(),
          ...authHeadersForUrl(resolved),
        },
      ),
    );
    final raw = res.data;
    if (res.statusCode != 200 || raw == null || raw.isEmpty) {
      final hint = res.statusCode == 424
          ? '后端图源请求失败 (HTTP 424)，可能是站点反爬/网络超时或插件不兼容'
          : '图片加载失败 (HTTP ${res.statusCode})';
      LogManager.addLog(LogLevel.error, 'Suwayomi', '$hint: $resolved');
      throw Exception('$hint: $resolved');
    }
    final bytes = Uint8List.fromList(raw);
    if (startGen != imageCacheGeneration) {
      yield DownloadProgress(bytes.length, bytes.length, resolved, '', bytes);
      return;
    }
    final tmpFile = File(
      '${cacheDir.path}${Platform.pathSeparator}$digest.img.tmp.$pid.${_tmpFileSeq++}',
    );
    var persistedPath = '';
    try {
      await tmpFile.writeAsBytes(bytes, flush: true);
      if (startGen == imageCacheGeneration) {
        try {
          await tmpFile.rename(file.path);
          persistedPath = file.path;
        } on FileSystemException {
          if (startGen == imageCacheGeneration) {
            if (await file.exists()) {
              await file.delete();
            }
            if (startGen == imageCacheGeneration) {
              await tmpFile.rename(file.path);
              persistedPath = file.path;
            }
          }
        }
      }
    } finally {
      if (persistedPath.isEmpty) {
        try {
          if (await tmpFile.exists()) {
            await tmpFile.delete();
          }
        } catch (_) {}
      }
    }
    yield DownloadProgress(
      bytes.length,
      bytes.length,
      resolved,
      persistedPath,
      bytes,
    );
  }

  Future<Map<String, dynamic>> _executeMultipartUpload({
    required String query,
    required String filePath,
    required String fileName,
    bool allowRefresh = true,
  }) async {
    final formData = FormData.fromMap({
      'operations': jsonEncode({
        'query': query,
        'variables': {'file': null},
      }),
      'map': jsonEncode({
        '0': ['variables.file'],
      }),
      '0': await MultipartFile.fromFile(filePath, filename: fileName),
    });
    final response = await _dio.post<dynamic>(
      '$baseUrl/api/graphql',
      data: formData,
      options: Options(
        headers: {
          ..._userAgentHeader(),
          ...authHeaders(),
        },
        receiveTimeout: const Duration(minutes: 3),
        sendTimeout: const Duration(minutes: 3),
      ),
    );
    if (response.statusCode == 401 &&
        allowRefresh &&
        authMode == SuwayomiAuthMode.uiLogin &&
        refreshToken != null &&
        refreshToken!.isNotEmpty) {
      await _refreshAccessToken();
      return _executeMultipartUpload(
        query: query,
        filePath: filePath,
        fileName: fileName,
        allowRefresh: false,
      );
    }
    final status = response.statusCode ?? 0;
    final body = _decodeResponseBody(response.data, status);
    if (status < 200 || status >= 300) {
      throw Exception('HTTP $status: $body');
    }
    if (body is! Map<String, dynamic>) {
      throw Exception('Invalid GraphQL multipart response: $body');
    }
    final errors = body['errors'] as List?;
    if (errors != null && errors.isNotEmpty) {
      final msgs = errors
          .map((e) => (e is Map ? e['message'] : e).toString())
          .join('; ');
      throw Exception(msgs);
    }
    return (body['data'] as Map<String, dynamic>?) ?? const {};
  }

  Future<JarInstallResult> convertAndInstallApkAsJar(String apkPath) async {
    final file = File(apkPath);
    if (!file.existsSync()) {
      throw Exception('找不到 APK 文件: $apkPath');
    }
    final rawName = apkPath.split(RegExp(r'[\\/]')).last;
    final fileName =
        rawName.toLowerCase().endsWith('.apk') ? rawName : '$rawName.apk';
    final data = await _executeMultipartUpload(
      query: r'''
        mutation Convert($file: Upload!) {
          convertAndInstallApkAsJar(input: {extensionFile: $file}) {
            extension { pkgName name }
            jarFileName
            jarPath
            sha256
            sourceCount
            diagnostics
          }
        }
      ''',
      filePath: apkPath,
      fileName: fileName,
    );
    return JarInstallResult.fromJson(
      data['convertAndInstallApkAsJar'] as Map<String, dynamic>,
    );
  }

  Future<String> installExternalJar(String jarPath) async {
    final file = File(jarPath);
    if (!file.existsSync()) {
      throw Exception('找不到 JAR 文件: $jarPath');
    }
    final rawName = jarPath.split(RegExp(r'[\\/]')).last;
    final fileName =
        rawName.toLowerCase().endsWith('.jar') ? rawName : '$rawName.jar';
    final data = await _executeMultipartUpload(
      query: r'''
        mutation InstallExternal($file: Upload!) {
          installExternalExtension(input: {extensionFile: $file}) {
            extension { pkgName name }
          }
        }
      ''',
      filePath: jarPath,
      fileName: fileName,
    );
    final ext = (data['installExternalExtension']
        as Map<String, dynamic>?)?['extension'] as Map<String, dynamic>?;
    return (ext?['name'] as String?) ??
        (ext?['pkgName'] as String?) ??
        fileName;
  }

  Future<JarExportResult> exportExtensionJar(String pkgName) async {
    final data = await execute(
      r'''
      mutation Export($pkg: String!) {
        exportExtensionJar(input: {pkgName: $pkg}) {
          jarFileName
          downloadUrl
          sha256
        }
      }
      ''',
      variables: {'pkg': pkgName},
    );
    return JarExportResult.fromJson(
      data['exportExtensionJar'] as Map<String, dynamic>,
      resolveUrl,
    );
  }

  Future<String> createBackupUrl() async {
    final data = await execute('''
      mutation CreateBackup {
        createBackup(input: {}) { url }
      }
    ''');
    final url =
        (data['createBackup'] as Map<String, dynamic>?)?['url'] as String? ??
            '';
    if (url.isEmpty) {
      throw Exception('后端未返回备份下载地址');
    }
    return resolveUrl(url);
  }

  Future<void> downloadBackupFile(String backupUrl, String savePath) async {
    await downloadExtensionJar(backupUrl, savePath);
  }

  Future<String> restoreBackupFile(String backupPath) async {
    final file = File(backupPath);
    if (!file.existsSync()) {
      throw Exception('找不到备份文件: $backupPath');
    }
    final rawName = backupPath.split(RegExp(r'[\\/]')).last;
    final data = await _executeMultipartUpload(
      query: r'''
        mutation RestoreBackup($file: Upload!) {
          restoreBackup(input: {backup: $file}) {
            id
            status { state mangaProgress totalManga }
          }
        }
      ''',
      filePath: backupPath,
      fileName: rawName,
    );
    final payload = data['restoreBackup'] as Map<String, dynamic>?;
    final restoreId = payload?['id'] as String?;
    var st = payload?['status'] as Map<String, dynamic>?;
    var state = st?['state'] as String? ?? 'UNKNOWN';
    var total = (st?['totalManga'] as num?)?.toInt() ?? 0;

    if (restoreId != null &&
        restoreId.isNotEmpty &&
        state != 'SUCCESS' &&
        state != 'FAILURE') {
      for (var i = 0; i < 120; i++) {
        await Future.delayed(const Duration(milliseconds: 500));
        try {
          final statusData = await execute(
            r'''
            query RestoreStatus($id: String!) {
              restoreStatus(id: $id) { state mangaProgress totalManga }
            }
            ''',
            variables: {'id': restoreId},
          );
          st = statusData['restoreStatus'] as Map<String, dynamic>?;
          if (st == null) continue;
          state = st['state'] as String? ?? state;
          final nextTotal = (st['totalManga'] as num?)?.toInt() ?? 0;
          if (nextTotal > total) total = nextTotal;
          if (state == 'SUCCESS' || state == 'FAILURE') break;
        } catch (_) {}
      }
    }
    if (state == 'FAILURE') {
      throw Exception('后端恢复备份失败（state=FAILURE）');
    }
    if (state == 'SUCCESS') {
      return total > 0 ? '备份恢复完成（共 $total 本漫画）' : '备份恢复完成';
    }
    throw TimeoutException(
      '等待备份恢复超时（当前状态: $state，共 $total 本漫画）',
      const Duration(seconds: 60),
    );
  }

  Future<void> downloadExtensionJar(String downloadUrl, String savePath) async {
    final resolved = resolveUrl(downloadUrl);
    final outFile = File(savePath);
    if (!await outFile.parent.exists()) {
      await outFile.parent.create(recursive: true);
    }
    final tmpPath = '$savePath.tmp.$pid.${_tmpFileSeq++}';
    final tmpFile = File(tmpPath);
    try {
      final res = await _dio.download(
        resolved,
        tmpPath,
        options: Options(
          headers: {
            ..._userAgentHeader(),
            ...authHeadersForUrl(resolved),
          },
          receiveTimeout: const Duration(minutes: 5),
        ),
      );
      final status = res.statusCode ?? 0;
      if (status != 200) {
        throw Exception('下载失败 (HTTP $status): $resolved');
      }
      if (!await tmpFile.exists() || await tmpFile.length() == 0) {
        throw Exception('下载文件为空: $resolved');
      }
      try {
        await tmpFile.rename(savePath);
      } on FileSystemException {
        if (await outFile.exists()) {
          await outFile.delete();
        }
        await tmpFile.rename(savePath);
      }
    } catch (_) {
      try {
        if (await tmpFile.exists()) {
          await tmpFile.delete();
        }
      } catch (_) {}
      rethrow;
    }
  }
}
