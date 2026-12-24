import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class SuwayomiMenuItem<T> {
  const SuwayomiMenuItem({
    required this.value,
    required this.label,
    required this.icon,
    this.destructive = false,
    this.enabled = true,
    this.dividerBefore = false,
  });

  final T value;
  final String label;
  final IconData icon;
  final bool destructive;
  final bool enabled;
  final bool dividerBefore;
}

Future<T?> showSuwayomiContextMenu<T>({
  required BuildContext context,
  required Offset globalPosition,
  required List<SuwayomiMenuItem<T>> items,
}) async {
  if (items.isEmpty) return null;

  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  final isAmoled = colors.surface == Colors.black;

  final overlayState = Overlay.maybeOf(context);
  final overlayBox = overlayState?.context.findRenderObject() as RenderBox?;
  final overlaySize = overlayBox?.size ?? MediaQuery.sizeOf(context);
  final localPos =
      overlayBox != null ? overlayBox.globalToLocal(globalPosition) : globalPosition;

  final position = RelativeRect.fromLTRB(
    localPos.dx,
    localPos.dy,
    overlaySize.width - localPos.dx,
    overlaySize.height - localPos.dy,
  );

  final entries = <PopupMenuEntry<T>>[];
  for (final item in items) {
    if (item.dividerBefore && entries.isNotEmpty) {
      entries.add(const PopupMenuDivider(height: 8));
    }
    final Color fg;
    if (!item.enabled) {
      fg = colors.onSurface.withValues(alpha: .38);
    } else if (item.destructive) {
      fg = colors.error;
    } else {
      fg = colors.onSurface;
    }

    entries.add(
      PopupMenuItem<T>(
        value: item.value,
        enabled: item.enabled,
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(item.icon, size: 18, color: fg),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                item.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  color: fg,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  return showMenu<T>(
    context: context,
    position: position,
    items: entries,
    elevation: 6,
    color: isAmoled ? const Color(0xFF14141A) : colors.surfaceContainerHigh,
    surfaceTintColor: Colors.transparent,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(
        color: colors.outlineVariant.withValues(alpha: isAmoled ? .62 : .42),
      ),
    ),
    constraints: const BoxConstraints(minWidth: 168, maxWidth: 260),
    menuPadding: const EdgeInsets.symmetric(vertical: 6),
  );
}

Future<void> copyMangaTitle(BuildContext context, String title) async {
  await Clipboard.setData(ClipboardData(text: title));
  if (!context.mounted) return;
  if (Scaffold.maybeOf(context) != null) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(
      SnackBar(
        content: Text('已复制标题：$title'),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}
