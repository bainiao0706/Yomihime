import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

import 'suwayomi_models.dart';
import 'suwayomi_service.dart';

/// Filter/sort/display/group state for the Yomihime library 4-tab popup.
class LibraryViewConfig {
  LibraryViewConfig({
    this.downloaded = false,
    this.unread = false,
    this.started = false,
    this.bookmarked = false,
    this.completed = false,
    this.customUpdateFreq = false,
    this.nsfw = false,
    this.tracked = false,
    Set<int>? includedCategories,
    Set<int>? excludedCategories,
    this.sortBy = 'title',
    this.sortDesc = false,
    this.viewMode = 'comfortable',
    this.gridColumns = 0,
    this.showUnreadBadge = true,
    this.showDownloadBadge = true,
    this.showLocalBadge = false,
    this.showLangBadge = false,
    this.showSourceIcon = false,
    this.showContinueButton = false,
    this.showCategoryTags = false,
    this.showHiddenCategories = false,
    this.showItemCount = false,
    this.groupBy = 'none',
  })  : includedCategories = includedCategories ?? <int>{},
        excludedCategories = excludedCategories ?? <int>{};

  bool downloaded;
  bool unread;
  bool started;
  bool bookmarked;
  bool completed;
  bool customUpdateFreq;
  bool nsfw;
  bool tracked;
  Set<int> includedCategories;
  Set<int> excludedCategories;

  // title | chapters | lastRead | lastChecked | unread | lastUpdated |
  // latestFetched | dateAdded | trackerScore | random
  String sortBy;
  bool sortDesc;

  String viewMode; // compact | comfortable | list | cover | panorama
  int gridColumns; // 0 = auto, 1..10 = explicit items per row
  bool showUnreadBadge;
  bool showDownloadBadge;
  bool showLocalBadge;
  bool showLangBadge;
  bool showSourceIcon;
  bool showContinueButton;
  bool showCategoryTags;
  bool showHiddenCategories;
  bool showItemCount;

  String groupBy; // category | source | status | tracked | none

  int get activeFilterCount {
    var count = 0;
    if (downloaded) count++;
    if (unread) count++;
    if (started) count++;
    if (bookmarked) count++;
    if (completed) count++;
    if (customUpdateFreq) count++;
    if (nsfw) count++;
    if (tracked) count++;
    count += includedCategories.length;
    count += excludedCategories.length;
    return count;
  }

  void clearFilters() {
    downloaded = false;
    unread = false;
    started = false;
    bookmarked = false;
    completed = false;
    customUpdateFreq = false;
    nsfw = false;
    tracked = false;
    includedCategories.clear();
    excludedCategories.clear();
  }
}

/// Shows a Komikku-style 4-column dropdown panel anchored beneath the filter button:
/// 筛选 | 排序 | 显示 | 分组, with an inline secondary menu for editing categories.
Future<void> showLibraryFilterPopover({
  required BuildContext context,
  required GlobalKey anchorKey,
  required LibraryViewConfig config,
  required VoidCallback onChanged,
  required void Function(String message) onNotice,
}) async {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  final box = anchorKey.currentContext?.findRenderObject() as RenderBox?;
  Offset? anchorPos;
  Size? anchorSize;
  if (overlay != null && box != null) {
    anchorPos = box.localToGlobal(Offset.zero, ancestor: overlay);
    anchorSize = box.size;
  }

  await showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭筛选面板',
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 170),
    pageBuilder: (dialogCtx, _, __) {
      final theme = Theme.of(dialogCtx);
      final cs = theme.colorScheme;
      final isDark = theme.brightness == Brightness.dark;
      final isAmoled = isDark && theme.scaffoldBackgroundColor == Colors.black;
      final size = MediaQuery.sizeOf(dialogCtx);
      final panelW = math.max(0.0, math.min(420.0, size.width - 24.0));
      final maxH = math.max(0.0, math.min(540.0, size.height - 96.0));
      final maxLeft = math.max(0.0, size.width - panelW - 8.0);
      final minLeft = math.min(8.0, maxLeft);
      final desiredLeft = anchorPos != null && anchorSize != null
          ? (anchorPos.dx + anchorSize.width - panelW)
          : (size.width - panelW - 16.0);
      final left = desiredLeft.clamp(minLeft, maxLeft);
      final maxTop = math.max(0.0, size.height - maxH - 8.0);
      final minTop = math.min(8.0, maxTop);
      final desiredTop = anchorPos != null && anchorSize != null
          ? (anchorPos.dy + anchorSize.height + 6.0)
          : 64.0;
      final top = desiredTop.clamp(minTop, maxTop);
      final glassBg = isDark
          ? (isAmoled
              ? const Color(0xEC0C0C10)
              : cs.surfaceContainerHigh.withValues(alpha: 0.90))
          : cs.surface.withValues(alpha: 0.94);
      final borderColor = isDark
          ? Colors.white.withValues(alpha: isAmoled ? 0.14 : 0.10)
          : cs.outlineVariant.withValues(alpha: 0.65);

      return Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.of(dialogCtx).pop(),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: isDark ? 0.36 : 0.14),
                ),
              ),
            ),
          ),
          Positioned(
            top: top,
            left: left,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.55 : 0.14),
                    blurRadius: 28,
                    offset: const Offset(0, 12),
                  ),
                  BoxShadow(
                    color: cs.primary.withValues(alpha: isDark ? 0.08 : 0.04),
                    blurRadius: 16,
                    spreadRadius: -2,
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: glassBg,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: borderColor, width: 1),
                    ),
                    child: Material(
                      type: MaterialType.transparency,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: panelW,
                          maxHeight: maxH,
                        ),
                        child: _LibraryFilterPanel(
                          config: config,
                          panelWidth: panelW,
                          onChanged: onChanged,
                          onNotice: onNotice,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
    transitionBuilder: (ctx, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, -0.025),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class _LibraryFilterPanel extends StatefulWidget {
  const _LibraryFilterPanel({
    required this.config,
    required this.panelWidth,
    required this.onChanged,
    required this.onNotice,
  });

  final LibraryViewConfig config;
  final double panelWidth;
  final VoidCallback onChanged;
  final void Function(String message) onNotice;

  @override
  State<_LibraryFilterPanel> createState() => _LibraryFilterPanelState();
}

class _LibraryFilterPanelState extends State<_LibraryFilterPanel>
    with SingleTickerProviderStateMixin {
  final service = SuwayomiService.instance;
  late final TabController _tabs = TabController(length: 4, vsync: this);
  bool _editingCategories = false;
  final _newCatCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    service.addListener(_onService);
  }

  @override
  void dispose() {
    service.removeListener(_onService);
    _tabs.dispose();
    _newCatCtrl.dispose();
    super.dispose();
  }

  void _onService() {
    if (mounted) setState(() {});
  }

  void _update(VoidCallback fn) {
    setState(fn);
    widget.onChanged();
  }

  void _cycleCategory(int id) {
    _update(() {
      if (widget.config.includedCategories.contains(id)) {
        widget.config.includedCategories.remove(id);
        widget.config.excludedCategories.add(id);
      } else if (widget.config.excludedCategories.contains(id)) {
        widget.config.excludedCategories.remove(id);
      } else {
        widget.config.includedCategories.add(id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_editingCategories) {
      return _buildCategoryEditor(context);
    }
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final filterCount = widget.config.activeFilterCount;
    final dividerColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : cs.outlineVariant.withValues(alpha: 0.45);
    return SizedBox(
      width: widget.panelWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
            child: Container(
              height: 36,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.06)
                    : cs.surfaceContainerHighest.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(10),
              ),
              child: TabBar(
                controller: _tabs,
                dividerColor: Colors.transparent,
                indicatorSize: TabBarIndicatorSize.tab,
                splashBorderRadius: BorderRadius.circular(8),
                indicator: BoxDecoration(
                  color: isDark
                      ? cs.primary.withValues(alpha: 0.22)
                      : cs.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: cs.primary.withValues(alpha: isDark ? 0.35 : 0.18),
                    width: 0.8,
                  ),
                  boxShadow: isDark
                      ? null
                      : [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.06),
                            blurRadius: 4,
                            offset: const Offset(0, 1),
                          ),
                        ],
                ),
                labelColor: cs.primary,
                unselectedLabelColor: cs.onSurfaceVariant,
                labelStyle: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
                unselectedLabelStyle: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
                labelPadding: EdgeInsets.zero,
                tabs: [
                  Tab(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('筛选'),
                        if (filterCount > 0) ...[
                          const SizedBox(width: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 1),
                            decoration: BoxDecoration(
                              color: cs.primary,
                              borderRadius: BorderRadius.circular(99),
                            ),
                            child: Text(
                              '$filterCount',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                height: 1.1,
                                color: cs.onPrimary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const Tab(text: '排序'),
                  const Tab(text: '显示'),
                  const Tab(text: '分组'),
                ],
              ),
            ),
          ),
          Divider(height: 1, thickness: 1, color: dividerColor),
          Flexible(
            child: SizedBox(
              height: 484,
              child: TabBarView(
                controller: _tabs,
                children: [
                  _buildFilterTab(cs),
                  _buildSortTab(cs),
                  _buildDisplayTab(cs),
                  _buildGroupTab(cs),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<SuwayomiCategory> get _visibleCategories => service.showHiddenLocked
      ? service.categories
      : service.categories.where((c) => !c.isHidden).toList();

  Widget _buildFilterTab(ColorScheme cs) {
    final c = widget.config;
    final visibleCats = _visibleCategories;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dividerColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : cs.outlineVariant.withValues(alpha: 0.45);
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        _checkTile('已下载', c.downloaded, (v) => _update(() => c.downloaded = v)),
        _checkTile('未读', c.unread, (v) => _update(() => c.unread = v)),
        _checkTile('阅读过', c.started, (v) => _update(() => c.started = v)),
        _checkTile('已添加书签', c.bookmarked, (v) => _update(() => c.bookmarked = v)),
        _checkTile('已完结', c.completed, (v) => _update(() => c.completed = v)),
        _checkTile(
          '自定义更新频率',
          c.customUpdateFreq,
          (v) => _update(() => c.customUpdateFreq = v),
        ),
        _checkTile('色情 (18+)', c.nsfw, (v) => _update(() => c.nsfw = v)),
        _checkTile('有阅读记录', c.tracked, (v) => _update(() => c.tracked = v)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Divider(height: 1, color: dividerColor),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 10, 4),
          child: Row(
            children: [
              Text(
                '分类',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.4,
                    ),
              ),
              const Spacer(),
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                icon: const Icon(Icons.edit_outlined, size: 14),
                label: const Text('编辑', style: TextStyle(fontSize: 12)),
                onPressed: () => setState(() => _editingCategories = true),
              ),
            ],
          ),
        ),
        if (visibleCats.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Text(
              '暂无可见分类',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          )
        else
          for (final cat in visibleCats) _categoryFilterTile(cat, cs),
        if (c.activeFilterCount > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
            child: FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              icon: const Icon(Icons.clear_all, size: 16),
              label: Text('重置筛选 (${c.activeFilterCount})'),
              onPressed: () => _update(c.clearFilters),
            ),
          ),
      ],
    );
  }

  Widget _checkTile(String label, bool value, ValueChanged<bool> onChanged) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: Material(
        color: value
            ? cs.primary.withValues(alpha: isDark ? 0.13 : 0.08)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        clipBehavior: Clip.antiAlias,
        child: CheckboxListTile(
          dense: true,
          visualDensity: const VisualDensity(vertical: -2),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          controlAffinity: ListTileControlAffinity.leading,
          checkboxShape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(4),
          ),
          title: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: value ? FontWeight.w600 : FontWeight.w400,
              color: value ? cs.onSurface : cs.onSurface.withValues(alpha: 0.9),
            ),
          ),
          value: value,
          onChanged: (v) => onChanged(v ?? false),
        ),
      ),
    );
  }

  Widget _categoryFilterTile(SuwayomiCategory cat, ColorScheme cs) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final included = widget.config.includedCategories.contains(cat.id);
    final excluded = widget.config.excludedCategories.contains(cat.id);
    final IconData icon;
    final Color color;
    final Color? bg;
    if (included) {
      icon = Icons.check_box_rounded;
      color = cs.primary;
      bg = cs.primary.withValues(alpha: isDark ? 0.14 : 0.08);
    } else if (excluded) {
      icon = Icons.indeterminate_check_box_rounded;
      color = cs.error;
      bg = cs.error.withValues(alpha: isDark ? 0.14 : 0.08);
    } else {
      icon = Icons.check_box_outline_blank_rounded;
      color = cs.onSurfaceVariant;
      bg = Colors.transparent;
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(9),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          dense: true,
          visualDensity: const VisualDensity(vertical: -2),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 10),
          leading: Icon(icon, size: 19, color: color),
          title: cat.isHidden
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.lock_outline,
                        size: 13.5, color: cs.onSurfaceVariant),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        cat.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: (included || excluded)
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                  ],
                )
              : Text(
                  cat.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: (included || excluded)
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ),
                ),
          trailing: included || excluded
              ? Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
                  decoration: BoxDecoration(
                    color: (included ? cs.primary : cs.error)
                        .withValues(alpha: isDark ? 0.22 : 0.12),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    included ? '包含' : '排除',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: included ? cs.primary : cs.error,
                    ),
                  ),
                )
              : null,
          onTap: () => _cycleCategory(cat.id),
        ),
      ),
    );
  }

  Widget _buildCategoryEditor(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final dividerColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : cs.outlineVariant.withValues(alpha: 0.45);
    final visibleCats = _visibleCategories;
    final reorderable = visibleCats.where((c) => c.id != 0).toList();
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: widget.panelWidth,
        maxHeight: 480,
      ),
      child: SizedBox(
        width: widget.panelWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 8, 14, 8),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '返回筛选',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.arrow_back_rounded, size: 19),
                    onPressed: () => setState(() => _editingCategories = false),
                  ),
                  const SizedBox(width: 2),
                  Text(
                    '编辑分类',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.08)
                          : cs.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      '${visibleCats.length} 个',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 1, thickness: 1, color: dividerColor),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _newCatCtrl,
                      decoration: InputDecoration(
                        isDense: true,
                        filled: true,
                        fillColor: isDark
                            ? Colors.white.withValues(alpha: 0.05)
                            : cs.surfaceContainerHighest.withValues(alpha: 0.55),
                        hintText: '新建分类名称…',
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: dividerColor),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: dividerColor),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: !service.status.connected
                        ? null
                        : () async {
                            final name = _newCatCtrl.text.trim();
                            if (name.isEmpty) return;
                            try {
                              await service.client.createCategory(name);
                              _newCatCtrl.clear();
                              await service.refreshLibrary();
                            } catch (e) {
                              widget.onNotice('创建分类失败：$e');
                            }
                          },
                    child: const Text('添加'),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                children: [
                  for (final cat in visibleCats)
                    Builder(builder: (_) {
                      final pos = reorderable.indexWhere((c) => c.id == cat.id);
                      final excludedUpdate = cat.includeInUpdate == 'EXCLUDE';
                      return Container(
                        margin: const EdgeInsets.only(bottom: 5),
                        decoration: BoxDecoration(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.04)
                              : cs.surfaceContainerLow.withValues(alpha: 0.8),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: dividerColor, width: 0.8),
                        ),
                        child: ListTile(
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          contentPadding:
                              const EdgeInsets.fromLTRB(10, 0, 4, 0),
                          leading: Icon(
                            cat.isHidden
                                ? Icons.lock_outline
                                : Icons.label_outline,
                            size: 17,
                            color: cat.isHidden
                                ? cs.onSurfaceVariant
                                : cs.primary,
                          ),
                          title: Text(
                            cat.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          subtitle: cat.id == 0
                              ? Text(
                                  '默认分类',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: cs.onSurfaceVariant,
                                  ),
                                )
                              : (excludedUpdate
                                  ? Text(
                                      '已排除自动更新',
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        color: cs.onSurfaceVariant,
                                      ),
                                    )
                                  : null),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (cat.id != 0 && pos > 0)
                                IconButton(
                                  tooltip: '上移',
                                  visualDensity: VisualDensity.compact,
                                  constraints: const BoxConstraints(
                                      minWidth: 28, minHeight: 28),
                                  icon:
                                      const Icon(Icons.arrow_upward, size: 14),
                                  onPressed: () async {
                                    try {
                                      await service.client
                                          .updateCategoryOrder(cat.id, pos);
                                      await service.refreshLibrary();
                                    } catch (e) {
                                      widget.onNotice('排序失败：$e');
                                    }
                                  },
                                ),
                              if (cat.id != 0 &&
                                  pos >= 0 &&
                                  pos < reorderable.length - 1)
                                IconButton(
                                  tooltip: '下移',
                                  visualDensity: VisualDensity.compact,
                                  constraints: const BoxConstraints(
                                      minWidth: 28, minHeight: 28),
                                  icon: const Icon(Icons.arrow_downward,
                                      size: 14),
                                  onPressed: () async {
                                    try {
                                      await service.client
                                          .updateCategoryOrder(cat.id, pos + 2);
                                      await service.refreshLibrary();
                                    } catch (e) {
                                      widget.onNotice('排序失败：$e');
                                    }
                                  },
                                ),
                              if (cat.id != 0)
                                IconButton(
                                  tooltip: '重命名',
                                  visualDensity: VisualDensity.compact,
                                  constraints: const BoxConstraints(
                                      minWidth: 28, minHeight: 28),
                                  icon: const Icon(
                                      Icons.drive_file_rename_outline,
                                      size: 15),
                                  onPressed: () => _renameCategory(cat),
                                ),
                              if (cat.id != 0)
                                IconButton(
                                  tooltip:
                                      excludedUpdate ? '包含于更新' : '排除于更新',
                                  visualDensity: VisualDensity.compact,
                                  constraints: const BoxConstraints(
                                      minWidth: 28, minHeight: 28),
                                  icon: Icon(
                                    excludedUpdate
                                        ? Icons.sync_disabled
                                        : Icons.sync,
                                    size: 15,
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
                                    } catch (e) {
                                      widget.onNotice('更新策略保存失败：$e');
                                    }
                                  },
                                ),
                              IconButton(
                                tooltip: cat.isHidden ? '取消隐藏' : '隐藏',
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints(
                                    minWidth: 28, minHeight: 28),
                                icon: Icon(
                                  cat.isHidden
                                      ? Icons.visibility_off
                                      : Icons.visibility,
                                  size: 15,
                                ),
                                onPressed: () async {
                                  try {
                                    await service.client.setCategoryHidden(
                                        cat.id, !cat.isHidden);
                                    await service.refreshLibrary();
                                  } catch (e) {
                                    widget.onNotice('更新隐藏状态失败：$e');
                                  }
                                },
                              ),
                              if (cat.id != 0)
                                IconButton(
                                  tooltip: '删除',
                                  visualDensity: VisualDensity.compact,
                                  constraints: const BoxConstraints(
                                      minWidth: 28, minHeight: 28),
                                  icon: Icon(
                                    Icons.delete_outline,
                                    size: 15,
                                    color: cs.error.withValues(alpha: 0.85),
                                  ),
                                  onPressed: () async {
                                    try {
                                      await service.client
                                          .deleteCategory(cat.id);
                                      widget.config.includedCategories
                                          .remove(cat.id);
                                      widget.config.excludedCategories
                                          .remove(cat.id);
                                      await service.refreshLibrary();
                                      widget.onChanged();
                                    } catch (e) {
                                      widget.onNotice('删除分类失败：$e');
                                    }
                                  },
                                ),
                            ],
                          ),
                        ),
                      );
                    }),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _renameCategory(SuwayomiCategory cat) async {
    final ctrl = TextEditingController(text: cat.name);
    final next = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名分类'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '分类名称',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (next == null || next.isEmpty || next == cat.name) return;
    try {
      await service.client.updateCategory(id: cat.id, name: next);
      await service.refreshLibrary();
    } catch (e) {
      widget.onNotice('重命名失败：$e');
    }
  }

  Widget _buildSortTab(ColorScheme cs) {
    final c = widget.config;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const options = [
      ('title', '名称'),
      ('chapters', '章节数'),
      ('lastRead', '最近阅读'),
      ('lastChecked', '检查更新时间'),
      ('unread', '未读章数'),
      ('lastUpdated', '作品更新时间'),
      ('latestFetched', '章节获取时间'),
      ('dateAdded', '收藏日期'),
      ('random', '随机'),
    ];
    const defaultDescKeys = {
      'chapters',
      'lastRead',
      'lastChecked',
      'unread',
      'lastUpdated',
      'latestFetched',
      'dateAdded',
    };
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        if (c.sortBy == 'trackerScore')
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
            child: Text(
              '注：评分排序暂未接入外部评分源，当前按名称排序。',
              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
            ),
          ),
        for (final opt in options)
          Builder(builder: (_) {
            final active = c.sortBy == opt.$1;
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1.5),
              child: Material(
                color: active
                    ? cs.primary.withValues(alpha: isDark ? 0.16 : 0.09)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  dense: true,
                  visualDensity: const VisualDensity(vertical: -2),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                  leading: active
                      ? Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: cs.primary
                                .withValues(alpha: isDark ? 0.22 : 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Icon(
                            c.sortDesc
                                ? Icons.arrow_downward_rounded
                                : Icons.arrow_upward_rounded,
                            size: 14,
                            color: cs.primary,
                          ),
                        )
                      : const SizedBox(width: 24),
                  title: Text(
                    opt.$2,
                    style: TextStyle(
                      fontSize: 13,
                      color: active ? cs.primary : null,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                  trailing: active
                      ? Text(
                          c.sortDesc ? '降序' : '升序',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: cs.primary.withValues(alpha: 0.85),
                          ),
                        )
                      : null,
                  onTap: () => _update(() {
                    if (c.sortBy == opt.$1) {
                      c.sortDesc = !c.sortDesc;
                    } else {
                      c.sortBy = opt.$1;
                      c.sortDesc = defaultDescKeys.contains(opt.$1);
                    }
                  }),
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _buildDisplayTab(ColorScheme cs) {
    final c = widget.config;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dividerColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : cs.outlineVariant.withValues(alpha: 0.45);
    const modes = [
      ('compact', '紧凑网格'),
      ('comfortable', '松散网格'),
      ('list', '列表'),
      ('cover', '封面网格'),
      ('panorama', '全景松散网格'),
    ];
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 10),
      children: [
        _sectionTitle('显示模式', cs),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
          child: Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              for (final mode in modes)
                Builder(builder: (_) {
                  final selected = c.viewMode == mode.$1;
                  return ChoiceChip(
                    label: Text(
                      mode.$2,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight:
                            selected ? FontWeight.w600 : FontWeight.w400,
                        color: selected ? cs.primary : cs.onSurface,
                      ),
                    ),
                    selected: selected,
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    side: BorderSide(
                      color: selected
                          ? cs.primary.withValues(alpha: 0.45)
                          : dividerColor,
                      width: 0.9,
                    ),
                    selectedColor:
                        cs.primary.withValues(alpha: isDark ? 0.18 : 0.10),
                    backgroundColor: isDark
                        ? Colors.white.withValues(alpha: 0.04)
                        : cs.surfaceContainerHighest.withValues(alpha: 0.4),
                    onSelected: (isSel) {
                      if (isSel) _update(() => c.viewMode = mode.$1);
                    },
                  );
                }),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Divider(height: 1, color: dividerColor),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
          child: Row(
            children: [
              Text(
                '每行数目',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.4,
                    ),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 2.5),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: isDark ? 0.20 : 0.12),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(
                    color: cs.primary.withValues(alpha: 0.28),
                    width: 0.7,
                  ),
                ),
                child: Text(
                  c.gridColumns == 0 ? '自动' : '${c.gridColumns}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: cs.primary,
                  ),
                ),
              ),
            ],
          ),
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 15),
          ),
          child: Slider(
            value: c.gridColumns.toDouble().clamp(0, 10),
            min: 0,
            max: 10,
            divisions: 10,
            label: c.gridColumns == 0 ? '自动' : '${c.gridColumns}',
            onChanged: (v) => _update(() => c.gridColumns = v.round()),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Divider(height: 1, color: dividerColor),
        ),
        _sectionTitle('标记和按钮', cs),
        _checkTile(
          '已下载的章节数',
          c.showDownloadBadge,
          (v) => _update(() => c.showDownloadBadge = v),
        ),
        _checkTile(
          '未读章节',
          c.showUnreadBadge,
          (v) => _update(() => c.showUnreadBadge = v),
        ),
        _checkTile(
          '本地图源',
          c.showLocalBadge,
          (v) => _update(() => c.showLocalBadge = v),
        ),
        _checkTile(
          '语言',
          c.showLangBadge,
          (v) => _update(() => c.showLangBadge = v),
        ),
        _checkTile(
          '源图标',
          c.showSourceIcon,
          (v) => _update(() => c.showSourceIcon = v),
        ),
        _checkTile(
          '继续阅读按钮',
          c.showContinueButton,
          (v) => _update(() => c.showContinueButton = v),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Divider(height: 1, color: dividerColor),
        ),
        _sectionTitle('标签', cs),
        _checkTile(
          '显示分类标签',
          c.showCategoryTags,
          (v) => _update(() => c.showCategoryTags = v),
        ),
        _checkTile(
          '显示隐藏分类',
          c.showHiddenCategories,
          (v) => _update(() => c.showHiddenCategories = v),
        ),
        _checkTile(
          '显示作品数',
          c.showItemCount,
          (v) => _update(() => c.showItemCount = v),
        ),
      ],
    );
  }

  Widget _sectionTitle(String title, ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Text(
        title,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: cs.primary,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.4,
            ),
      ),
    );
  }

  Widget _buildGroupTab(ColorScheme cs) {
    final c = widget.config;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const options = [
      ('category', '分类', Icons.label_outline),
      ('source', '图源', Icons.explore_outlined),
      ('status', '状态', Icons.schedule_outlined),
      ('tracked', '阅读记录状态', Icons.history_edu_outlined),
      ('none', '不分组', Icons.grid_view_outlined),
    ];
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        for (final opt in options)
          Builder(builder: (_) {
            final active = c.groupBy == opt.$1;
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1.5),
              child: Material(
                color: active
                    ? cs.primary.withValues(alpha: isDark ? 0.16 : 0.09)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  dense: true,
                  visualDensity: const VisualDensity(vertical: -2),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                  leading: Icon(
                    opt.$3,
                    size: 19,
                    color: active ? cs.primary : cs.onSurfaceVariant,
                  ),
                  title: Text(
                    opt.$2,
                    style: TextStyle(
                      fontSize: 13,
                      color: active ? cs.primary : null,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                  trailing: active
                      ? Icon(Icons.check_rounded, size: 18, color: cs.primary)
                      : null,
                  onTap: () => _update(() => c.groupBy = opt.$1),
                ),
              ),
            );
          }),
      ],
    );
  }
}
