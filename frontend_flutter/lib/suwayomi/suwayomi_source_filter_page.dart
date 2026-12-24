import 'package:flutter/material.dart';

import 'suwayomi_models.dart';
import 'suwayomi_service.dart';

/// Komikku-style Sources Filter page (图 8):
/// Groups installed sources by language with per-language toggle switches,
/// per-language "all sources" master switches, and individual source checkboxes.
class SuwayomiSourceFilterPage extends StatefulWidget {
  const SuwayomiSourceFilterPage({super.key});

  @override
  State<SuwayomiSourceFilterPage> createState() =>
      _SuwayomiSourceFilterPageState();
}

class _SuwayomiSourceFilterPageState extends State<SuwayomiSourceFilterPage> {
  final service = SuwayomiService.instance;

  @override
  void initState() {
    super.initState();
    service.addListener(_onService);
  }

  @override
  void dispose() {
    service.removeListener(_onService);
    super.dispose();
  }

  void _onService() {
    if (mounted) setState(() {});
  }

  String _langDisplayName(String code) {
    switch (code.toLowerCase()) {
      case 'all':
        return '多语言 (ALL)';
      case 'zh':
      case 'zh-hans':
      case 'zh-cn':
        return '中文 (简体)';
      case 'zh-hant':
      case 'zh-tw':
      case 'zh-hk':
        return '中文 (繁体)';
      case 'en':
        return 'English (英语)';
      case 'ja':
        return '日本語 (日语)';
      case 'ko':
        return '한국어 (韩语)';
      case 'es':
        return 'Español (西班牙语)';
      case 'fr':
        return 'Français (法语)';
      case 'de':
        return 'Deutsch (德语)';
      case 'ru':
        return 'Русский (俄语)';
      case 'pt':
      case 'pt-br':
        return 'Português (葡萄牙语)';
      case 'vi':
        return 'Tiếng Việt (越南语)';
      case 'id':
        return 'Bahasa Indonesia (印尼语)';
      default:
        return code.toUpperCase();
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final server = Uri.tryParse(service.client.baseUrl);
    bool sameOrigin(String url) {
      final uri = Uri.tryParse(url);
      return uri != null &&
          (uri.scheme == 'http' || uri.scheme == 'https') &&
          uri.host.isNotEmpty &&
          uri.scheme == server?.scheme &&
          uri.host == server?.host &&
          uri.port == server?.port;
    }

    final visibleSources = service.sources
        .where((s) => s.id != '0' && (service.showNsfw || !s.isNsfw))
        .toList();
    final byLang = <String, List<SuwayomiSource>>{};
    for (final src in visibleSources) {
      final lang = src.lang.toLowerCase().trim().isEmpty
          ? 'all'
          : src.lang.toLowerCase().trim();
      byLang.putIfAbsent(lang, () => []).add(src);
    }
    final langs = byLang.keys.toList()
      ..sort((a, b) {
        if (a == 'all') return -1;
        if (b == 'all') return 1;
        if (a.startsWith('zh') && !b.startsWith('zh')) return -1;
        if (b.startsWith('zh') && !a.startsWith('zh')) return 1;
        return a.compareTo(b);
      });

    return Scaffold(
      appBar: AppBar(
        title: const Text('图源筛选'),
        actions: [
          if (service.disabledSourceLangs.isNotEmpty ||
              service.disabledSourceIds.isNotEmpty)
            TextButton(
              onPressed: () => service.resetSourceFilters(),
              child: const Text('重置'),
            ),
        ],
      ),
      body: Center(
          child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 880),
              child: langs.isEmpty
                  ? const Center(child: Text('暂无已安装图源'))
                  : ListView(
                      padding: const EdgeInsets.only(bottom: 24),
                      children: [
                        for (final lang in langs)
                          Builder(builder: (_) {
                            final list = byLang[lang]!
                              ..sort((a, b) => a.displayName
                                  .toLowerCase()
                                  .compareTo(b.displayName.toLowerCase()));
                            final langEnabled =
                                !service.disabledSourceLangs.contains(lang);
                            final allSourcesEnabled = list.every((s) =>
                                !service.disabledSourceIds.contains(s.id));
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SwitchListTile(
                                  title: Text(
                                    _langDisplayName(lang),
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                  value: langEnabled,
                                  onChanged: (v) =>
                                      service.setSourceLangEnabled(lang, v),
                                ),
                                if (langEnabled) ...[
                                  SwitchListTile(
                                    dense: true,
                                    contentPadding: const EdgeInsets.symmetric(
                                        horizontal: 20),
                                    title: Text(
                                      '所有图源 (${list.length})',
                                      style:
                                          TextStyle(color: cs.onSurfaceVariant),
                                    ),
                                    value: allSourcesEnabled,
                                    onChanged: (v) =>
                                        service.setSourcesEnabledBulk(
                                      list.map((s) => s.id).toList(),
                                      v,
                                    ),
                                  ),
                                  for (final src in list)
                                    CheckboxListTile(
                                      dense: true,
                                      contentPadding: const EdgeInsets.fromLTRB(
                                          20, 0, 16, 0),
                                      secondary: src.iconUrl.isNotEmpty
                                          ? ClipRRect(
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                              child: Image.network(
                                                src.iconUrl,
                                                width: 30,
                                                height: 30,
                                                headers: sameOrigin(src.iconUrl)
                                                    ? service.client
                                                        .authHeaders()
                                                    : null,
                                                errorBuilder: (_, __, ___) =>
                                                    const Icon(Icons.extension,
                                                        size: 22),
                                              ),
                                            )
                                          : const Icon(Icons.extension,
                                              size: 22),
                                      title: Text(
                                        src.displayName.isNotEmpty
                                            ? src.displayName
                                            : src.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      subtitle: Text(
                                        '${_langDisplayName(lang)}${src.isNsfw ? ' · 18+' : ''}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: src.isNsfw
                                              ? cs.error
                                              : cs.onSurfaceVariant,
                                        ),
                                      ),
                                      value: !service.disabledSourceIds
                                          .contains(src.id),
                                      onChanged: (v) => service
                                          .setSourceEnabled(src.id, v ?? true),
                                    ),
                                ],
                                const Divider(height: 1),
                              ],
                            );
                          }),
                      ],
                    ))),
    );
  }
}
