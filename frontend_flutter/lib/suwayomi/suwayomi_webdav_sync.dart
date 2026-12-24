import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

import 'suwayomi_service.dart';

class SuwayomiWebDavSync {
  SuwayomiWebDavSync._();

  static const String backupFileName = 'yomihime_sync.tachibk';
  static const Duration _connectionTimeout = Duration(seconds: 15);

  static HttpClient _createClient() =>
      HttpClient()..connectionTimeout = _connectionTimeout;

  static String _authHeader(String user, String pass) =>
      'Basic ${base64Encode(utf8.encode('$user:$pass'))}';

  static void _attachAuth(HttpClientRequest request, String user, String pass) {
    if (user.isNotEmpty || pass.isNotEmpty) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        _authHeader(user, pass),
      );
    }
  }

  static Uri _parseBaseUri(String baseUrl) {
    final trimmed = baseUrl.trim();
    if (trimmed.isEmpty) {
      throw StateError('请先填写 WebDAV 服务器 URL');
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw StateError('无效的 WebDAV 服务器 URL：$trimmed');
    }
    return uri;
  }

  static Uri _normalizeFolderUri(String baseUrl, String folder) {
    final baseUri = _parseBaseUri(baseUrl);
    final baseSegments =
        baseUri.pathSegments.where((s) => s.isNotEmpty).toList();
    final folderSegments = folder
        .trim()
        .split(RegExp(r'[/\\]+'))
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .toList();
    return baseUri.replace(
      pathSegments: [...baseSegments, ...folderSegments, ''],
      query: null,
      fragment: null,
    );
  }

  static Uri _backupFileUri(String baseUrl, String folder) {
    final folderUri = _normalizeFolderUri(baseUrl, folder);
    final segments = folderUri.pathSegments.where((s) => s.isNotEmpty).toList();
    return folderUri.replace(
      pathSegments: [...segments, backupFileName],
      query: null,
      fragment: null,
    );
  }

  static String _httpErrorMessage(int statusCode, String action) {
    return switch (statusCode) {
      401 => '$action失败：认证失败（HTTP 401），请检查用户名和密码',
      403 => '$action失败：无访问权限（HTTP 403）',
      404 => '$action失败：服务器地址或目标路径不存在（HTTP 404）',
      405 => '$action失败：服务器不支持该请求方法（HTTP 405）',
      _ => '$action失败（HTTP $statusCode）',
    };
  }

  static Future<void> _ensureRemoteFolders(
    HttpClient httpClient,
    String baseUrl,
    String folder,
    String user,
    String pass,
  ) async {
    final baseUri = _parseBaseUri(baseUrl);
    final baseSegments =
        baseUri.pathSegments.where((s) => s.isNotEmpty).toList();
    final folderSegments = folder
        .trim()
        .split(RegExp(r'[/\\]+'))
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .toList();
    if (folderSegments.isEmpty) return;

    final current = <String>[...baseSegments];
    for (final seg in folderSegments) {
      current.add(seg);
      final segUri = baseUri.replace(
        pathSegments: [...current, ''],
        query: null,
        fragment: null,
      );
      final req = await httpClient.openUrl('MKCOL', segUri);
      _attachAuth(req, user, pass);
      final resp = await req.close();
      await resp.drain<void>();
      final code = resp.statusCode;
      if (code == 200 || code == 201 || code == 301 || code == 405) {
        continue;
      }
      if (code == 409) {
        final probe = await httpClient.openUrl('PROPFIND', segUri);
        _attachAuth(probe, user, pass);
        probe.headers.set('Depth', '0');
        final probeResp = await probe.close();
        await probeResp.drain<void>();
        if (probeResp.statusCode == 207 ||
            (probeResp.statusCode >= 200 && probeResp.statusCode < 300)) {
          continue;
        }
      }
      throw StateError(
        _httpErrorMessage(code, '创建云端目录 "/${current.join('/')}"'),
      );
    }
  }

  static Future<String> testConnection({
    required String url,
    required String username,
    required String password,
    required String folder,
  }) async {
    final user = username.trim();
    final baseUri = _parseBaseUri(url);
    final folderUri = _normalizeFolderUri(url, folder);

    final client = _createClient();
    try {
      var request = await client.openUrl('PROPFIND', baseUri);
      _attachAuth(request, user, password);
      request.headers.set('Depth', '0');
      var response = await request.close();
      await response.drain<void>();
      var code = response.statusCode;

      if (code == 405 || code == 501) {
        request = await client.openUrl('OPTIONS', baseUri);
        _attachAuth(request, user, password);
        response = await request.close();
        await response.drain<void>();
        code = response.statusCode;
      }

      if (code != 207 && (code < 200 || code >= 300)) {
        throw StateError(_httpErrorMessage(code, '连接测试'));
      }

      if (folderUri.path != baseUri.path) {
        final folderReq = await client.openUrl('PROPFIND', folderUri);
        _attachAuth(folderReq, user, password);
        folderReq.headers.set('Depth', '0');
        final folderResp = await folderReq.close();
        await folderResp.drain<void>();
        final folderCode = folderResp.statusCode;
        if (folderCode == 401 || folderCode == 403) {
          throw StateError(_httpErrorMessage(folderCode, '访问云端目录'));
        }
        if (folderCode == 404) {
          return '连接成功（HTTP $code），上传时将自动创建目录';
        }
        if (folderCode == 207 || (folderCode >= 200 && folderCode < 300)) {
          return '连接成功（目录可访问，HTTP $folderCode）';
        }
      }
      return '连接成功（HTTP $code）';
    } finally {
      client.close(force: true);
    }
  }

  static Future<String> uploadBackup() async {
    final service = SuwayomiService.instance;
    if (service.webdavSyncing) {
      throw StateError('已有 WebDAV 同步任务正在进行中，请稍候');
    }
    if (!service.status.connected) {
      throw StateError('未连接到后端，无法上传备份');
    }
    if (service.webdavUrl.trim().isEmpty) {
      throw StateError('请先配置 WebDAV 服务器 URL');
    }

    final user = service.webdavUsername.trim();
    final pass = service.webdavPassword;
    final tempPath =
        '${Directory.systemTemp.path}${Platform.pathSeparator}yomihime_webdav_up_${DateTime.now().millisecondsSinceEpoch}.tachibk';
    final tempFile = File(tempPath);
    final httpClient = _createClient();
    service.setWebDavSyncing(true, '正在生成备份文件…');

    try {
      final fileUri = _backupFileUri(service.webdavUrl, service.webdavFolder);

      final backupUrl = await service.client.createBackupUrl();
      await service.client.downloadBackupFile(backupUrl, tempPath);
      if (!await tempFile.exists() || await tempFile.length() == 0) {
        throw StateError('生成的备份文件为空');
      }

      service.setWebDavSyncing(true, '正在准备云端目录…');
      await _ensureRemoteFolders(
        httpClient,
        service.webdavUrl,
        service.webdavFolder,
        user,
        pass,
      );

      service.setWebDavSyncing(true, '正在上传备份至 WebDAV…');
      final fileLength = await tempFile.length();
      final putReq = await httpClient.putUrl(fileUri);
      _attachAuth(putReq, user, pass);
      putReq.headers.contentType = ContentType('application', 'octet-stream');
      putReq.contentLength = fileLength;
      await putReq.addStream(tempFile.openRead());
      final putResp = await putReq.close();
      await putResp.drain<void>();
      if (putResp.statusCode < 200 || putResp.statusCode >= 300) {
        throw StateError(_httpErrorMessage(putResp.statusCode, '上传备份'));
      }

      const message = '已上传同步至 WebDAV';
      await service.recordWebDavSyncResult(message, success: true);
      return message;
    } catch (e) {
      await service.recordWebDavSyncResult('上传失败：$e', success: false);
      rethrow;
    } finally {
      try {
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
      } catch (_) {}
      httpClient.close(force: true);
      service.setWebDavSyncing(false);
    }
  }

  static Future<String> downloadAndRestoreBackup() async {
    final service = SuwayomiService.instance;
    if (service.webdavSyncing) {
      throw StateError('已有 WebDAV 同步任务正在进行中，请稍候');
    }
    if (!service.status.connected) {
      throw StateError('未连接到后端，无法从云端恢复');
    }
    if (service.webdavUrl.trim().isEmpty) {
      throw StateError('请先配置 WebDAV 服务器 URL');
    }

    final user = service.webdavUsername.trim();
    final pass = service.webdavPassword;
    final tempPath =
        '${Directory.systemTemp.path}${Platform.pathSeparator}yomihime_webdav_dl_${DateTime.now().millisecondsSinceEpoch}.tachibk';
    final tempFile = File(tempPath);
    final httpClient = _createClient();
    service.setWebDavSyncing(true, '正在从 WebDAV 下载备份…');

    try {
      final fileUri = _backupFileUri(service.webdavUrl, service.webdavFolder);

      final getReq = await httpClient.getUrl(fileUri);
      _attachAuth(getReq, user, pass);
      final getResp = await getReq.close();
      if (getResp.statusCode < 200 || getResp.statusCode >= 300) {
        await getResp.drain<void>();
        if (getResp.statusCode == 404) {
          throw StateError('云端未找到同步备份文件（$backupFileName）');
        }
        throw StateError(_httpErrorMessage(getResp.statusCode, '下载备份'));
      }

      final sink = tempFile.openWrite();
      await getResp.pipe(sink);

      if (!await tempFile.exists() || await tempFile.length() == 0) {
        throw StateError('下载的云端备份文件为空');
      }

      service.setWebDavSyncing(true, '正在恢复备份数据…');
      final restoreMsg = await service.client.restoreBackupFile(tempPath);

      await Future.wait([
        service.refreshLibrary(),
        service.refreshHistory(),
        service.refreshUpdates(),
        service.refreshBrowse(),
      ]);

      final message = '已从云端恢复：$restoreMsg';
      await service.recordWebDavSyncResult(message, success: true);
      return message;
    } catch (e) {
      await service.recordWebDavSyncResult('恢复失败：$e', success: false);
      rethrow;
    } finally {
      try {
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
      } catch (_) {}
      httpClient.close(force: true);
      service.setWebDavSyncing(false);
    }
  }

  static String _csvEscape(String value) {
    if (value.contains(',') ||
        value.contains('"') ||
        value.contains('\n') ||
        value.contains('\r')) {
      return '"${value.replaceAll('"', '""')}"';
    }
    return value;
  }

  static Future<String?> exportLibraryList({required String format}) async {
    final normalized = format.trim().toLowerCase();
    if (normalized != 'csv' && normalized != 'json') {
      throw ArgumentError.value(format, 'format', '仅支持 csv 或 json');
    }

    final service = SuwayomiService.instance;
    final categoryMap = {
      for (final c in service.categories) c.id: c.name,
    };
    final visibleMangas = service.libraryMangas
        .where((m) => !service.isMangaHiddenLocked(m.id, m))
        .toList();

    final String content;
    if (normalized == 'csv') {
      final buffer = StringBuffer('\uFEFF');
      buffer.write(
        'id,title,author,status,sourceName,unreadCount,downloadCount,categories\r\n',
      );
      for (final m in visibleMangas) {
        final cats = m.categoryIds
            .map((id) => categoryMap[id])
            .whereType<String>()
            .where((name) => name.isNotEmpty)
            .join('|');
        final row = [
          m.id.toString(),
          m.title,
          m.author ?? '',
          m.status,
          m.sourceName,
          m.unreadCount.toString(),
          m.downloadCount.toString(),
          cats,
        ].map(_csvEscape).join(',');
        buffer.write('$row\r\n');
      }
      content = buffer.toString();
    } else {
      final records = [
        for (final m in visibleMangas)
          {
            'id': m.id,
            'title': m.title,
            'author': m.author ?? '',
            'status': m.status,
            'sourceName': m.sourceName,
            'unreadCount': m.unreadCount,
            'downloadCount': m.downloadCount,
            'categories': m.categoryIds
                .map((id) => categoryMap[id])
                .whereType<String>()
                .where((name) => name.isNotEmpty)
                .toList(),
          },
      ];
      content = const JsonEncoder.withIndent('  ').convert(records);
    }

    final now = DateTime.now();
    String pad(int n) => n.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${pad(now.month)}${pad(now.day)}_${pad(now.hour)}${pad(now.minute)}${pad(now.second)}';
    final path = await FilePicker.platform.saveFile(
      dialogTitle: '导出书架列表（${normalized.toUpperCase()}）',
      fileName: 'yomihime_library_$stamp.$normalized',
      type: FileType.custom,
      allowedExtensions: [normalized],
    );
    if (path == null || path.isEmpty) return null;

    await File(path).writeAsString(content, encoding: utf8);
    return path;
  }
}
