import 'package:flutter/material.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:pica_comic/utils/show_blurred_dialog.dart';

/// Opens a desktop-friendly dialog for ordering and selecting visible
/// Suwayomi sources used by global search.
Future<void> showSearchSourcePrioritySheet(BuildContext context) {
  return showBlurredDialog<void>(
    context: context,
    builder: (_) => const _SearchSourcePriorityDialog(),
  );
}

class _SearchSourcePriorityDialog extends StatefulWidget {
  const _SearchSourcePriorityDialog();

  @override
  State<_SearchSourcePriorityDialog> createState() =>
      _SearchSourcePriorityDialogState();
}

class _SearchSourcePriorityDialogState
    extends State<_SearchSourcePriorityDialog> {
  final SuwayomiService _service = SuwayomiService.instance;

  late List<SuwayomiSource> _items;
  late Set<String> _selectedIds;
  String? _hint;

  @override
  void initState() {
    super.initState();
    _syncFromService();
  }

  List<SuwayomiSource> _visibleSources() {
    return _service.sources.where(_service.isSourceVisible).toList();
  }

  void _syncFromService() {
    _items = _service.orderedSearchSources(_visibleSources());
    final visibleIds = _items.map((s) => s.id).toSet();
    final pruned =
        _service.searchSelectedSourceIds.where(visibleIds.contains).toSet();
    _selectedIds = pruned;
  }

  bool _isSelected(String id) {
    // Empty set in SuwayomiService means all visible sources are included.
    if (_selectedIds.isEmpty) return true;
    return _selectedIds.contains(id);
  }

  int get _checkedCount {
    final visibleIds = _items.map((s) => s.id).toSet();
    final pruned = _selectedIds.where(visibleIds.contains).toSet();
    if (pruned.isEmpty) return _items.length;
    return pruned.length;
  }

  Map<String, String>? _iconHeadersForUrl(String url) {
    final headers = _service.client.authHeadersForUrl(url);
    return headers.isEmpty ? null : headers;
  }

  List<String> _buildFullOrder(List<SuwayomiSource> orderedVisible) {
    final visibleIds = orderedVisible.map((s) => s.id).toList();
    final visibleSet = visibleIds.toSet();
    final preservedHidden =
        _service.searchSourceOrder.where((id) => !visibleSet.contains(id));
    return [...visibleIds, ...preservedHidden];
  }

  Future<void> _persistOrder() async {
    await _service.setSearchSourceOrder(_buildFullOrder(_items));
  }

  Future<void> _persistSelection() async {
    await _service.setSearchSelectedSources(_selectedIds);
  }

  void _onReorder(int oldIndex, int newIndex) {
    if (oldIndex == newIndex) return;
    setState(() {
      final moved = _items.removeAt(oldIndex);
      _items.insert(newIndex, moved);
      _hint = null;
    });
    _persistOrder();
  }

  void _moveItem(int index, int delta) {
    final target = index + delta;
    if (target < 0 || target >= _items.length) return;
    setState(() {
      final moved = _items.removeAt(index);
      _items.insert(target, moved);
      _hint = null;
    });
    _persistOrder();
  }

  void _toggleSource(SuwayomiSource source, bool checked) {
    final visibleIds = _items.map((s) => s.id).toSet();
    final effective = _selectedIds.isEmpty
        ? Set<String>.from(visibleIds)
        : _selectedIds.where(visibleIds.contains).toSet();

    if (checked) {
      effective.add(source.id);
    } else {
      if (effective.length <= 1 && effective.contains(source.id)) {
        setState(() {
          _hint = '至少保留一个图源参与全局搜索，或点击“重置默认”';
        });
        return;
      }
      effective.remove(source.id);
    }

    setState(() {
      _hint = null;
      if (effective.length == visibleIds.length &&
          effective.containsAll(visibleIds)) {
        _selectedIds = {};
      } else {
        _selectedIds = effective;
      }
    });
    _persistSelection();
  }

  void _movePinnedFirst() {
    if (_items.isEmpty) return;
    final pinned = _items.where((s) => s.isPinned).toList();
    final others = _items.where((s) => !s.isPinned).toList();
    setState(() {
      _items = [...pinned, ...others];
      _hint = pinned.isEmpty ? '当前没有已置顶图源' : '已将置顶图源移至前列';
    });
    _persistOrder();
  }

  void _selectAll() {
    setState(() {
      _selectedIds = {};
      _hint = null;
    });
    _persistSelection();
  }

  Future<void> _resetDefault() async {
    await _service.setSearchSourceOrder(const []);
    await _service.setSearchSelectedSources(const {});
    if (!mounted) return;
    setState(() {
      _syncFromService();
      _hint = '已恢复默认排序并启用全部可见图源';
    });
  }

  Future<void> _finish() async {
    await _persistOrder();
    await _persistSelection();
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final dialogWidth = (screen.width - 32).clamp(320.0, 480.0);
    final dialogHeight = (screen.height - 48).clamp(360.0, 520.0);
    final isAllSelected = _selectedIds.isEmpty;

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '全局搜索图源优先级',
                          style: Theme.of(context)
                              .textTheme
                              .titleMedium
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _items.isEmpty
                              ? '暂无可见图源'
                              : isAllSelected
                                  ? '默认搜索全部可见图源（${_items.length}/${_items.length}），拖动或用箭头调整顺序'
                                  : '已勾选 $_checkedCount/${_items.length} 个图源',
                          style:
                              Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    icon: const Icon(Icons.close),
                    onPressed: _finish,
                  ),
                ],
              ),
            ),
            if (_hint != null)
              Container(
                margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: scheme.secondaryContainer.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _hint!,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSecondaryContainer,
                      ),
                ),
              ),
            const Divider(height: 1),
            Expanded(
              child: _items.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          '没有可用的可见图源。\n请先连接后端或检查图源筛选设置。',
                          textAlign: TextAlign.center,
                          style:
                              Theme.of(context).textTheme.bodyMedium?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                        ),
                      ),
                    )
                  : ReorderableListView.builder(
                      buildDefaultDragHandles: false,
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      itemCount: _items.length,
                      onReorderItem: _onReorder,
                      itemBuilder: (context, index) {
                        final src = _items[index];
                        final checked = _isSelected(src.id);
                        final title = src.displayName.isNotEmpty
                            ? src.displayName
                            : src.name;
                        final lang = src.lang.trim().toUpperCase();
                        return _SearchSourceRow(
                          key: ValueKey('search_src_${src.id}'),
                          index: index,
                          total: _items.length,
                          source: src,
                          title: title,
                          langLabel: lang.isEmpty ? 'ALL' : lang,
                          checked: checked,
                          headers: _iconHeadersForUrl(src.iconUrl),
                          onMoveUp: () => _moveItem(index, -1),
                          onMoveDown: () => _moveItem(index, 1),
                          onToggle: (value) => _toggleSource(src, value),
                        );
                      },
                    ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 4,
                runSpacing: 6,
                children: [
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      TextButton.icon(
                        onPressed: _items.isEmpty ? null : _movePinnedFirst,
                        icon: const Icon(Icons.push_pin_outlined, size: 16),
                        label: const Text('置顶源优先'),
                      ),
                      TextButton(
                        onPressed: _items.isEmpty ? null : _selectAll,
                        child: const Text('全选'),
                      ),
                      TextButton(
                        onPressed: _resetDefault,
                        child: const Text('重置默认'),
                      ),
                    ],
                  ),
                  FilledButton(
                    onPressed: _finish,
                    child: const Text('完成'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchSourceRow extends StatelessWidget {
  const _SearchSourceRow({
    super.key,
    required this.index,
    required this.total,
    required this.source,
    required this.title,
    required this.langLabel,
    required this.checked,
    required this.headers,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onToggle,
  });

  final int index;
  final int total;
  final SuwayomiSource source;
  final String title;
  final String langLabel;
  final bool checked;
  final Map<String, String>? headers;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final ValueChanged<bool> onToggle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => onToggle(!checked),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            children: [
              ReorderableDragStartListener(
                index: index,
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Icon(
                    Icons.drag_handle,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 24,
                    height: 20,
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      iconSize: 16,
                      tooltip: '上移',
                      onPressed: index > 0 ? onMoveUp : null,
                      icon: const Icon(Icons.keyboard_arrow_up),
                    ),
                  ),
                  SizedBox(
                    width: 24,
                    height: 20,
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      iconSize: 16,
                      tooltip: '下移',
                      onPressed: index < total - 1 ? onMoveDown : null,
                      icon: const Icon(Icons.keyboard_arrow_down),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: source.iconUrl.isNotEmpty
                    ? Image.network(
                        source.iconUrl,
                        width: 32,
                        height: 32,
                        fit: BoxFit.cover,
                        headers: headers,
                        errorBuilder: (_, __, ___) => _fallbackIcon(scheme),
                      )
                    : _fallbackIcon(scheme),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        if (source.isPinned) ...[
                          Icon(
                            Icons.push_pin,
                            size: 14,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(
                                  fontWeight: FontWeight.w500,
                                  color: checked
                                      ? scheme.onSurface
                                      : scheme.onSurfaceVariant,
                                ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _TagChip(
                          label: langLabel,
                          background: scheme.surfaceContainerHighest,
                          foreground: scheme.onSurfaceVariant,
                        ),
                        if (source.isNsfw)
                          _TagChip(
                            label: '18+',
                            background: scheme.errorContainer,
                            foreground: scheme.onErrorContainer,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              Checkbox(
                value: checked,
                onChanged: (value) => onToggle(value ?? false),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fallbackIcon(ColorScheme scheme) {
    return Container(
      width: 32,
      height: 32,
      color: scheme.surfaceContainerHighest,
      child: Icon(
        Icons.extension,
        size: 18,
        color: scheme.onSurfaceVariant,
      ),
    );
  }
}

class _TagChip extends StatelessWidget {
  const _TagChip({
    required this.label,
    required this.background,
    required this.foreground,
  });

  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: foreground,
        ),
      ),
    );
  }
}
