part of 'settings_page.dart';

/// Clean Yomihime About page replacing the legacy PicaComic about/updater links.
class AboutSettings extends StatefulWidget {
  const AboutSettings({super.key, this.onBack});

  final VoidCallback? onBack;

  @override
  State<AboutSettings> createState() => _AboutSettingsState();
}

class _AboutSettingsState extends State<AboutSettings> {
  @override
  Widget build(BuildContext context) {
    return _SettingsPageView(
      title: "关于 Yomihime".tl,
      description: "版本信息、后端状态与诊断".tl,
      onBack: widget.onBack,
      intro: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: const Image(
              width: 64,
              height: 64,
              image: AssetImage("images/app_icon_no_bg.png"),
              filterQuality: FilterQuality.medium,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  "Yomihime",
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  "基于 Flutter 桌面阅读器外壳与 Suwayomi-Server 通用扩展后端构建。".tl,
                  style: TextStyle(
                    fontSize: 12,
                    color: context.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_platformIcon != null) ...[
                      _platformIcon!,
                      const SizedBox(width: 4),
                    ],
                    Text(
                      _platformName,
                      style: TextStyle(
                        fontSize: 12,
                        color: context.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
      sections: [
        _SettingsSection(
          title: '诊断与调试',
          common: true,
          children: [
            ListTile(
              title: const Text('应用日志'),
              subtitle: const Text('搜索、筛选和导出运行日志'),
              leading: const Icon(Icons.receipt_long_outlined),
              onTap: () => context.to(() => const LogsPage()),
            ),
            ListTile(
              title: const Text('Debug'),
              subtitle: const Text('高级排查工具'),
              leading: const Icon(Icons.code),
              onTap: () => context.to(
                () => Scaffold(
                  appBar: Appbar(
                    title: const Text('Debug'),
                    leading: IconButton(
                      icon: const Icon(Icons.arrow_back),
                      onPressed: () => context.pop(),
                    ),
                  ),
                  body: const DebugPage(),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}




/// Mirrors Pica Comic's `_SettingsSection` data holder.
class _SettingsSection {
  const _SettingsSection({
    required this.title,
    required this.children,
    this.common = false,
  });

  final String title;
  final bool common;
  final List<Widget> children;
}

/// Mirrors Pica Comic's `_SettingsPageView`: a full page with an optional header
/// and a `SmoothCustomScrollView` rendering title, description, intro and the
/// common sections. Adapted to PicaComic's `Appbar` / `SmoothCustomScrollView`.
class _SettingsPageView extends StatelessWidget {
  const _SettingsPageView({
    required this.title,
    required this.sections,
    this.description,
    this.intro,
    this.showHeader = true,
    this.onBack,
  });

  final String title;
  final String? description;
  final List<_SettingsSection> sections;
  final Widget? intro;
  final bool showHeader;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) =>
        _buildView(context, constraints.maxWidth),
  );

  Widget _buildView(BuildContext context, double width) {
    final colors = context.colorScheme;
    final wide = width >= 700;
    final theme = Theme.of(context);
    final titleStyle = theme.textTheme.bodyMedium?.copyWith(fontSize: 14);
    final body = SmoothCustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: double.infinity),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  wide ? 32 : 20,
                  12,
                  wide ? 32 : 20,
                  32,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.headlineMedium?.copyWith(
                        fontSize: 27,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (description != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          description!,
                          style: TextStyle(
                            fontSize: 13,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    const SizedBox(height: 24),
                    if (intro != null) ...[intro!, const SizedBox(height: 24)],
                    for (final item in sections.where((i) => i.common))
                      _SettingsGroup(title: item.title, children: item.children),
                    SizedBox(height: MediaQuery.of(context).padding.bottom),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
    return Theme(
      data: theme.copyWith(
        canvasColor: colors.surface,
        scaffoldBackgroundColor: colors.surface,
        listTileTheme: theme.listTileTheme.copyWith(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 4,
          ),
          minTileHeight: 60,
          titleTextStyle: titleStyle,
          subtitleTextStyle: theme.textTheme.bodySmall?.copyWith(
            fontSize: 12,
            color: colors.onSurfaceVariant,
          ),
          iconColor: colors.onSurfaceVariant,
        ),
        dividerTheme: theme.dividerTheme.copyWith(
          space: 1,
          thickness: 0.6,
          color: colors.outlineVariant,
        ),
      ),
      child: Material(
        color: colors.surface,
        child: Column(
          children: [
            if (showHeader)
              Appbar(
                title: Text(
                  "设置".tl,
                  style: const TextStyle(fontSize: 14),
                ),
                leading: onBack == null
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.arrow_back),
                        onPressed: onBack,
                      ),
                backgroundColor: colors.surface,
              ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }
}

/// Mirrors Pica Comic's `_SettingsGroup`: a titled, rounded card with dividers.
class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({this.title, required this.children, this.columns = 1});

  final String? title;
  final List<Widget> children;
  final int columns;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    final colors = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 9),
              child: Text(
                title!,
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
            ),
          Material(
            color: colors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(
                color: colors.outlineVariant.withValues(alpha: 0.65),
                width: 0.7,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < children.length; i += columns) ...[
                  if (i > 0) const Divider(indent: 16, endIndent: 16),
                  if (columns == 1 || i + 1 == children.length)
                    children[i]
                  else
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: children[i]),
                          const VerticalDivider(width: 1, thickness: 0.6),
                          Expanded(child: children[i + 1]),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
