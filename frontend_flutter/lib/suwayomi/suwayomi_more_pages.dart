import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'suwayomi_client.dart';
import 'suwayomi_context_menu.dart';
import 'suwayomi_models.dart';
import 'suwayomi_service.dart';

const _mangaChapterCountQuery = r'''
  query DownloadedMangaChapterCount($id: Int!) {
    manga(id: $id) {
      id title thumbnailUrl sourceId
    categories { nodes { id meta { key value } } }
      source { id name displayName }
      chapters { totalCount }
    }
  }
''';

const _downloadedChaptersPageQuery = r'''
  query DownloadedChaptersPage($after: Cursor) {
    chapters(
      filter: {isDownloaded: {equalTo: true}}
      order: [{by: FETCHED_AT, byType: DESC}]
      first: 200, after: $after
    ) {
      nodes { id mangaId manga { id title thumbnailUrl sourceId categories { nodes { id meta { key value } } } source { id name displayName } } }
      pageInfo { hasNextPage endCursor }
    }
  }
''';

abstract class _ServicePageState<T extends StatefulWidget> extends State<T> {
  final service = SuwayomiService.instance;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    service.addListener(serviceChanged);
  }

  @override
  void dispose() {
    service.removeListener(serviceChanged);
    super.dispose();
  }

  void serviceChanged() {
    if (mounted) setState(() {});
  }

  void notify(String message) {
    if (mounted && Scaffold.maybeOf(context) != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(message)),
      );
    }
  }

  Future<void> run(String failure, Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (error) {
      notify('$failure：$error');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }
}

Widget _emptyState(
    BuildContext context, IconData icon, String title, String subtitle) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  return Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              color: colors.surfaceContainerHigh,
              shape: BoxShape.circle,
              border: Border.all(
                color: colors.outlineVariant.withValues(alpha: .4),
              ),
            ),
            child: Icon(icon, size: 32, color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: Text(
              subtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class SuwayomiDownloadedMangasPage extends StatefulWidget {
  const SuwayomiDownloadedMangasPage({super.key, required this.onOpenManga});

  final void Function(SuwayomiManga manga) onOpenManga;

  @override
  State<SuwayomiDownloadedMangasPage> createState() =>
      _SuwayomiDownloadedMangasPageState();
}

enum _MangaAction {
  open,
  export,
  folder,
  copyTitle,
  delete,
}

enum _QueueAction {
  moveTop,
  moveUp,
  moveDown,
  moveBottom,
  copyTitle,
  remove,
}

enum _UpdateErrorAction {
  open,
  retry,
  copyTitle,
  clear,
}

class _SuwayomiDownloadedMangasPageState
    extends _ServicePageState<SuwayomiDownloadedMangasPage> {
  SuwayomiClient? _client;
  bool _connected = false;
  bool _loading = false;
  int _generation = 0;
  List<SuwayomiChapter>? _snapshot;
  List<SuwayomiChapter>? _fullDownloads;
  final _requested = <int>{};
  final _details =
      <int, ({SuwayomiManga manga, String? sourceName, int? total})>{};

  @override
  void initState() {
    super.initState();
    _syncCounts();
    if (service.downloadedChapters.isEmpty) unawaited(_refresh());
  }

  @override
  void serviceChanged() {
    if (!mounted) return;
    _syncCounts();
    super.serviceChanged();
  }

  Future<void> _refresh() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _generation++;
      _requested.clear();
      _details.clear();
      _snapshot = null;
      _fullDownloads = null;
    });
    await service.refreshDownloadedChapters();
    if (!mounted) return;
    _syncCounts();
    setState(() => _loading = false);
  }

  void _syncCounts() {
    final client = service.client;
    if (_client != client || _connected != service.status.connected) {
      _client = client;
      _connected = service.status.connected;
      _generation++;
      _requested.clear();
      _details.clear();
      _snapshot = null;
      _fullDownloads = null;
    }
    if (!_connected) return;
    final snapshot = service.downloadedChapters;
    if (!identical(_snapshot, snapshot)) {
      _snapshot = snapshot;
      _fullDownloads = null;
      // Complete snapshots that hit getDownloadedChapters' default limit.
      if (snapshot.length >= 2000) {
        unawaited(_loadAllDownloads(client, snapshot, _generation));
      }
    }
    final ids = (_fullDownloads ?? snapshot).map((ch) => ch.mangaId).toSet();
    for (final id in ids) {
      if (_requested.add(id)) unawaited(_loadDetails(client, id, _generation));
    }
  }

  Future<void> _loadAllDownloads(
    SuwayomiClient client,
    List<SuwayomiChapter> snapshot,
    int generation,
  ) async {
    final chapters = <int, SuwayomiChapter>{};
    final cursors = <String>{};
    String? cursor;
    try {
      do {
        final data = await client.execute(
          _downloadedChaptersPageQuery,
          variables: {'after': cursor},
        );
        if (!mounted ||
            generation != _generation ||
            !identical(snapshot, _snapshot)) {
          return;
        }
        final connection = data['chapters'] as Map<String, dynamic>;
        final nodes =
            (connection['nodes'] as List).cast<Map<String, dynamic>>();
        for (final node in nodes) {
          final chapter = SuwayomiChapter.fromJson(node, client.resolveUrl);
          chapters[chapter.id] = chapter;
        }
        final pageInfo = connection['pageInfo'] as Map<String, dynamic>;
        if (pageInfo['hasNextPage'] != true) break;
        cursor = pageInfo['endCursor'] as String?;
        if (cursor == null || !cursors.add(cursor)) return;
      } while (true);
      setState(() => _fullDownloads = chapters.values.toList());
      _syncCounts();
    } on Exception {
      // Keep the service snapshot visible if the full request fails.
    }
  }

  Future<void> _loadDetails(
      SuwayomiClient client, int id, int generation) async {
    try {
      final data =
          await client.execute(_mangaChapterCountQuery, variables: {'id': id});
      final json = data['manga'] as Map<String, dynamic>?;
      if (!mounted || generation != _generation || json == null) {
        return;
      }
      final manga = SuwayomiManga.fromJson(json, client.resolveUrl);
      final source = json['source'] as Map<String, dynamic>?;
      final chapters = json['chapters'] as Map<String, dynamic>?;
      final total = (chapters?['totalCount'] as num?)?.toInt();
      setState(() => _details[id] = (
            manga: manga,
            sourceName: source?['name'] as String?,
            total: total != null && total >= 0 ? total : null,
          ));
    } on Exception {
      // The card still has its downloaded count. Refresh can retry the query.
    }
  }

  Future<void> _showMenuAt(
    Offset globalPosition,
    SuwayomiManga manga,
    List<SuwayomiChapter> chapters,
  ) async {
    final action = await showSuwayomiContextMenu<_MangaAction>(
      context: context,
      globalPosition: globalPosition,
      items: [
        SuwayomiMenuItem(
          value: _MangaAction.open,
          label: '打开详情',
          icon: Icons.open_in_new_outlined,
          enabled: !busy,
        ),
        SuwayomiMenuItem(
          value: _MangaAction.export,
          label: '导出',
          icon: Icons.drive_file_move_outlined,
          enabled: !busy,
        ),
        SuwayomiMenuItem(
          value: _MangaAction.folder,
          label: '打开文件目录',
          icon: Icons.folder_open_outlined,
          enabled: !busy,
        ),
        const SuwayomiMenuItem(
          value: _MangaAction.copyTitle,
          label: '复制标题',
          icon: Icons.copy_outlined,
          dividerBefore: true,
        ),
        SuwayomiMenuItem(
          value: _MangaAction.delete,
          label: '删除已下载章节',
          icon: Icons.delete_outline,
          destructive: true,
          enabled: !busy,
        ),
      ],
    );
    if (mounted && action != null) await _handle(action, manga, chapters);
  }

  Future<void> _handle(
    _MangaAction action,
    SuwayomiManga manga,
    List<SuwayomiChapter> chapters,
  ) async {
    final sourceName = _details[manga.id]?.sourceName;
    switch (action) {
      case _MangaAction.open:
        widget.onOpenManga(manga);
      case _MangaAction.copyTitle:
        await copyMangaTitle(context, manga.title);
      case _MangaAction.delete:
        await run('删除下载失败', () async {
          final client = service.client;
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('删除已下载章节？'),
              content: Text('将删除《${manga.title}》的 ${chapters.length} 个已下载章节。'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('删除')),
              ],
            ),
          );
          if (confirmed == true && identical(client, service.client)) {
            await service
                .deleteDownloadedChapters(chapters.map((ch) => ch.id).toList());
          }
        });
      case _MangaAction.export:
        await run('导出失败', () async {
          final selected = await FilePicker.platform.getDirectoryPath(
            dialogTitle: '选择导出目标目录',
          );
          if (selected == null || selected.isEmpty) return;
          final folder = await _findDownloadFolder(
              service.effectiveDownloadsPath, manga, sourceName);
          if (folder == null) {
            notify('在本地下载目录中找不到《${manga.title}》的文件夹。');
            return;
          }
          final parent = await Directory(selected).resolveSymbolicLinks();
          final destination =
              Directory(p.join(parent, _safePathPart(manga.title)));
          final source = await folder.resolveSymbolicLinks();
          if (p.isWithin(source, destination.path) ||
              await FileSystemEntity.type(destination.path,
                      followLinks: false) !=
                  FileSystemEntityType.notFound) {
            notify('无法导出到 ${destination.path}，请选择其他目录。');
            return;
          }
          final count = await _copyDirectory(Directory(source), destination);
          notify('已导出 $count 个文件到 ${destination.path}');
        });
      case _MangaAction.folder:
        await run('打开文件目录失败', () async {
          final root = service.effectiveDownloadsPath;
          final folder = await _findDownloadFolder(root, manga, sourceName);
          if (folder != null) {
            await _openDirectory(folder.path);
          } else if (root.isNotEmpty && await Directory(root).exists()) {
            await _openDirectory(root);
            notify('找不到《${manga.title}》的文件夹，已打开下载目录。');
          } else {
            notify('找不到《${manga.title}》的文件夹，本地下载目录也不可用。');
          }
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final groups = <int, List<SuwayomiChapter>>{};
    final downloads = _fullDownloads ?? service.downloadedChapters;
    final complete = _fullDownloads != null || downloads.length < 2000;
    for (final chapter in downloads) {
      (groups[chapter.mangaId] ??= []).add(chapter);
    }
    final library = {
      for (final manga in service.libraryMangas) manga.id: manga
    };
    final entries = groups.entries.where((entry) {
      final manga = library[entry.key] ??
          _details[entry.key]?.manga ??
          entry.value.first.manga;
      if (manga == null ||
          (library[entry.key] == null &&
              !service.showHiddenLocked &&
              service.hiddenCategoryIds.isNotEmpty &&
              !_details.containsKey(entry.key))) {
        return false;
      }
      return !service.isMangaHiddenLocked(entry.key, manga);
    }).toList();
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return Scaffold(
      appBar: AppBar(
        title: const Text('已下载漫画'),
        actions: [
          IconButton(
              tooltip: '刷新',
              onPressed: _loading || busy ? null : _refresh,
              icon: const Icon(Icons.refresh)),
        ],
      ),
      body: entries.isEmpty
          ? Center(
              child: _loading
                  ? const CircularProgressIndicator()
                  : _emptyState(context, Icons.download_outlined, '暂无已下载漫画',
                      '下载章节后，可在这里查看和管理离线漫画。'))
          : GridView.builder(
              scrollCacheExtent: const ScrollCacheExtent.pixels(600),
              addRepaintBoundaries: true,
              padding: const EdgeInsets.all(16),
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 190,
                childAspectRatio: 0.65 / scale.clamp(1.0, 3.0),
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
              ),
              itemCount: entries.length,
              itemBuilder: (context, index) {
                final entry = entries[index];
                final details = _details[entry.key];
                final manga = library[entry.key] ??
                    details?.manga ??
                    entry.value.first.manga!;
                final source = [
                  manga.sourceName,
                  details?.manga.sourceName ?? '',
                  manga.sourceId
                ].firstWhere((value) => value.isNotEmpty, orElse: () => '未知图源');
                final count = entry.value.length;
                final total = complete ? details?.total : null;
                final badge = total == null
                    ? '已下载 $count 话'
                    : '已下载 $count / 未下载 ${(total - count).clamp(0, total)}';
                final colors = Theme.of(context).colorScheme;
                final isAmoled = colors.surface == Colors.black;
                return GestureDetector(
                  onSecondaryTapUp: (tap) =>
                      _showMenuAt(tap.globalPosition, manga, entry.value),
                  child: Card(
                    margin: EdgeInsets.zero,
                    elevation: 0,
                    color: isAmoled
                        ? const Color(0xFF0B0B0E)
                        : colors.surfaceContainerLow,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(
                        color: colors.outlineVariant
                            .withValues(alpha: isAmoled ? .60 : .40),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => widget.onOpenManga(manga),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                _MangaCover(manga.thumbnailUrl, service.client),
                                Positioned.fill(
                                  child: IgnorePointer(
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        gradient: LinearGradient(
                                          begin: Alignment.topCenter,
                                          end: Alignment.bottomCenter,
                                          stops: const [0.55, 1.0],
                                          colors: [
                                            Colors.transparent,
                                            Colors.black.withValues(alpha: .42),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                Positioned(
                                  bottom: 8,
                                  left: 8,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(alpha: .68),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: Colors.white
                                            .withValues(alpha: .16),
                                      ),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      child: Text(
                                        badge,
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelSmall
                                            ?.copyWith(
                                              color: Colors.white,
                                              fontWeight: FontWeight.w600,
                                              fontFeatures: const [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                      ),
                                    ),
                                  ),
                                ),
                                Positioned(
                                  top: 6,
                                  right: 6,
                                  child: Material(
                                    color: Colors.black.withValues(alpha: .48),
                                    shape: const CircleBorder(),
                                    child: Builder(
                                      builder: (btnContext) => IconButton(
                                        tooltip: '漫画操作',
                                        color: Colors.white,
                                        iconSize: 20,
                                        onPressed: () {
                                          final box = btnContext
                                              .findRenderObject() as RenderBox?;
                                          if (box == null || !box.hasSize) {
                                            return;
                                          }
                                          final anchor = box.localToGlobal(
                                            Offset(0, box.size.height),
                                          );
                                          _showMenuAt(
                                            anchor,
                                            manga,
                                            entry.value,
                                          );
                                        },
                                        icon: const Icon(Icons.more_vert),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(10, 10, 10, 11),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  manga.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleSmall
                                      ?.copyWith(fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  source,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(
                                        color: colors.onSurfaceVariant,
                                      ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}

String _safePathPart(String value) {
  final safe = value
      .trim()
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
      .replaceFirst(RegExp(r'[. ]+$'), '');
  if (safe.isEmpty) return '_';
  return RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)',
              caseSensitive: false)
          .hasMatch(safe)
      ? '_$safe'
      : safe;
}

Future<Directory?> _findDownloadFolder(
    String root, SuwayomiManga manga, String? sourceName) async {
  if (root.isEmpty) return null;
  final sources = {
    for (final name in [sourceName, manga.sourceName, manga.sourceId])
      if (name != null && name.trim().isNotEmpty) _safePathPart(name),
  };
  final title = _safePathPart(manga.title);
  final bases = [p.join(root, 'mangas'), root];
  for (final base in bases) {
    final noSourceFolder = Directory(p.join(base, title));
    if (await noSourceFolder.exists()) return noSourceFolder;
    for (final source in sources) {
      final folder = Directory(p.join(base, source, title));
      if (await folder.exists()) return folder;
    }
  }

  final normalizedSources = sources.map((name) => name.toLowerCase()).toSet();
  final matches = <Directory>[];
  for (final base in bases) {
    final parent = Directory(base);
    if (!await parent.exists()) continue;
    await for (final source in parent.list(followLinks: false)) {
      if (source is! Directory || p.equals(source.path, bases.first)) continue;
      await for (final folder in source.list(followLinks: false)) {
        if (folder is! Directory ||
            _safePathPart(p.basename(folder.path)).toLowerCase() !=
                title.toLowerCase()) {
          continue;
        }
        if (normalizedSources
            .contains(_safePathPart(p.basename(source.path)).toLowerCase())) {
          return folder;
        }
        matches.add(folder);
      }
    }
  }
  return matches.length == 1 ? matches.single : null;
}

Future<int> _copyDirectory(Directory source, Directory destination) async {
  await destination.create();
  var count = 0;
  await for (final entry in source.list(followLinks: false)) {
    final path = p.join(destination.path, p.basename(entry.path));
    if (entry is Directory) {
      count += await _copyDirectory(entry, Directory(path));
    } else if (entry is File) {
      await entry.copy(path);
      count++;
    }
  }
  return count;
}

Future<void> _openDirectory(String path) async {
  final command = Platform.isWindows
      ? 'explorer.exe'
      : Platform.isMacOS
          ? 'open'
          : 'xdg-open';
  final result = await Process.run(command, [Directory(path).absolute.path]);
  if (result.exitCode != 0 && !(Platform.isWindows && result.exitCode == 1)) {
    throw ProcessException(
        command, [path], '${result.stderr}', result.exitCode);
  }
}

class _MangaCover extends StatelessWidget {
  const _MangaCover(this.path, this.client);

  final String? path;
  final SuwayomiClient client;

  @override
  Widget build(BuildContext context) {
    final server = Uri.tryParse(client.baseUrl);
    final uri = Uri.tryParse(client.resolveUrl(path));
    final colors = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Center(
          child:
              Icon(Icons.menu_book_outlined, color: colors.onSurfaceVariant)),
    );
    if (uri == null ||
        !uri.hasAuthority ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      return placeholder;
    }
    final sameServer = server != null &&
        server.scheme == uri.scheme &&
        server.host == uri.host &&
        server.port == uri.port;
    return LayoutBuilder(
      builder: (context, constraints) => Image.network(
        uri.toString(),
        key: ValueKey(uri.toString()),
        cacheWidth: (constraints.maxWidth * MediaQuery.devicePixelRatioOf(context))
            .round()
            .clamp(120, 720),
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        headers: sameServer ? client.authHeaders() : null,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => placeholder,
      ),
    );
  }
}

class SuwayomiDownloadQueuePage extends StatefulWidget {
  const SuwayomiDownloadQueuePage({super.key});

  @override
  State<SuwayomiDownloadQueuePage> createState() =>
      _SuwayomiDownloadQueuePageState();
}

class _SuwayomiDownloadQueuePageState
    extends _ServicePageState<SuwayomiDownloadQueuePage> {
  final _searchCtrl = TextEditingController();
  String _stateFilter = 'ALL';

  @override
  void initState() {
    super.initState();
    if (service.status.connected) unawaited(service.refreshDownloads());
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<SuwayomiDownloadItem> get _allVisibleQueue => service.downloadQueue
      .where((item) => !service.isMangaHiddenLocked(item.mangaId))
      .toList();

  List<SuwayomiDownloadItem> get _visibleQueue {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _allVisibleQueue.where((item) {
      final st = item.state.toUpperCase();
      if (_stateFilter != 'ALL' && st != _stateFilter) return false;
      if (q.isEmpty) return true;
      return item.mangaTitle.toLowerCase().contains(q) ||
          item.chapterName.toLowerCase().contains(q) ||
          (item.errorMessage?.toLowerCase().contains(q) ?? false);
    }).toList();
  }

  Future<void> _move(int chapterId, int Function(int) target) async {
    final queue = _allVisibleQueue;
    final index = queue.indexWhere((item) => item.chapterId == chapterId);
    if (index < 0) return;
    final to = target(index);
    if (to < 0 || to >= queue.length || to == index) return;
    final position = service.downloadQueue.indexOf(queue[to]);
    await run('排序失败', () => service.reorderDownload(chapterId, position));
  }

  Future<void> _showItemMenu(
    Offset globalPosition,
    SuwayomiDownloadItem item,
    int index,
    int total,
  ) async {
    final enabled = service.status.connected && !busy;
    final action = await showSuwayomiContextMenu<_QueueAction>(
      context: context,
      globalPosition: globalPosition,
      items: [
        if (index > 0)
          SuwayomiMenuItem(
            value: _QueueAction.moveTop,
            label: '置顶',
            icon: Icons.vertical_align_top,
            enabled: enabled,
          ),
        if (index > 0)
          SuwayomiMenuItem(
            value: _QueueAction.moveUp,
            label: '上移',
            icon: Icons.arrow_upward,
            enabled: enabled,
          ),
        if (index < total - 1)
          SuwayomiMenuItem(
            value: _QueueAction.moveDown,
            label: '下移',
            icon: Icons.arrow_downward,
            enabled: enabled,
          ),
        if (index < total - 1)
          SuwayomiMenuItem(
            value: _QueueAction.moveBottom,
            label: '移到队尾',
            icon: Icons.vertical_align_bottom,
            enabled: enabled,
          ),
        const SuwayomiMenuItem(
          value: _QueueAction.copyTitle,
          label: '复制标题',
          icon: Icons.copy_outlined,
          dividerBefore: true,
        ),
        SuwayomiMenuItem(
          value: _QueueAction.remove,
          label: '移出队列',
          icon: Icons.close,
          destructive: true,
          enabled: enabled,
        ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _QueueAction.moveTop:
        await _move(item.chapterId, (_) => 0);
      case _QueueAction.moveUp:
        await _move(item.chapterId, (i) => i - 1);
      case _QueueAction.moveDown:
        await _move(item.chapterId, (i) => i + 1);
      case _QueueAction.moveBottom:
        await _move(item.chapterId, (_) => _allVisibleQueue.length - 1);
      case _QueueAction.copyTitle:
        await copyMangaTitle(context, item.mangaTitle);
      case _QueueAction.remove:
        await run(
          '移出队列失败',
          () => service.dequeueDownload(item.chapterId),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final allQueue = _allVisibleQueue;
    final queue = _visibleQueue;
    final downloadingCount = allQueue
        .where((item) => item.state.toUpperCase() == 'DOWNLOADING')
        .length;
    final queuedCount =
        allQueue.where((item) => item.state.toUpperCase() == 'QUEUED').length;
    final errorIds = allQueue
        .where((item) => item.state.toUpperCase() == 'ERROR')
        .map((item) => item.chapterId)
        .toList();
    final avgProgress = allQueue.isEmpty
        ? 0.0
        : allQueue
                .map((e) => e.progress.clamp(0.0, 1.0))
                .reduce((a, b) => a + b) /
            allQueue.length;
    final running = service.downloaderRunning;
    final enabled = service.status.connected && !busy;
    final colors = Theme.of(context).colorScheme;
    final isAmoled = colors.surface == Colors.black;
    final isDark = colors.brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(title: const Text('后端下载队列')),
      body: Center(
          child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    child: Card(
                      margin: EdgeInsets.zero,
                      elevation: 0,
                      color: isAmoled
                          ? const Color(0xFF0B0B0E)
                          : colors.surfaceContainerLow,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(
                          color: colors.outlineVariant
                              .withValues(alpha: isAmoled ? .60 : .42),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        child: Wrap(
                          spacing: 12,
                          runSpacing: 8,
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: running
                                        ? (isDark
                                            ? const Color(0xFF6EE7B7)
                                            : const Color(0xFF059669))
                                        : colors.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '${running ? '运行中' : '已暂停'} · 共 ${allQueue.length} 项'
                                  '（下载 $downloadingCount / 等待 $queuedCount / 失败 ${errorIds.length}）',
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleSmall
                                      ?.copyWith(
                                        fontWeight: FontWeight.w600,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                ),
                              ],
                            ),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                FilledButton.icon(
                                  onPressed: enabled
                                      ? () => run(
                                          running ? '暂停失败' : '启动下载失败',
                                          running
                                              ? service.stopDownloader
                                              : service.startDownloader)
                                      : null,
                                  icon: Icon(
                                    running ? Icons.pause : Icons.play_arrow,
                                    size: 18,
                                  ),
                                  label: Text(running ? '暂停' : '开始'),
                                ),
                                if (errorIds.isNotEmpty) ...[
                                  OutlinedButton.icon(
                                    onPressed: enabled
                                        ? () => run(
                                              '重试失败',
                                              () => service
                                                  .enqueueDownloads(errorIds),
                                            )
                                        : null,
                                    icon: const Icon(
                                      Icons.refresh,
                                      size: 18,
                                    ),
                                    label: Text('重试失败 (${errorIds.length})'),
                                  ),
                                  TextButton.icon(
                                    onPressed: enabled
                                        ? () => run('清除失败项失败', () async {
                                              for (final id in errorIds) {
                                                await service
                                                    .dequeueDownload(id);
                                              }
                                            })
                                        : null,
                                    icon: const Icon(
                                      Icons.delete_sweep_outlined,
                                      size: 18,
                                    ),
                                    label: const Text('清除失败项'),
                                  ),
                                ],
                                OutlinedButton.icon(
                                  onPressed: enabled && queue.isNotEmpty
                                      ? () => run('清空失败', () async {
                                            if (queue.length ==
                                                service.downloadQueue.length) {
                                              await service.clearDownloader();
                                            } else {
                                              for (final item in queue) {
                                                await service.dequeueDownload(
                                                    item.chapterId);
                                              }
                                            }
                                          })
                                      : null,
                                  icon: const Icon(
                                    Icons.clear_all_outlined,
                                    size: 18,
                                  ),
                                  label: const Text('清空'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (allQueue.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: avgProgress,
                              minHeight: 5,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              for (final (key, label) in [
                                ('ALL', '全部 (${allQueue.length})'),
                                ('DOWNLOADING', '下载中 ($downloadingCount)'),
                                ('QUEUED', '等待中 ($queuedCount)'),
                                ('ERROR', '失败 (${errorIds.length})'),
                              ])
                                ChoiceChip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(label),
                                  selected: _stateFilter == key,
                                  onSelected: (_) =>
                                      setState(() => _stateFilter = key),
                                ),
                              SizedBox(
                                width: 220,
                                child: TextField(
                                  controller: _searchCtrl,
                                  onChanged: (_) => setState(() {}),
                                  decoration: InputDecoration(
                                    hintText: '筛选漫画或章节…',
                                    prefixIcon:
                                        const Icon(Icons.search, size: 18),
                                    suffixIcon: _searchCtrl.text.isEmpty
                                        ? null
                                        : IconButton(
                                            icon: const Icon(Icons.clear,
                                                size: 16),
                                            onPressed: () {
                                              _searchCtrl.clear();
                                              setState(() {});
                                            },
                                          ),
                                    isDense: true,
                                    contentPadding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 8),
                                    border: const OutlineInputBorder(),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  Expanded(
                    child: queue.isEmpty
                        ? _emptyState(
                            context,
                            Icons.download_for_offline_outlined,
                            '下载队列为空',
                            '在漫画详情页选择章节下载后，可在这里查看进度。')
                        : ListView.separated(
                            scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                            addRepaintBoundaries: true,
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                            itemCount: queue.length,
                            separatorBuilder: (context, index) =>
                                const SizedBox(height: 10),
                            itemBuilder: (context, index) {
                              final item = queue[index];
                              final state = item.state.toUpperCase();
                              final (label, pillBg, pillFg) = switch (state) {
                                'DOWNLOADING' => (
                                    '下载中',
                                    colors.primaryContainer,
                                    colors.onPrimaryContainer,
                                  ),
                                'QUEUED' => (
                                    '等待中',
                                    colors.surfaceContainerHighest,
                                    colors.onSurfaceVariant,
                                  ),
                                'ERROR' => (
                                    '失败',
                                    colors.errorContainer,
                                    colors.onErrorContainer,
                                  ),
                                'FINISHED' => (
                                    '已完成',
                                    isDark
                                        ? const Color(0xFF103C29)
                                        : const Color(0xFFD0F8DE),
                                    isDark
                                        ? const Color(0xFFA4F4C3)
                                        : const Color(0xFF075631),
                                  ),
                                _ => (
                                    item.state,
                                    colors.surfaceContainerHighest,
                                    colors.onSurfaceVariant,
                                  ),
                              };
                              final progress = item.progress.isFinite
                                  ? item.progress.clamp(0.0, 1.0)
                                  : 0.0;
                              final error = item.errorMessage;
                              return GestureDetector(
                                onSecondaryTapUp: (tap) => _showItemMenu(
                                  tap.globalPosition,
                                  item,
                                  index,
                                  queue.length,
                                ),
                                child: Card(
                                  margin: EdgeInsets.zero,
                                elevation: 0,
                                color: isAmoled
                                    ? const Color(0xFF0B0B0E)
                                    : colors.surfaceContainerLow,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  side: BorderSide(
                                    color: state == 'ERROR'
                                        ? colors.error.withValues(alpha: .38)
                                        : colors.outlineVariant.withValues(
                                            alpha: isAmoled ? .60 : .40,
                                          ),
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  item.mangaTitle,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: Theme.of(context)
                                                      .textTheme
                                                      .titleSmall
                                                      ?.copyWith(
                                                        fontWeight:
                                                            FontWeight.w600,
                                                      ),
                                                ),
                                                const SizedBox(height: 2),
                                                Text(
                                                  item.chapterName,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: Theme.of(context)
                                                      .textTheme
                                                      .bodySmall
                                                      ?.copyWith(
                                                        color: colors
                                                            .onSurfaceVariant,
                                                      ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          DecoratedBox(
                                            decoration: BoxDecoration(
                                              color: pillBg,
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                            ),
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 3,
                                              ),
                                              child: Text(
                                                label,
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .labelSmall
                                                    ?.copyWith(
                                                      color: pillFg,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Text(
                                            '${(progress * 100).round()}%',
                                            style: Theme.of(context)
                                                .textTheme
                                                .labelMedium
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w700,
                                                  fontFeatures: const [
                                                    FontFeature
                                                        .tabularFigures(),
                                                  ],
                                                ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 10),
                                      RepaintBoundary(
                                        child: ClipRRect(
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          child: LinearProgressIndicator(
                                            value: state == 'DOWNLOADING' &&
                                                    progress <= 0
                                                ? null
                                                : progress,
                                            minHeight: 6,
                                            color: state == 'ERROR'
                                                ? colors.error
                                                : colors.primary,
                                            backgroundColor:
                                                colors.surfaceContainerHighest,
                                          ),
                                        ),
                                      ),
                                      if (error != null &&
                                          error.isNotEmpty) ...[
                                        const SizedBox(height: 8),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 6,
                                          ),
                                          decoration: BoxDecoration(
                                            color: colors.errorContainer
                                                .withValues(alpha: .35),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                          child: Text(
                                            error,
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall
                                                ?.copyWith(
                                                  color: colors.error,
                                                ),
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 4),
                                      Wrap(
                                        alignment: WrapAlignment.end,
                                        spacing: 2,
                                        children: [
                                          IconButton(
                                            tooltip: '移至队首',
                                            visualDensity:
                                                VisualDensity.compact,
                                            onPressed: enabled && index > 0
                                                ? () => _move(
                                                    item.chapterId, (_) => 0)
                                                : null,
                                            icon: const Icon(
                                              Icons.vertical_align_top,
                                              size: 19,
                                            ),
                                          ),
                                          IconButton(
                                            tooltip: '上移',
                                            visualDensity:
                                                VisualDensity.compact,
                                            onPressed: enabled && index > 0
                                                ? () => _move(item.chapterId,
                                                    (i) => i - 1)
                                                : null,
                                            icon: const Icon(
                                              Icons.arrow_upward,
                                              size: 19,
                                            ),
                                          ),
                                          IconButton(
                                            tooltip: '下移',
                                            visualDensity:
                                                VisualDensity.compact,
                                            onPressed: enabled &&
                                                    index < queue.length - 1
                                                ? () => _move(item.chapterId,
                                                    (i) => i + 1)
                                                : null,
                                            icon: const Icon(
                                              Icons.arrow_downward,
                                              size: 19,
                                            ),
                                          ),
                                          IconButton(
                                            tooltip: '移到队尾',
                                            visualDensity:
                                                VisualDensity.compact,
                                            onPressed: enabled &&
                                                    index < queue.length - 1
                                                ? () => _move(
                                                    item.chapterId,
                                                    (_) =>
                                                        _allVisibleQueue
                                                            .length -
                                                        1)
                                                : null,
                                            icon: const Icon(
                                              Icons.vertical_align_bottom,
                                              size: 19,
                                            ),
                                          ),
                                          if (state == 'ERROR')
                                            IconButton(
                                              tooltip: '重试',
                                              visualDensity:
                                                  VisualDensity.compact,
                                              onPressed: enabled
                                                  ? () => run(
                                                      '重试失败',
                                                      () => service
                                                          .enqueueDownloads(
                                                              [item.chapterId]))
                                                  : null,
                                              icon: const Icon(
                                                Icons.refresh,
                                                size: 19,
                                              ),
                                            ),
                                          IconButton(
                                            tooltip: '移出队列',
                                            visualDensity:
                                                VisualDensity.compact,
                                            onPressed: enabled
                                                ? () => run(
                                                    '移出队列失败',
                                                    () =>
                                                        service.dequeueDownload(
                                                            item.chapterId))
                                                : null,
                                            icon: const Icon(
                                              Icons.close,
                                              size: 19,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ))),
    );
  }
}

class SuwayomiUpdateErrorsPage extends StatefulWidget {
  const SuwayomiUpdateErrorsPage({super.key, required this.onOpenManga});

  final void Function(SuwayomiManga manga) onOpenManga;

  @override
  State<SuwayomiUpdateErrorsPage> createState() =>
      _SuwayomiUpdateErrorsPageState();
}

class _SuwayomiUpdateErrorsPageState
    extends _ServicePageState<SuwayomiUpdateErrorsPage> {
  Future<void> _clear(List<int>? ids) => run('清除失败', () async {
        final previous = service.updateErrors;
        await service.clearUpdateErrors(mangaIds: ids);
        if (identical(previous, service.updateErrors) &&
            service.lastError != null) {
          notify('清除失败：${service.lastError}');
        }
      });

  Future<void> _retry(SuwayomiManga manga) => run('重试检查更新失败', () async {
        final client = service.client;
        await client.getMangaDetail(manga.id, refreshFromSource: true);
        if (!identical(client, service.client)) return;
        final previousErrors = service.updateErrors;
        await service.clearUpdateErrors(mangaIds: [manga.id]);
        if (!identical(client, service.client)) return;
        final clearError = identical(previousErrors, service.updateErrors)
            ? service.lastError
            : null;
        await service.refreshUpdates();
        if (service.lastError != null) {
          notify('重试后刷新失败：${service.lastError}');
        } else if (clearError != null) {
          notify('已重新检查更新，但清除记录失败：$clearError');
        } else {
          notify('已重新检查《${manga.title}》的更新');
        }
      });

  Future<void> _showErrorMenu(
    Offset globalPosition,
    SuwayomiManga manga,
  ) async {
    final enabled = service.status.connected && !busy;
    final action = await showSuwayomiContextMenu<_UpdateErrorAction>(
      context: context,
      globalPosition: globalPosition,
      items: [
        const SuwayomiMenuItem(
          value: _UpdateErrorAction.open,
          label: '打开详情',
          icon: Icons.open_in_new_outlined,
        ),
        SuwayomiMenuItem(
          value: _UpdateErrorAction.retry,
          label: '重试检查更新',
          icon: Icons.refresh,
          enabled: enabled,
        ),
        const SuwayomiMenuItem(
          value: _UpdateErrorAction.copyTitle,
          label: '复制标题',
          icon: Icons.copy_outlined,
          dividerBefore: true,
        ),
        SuwayomiMenuItem(
          value: _UpdateErrorAction.clear,
          label: '清除此条记录',
          icon: Icons.delete_outline,
          destructive: true,
          enabled: enabled,
        ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _UpdateErrorAction.open:
        widget.onOpenManga(manga);
      case _UpdateErrorAction.retry:
        await _retry(manga);
      case _UpdateErrorAction.copyTitle:
        await copyMangaTitle(context, manga.title);
      case _UpdateErrorAction.clear:
        await _clear([manga.id]);
    }
  }

  String _timestamp(BuildContext context, int milliseconds) {
    if (milliseconds <= 0) return '时间未知';
    final date = DateTime.fromMillisecondsSinceEpoch(milliseconds);
    final localizations = MaterialLocalizations.of(context);
    return '${localizations.formatCompactDate(date)} ${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(date))}';
  }

  @override
  Widget build(BuildContext context) {
    final library = {
      for (final manga in service.libraryMangas) manga.id: manga
    };
    final errors = service.updateErrors
        .where((err) => !service.isMangaHiddenLocked(
              err.manga.id,
              library[err.manga.id] ?? err.manga,
            ))
        .toList();
    final enabled = service.status.connected && !busy;
    return Scaffold(
      appBar: AppBar(
        title: const Text('更新失败记录'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: enabled
                ? () => run('刷新失败', () async {
                      await service.refreshUpdates();
                      if (service.lastError != null) {
                        notify('刷新失败：${service.lastError}');
                      }
                    })
                : null,
            icon: const Icon(Icons.refresh),
          ),
          TextButton(
              onPressed: enabled && errors.isNotEmpty
                  ? () => _clear(
                        errors.length == service.updateErrors.length
                            ? null
                            : errors.map((e) => e.manga.id).toList(),
                      )
                  : null,
              child: const Text('全部清除')),
          const SizedBox(width: 8),
        ],
      ),
      body: Center(
          child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: errors.isEmpty
                  ? _emptyState(context, Icons.check_circle_outline, '暂无更新失败记录',
                      '书架更新失败时，可在这里查看原因并重试。')
                  : ListView.separated(
                      scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                      addRepaintBoundaries: true,
                      padding: const EdgeInsets.all(16),
                      itemCount: errors.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final err = errors[index];
                        final manga = library[err.manga.id] ?? err.manga;
                        final colors = Theme.of(context).colorScheme;
                        final isAmoled = colors.surface == Colors.black;
                        return GestureDetector(
                          onSecondaryTapUp: (tap) =>
                              _showErrorMenu(tap.globalPosition, manga),
                          child: Card(
                            margin: EdgeInsets.zero,
                          elevation: 0,
                          color: isAmoled
                              ? const Color(0xFF140D0E)
                              : Color.alphaBlend(
                                  colors.errorContainer.withValues(alpha: .16),
                                  colors.surfaceContainerLow,
                                ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: BorderSide(
                              color: colors.error.withValues(
                                alpha: isAmoled ? .36 : .24,
                              ),
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            leading: Container(
                              width: 44,
                              height: 58,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: colors.outlineVariant
                                      .withValues(alpha: .35),
                                  width: .8,
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: _MangaCover(
                                manga.thumbnailUrl ?? err.manga.thumbnailUrl,
                                service.client,
                              ),
                            ),
                            title: Text(
                              manga.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            subtitle: Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    err.message,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall
                                        ?.copyWith(
                                          color: colors.onErrorContainer,
                                        ),
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.schedule_outlined,
                                        size: 13,
                                        color: colors.onSurfaceVariant,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        _timestamp(context, err.occurredAtMs),
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelSmall
                                            ?.copyWith(
                                              color: colors.onSurfaceVariant,
                                              fontFeatures: const [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            onTap: () => widget.onOpenManga(manga),
                            trailing: IconButton(
                              tooltip: '清除记录',
                              visualDensity: VisualDensity.compact,
                              onPressed:
                                  enabled ? () => _clear([err.manga.id]) : null,
                              icon: const Icon(Icons.close, size: 19),
                            ),
                          ),
                          ),
                        );
                      },
                    ))),
    );
  }
}
