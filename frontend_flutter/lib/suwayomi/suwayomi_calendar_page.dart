import 'dart:math' as math;
import 'package:pica_comic/utils/show_blurred_dialog.dart';

import 'package:flutter/material.dart';

import 'suwayomi_client.dart';
import 'suwayomi_context_menu.dart';
import 'suwayomi_models.dart';
import 'suwayomi_service.dart';

class MangaUpdateEstimate {
  const MangaUpdateEstimate({
    this.nextDate,
    this.intervalDays,
    required this.label,
  });

  final DateTime? nextDate;
  final int? intervalDays;
  final String label;
}

MangaUpdateEstimate estimateMangaUpdate(
  List<SuwayomiChapter> chapters, {
  DateTime? now,
}) {
  return _ChapterTiming.fromChapters(chapters).estimate(now ?? DateTime.now());
}

int _daysUntil(DateTime date, DateTime now) {
  final target = now.isUtc ? date.toUtc() : date.toLocal();
  // Compare calendar dates without a daylight-saving offset.
  return DateTime.utc(target.year, target.month, target.day)
      .difference(DateTime.utc(now.year, now.month, now.day))
      .inDays;
}

class _ChapterTiming {
  const _ChapterTiming(this.latestUploadMs, this.intervalDays);

  factory _ChapterTiming.fromChapters(List<SuwayomiChapter> chapters) {
    final dates = {
      for (final chapter in chapters)
        if (chapter.uploadDateMs > 0) chapter.uploadDateMs,
    }.toList()
      ..sort();
    if (dates.isEmpty) return const _ChapterTiming(null, null);
    final gaps = <int>[];
    for (var i = 1; i < dates.length; i++) {
      final days = (dates[i] - dates[i - 1]) ~/ Duration.millisecondsPerDay;
      if (days > 0) gaps.add(days);
    }
    if (gaps.isEmpty) return _ChapterTiming(dates.last, null);
    gaps.sort();
    final middle = gaps.length ~/ 2;
    final median = (gaps[middle] + gaps[(gaps.length - 1) ~/ 2]) / 2;
    return _ChapterTiming(dates.last, median.round().clamp(1, 180));
  }

  final int? latestUploadMs;
  final int? intervalDays;

  MangaUpdateEstimate estimate(DateTime now) {
    final latest = latestUploadMs;
    final interval = intervalDays;
    if (latest == null || interval == null) {
      return const MangaUpdateEstimate(label: '样本不足，暂无法估算');
    }
    final nextDate =
        DateTime.fromMillisecondsSinceEpoch(latest, isUtc: now.isUtc)
            .add(Duration(days: interval));
    final days = _daysUntil(nextDate, now);
    final label = switch (days) {
      < 0 => '已超期 ${-days} 天',
      0 => '预计今天更新',
      _ => '预计 $days 天后',
    };
    return MangaUpdateEstimate(
      nextDate: nextDate,
      intervalDays: interval,
      label: '$label（约每 $interval 天）',
    );
  }
}

Route<void> buildUpdateCalendarRoute({
  required void Function(SuwayomiManga manga) onOpenManga,
}) {
  return PageRouteBuilder<void>(
    transitionDuration: const Duration(milliseconds: 260),
    reverseTransitionDuration: const Duration(milliseconds: 260),
    pageBuilder: (_, animation, secondaryAnimation) =>
        SuwayomiUpdateCalendarPage(onOpenManga: onOpenManga),
    transitionsBuilder: (_, animation, secondaryAnimation, child) =>
        SlideTransition(
      position: animation.drive(
        Tween(begin: const Offset(1.0, 0.0), end: Offset.zero)
            .chain(CurveTween(curve: Curves.easeOutCubic)),
      ),
      child: child,
    ),
  );
}

class SuwayomiUpdateCalendarPage extends StatefulWidget {
  const SuwayomiUpdateCalendarPage({super.key, required this.onOpenManga});

  final void Function(SuwayomiManga manga) onOpenManga;

  @override
  State<SuwayomiUpdateCalendarPage> createState() =>
      _SuwayomiUpdateCalendarPageState();
}

typedef _CalendarEntry = ({SuwayomiManga manga, int intervalDays});
typedef _CalendarGroup = ({String label, int count});

enum _CalendarAction { toggleDue, updateLibrary, refresh }

enum _CalendarTileMenuAction { open, refreshChapters, copyTitle }

class _SuwayomiUpdateCalendarPageState
    extends State<SuwayomiUpdateCalendarPage> {
  static final _cache = Expando<Map<int, _ChapterTiming>>();
  // A reopened page waits for any requests still running from the prior page.
  static Future<void> _activeBatch = Future.value();
  final _service = SuwayomiService.instance;
  late DateTime _month;
  DateTime? _selectedDay;
  bool _dueOnly = false;
  bool _requestingUpdate = false;
  int _total = 0;
  int _finished = 0;
  int _failed = 0;
  bool _lastShowHiddenLocked = false;

  bool get _loading => _finished < _total;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _month = DateTime(now.year, now.month);
    _lastShowHiddenLocked = _service.showHiddenLocked;
    _service.addListener(_onServiceChanged);
    _load();
  }

  @override
  void dispose() {
    _service.removeListener(_onServiceChanged);
    super.dispose();
  }

  void _onServiceChanged() {
    if (!mounted) return;
    final showHidden = _service.showHiddenLocked;
    setState(() {});
    if (showHidden != _lastShowHiddenLocked) {
      _lastShowHiddenLocked = showHidden;
      if (showHidden && !_loading) {
        _load();
      }
    }
  }

  Future<void> _load({bool refresh = false}) async {
    if (_loading) return;
    final client = _service.client;
    final cache = _cache[client] ??= {};
    final ids = _service.libraryMangas
        .where((manga) => !_service.isMangaHiddenLocked(manga.id, manga))
        .map((manga) => manga.id)
        .where((id) => refresh || !cache.containsKey(id))
        .toSet()
        .toList();
    setState(() {
      _total = ids.length;
      _finished = 0;
      _failed = 0;
    });
    if (ids.isEmpty) return;

    var next = 0;
    Future<void> worker() async {
      while (
          mounted && identical(client, _service.client) && next < ids.length) {
        final id = ids[next++];
        var failed = false;
        try {
          if (refresh || !cache.containsKey(id)) {
            final (_, chapters) = await client.getMangaDetail(
              id,
              refreshFromSource: false,
            );
            cache[id] = _ChapterTiming.fromChapters(chapters);
          }
        } catch (_) {
          failed = true;
        }
        if (mounted) {
          setState(() {
            _finished++;
            if (failed) _failed++;
          });
        }
      }
    }

    final previousBatch = _activeBatch;
    final batch = previousBatch.then((_) async {
      await Future.wait(
          List.generate(math.min(4, ids.length), (_) => worker()));
    });
    _activeBatch = batch;
    await batch;
    if (mounted && !identical(client, _service.client)) {
      setState(() => _finished = _total);
      await _load();
    }
  }

  void _moveMonth(int offset) {
    setState(() {
      _month = DateUtils.addMonthsToMonthDate(_month, offset);
      _selectedDay = null;
    });
  }

  Future<void> _showActions() async {
    final action = await showModalBottomSheet<_CalendarAction>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (context) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(
                _dueOnly ? Icons.check_box : Icons.check_box_outline_blank,
              ),
              title: const Text('仅看今日及已超期待更新'),
              onTap: () => Navigator.pop(context, _CalendarAction.toggleDue),
            ),
            ListTile(
              leading: const Icon(Icons.sync),
              title: const Text('触发书架更新'),
              enabled: !_requestingUpdate,
              onTap: () =>
                  Navigator.pop(context, _CalendarAction.updateLibrary),
            ),
            ListTile(
              leading: const Icon(Icons.refresh),
              title: const Text('刷新估算数据'),
              enabled: !_loading,
              onTap: () => Navigator.pop(context, _CalendarAction.refresh),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _CalendarAction.toggleDue:
        setState(() {
          _dueOnly = !_dueOnly;
          _selectedDay = null;
          if (_dueOnly) {
            final now = DateTime.now();
            _month = DateTime(now.year, now.month);
          }
        });
      case _CalendarAction.updateLibrary:
        await _triggerLibraryUpdate();
      case _CalendarAction.refresh:
        await _load(refresh: true);
    }
  }

  Future<void> _triggerLibraryUpdate() async {
    if (_requestingUpdate) return;
    setState(() => _requestingUpdate = true);
    var message = '已触发书架更新';
    try {
      await _service.triggerLibraryUpdate();
    } catch (_) {
      message = '触发书架更新失败';
    } finally {
      if (mounted) {
        setState(() => _requestingUpdate = false);
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(message)),
        );
      }
    }
  }

  void _showHelp() {
    showBlurredDialog<void>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('如何估算更新日期？'),
          content: const Text(
            '日历取历史章节上传间隔（至少一天）的中位数，加到最近一章的上传日期，'
            '得到预计更新日期。「已超期」表示已过预计日期且尚未检测到新章节，并不代表图源延更。'
            '章节记录不足时暂不显示估算，实际更新时间以图源为准。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('知道了'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final client = _service.client;
    final cache = _cache[client];
    final now = DateTime.now();
    final currentMonth = DateUtils.isSameMonth(now, _month);
    final entriesByDay = <DateTime, List<_CalendarEntry>>{};
    for (final manga in _service.libraryMangas) {
      if (_service.isMangaHiddenLocked(manga.id, manga)) continue;
      final estimate = cache?[manga.id]?.estimate(now);
      final nextDate = estimate?.nextDate;
      final intervalDays = estimate?.intervalDays;
      if (nextDate == null || intervalDays == null) continue;

      final day = DateUtils.dateOnly(nextDate);
      final days = _daysUntil(day, now);
      if (_dueOnly && days > 0) continue;
      if (!DateUtils.isSameMonth(day, _month) && !(currentMonth && days < 0)) {
        continue;
      }
      (entriesByDay[day] ??= [])
          .add((manga: manga, intervalDays: intervalDays));
    }

    final groups = <int, List<_CalendarEntry>>{};
    final days = entriesByDay.keys.toList()..sort();
    for (final day in days) {
      if (_selectedDay != null && day != _selectedDay) continue;
      final daysUntil = _daysUntil(day, now);
      final groupDay = daysUntil < 0 ? -1 : daysUntil;
      (groups[groupDay] ??= []).addAll(entriesByDay[day]!);
    }
    final rows = <Object>[
      for (final MapEntry(key: daysUntil, value: entries)
          in groups.entries) ...[
        (
          label: switch (daysUntil) {
            < 0 => '已超期 · 已过预计更新日',
            0 => '今天',
            _ => '$daysUntil 天后',
          },
          count: entries.length,
        ),
        ...entries,
      ],
    ];

    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: const Text('即将推出'),
        actions: [
          IconButton(
            tooltip: '待更新筛选 / 触发更新',
            isSelected: _dueOnly,
            style: _dueOnly
                ? IconButton.styleFrom(
                    backgroundColor: colors.secondaryContainer,
                    foregroundColor: colors.onSecondaryContainer,
                  )
                : null,
            icon: const Icon(Icons.new_releases_outlined),
            onPressed: _showActions,
          ),
          IconButton(
            tooltip: '帮助说明',
            icon: const Icon(Icons.help_outline),
            onPressed: _showHelp,
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final inset = math.max(12.0, (constraints.maxWidth - 624) / 2);
            return CustomScrollView(
              scrollCacheExtent: const ScrollCacheExtent.pixels(600),
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: inset),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildMonth(now, entriesByDay),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Wrap(
                            spacing: 8,
                            children: [
                              ChoiceChip(
                                label: const Text('全部'),
                                selected: _selectedDay == null,
                                onSelected: (_) =>
                                    setState(() => _selectedDay = null),
                              ),
                              if (_selectedDay case final day?)
                                InputChip(
                                  label: Text('${day.month}月${day.day}日'),
                                  selected: true,
                                  onDeleted: () =>
                                      setState(() => _selectedDay = null),
                                ),
                            ],
                          ),
                        ),
                        if (_loading)
                          LinearProgressIndicator(
                            value: _finished / _total,
                            semanticsLabel: '正在读取章节',
                            semanticsValue: '$_finished / $_total',
                          ),
                        if (_failed > 0)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                            child: Text(
                              '$_failed 部漫画的章节读取失败',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (rows.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Text(
                        _loading
                            ? '正在生成更新日历…'
                            : _selectedDay != null
                                ? '这一天暂无预计更新'
                                : _dueOnly
                                    ? '暂无待更新作品'
                                    : '本月暂无预计更新',
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(inset, 0, inset, 20),
                    sliver: SliverList.builder(
                      itemCount: rows.length,
                      itemBuilder: (context, index) => switch (rows[index]) {
                        final _CalendarGroup group => _groupHeader(group),
                        final _CalendarEntry entry => _tile(client, entry),
                        _ => throw StateError('Unexpected calendar row'),
                      },
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildMonth(
    DateTime now,
    Map<DateTime, List<_CalendarEntry>> entriesByDay,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isAmoled = colors.surface == Colors.black;
    final firstColumn = _month.weekday - DateTime.monday;
    final dayCount = DateUtils.getDaysInMonth(_month.year, _month.month);
    final weekCount = (firstColumn + dayCount + 6) ~/ 7;
    return Card(
      margin: const EdgeInsets.only(top: 8, bottom: 10),
      elevation: 0,
      color: isAmoled ? const Color(0xFF0B0B0E) : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: colors.outlineVariant.withValues(alpha: isAmoled ? .62 : .45),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
        child: Column(
          children: [
            Row(
              children: [
                IconButton.filledTonal(
                  tooltip: '上个月',
                  visualDensity: VisualDensity.compact,
                  style: IconButton.styleFrom(
                    backgroundColor: colors.surfaceContainerHighest
                        .withValues(alpha: isAmoled ? .75 : .65),
                  ),
                  icon: const Icon(Icons.chevron_left, size: 20),
                  onPressed: () => _moveMonth(-1),
                ),
                Expanded(
                  child: Text(
                    '${_month.year}年${_month.month}月',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                IconButton.filledTonal(
                  tooltip: '下个月',
                  visualDensity: VisualDensity.compact,
                  style: IconButton.styleFrom(
                    backgroundColor: colors.surfaceContainerHighest
                        .withValues(alpha: isAmoled ? .75 : .65),
                  ),
                  icon: const Icon(Icons.chevron_right, size: 20),
                  onPressed: () => _moveMonth(1),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Table(
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              children: [
                TableRow(
                  children: [
                    for (final weekday in const [
                      '一',
                      '二',
                      '三',
                      '四',
                      '五',
                      '六',
                      '日'
                    ])
                      Padding(
                        padding: const EdgeInsets.only(top: 2, bottom: 6),
                        child: Text(
                          weekday,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
                for (var week = 0; week < weekCount; week++)
                  TableRow(
                    children: [
                      for (var column = 0; column < 7; column++)
                        _buildDayCell(
                          week * 7 + column - firstColumn + 1,
                          dayCount,
                          now,
                          entriesByDay,
                        ),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDayCell(
    int number,
    int dayCount,
    DateTime now,
    Map<DateTime, List<_CalendarEntry>> entriesByDay,
  ) {
    if (number < 1 || number > dayCount) return const SizedBox(height: 46);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final day = DateTime(_month.year, _month.month, number);
    final count = entriesByDay[day]?.length ?? 0;
    final selected = day == _selectedDay;
    final today = DateUtils.isSameDay(day, now);
    return Semantics(
      label: '${day.month}月${day.day}日${today ? '，今天' : ''}，$count 部预计更新',
      selected: selected,
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () => setState(() => _selectedDay = selected ? null : day),
        child: ExcludeSemantics(
          child: SizedBox(
            height: 46,
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected
                        ? colors.primary
                        : today
                            ? colors.primaryContainer.withValues(alpha: .55)
                            : null,
                    border: today && !selected
                        ? Border.all(color: colors.primary, width: 1.6)
                        : null,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '$number',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: selected
                          ? colors.onPrimary
                          : today
                              ? colors.onPrimaryContainer
                              : null,
                      fontWeight: today || selected || count > 0
                          ? FontWeight.w700
                          : FontWeight.w500,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (count > 0)
                  Align(
                    alignment: Alignment.topCenter,
                    child: Transform.translate(
                      offset: const Offset(13, 2),
                      child: _countPill(count, compact: true),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _countPill(int count, {bool compact = false}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      constraints: BoxConstraints(minWidth: compact ? 13 : 24),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 3 : 6,
        vertical: compact ? 1 : 4,
      ),
      decoration: ShapeDecoration(
        color: colors.primary,
        shape: const StadiumBorder(),
      ),
      child: Text(
        '$count',
        textAlign: TextAlign.center,
        textScaler: compact
            ? MediaQuery.textScalerOf(context).clamp(
                maxScaleFactor: 1.25,
              )
            : null,
        style: theme.textTheme.labelSmall?.copyWith(
          color: colors.onPrimary,
          fontSize: compact ? 10 : null,
          height: 1.15,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _groupHeader(_CalendarGroup group) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
        child: Row(
          children: [
            Container(
              width: 3,
              height: 15,
              decoration: BoxDecoration(
                color: colors.primary,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              group.label,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 8),
            _countPill(group.count),
          ],
        ),
      ),
    );
  }

  void _showSnack(String message) {
    if (!mounted || Scaffold.maybeOf(context) == null) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _refreshMangaChapters(
    SuwayomiClient client,
    SuwayomiManga manga,
  ) async {
    if (_service.isMangaHiddenLocked(manga.id, manga)) return;
    try {
      final (_, chapters) = await client.getMangaDetail(
        manga.id,
        refreshFromSource: true,
      );
      if (!mounted || !identical(client, _service.client)) return;
      final cache = _cache[client] ??= {};
      cache[manga.id] = _ChapterTiming.fromChapters(chapters);
      setState(() {});
      _showSnack('已刷新「${manga.title}」章节');
    } catch (e) {
      if (!mounted || !identical(client, _service.client)) return;
      _showSnack('刷新章节失败：$e');
    }
  }

  Future<void> _showTileContextMenu(
    SuwayomiClient client,
    SuwayomiManga manga,
    Offset globalPosition,
  ) async {
    if (_service.isMangaHiddenLocked(manga.id, manga)) return;
    final action = await showSuwayomiContextMenu<_CalendarTileMenuAction>(
      context: context,
      globalPosition: globalPosition,
      items: const [
        SuwayomiMenuItem(
          value: _CalendarTileMenuAction.open,
          label: '打开漫画详情',
          icon: Icons.open_in_new_rounded,
        ),
        SuwayomiMenuItem(
          value: _CalendarTileMenuAction.refreshChapters,
          label: '刷新此作品章节',
          icon: Icons.refresh_rounded,
        ),
        SuwayomiMenuItem(
          value: _CalendarTileMenuAction.copyTitle,
          label: '复制标题',
          icon: Icons.copy_rounded,
          dividerBefore: true,
        ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _CalendarTileMenuAction.open:
        if (_service.isMangaHiddenLocked(manga.id, manga)) return;
        widget.onOpenManga(manga);
      case _CalendarTileMenuAction.refreshChapters:
        await _refreshMangaChapters(client, manga);
      case _CalendarTileMenuAction.copyTitle:
        await copyMangaTitle(context, manga.title);
    }
  }

  Widget _tile(SuwayomiClient client, _CalendarEntry entry) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isAmoled = colors.surface == Colors.black;
    final manga = entry.manga;
    final url = client.resolveUrl(manga.thumbnailUrl);
    final uri = Uri.tryParse(url);
    final server = Uri.tryParse(client.baseUrl);
    final placeholder = ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.menu_book_outlined,
          size: 19,
          color: colors.onSurfaceVariant,
        ),
      ),
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: isAmoled ? const Color(0xFF0B0B0E) : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: colors.outlineVariant.withValues(alpha: isAmoled ? .60 : .40),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: GestureDetector(
        onSecondaryTapUp: (details) => _showTileContextMenu(
          client,
          manga,
          details.globalPosition,
        ),
        child: ListTile(
        minTileHeight: 78,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        leading: Container(
          width: 46,
          height: 62,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: colors.outlineVariant.withValues(alpha: .35),
              width: .8,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: uri != null &&
                  uri.host.isNotEmpty &&
                  (uri.scheme == 'http' || uri.scheme == 'https')
              ? Image.network(
                  url,
                  key: ValueKey(url),
                  cacheWidth: (46 * MediaQuery.devicePixelRatioOf(context)).round().clamp(120, 720),
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.medium,
                  headers: server?.scheme == uri.scheme &&
                          server?.host == uri.host &&
                          server?.port == uri.port
                      ? client.authHeaders()
                      : null,
                  fit: BoxFit.cover,
                  frameBuilder: (_, child, frame, wasSynchronouslyLoaded) =>
                      wasSynchronouslyLoaded || frame != null
                          ? child
                          : placeholder,
                  errorBuilder: (_, error, stackTrace) => placeholder,
                )
              : placeholder,
        ),
        title: Text(
          manga.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Text(
            [
              '约每 ${entry.intervalDays} 天',
              if (manga.sourceName.isNotEmpty) manga.sourceName,
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
        trailing: Icon(
          Icons.chevron_right,
          size: 20,
          color: colors.onSurfaceVariant,
        ),
        onTap: () => widget.onOpenManga(manga),
      ),
      ),
    );
  }
}
