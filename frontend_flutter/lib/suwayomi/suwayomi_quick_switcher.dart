import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'suwayomi_context_menu.dart';
import 'suwayomi_models.dart';
import 'suwayomi_service.dart';

Map<String, String> _sameOriginHeaders(SuwayomiService service, String url) =>
    service.client.authHeadersForUrl(url);

Future<void> showSuwayomiQuickSwitcher({
  required BuildContext context,
  required void Function(SuwayomiManga manga) onOpenManga,
  required void Function(SuwayomiSource source) onOpenSource,
  required void Function(String actionId) onAction,
}) async {
  final execute = await showGeneralDialog<VoidCallback>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 190),
    pageBuilder: (context, _, __) {
      final isDark = Theme.of(context).brightness == Brightness.dark;
      return Stack(
        fit: StackFit.expand,
        children: [
          IgnorePointer(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
              child: ColoredBox(
                color: Colors.black.withValues(alpha: isDark ? 0.56 : 0.24),
              ),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                24,
                16,
                16 + MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: Align(
                alignment: const Alignment(0, -0.22),
                child: _QuickSwitcher(
                  onOpenManga: onOpenManga,
                  onOpenSource: onOpenSource,
                  onAction: onAction,
                ),
              ),
            ),
          ),
        ],
      );
    },
    transitionBuilder: (context, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.965, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
  if (context.mounted) execute?.call();
}

const _commands = [
  ('open_global_search', '打开聚合搜索', Icons.travel_explore, 'search'),
  ('update_library', '更新全部书架', Icons.sync, 'refresh update library'),
  ('random_manga', '随机打开一本漫画', Icons.shuffle, 'random manga'),
  ('open_calendar', '打开更新日历', Icons.calendar_month_outlined, 'calendar'),
  ('open_stats', '打开阅读统计', Icons.insights, 'stats reading'),
  ('open_downloads', '打开下载队列', Icons.download_outlined, 'download queue'),
  (
    'open_downloaded_mangas',
    '打开已下载漫画',
    Icons.offline_pin_outlined,
    'downloaded manga'
  ),
  (
    'open_update_errors',
    '打开库更新错误',
    Icons.error_outline,
    'library update errors'
  ),
  ('toggle_incognito', '切换无痕模式', Icons.visibility_off_outlined, 'incognito'),
  (
    'toggle_downloaded_only',
    '切换仅限已下载',
    Icons.filter_alt_outlined,
    'downloaded only'
  ),
  ('toggle_nsfw', '切换显示/隐藏 18+', Icons.shield_outlined, 'nsfw adult'),
  ('open_settings', '打开设置', Icons.settings_outlined, 'settings'),
];

enum _QuickMangaMenuAction { open, copyTitle }

class _QuickResult {
  const _QuickResult({
    required this.title,
    required this.icon,
    required this.execute,
    this.manga,
    this.keywords = '',
    this.subtitle,
    this.imageUrl,
    this.badge,
    this.isCover = false,
  });

  final String title;
  final IconData icon;
  final VoidCallback execute;
  final SuwayomiManga? manga;
  final String keywords;
  final String? subtitle;
  final String? imageUrl;
  final String? badge;
  final bool isCover;

  int? score(List<String> terms) {
    final name = title.toLowerCase();
    final extra = '${subtitle ?? ''} $keywords'.toLowerCase();
    var score = 0;
    for (final term in terms) {
      if (name == term) {
        score += 100;
      } else if (name.startsWith(term)) {
        score += 80;
      } else if (name.contains(term)) {
        score += 60;
      } else if (extra.contains(term)) {
        score += 40;
      } else {
        var end = -1;
        var start = -1;
        for (final char in term.runes) {
          end = name.indexOf(String.fromCharCode(char), end + 1);
          if (end < 0) return null;
          if (start < 0) start = end;
        }
        score += (30 - (end - start)).clamp(1, 30);
      }
    }
    return score;
  }
}

class _QuickSwitcher extends StatefulWidget {
  const _QuickSwitcher({
    required this.onOpenManga,
    required this.onOpenSource,
    required this.onAction,
  });

  final void Function(SuwayomiManga) onOpenManga;
  final void Function(SuwayomiSource) onOpenSource;
  final void Function(String) onAction;

  @override
  State<_QuickSwitcher> createState() => _QuickSwitcherState();
}

class _QuickSwitcherState extends State<_QuickSwitcher> {
  final _service = SuwayomiService.instance;
  final _search = TextEditingController();
  final _scroll = ScrollController();
  List<(String, List<_QuickResult>)> _groups = [];
  List<_QuickResult> _results = [];
  List<GlobalKey> _rowKeys = [];
  int _selected = 0;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _filter();
    _service.addListener(_refreshResults);
  }

  @override
  void dispose() {
    _service.removeListener(_refreshResults);
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _refreshResults() {
    if (_closing) return;
    setState(_filter);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _filter() {
    final query = _search.text.trim().toLowerCase();
    final terms = query.isEmpty ? <String>[] : query.split(RegExp(r'\s+'));
    final sourceNames = {
      for (final source in _service.sources)
        source.id:
            source.displayName.isEmpty ? source.name : source.displayName,
    };
    _groups = [
      (
        '快捷操作',
        _rank([
          for (final (id, label, icon, aliases) in _commands)
            _QuickResult(
              title: label,
              icon: icon,
              keywords: '$id $aliases',
              execute: () => widget.onAction(id),
            ),
        ], terms, _commands.length),
      ),
      (
        '书架作品',
        _rank([
          for (final manga in _service.libraryMangas
              .where((m) => !_service.isMangaHiddenLocked(m.id, m)))
            _QuickResult(
              title: manga.title,
              subtitle: manga.sourceName.trim().isNotEmpty
                  ? manga.sourceName
                  : sourceNames[manga.sourceId] ?? '未知图源',
              icon: Icons.auto_stories_outlined,
              imageUrl: manga.thumbnailUrl,
              badge: manga.unreadCount > 0 ? '${manga.unreadCount} 未读' : null,
              isCover: true,
              manga: manga,
              execute: () => widget.onOpenManga(manga),
            ),
        ], terms, 8),
      ),
      (
        '已安装图源',
        _rank([
          for (final source in _service.sources.where(_service.isSourceVisible))
            _QuickResult(
              title: sourceNames[source.id]!,
              icon: Icons.public,
              imageUrl: source.iconUrl,
              keywords: '${source.name} ${source.lang}',
              badge: source.lang.trim().isEmpty
                  ? 'ALL'
                  : source.lang.toUpperCase(),
              execute: () => widget.onOpenSource(source),
            ),
        ], terms, 8),
      ),
    ];
    _results = [for (final (_, results) in _groups) ...results];
    _rowKeys = List.generate(_results.length, (_) => GlobalKey());
    _selected = 0;
  }

  List<_QuickResult> _rank(
    List<_QuickResult> results,
    List<String> terms,
    int limit,
  ) {
    if (terms.isEmpty) return results.take(limit).toList();
    final matches = <(int, int)>[];
    for (var i = 0; i < results.length; i++) {
      final score = results[i].score(terms);
      if (score != null) matches.add((i, score));
    }
    matches.sort((a, b) {
      final byScore = b.$2.compareTo(a.$2);
      return byScore == 0 ? a.$1.compareTo(b.$1) : byScore;
    });
    return matches.take(limit).map((match) => results[match.$1]).toList();
  }

  void _close([VoidCallback? execute]) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop(execute);
  }

  Future<void> _showMangaContextMenu(
    BuildContext rowContext,
    _QuickResult result,
    Offset globalPosition,
  ) async {
    final manga = result.manga;
    if (manga == null || _closing) return;
    if (_service.isMangaHiddenLocked(manga.id, manga)) return;
    final action = await showSuwayomiContextMenu<_QuickMangaMenuAction>(
      context: rowContext,
      globalPosition: globalPosition,
      items: const [
        SuwayomiMenuItem(
          value: _QuickMangaMenuAction.open,
          label: '打开详情',
          icon: Icons.open_in_new_rounded,
        ),
        SuwayomiMenuItem(
          value: _QuickMangaMenuAction.copyTitle,
          label: '复制标题',
          icon: Icons.copy_rounded,
          dividerBefore: true,
        ),
      ],
    );
    if (!mounted || _closing || action == null) return;
    switch (action) {
      case _QuickMangaMenuAction.open:
        if (_service.isMangaHiddenLocked(manga.id, manga)) return;
        _close(result.execute);
      case _QuickMangaMenuAction.copyTitle:
        await copyMangaTitle(context, manga.title);
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (_search.value.isComposingRangeValid &&
        !_search.value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.escape) {
      _close();
      return KeyEventResult.handled;
    }
    if (_results.isEmpty) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _close(_results[_selected].execute);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      final delta = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
      final next = _selected + delta;
      final wrapped = next < 0 || next >= _results.length;
      setState(() => _selected = next % _results.length);
      final row = _rowKeys[_selected].currentContext;
      if (row != null) {
        Scrollable.ensureVisible(
          row,
          alignment: delta > 0 ? 0 : 1,
          alignmentPolicy: wrapped
              ? ScrollPositionAlignmentPolicy.explicit
              : delta > 0
                  ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
                  : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        );
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _keyCap(String label, ColorScheme colors, bool isDark) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.08)
            : colors.surfaceContainerHighest.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.14)
              : colors.outlineVariant.withValues(alpha: 0.8),
          width: 0.8,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 2),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            height: 1.15,
            color: colors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isAmoled = isDark && theme.scaffoldBackgroundColor == Colors.black;
    final panelBg = isDark
        ? (isAmoled
            ? const Color(0xF00B0B0F)
            : colors.surfaceContainerLow.withValues(alpha: 0.94))
        : colors.surface.withValues(alpha: 0.96);
    final dividerColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : colors.outlineVariant.withValues(alpha: 0.5);
    var index = 0;

    return Focus(
      onKeyEvent: _onKey,
      canRequestFocus: false,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 540),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.62 : 0.18),
                blurRadius: 36,
                offset: const Offset(0, 16),
              ),
              BoxShadow(
                color: colors.primary.withValues(alpha: isDark ? 0.16 : 0.07),
                blurRadius: 24,
                spreadRadius: -4,
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: panelBg,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: colors.primary.withValues(alpha: isDark ? 0.28 : 0.20),
                    width: 1,
                  ),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: SizedBox(
                    width: double.infinity,
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 2, 10, 2),
                          child: Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _search,
                                  autofocus: true,
                                  style: theme.textTheme.bodyLarge?.copyWith(
                                    fontSize: 15.5,
                                    letterSpacing: -0.1,
                                  ),
                                  textInputAction: TextInputAction.search,
                                  onChanged: (_) => _refreshResults(),
                                  onSubmitted: (_) {
                                    if (_results.isNotEmpty) {
                                      _close(_results[_selected].execute);
                                    }
                                  },
                                  decoration: InputDecoration(
                                    hintText: '搜索操作、漫画或图源…',
                                    hintStyle: TextStyle(
                                      color: colors.onSurfaceVariant
                                          .withValues(alpha: 0.72),
                                      fontSize: 15,
                                    ),
                                    prefixIcon: Icon(
                                      Icons.search_rounded,
                                      size: 21,
                                      color: colors.primary,
                                    ),
                                    suffixIcon: _search.text.isNotEmpty
                                        ? IconButton(
                                            tooltip: '清空',
                                            visualDensity:
                                                VisualDensity.compact,
                                            onPressed: () {
                                              _search.clear();
                                              _refreshResults();
                                            },
                                            icon: Icon(
                                              Icons.cancel_rounded,
                                              size: 17,
                                              color: colors.onSurfaceVariant,
                                            ),
                                          )
                                        : null,
                                    border: InputBorder.none,
                                    enabledBorder: InputBorder.none,
                                    focusedBorder: InputBorder.none,
                                    filled: false,
                                    contentPadding: const EdgeInsets.symmetric(
                                        vertical: 16),
                                  ),
                                ),
                              ),
                              InkWell(
                                borderRadius: BorderRadius.circular(6),
                                onTap: _close,
                                child: _keyCap('Esc', colors, isDark),
                              ),
                            ],
                          ),
                        ),
                        Divider(height: 1, thickness: 1, color: dividerColor),
                        Expanded(
                          child: _results.isEmpty
                              ? Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.search_off_rounded,
                                        size: 36,
                                        color: colors.outline
                                            .withValues(alpha: 0.7),
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        '没有匹配的结果',
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                          color: colors.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : Scrollbar(
                                  controller: _scroll,
                                  child: SingleChildScrollView(
                                    controller: _scroll,
                                    padding:
                                        const EdgeInsets.fromLTRB(10, 6, 10, 10),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        for (final (label, results) in _groups)
                                          if (results.isNotEmpty) ...[
                                            Padding(
                                              padding:
                                                  const EdgeInsets.fromLTRB(
                                                      10, 10, 10, 5),
                                              child: Row(
                                                children: [
                                                  Text(
                                                    label,
                                                    style: theme
                                                        .textTheme.labelSmall
                                                        ?.copyWith(
                                                      fontSize: 11,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      letterSpacing: 0.4,
                                                      color: colors
                                                          .onSurfaceVariant
                                                          .withValues(
                                                              alpha: 0.8),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 6),
                                                  Text(
                                                    '${results.length}',
                                                    style: TextStyle(
                                                      fontSize: 10.5,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      color: colors.outline
                                                          .withValues(
                                                              alpha: 0.75),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            for (final result in results)
                                              RepaintBoundary(
                                                child: _QuickRow(
                                                  rowKey: _rowKeys[index],
                                                  result: result,
                                                  selected: _selected == index++,
                                                  service: _service,
                                                  onTap: () =>
                                                      _close(result.execute),
                                                  onSecondaryTapUp:
                                                      result.manga == null
                                                          ? null
                                                          : (rowCtx, pos) =>
                                                              _showMangaContextMenu(
                                                                rowCtx,
                                                                result,
                                                                pos,
                                                              ),
                                                ),
                                              ),
                                          ],
                                      ],
                                    ),
                                  ),
                                ),
                        ),
                        Divider(height: 1, thickness: 1, color: dividerColor),
                        Container(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.025)
                              : colors.surfaceContainerLow
                                  .withValues(alpha: 0.65),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 9),
                          child: Row(
                            children: [
                              Text(
                                '${_results.length} 项结果',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colors.onSurfaceVariant
                                      .withValues(alpha: 0.7),
                                ),
                              ),
                              const Spacer(),
                              _keyCap('↑↓', colors, isDark),
                              const SizedBox(width: 5),
                              Text(
                                '选择',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(width: 12),
                              _keyCap('↵', colors, isDark),
                              const SizedBox(width: 5),
                              Text(
                                '打开',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(width: 12),
                              _keyCap('Esc', colors, isDark),
                              const SizedBox(width: 5),
                              Text(
                                '关闭',
                                style: theme.textTheme.labelSmall?.copyWith(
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
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickRow extends StatefulWidget {
  const _QuickRow({
    required this.rowKey,
    required this.result,
    required this.selected,
    required this.service,
    required this.onTap,
    this.onSecondaryTapUp,
  });

  final GlobalKey rowKey;
  final _QuickResult result;
  final bool selected;
  final SuwayomiService service;
  final VoidCallback onTap;
  final void Function(BuildContext context, Offset globalPosition)?
      onSecondaryTapUp;

  @override
  State<_QuickRow> createState() => _QuickRowState();
}

class _QuickRowState extends State<_QuickRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final result = widget.result;
    final selected = widget.selected;
    final url = result.imageUrl;
    final badge = result.badge;
    final isUnreadBadge = result.isCover && badge != null;

    final bgColor = selected
        ? colors.primary.withValues(alpha: isDark ? 0.16 : 0.10)
        : (_hovered
            ? (isDark
                ? Colors.white.withValues(alpha: 0.055)
                : colors.surfaceContainerHighest.withValues(alpha: 0.55))
            : Colors.transparent);

    final fallback = Icon(
      result.icon,
      size: 18,
      color: selected ? colors.primary : colors.onSurfaceVariant,
    );

    return Semantics(
      key: widget.rowKey,
      selected: selected,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 1.5),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            curve: Curves.easeOut,
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected
                    ? colors.primary.withValues(alpha: isDark ? 0.34 : 0.28)
                    : Colors.transparent,
                width: 1,
              ),
            ),
            child: Material(
              type: MaterialType.transparency,
              borderRadius: BorderRadius.circular(10),
              clipBehavior: Clip.antiAlias,
              child: GestureDetector(
                onSecondaryTapUp: widget.onSecondaryTapUp == null
                    ? null
                    : (details) => widget.onSecondaryTapUp!(
                          context,
                          details.globalPosition,
                        ),
                child: InkWell(
                canRequestFocus: false,
                onTap: widget.onTap,
                hoverColor: Colors.transparent,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: Row(
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 110),
                        width: 2.5,
                        height: result.isCover ? 26 : 18,
                        margin: const EdgeInsets.only(right: 8),
                        decoration: BoxDecoration(
                          color: selected ? colors.primary : Colors.transparent,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      Container(
                        width: 32,
                        height: result.isCover ? 44 : 32,
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          color: result.isCover
                              ? colors.surfaceContainerHighest
                              : colors.primary.withValues(
                                  alpha: selected
                                      ? (isDark ? 0.22 : 0.14)
                                      : (isDark ? 0.10 : 0.08),
                                ),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isDark
                                ? Colors.white.withValues(alpha: 0.09)
                                : colors.outlineVariant.withValues(alpha: 0.5),
                            width: 0.6,
                          ),
                        ),
                        child: url == null || url.isEmpty
                            ? fallback
                            : Image.network(
                                url,
                                key: ValueKey(url),
                                cacheWidth: (32 * MediaQuery.devicePixelRatioOf(context))
                                    .round().clamp(120, 720),
                                gaplessPlayback: true,
                                filterQuality: FilterQuality.medium,
                                headers: _sameOriginHeaders(widget.service, url),
                                fit: result.isCover
                                    ? BoxFit.cover
                                    : BoxFit.contain,
                                errorBuilder: (_, __, ___) => fallback,
                              ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              result.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: selected
                                    ? colors.onSurface
                                    : colors.onSurface.withValues(alpha: 0.92),
                              ),
                            ),
                            if (result.subtitle case final subtitle?)
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: selected
                                      ? colors.onSurfaceVariant
                                      : colors.onSurfaceVariant
                                          .withValues(alpha: 0.8),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (badge != null) ...[
                        const SizedBox(width: 8),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: isUnreadBadge
                                ? colors.primary
                                    .withValues(alpha: isDark ? 0.22 : 0.12)
                                : (isDark
                                    ? Colors.white.withValues(alpha: 0.08)
                                    : colors.surfaceContainerHighest),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: isUnreadBadge
                                  ? colors.primary.withValues(alpha: 0.28)
                                  : Colors.transparent,
                              width: 0.6,
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2.5),
                            child: Text(
                              badge,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: isUnreadBadge
                                    ? colors.primary
                                    : colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (selected) ...[
                        const SizedBox(width: 8),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: isDark
                                ? Colors.white.withValues(alpha: 0.10)
                                : colors.surface,
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(
                              color: colors.primary.withValues(alpha: 0.32),
                              width: 0.8,
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 2),
                            child: Text(
                              '↵',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                height: 1.1,
                                color: colors.primary,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
