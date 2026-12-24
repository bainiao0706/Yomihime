import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'suwayomi_client.dart';
import 'suwayomi_models.dart';
import 'suwayomi_service.dart';

const _publicationLabels = {
  'ONGOING': '连载中',
  'COMPLETED': '已完结',
  'LICENSED': '已授权',
  'PUBLISHING_FINISHED': '出版结束',
  'CANCELLED': '已取消',
  'ON_HIATUS': '休刊中',
  'UNKNOWN': '未知',
};

const _activityDays = 30;
const _day = Duration(days: 1);

class SuwayomiStatsPage extends StatefulWidget {
  const SuwayomiStatsPage({super.key});

  @override
  State<SuwayomiStatsPage> createState() => _SuwayomiStatsPageState();
}

class _SuwayomiStatsPageState extends State<SuwayomiStatsPage> {
  final _service = SuwayomiService.instance;
  SuwayomiClient? _client;
  List<SuwayomiManga>? _library;
  List<SuwayomiChapter>? _history;
  List<SuwayomiChapter>? _downloads;
  Set<int>? _readIds;
  _ReadingActivity? _activity;
  int? _downloadTotal;
  bool _readingLoading = false;
  bool _refreshing = false;
  int _readingRequest = 0;
  int _activityRequest = 0;
  int _downloadRequest = 0;

  @override
  void initState() {
    super.initState();
    _service.addListener(_serviceChanged);
    _serviceChanged();
  }

  @override
  void dispose() {
    _service.removeListener(_serviceChanged);
    super.dispose();
  }

  void _serviceChanged() {
    final client = _service.status.connected ? _service.client : null;
    final library = _service.libraryMangas;
    final history = _service.history;
    final downloads = _service.downloadedChapters;
    final connectionChanged = client != _client;
    final readingChanged =
        connectionChanged || library != _library || history != _history;
    final activityChanged = connectionChanged || history != _history;
    final downloadsChanged = connectionChanged || downloads != _downloads;
    setState(() {
      _client = client;
      _library = library;
      _history = history;
      _downloads = downloads;
      if (readingChanged) {
        _readingRequest++;
        if (connectionChanged) _readIds = null;
        _readingLoading = client != null && library.isNotEmpty;
      }
      if (activityChanged) {
        _activityRequest++;
        _activity = null;
      }
      if (downloadsChanged) {
        _downloadRequest++;
        _downloadTotal = null;
      }
    });
    if (client == null) return;
    if (activityChanged) _loadActivity(client, _activityRequest);
    if (readingChanged && library.isNotEmpty) {
      _loadReadIds(client, _readingRequest);
    }
    // A full client snapshot may still have additional pages on the server.
    if (downloadsChanged && downloads.length >= 2000) {
      _loadDownloadTotal(client, _downloadRequest);
    }
  }

  Future<void> _loadActivity(SuwayomiClient client, int request) async {
    try {
      final data = await client.execute('''
        query ReadingActivity {
          readingStatsSummary(days: $_activityDays) {
            currentStreak
            longestStreak
            totalChaptersRead
            estimatedPagesRead
            dailyCounts { date count }
          }
        }
        ''');
      final summary = data['readingStatsSummary'] as Map<String, dynamic>;
      final activity = _ReadingActivity(
        currentStreak: summary['currentStreak'] as int,
        longestStreak: summary['longestStreak'] as int,
        chaptersRead: summary['totalChaptersRead'] as int,
        pagesRead: summary['estimatedPagesRead'] as int,
        dailyCounts: {
          for (final entry in (summary['dailyCounts'] as List).cast<Map>())
            entry['date'] as String: entry['count'] as int,
        },
      );
      if (mounted && request == _activityRequest) {
        setState(() => _activity = activity);
      }
    } catch (_) {
      // Older servers can use the activity derived from reading history.
    }
  }

  Future<void> _loadReadIds(SuwayomiClient client, int request) async {
    bool isCurrent() => mounted && request == _readingRequest;
    Set<int>? readIds;
    try {
      final ids = <int>{};
      String? cursor;
      do {
        final data = await client.execute(
          r'''
          query LibraryReadingStats($after: Cursor) {
            mangas(condition: {inLibrary: true}, order: [{by: TITLE, byType: ASC}], first: 100, after: $after) {
              nodes { id user { latestReadChapter { id } } }
              pageInfo { hasNextPage endCursor }
            }
          }
          ''',
          variables: {'after': cursor},
        );
        if (!isCurrent()) return;
        final connection = data['mangas'] as Map<String, dynamic>;
        for (final node in (connection['nodes'] as List).cast<Map>()) {
          if ((node['user'] as Map?)?['latestReadChapter'] != null) {
            ids.add(node['id'] as int);
          }
        }
        final page = connection['pageInfo'] as Map<String, dynamic>;
        cursor =
            page['hasNextPage'] == true ? page['endCursor'] as String : null;
      } while (cursor != null);
      readIds = ids;
    } catch (_) {
      // Recent history still provides a fallback if this query fails.
    }
    if (!isCurrent()) return;
    setState(() {
      _readIds = readIds;
      _readingLoading = false;
    });
  }

  Future<void> _loadDownloadTotal(SuwayomiClient client, int request) async {
    try {
      final data = await client.execute('''
        query DownloadedChapterTotal {
          chapters(filter: {isDownloaded: {equalTo: true}}) { totalCount }
        }
        ''');
      final total = (data['chapters'] as Map)['totalCount'] as int;
      if (mounted && request == _downloadRequest) {
        setState(() => _downloadTotal = total);
      }
    } catch (_) {
      // Keep showing the lower bound from the service's loaded chapters.
    }
  }

  Future<void> _refresh() async {
    if (_refreshing || !_service.status.connected) return;
    setState(() => _refreshing = true);
    try {
      // Library and history refreshes share the service's loading and error flags.
      await _service.refreshLibrary();
      final libraryFailed = _service.lastError != null;
      await _service.refreshHistory();
      final historyFailed = _service.lastError != null;
      await _service.refreshDownloadedChapters();
      if (mounted && (libraryFailed || historyFailed)) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('部分统计刷新失败，请稍后重试。')),
        );
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  bool get _filterHidden =>
      !_service.showHiddenLocked &&
      (_service.hiddenCategoryIds.isNotEmpty ||
          _service.libraryMangas
              .any((m) => m.categories.any((c) => c.isHidden)) ||
          _service.history.any(
              (ch) => ch.manga?.categories.any((c) => c.isHidden) ?? false) ||
          _service.downloadedChapters.any(
              (ch) => ch.manga?.categories.any((c) => c.isHidden) ?? false));
  List<SuwayomiChapter> get _visibleHistory => _service.history
      .where((chapter) =>
          !_service.isMangaHiddenLocked(chapter.mangaId, chapter.manga))
      .toList();

  @override
  Widget build(BuildContext context) {
    final mangas = _service.libraryMangas
        .where((m) => !_service.isMangaHiddenLocked(m.id, m))
        .toList();
    final connected = _service.status.connected;
    final today = _calendarDay(DateTime.now());
// Server aggregates include hidden titles and cannot be filtered by manga.
    final activity = (_filterHidden ? null : _activity) ??
        _ReadingActivity.fromHistory(_visibleHistory, today);
    return Scaffold(
      appBar: AppBar(
        title: const Text('阅读统计'),
        actions: [
          IconButton(
            tooltip: '刷新统计',
            onPressed: connected && !_refreshing ? _refresh : null,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_refreshing || (_service.loading && mangas.isEmpty))
            const LinearProgressIndicator(),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _refresh,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final inset = ((constraints.maxWidth - 1160) / 2)
                      .clamp(16.0, double.infinity);
                  return ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(inset, 12, inset, 24),
                    children: [
                      _ReadingActivityCard(activity: activity, today: today),
                      if (_filterHidden)
                        Padding(
                          padding: const EdgeInsets.only(top: 8, left: 4),
                          child: Text(
                            '阅读活动与下载数仅统计已加载的可见记录。',
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                        ),
                      const SizedBox(height: 12),
                      if (!connected && mangas.isNotEmpty)
                        const ListTile(
                          leading: Icon(Icons.cloud_off_outlined),
                          title: Text('服务器未连接，正在显示上次加载的藏书。'),
                        ),
                      if (mangas.isEmpty)
                        ListTile(
                          leading: const Icon(Icons.auto_stories_outlined),
                          title: Text(
                            !connected
                                ? '连接 Suwayomi 服务器后即可查看阅读统计。'
                                : _service.loading
                                    ? '正在加载藏书…'
                                    : '书架暂无漫画，收藏漫画后即可查看统计。',
                          ),
                        )
                      else
                        ..._statistics(context, mangas),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _statistics(BuildContext context, List<SuwayomiManga> mangas) {
    final colors = Theme.of(context).colorScheme;
    final categories = _service.categories
        .where((c) => _service.showHiddenLocked || !c.isHidden)
        .toList();
    final defaultId =
        categories.where((category) => category.isDefault).firstOrNull?.id;
    final sourceNames = {
      for (final source in _service.sources)
        source.id: source.displayName.trim().isEmpty
            ? source.name.trim()
            : source.displayName.trim(),
    };
    final historyIds =
        _visibleHistory.map((chapter) => chapter.mangaId).toSet();
    final titleCounts = <String, int>{};
    final tags = <String, int>{};
    final tagLabels = <String, String>{};
    final publication = <String, int>{};
    final byCategory = <int, _Tally>{};
    final bySource = <String, _Tally>{};
    var unread = 0;
    var entirelyUnread = 0;
    var reading = 0;
    var noUnread = 0;

    for (final manga in mangas) {
      unread += manga.unreadCount;
      if (manga.unreadCount == 0) {
        noUnread++;
      } else if (historyIds.contains(manga.id) ||
          (_readIds?.contains(manga.id) ?? false)) {
        reading++;
      } else {
        entirelyUnread++;
      }

      final title = manga.title.trim().toLowerCase();
      titleCounts.update(title, (count) => count + 1, ifAbsent: () => 1);
      final status = manga.status.trim().toUpperCase();
      final key = _publicationLabels.containsKey(status) ? status : 'UNKNOWN';
      publication.update(key, (count) => count + 1, ifAbsent: () => 1);

      final categoryIds = manga.categoryIds.toSet();
      if (categoryIds.isEmpty && defaultId != null) categoryIds.add(defaultId);
      for (final id in categoryIds) {
        byCategory.putIfAbsent(id, _Tally.new).add(manga);
      }
      bySource.putIfAbsent(manga.sourceId, _Tally.new).add(manga);
      final sourceName = manga.sourceName.trim();
      if (sourceName.isNotEmpty &&
          (sourceNames[manga.sourceId]?.isEmpty ?? true)) {
        sourceNames[manga.sourceId] = sourceName;
      }

      final mangaTags = <String>{};
      for (final genre in manga.genres) {
        final label = genre.trim();
        if (label.isEmpty) continue;
        final key = label.toLowerCase();
        tagLabels.putIfAbsent(key, () => label);
        mangaTags.add(key);
      }
      for (final key in mangaTags) {
        tags.update(key, (count) => count + 1, ifAbsent: () => 1);
      }
    }

    final topSources = bySource.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.count.compareTo(a.value.count);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });
    final topTags = tags.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });
    final downloads = _service.downloadedChapters
        .where((chapter) =>
            !_service.isMangaHiddenLocked(chapter.mangaId, chapter.manga))
        .length;
    final downloadLabel = (_filterHidden ? null : _downloadTotal)?.toString() ??
        (_service.downloadedChapters.length >= 2000
            ? '$downloads+'
            : '$downloads');
    final duplicates = titleCounts.values.where((count) => count > 1).length;
    final total = mangas.length;

    return [
      LayoutBuilder(
        builder: (context, constraints) {
          const gap = 12.0;
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final columns = switch (
              constraints.maxWidth / scale.clamp(1.0, double.infinity)) {
            >= 1040 => 6,
            >= 510 => 3,
            >= 330 => 2,
            _ => 1,
          };
          final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
          final isAmoled = colors.surface == Colors.black;
          final kpiItems = [
            ('总藏书', '$total', Icons.library_books_outlined, colors.primary),
            ('未读章节', '$unread', Icons.bookmarks_outlined, colors.secondary),
            (
              '已下载章节',
              downloadLabel,
              Icons.download_outlined,
              colors.tertiary
            ),
            (
              '连载中',
              '${publication['ONGOING'] ?? 0}',
              Icons.update,
              colors.primary
            ),
            (
              '已完结',
              '${publication['COMPLETED'] ?? 0}',
              Icons.task_alt,
              colors.secondary
            ),
            (
              '疑似重复',
              '$duplicates',
              Icons.copy_all_outlined,
              colors.onSurfaceVariant
            ),
          ];
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final (label, value, icon, accent) in kpiItems)
                SizedBox(
                  width: width,
                  child: Card(
                    margin: EdgeInsets.zero,
                    elevation: 0,
                    color: isAmoled
                        ? const Color(0xFF0B0B0E)
                        : colors.surfaceContainerLow,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(
                        color: colors.outlineVariant
                            .withValues(alpha: isAmoled ? .62 : .42),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              color: accent.withValues(
                                alpha: colors.brightness == Brightness.dark
                                    ? .18
                                    : .11,
                              ),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(icon, size: 18, color: accent),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            value,
                            style: Theme.of(context)
                                .textTheme
                                .headlineSmall
                                ?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            label,
                            style: Theme.of(context)
                                .textTheme
                                .labelMedium
                                ?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
      _StatsSection(
        title: '阅读状态分布',
        children: [
          _StatsBar(
              label: '全部未读',
              count: entirelyUnread,
              total: total,
              color: colors.secondary),
          _StatsBar(
              label: '阅读中',
              count: reading,
              total: total,
              color: colors.primary),
          _StatsBar(
              label: '无未读或已清零',
              count: noUnread,
              total: total,
              color: colors.tertiary),
          if (_readingLoading)
            const LinearProgressIndicator()
          else if (_readIds == null)
            const Text('阅读进度暂按已加载的历史记录统计。'),
        ],
      ),
      _StatsSection(
        title: '分类分布',
        children: [
          if (categories.isEmpty) const Text('暂无分类'),
          for (final category in categories)
            _StatsBar(
              label: category.name,
              count: byCategory[category.id]?.count ?? 0,
              unread: byCategory[category.id]?.unread ?? 0,
              total: total,
            ),
        ],
      ),
      _StatsSection(
        title: '图源分布 Top 10',
        children: [
          for (final entry in topSources.take(10))
            _StatsBar(
              label: sourceNames[entry.key]?.isNotEmpty == true
                  ? sourceNames[entry.key]!
                  : '未知图源',
              count: entry.value.count,
              unread: entry.value.unread,
              total: total,
            ),
        ],
      ),
      _StatsSection(
        title: '题材 / 标签分布 Top 15',
        children: [
          if (topTags.isEmpty) const Text('暂无题材或标签'),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final entry in topTags.take(15))
                Chip(label: Text('${tagLabels[entry.key]} · ${entry.value}')),
            ],
          ),
        ],
      ),
      _StatsSection(
        title: '出版状态分布',
        children: [
          for (final entry in _publicationLabels.entries)
            _StatsBar(
                label: entry.value,
                count: publication[entry.key] ?? 0,
                total: total),
        ],
      ),
    ];
  }
}

DateTime _calendarDay(DateTime date) =>
    DateTime.utc(date.year, date.month, date.day);

String _dateKey(DateTime day) => day.toIso8601String().split('T').first;

class _ReadingActivity {
  const _ReadingActivity({
    required this.currentStreak,
    required this.longestStreak,
    required this.chaptersRead,
    required this.pagesRead,
    required this.dailyCounts,
  });

  factory _ReadingActivity.fromHistory(
    List<SuwayomiChapter> history,
    DateTime today,
  ) {
    final counts = <DateTime, int>{};
    var chaptersRead = 0;
    var pagesRead = 0;
    for (final chapter in history) {
      if (chapter.lastReadAtSec <= 0) continue;
      final day = _calendarDay(
        DateTime.fromMillisecondsSinceEpoch(chapter.lastReadAtSec * 1000),
      );
      if (day.isAfter(today)) continue;
      counts.update(day, (count) => count + 1, ifAbsent: () => 1);
      if (chapter.isRead) chaptersRead++;
      final pagesSeen = math.max(0, chapter.lastPageRead + 1);
      pagesRead += switch (chapter.pageCount) {
        <= 0 => pagesSeen,
        final count when chapter.isRead => count,
        final count => pagesSeen.clamp(0, count),
      };
    }

    var longest = 0;
    var streak = 0;
    DateTime? previous;
    for (final date in counts.keys.toList()..sort()) {
      streak = previous == date.subtract(_day) ? streak + 1 : 1;
      if (streak > longest) longest = streak;
      previous = date;
    }
    final current =
        previous == today || previous == today.subtract(_day) ? streak : 0;
    return _ReadingActivity(
      currentStreak: current,
      longestStreak: longest,
      chaptersRead: chaptersRead,
      pagesRead: pagesRead,
      dailyCounts: {
        for (final entry in counts.entries) _dateKey(entry.key): entry.value,
      },
    );
  }

  final int currentStreak;
  final int longestStreak;
  final int chaptersRead;
  final int pagesRead;
  final Map<String, int> dailyCounts;
}

class _ReadingActivityCard extends StatelessWidget {
  const _ReadingActivityCard({required this.activity, required this.today});

  final _ReadingActivity activity;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isAmoled = colors.surface == Colors.black;
    final isDark = colors.brightness == Brightness.dark;
    final metrics = [
      ('当前连续阅读', '${activity.currentStreak} 天', Icons.local_fire_department),
      ('最长连续', '${activity.longestStreak} 天', Icons.bolt_outlined),
      ('累计已读章节', '${activity.chaptersRead} 话', Icons.auto_stories_outlined),
      ('估算已读页数', '${activity.pagesRead} 页', Icons.article_outlined),
    ];
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: isAmoled ? const Color(0xFF0B0B0E) : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: colors.outlineVariant.withValues(alpha: isAmoled ? .65 : .45),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: isDark ? .20 : .11),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.insights_outlined,
                    size: 18,
                    color: colors.primary,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '阅读活跃度与连续打卡',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            LayoutBuilder(
              builder: (context, constraints) {
                final columns = switch (constraints.maxWidth) {
                  >= 640 => 4,
                  >= 235 => 2,
                  _ => 1,
                };
                const gap = 10.0;
                final width =
                    (constraints.maxWidth - gap * (columns - 1)) / columns;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final (label, value, icon) in metrics)
                      SizedBox(
                        width: width,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: icon == Icons.local_fire_department
                                ? colors.primaryContainer
                                    .withValues(alpha: isAmoled ? .78 : 1.0)
                                : isAmoled
                                    ? const Color(0xFF141418)
                                    : colors.surfaceContainer,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: icon == Icons.local_fire_department
                                  ? colors.primary.withValues(alpha: .35)
                                  : colors.outlineVariant.withValues(
                                      alpha: isAmoled ? .45 : .28,
                                    ),
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  width: 30,
                                  height: 30,
                                  decoration: BoxDecoration(
                                    color: icon == Icons.local_fire_department
                                        ? colors.primary.withValues(alpha: .16)
                                        : colors.primary.withValues(
                                            alpha: isDark ? .16 : .10,
                                          ),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Icon(
                                    icon,
                                    size: 17,
                                    color: icon == Icons.local_fire_department
                                        ? colors.onPrimaryContainer
                                        : colors.primary,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  value,
                                  style: theme.textTheme.titleLarge?.copyWith(
                                    color: icon == Icons.local_fire_department
                                        ? colors.onPrimaryContainer
                                        : colors.onSurface,
                                    fontWeight: FontWeight.w700,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  label,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: icon == Icons.local_fire_department
                                        ? colors.onPrimaryContainer
                                            .withValues(alpha: .85)
                                        : colors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: 18),
            Divider(
              height: 1,
              color: colors.outlineVariant.withValues(alpha: .35),
            ),
            const SizedBox(height: 16),
            _ReadingHeatmap(today: today, counts: activity.dailyCounts),
          ],
        ),
      ),
    );
  }
}

class _ReadingHeatmap extends StatelessWidget {
  const _ReadingHeatmap({required this.today, required this.counts});

  final DateTime today;
  final Map<String, int> counts;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final first = today.subtract(const Duration(days: _activityDays - 1));
    final offset = first.weekday - DateTime.monday;
    final weeks = (_activityDays + offset + 6) ~/ 7;

    final isDark = colors.brightness == Brightness.dark;
    final isAmoled = colors.surface == Colors.black;

    Color tierColor(int tier) {
      if (tier == 0) {
        if (isAmoled) return const Color(0xFF1A1A20);
        return isDark
            ? colors.surfaceContainerHighest.withValues(alpha: .72)
            : colors.outlineVariant.withValues(alpha: .28);
      }
      final alphas =
          isDark ? const [.30, .52, .74, .96] : const [.24, .46, .68, .92];
      return colors.primary.withValues(alpha: alphas[tier - 1]);
    }

    Widget square(int tier, {double size = 18, bool isToday = false}) =>
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: tierColor(tier),
            borderRadius: BorderRadius.circular(size >= 16 ? 5 : 3),
            border: isToday
                ? Border.all(color: colors.primary, width: 1.8)
                : tier == 0
                    ? Border.all(
                        color: colors.outlineVariant.withValues(
                          alpha: isAmoled ? .40 : .22,
                        ),
                        width: .8,
                      )
                    : null,
          ),
        );

    Widget dayCell(int index) {
      if (index < 0 || index >= _activityDays) {
        return const SizedBox(width: 18, height: 18);
      }
      final date = _dateKey(first.add(Duration(days: index)));
      final count = counts[date] ?? 0;
      final tier = switch (count) {
        <= 0 => 0,
        <= 2 => 1,
        <= 5 => 2,
        <= 9 => 3,
        _ => 4,
      };
      return Tooltip(
        message: '$date · $count 话',
        waitDuration: const Duration(milliseconds: 180),
        child: square(tier, isToday: index == _activityDays - 1),
      );
    }

    final weekLabels = ['一', '', '三', '', '五', '', '日'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              '近 30 天阅读热力图',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: [
                Text(
                  '少',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                for (var tier = 0; tier < 5; tier++) square(tier, size: 11),
                Text(
                  '多',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 5,
            children: [
              Column(
                spacing: 5,
                children: [
                  for (final label in weekLabels)
                    SizedBox(
                      height: 18,
                      width: 18,
                      child: Center(
                        child: Text(
                          label,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              for (var week = 0; week < weeks; week++)
                Column(
                  spacing: 5,
                  children: [
                    for (var weekday = 0; weekday < 7; weekday++)
                      dayCell(week * 7 + weekday - offset),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Tally {
  int count = 0;
  int unread = 0;

  void add(SuwayomiManga manga) {
    count++;
    unread += manga.unreadCount;
  }
}

class _StatsSection extends StatelessWidget {
  const _StatsSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isAmoled = colors.surface == Colors.black;
    return Card(
      margin: const EdgeInsets.only(top: 12),
      elevation: 0,
      color: isAmoled ? const Color(0xFF0B0B0E) : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: colors.outlineVariant.withValues(alpha: isAmoled ? .62 : .42),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 14),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _StatsBar extends StatelessWidget {
  const _StatsBar({
    required this.label,
    required this.count,
    required this.total,
    this.unread,
    this.color,
  });

  final String label;
  final int count;
  final int total;
  final int? unread;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ratio = total <= 0 ? 0.0 : (count / total).clamp(0.0, 1.0);
    final percentage = '${(ratio * 100).toStringAsFixed(1)}%';
    final accent = color ?? colors.primary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                '$count 部 · $percentage${unread == null ? '' : ' · 未读 $unread'}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: ratio,
              color: accent,
              backgroundColor: colors.surfaceContainerHighest.withValues(
                alpha: colors.surface == Colors.black ? .85 : .75,
              ),
              minHeight: 7,
              semanticsLabel: label,
            ),
          ),
        ],
      ),
    );
  }
}
