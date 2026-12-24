import 'package:flutter/material.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:pica_comic/utils/show_blurred_dialog.dart';

/// Metadata for one of the 5 logical top-level navigation tabs.
class NavTabMeta {
  const NavTabMeta({
    required this.id,
    required this.label,
    required this.icon,
    required this.activeIcon,
  });

  final int id;
  final String label;
  final IconData icon;
  final IconData activeIcon;
}

const List<int> kDefaultNavTabOrder = [0, 1, 2, 3, 4];

const List<NavTabMeta> kNavTabEntries = [
  NavTabMeta(
    id: 0,
    label: '书架',
    icon: Icons.collections_bookmark_outlined,
    activeIcon: Icons.collections_bookmark,
  ),
  NavTabMeta(
    id: 1,
    label: '更新',
    icon: Icons.new_releases_outlined,
    activeIcon: Icons.new_releases,
  ),
  NavTabMeta(
    id: 2,
    label: '历史',
    icon: Icons.history_outlined,
    activeIcon: Icons.history,
  ),
  NavTabMeta(
    id: 3,
    label: '浏览',
    icon: Icons.explore_outlined,
    activeIcon: Icons.explore,
  ),
  NavTabMeta(
    id: 4,
    label: '更多',
    icon: Icons.more_horiz_outlined,
    activeIcon: Icons.more_horiz,
  ),
];

/// Returns a human-readable summary such as `'书架 → 更新 → 历史 → 浏览 → 更多'`.
String formatNavTabOrder(List<int> order) {
  final labels = <String>[];
  for (final id in order) {
    if (id >= 0 && id < kNavTabEntries.length) {
      labels.add(kNavTabEntries[id].label);
    }
  }
  if (labels.length != kNavTabEntries.length) {
    return kNavTabEntries.map((e) => e.label).join(' → ');
  }
  return labels.join(' → ');
}

/// Opens a dialog that lets the user customize the order of the 5 navigation tabs.
Future<void> showNavTabOrderDialog(BuildContext context) {
  return showBlurredDialog<void>(
    context: context,
    builder: (_) => const _NavTabOrderDialog(),
  );
}

class _NavTabOrderDialog extends StatefulWidget {
  const _NavTabOrderDialog();

  @override
  State<_NavTabOrderDialog> createState() => _NavTabOrderDialogState();
}

class _NavTabOrderDialogState extends State<_NavTabOrderDialog> {
  final SuwayomiService _service = SuwayomiService.instance;
  late List<int> _order;

  @override
  void initState() {
    super.initState();
    final current = _service.navTabOrder;
    if (current.length == 5 &&
        current.toSet().containsAll(kDefaultNavTabOrder)) {
      _order = List<int>.from(current);
    } else {
      _order = List<int>.from(kDefaultNavTabOrder);
    }
  }

  void _onReorder(int oldIndex, int newIndex) {
    if (oldIndex == newIndex) return;
    setState(() {
      final moved = _order.removeAt(oldIndex);
      _order.insert(newIndex, moved);
    });
  }

  void _moveItem(int index, int delta) {
    final target = index + delta;
    if (target < 0 || target >= _order.length) return;
    setState(() {
      final moved = _order.removeAt(index);
      _order.insert(target, moved);
    });
  }

  void _restoreDefault() {
    setState(() {
      _order = List<int>.from(kDefaultNavTabOrder);
    });
  }

  Future<void> _save() async {
    await _service.setNavTabOrder(_order);
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final dialogWidth = (screen.width - 32).clamp(320.0, 440.0);

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: SizedBox(
        width: dialogWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '自定义导航栏顺序',
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    formatNavTabOrder(_order),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 340),
              child: ReorderableListView.builder(
                shrinkWrap: true,
                buildDefaultDragHandles: false,
                padding: const EdgeInsets.symmetric(vertical: 6),
                itemCount: _order.length,
                onReorderItem: _onReorder,
                itemBuilder: (context, index) {
                  final tabId = _order[index];
                  final entry = kNavTabEntries[tabId];
                  return Material(
                    key: ValueKey('nav_tab_$tabId'),
                    color: Colors.transparent,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      child: Container(
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: scheme.outlineVariant.withValues(alpha: 0.6),
                          ),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 6,
                        ),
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
                            const SizedBox(width: 4),
                            Container(
                              width: 22,
                              height: 22,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: scheme.primaryContainer,
                                shape: BoxShape.circle,
                              ),
                              child: Text(
                                '${index + 1}',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: scheme.onPrimaryContainer,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Icon(entry.activeIcon, size: 20),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                entry.label,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.copyWith(fontWeight: FontWeight.w500),
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: '上移',
                              onPressed: index > 0
                                  ? () => _moveItem(index, -1)
                                  : null,
                              icon: const Icon(Icons.keyboard_arrow_up),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: '下移',
                              onPressed: index < _order.length - 1
                                  ? () => _moveItem(index, 1)
                                  : null,
                              icon: const Icon(Icons.keyboard_arrow_down),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 16, 12),
              child: Row(
                children: [
                  TextButton(
                    onPressed: _restoreDefault,
                    child: const Text('恢复默认'),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _save,
                    child: const Text('保存'),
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
