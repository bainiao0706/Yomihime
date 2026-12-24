import 'package:flutter/material.dart';
import 'package:pica_comic/utils/show_blurred_dialog.dart';

import 'suwayomi_client.dart';
import 'suwayomi_service.dart';

const _downloadSwitches = {
  'autoDownloadNewChapters': '自动下载新章节',
  'excludeEntryWithUnreadChapters': '自动下载时跳过已有未读章节的漫画',
  'autoDownloadIgnoreReUploads': '自动下载时忽略重新上传的章节',
  'downloadAsCbz': '下载保存为 CBZ',
};

const _updateSwitches = {
  'excludeUnreadChapters': '更新时排除有未读章节的漫画',
  'excludeNotStarted': '更新时排除尚未开始阅读的漫画',
  'excludeCompleted': '更新时排除已完结的漫画',
};

const _settingsFields = '''
  autoDownloadNewChapters
  excludeEntryWithUnreadChapters
  autoDownloadIgnoreReUploads
  autoDownloadNewChaptersLimit
  downloadAsCbz
  globalUpdateInterval
  maxSourcesInParallel
  excludeUnreadChapters
  excludeNotStarted
  excludeCompleted
''';

const _downloadThreadsKey = 'downloadThreads';

String _fields(bool includeThreads) =>
    includeThreads ? '$_settingsFields $_downloadThreadsKey' : _settingsFields;

bool _unknownDownloadThreads(Object error) {
  final message = error.toString().toLowerCase();
  return message.contains(_downloadThreadsKey.toLowerCase()) &&
      RegExp(
        r'unknown field|fieldundefined|undefined|cannot query field|'
        r'not defined|not in|does not exist|unrecognized field',
      ).hasMatch(message);
}

const _clearImagesMutation = r'''
  mutation ClearServerImages($input: ClearCachedImagesInput!) {
    clearCachedImages(input: $input) {
      downloadedThumbnails
      cachedThumbnails
      cachedPages
    }
  }
''';

const _clearCookiesMutation = r'''
  mutation ClearServerCookies($input: ClearCookiesAndCacheInput!) {
    clearCookiesAndCache(input: $input) { clientMutationId }
  }
''';

enum _Cleanup {
  cachedImages(
    '清理缓存页面与缩略图',
    '将删除服务器缓存的漫画页面和缩略图。再次打开时，服务器需要重新获取这些图片。',
    Icons.photo_library_outlined,
    {
      'downloadedThumbnails': false,
      'cachedThumbnails': true,
      'cachedPages': true,
    },
  ),
  allThumbnails(
    '清理所有缩略图',
    '将删除缓存的缩略图和已下载的封面。部分封面需要联网重新获取。',
    Icons.image_not_supported_outlined,
    {
      'downloadedThumbnails': true,
      'cachedThumbnails': true,
      'cachedPages': false,
    },
  ),
  cookies(
    '清理全局 Cookie 与 WebView 缓存',
    '将清除服务器全局 Cookie 和 WebView 缓存。部分图源可能需要重新登录。',
    Icons.cookie_outlined,
    {},
  );

  const _Cleanup(this.label, this.description, this.icon, this.input);

  final String label;
  final String description;
  final IconData icon;
  final Map<String, bool> input;
}

class SuwayomiServerSettingsPage extends StatefulWidget {
  const SuwayomiServerSettingsPage({super.key});

  @override
  State<SuwayomiServerSettingsPage> createState() =>
      _SuwayomiServerSettingsPageState();
}

class _SuwayomiServerSettingsPageState
    extends State<SuwayomiServerSettingsPage> {
  final _service = SuwayomiService.instance;
  final _interval = TextEditingController();
  final _parallel = TextEditingController();
  final _threads = TextEditingController();
  final _downloadLimit = TextEditingController();
  SuwayomiClient? _client;
  int _connectionVersion = 0;
  Map<String, Object>? _saved;
  Map<String, bool> _switches = {};
  String? _pending;
  String? _loadError;
  bool _threadsUnsupported = false;

  bool get _supportsThreads =>
      _saved?.containsKey(_downloadThreadsKey) ?? false;

  Map<String, Object?> get _draft => {
        ..._switches,
        'globalUpdateInterval': double.tryParse(_interval.text.trim()),
        'maxSourcesInParallel': int.tryParse(_parallel.text.trim()),
        if (_supportsThreads)
          _downloadThreadsKey: int.tryParse(_threads.text.trim()),
        'autoDownloadNewChaptersLimit':
            int.tryParse(_downloadLimit.text.trim()),
      };

  Map<String, Object?> get _changes {
    final saved = _saved;
    if (saved == null) return {};
    return {
      for (final entry in _draft.entries)
        if (entry.value != saved[entry.key]) entry.key: entry.value,
    };
  }

  @override
  void initState() {
    super.initState();
    _service.addListener(_connectionChanged);
    _connectionChanged();
  }

  @override
  void dispose() {
    _service.removeListener(_connectionChanged);
    _interval.dispose();
    _parallel.dispose();
    _threads.dispose();
    _downloadLimit.dispose();
    super.dispose();
  }

  void _connectionChanged() {
    final client = _service.status.connected ? _service.client : null;
    if (client == _client) return;
    setState(() {
      _client = client;
      _connectionVersion++;
      _saved = null;
      _pending = null;
      _loadError = null;
      _threadsUnsupported = false;
    });
    if (client != null) _load();
  }

  bool _isCurrent(int version) =>
      mounted && version == _connectionVersion && _client != null;

  void _notify(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Map<String, Object> _readSettings(Object? data) {
    final settings = data as Map<String, dynamic>;
    return {
      for (final key in [..._downloadSwitches.keys, ..._updateSwitches.keys])
        key: settings[key] as bool,
      'globalUpdateInterval':
          (settings['globalUpdateInterval'] as num).toDouble(),
      'maxSourcesInParallel': settings['maxSourcesInParallel'] as int,
      if (settings[_downloadThreadsKey] case final int threads)
        _downloadThreadsKey: threads,
      'autoDownloadNewChaptersLimit':
          settings['autoDownloadNewChaptersLimit'] as int,
    };
  }

  void _applySettings(Map<String, Object> settings) {
    final interval = settings['globalUpdateInterval'] as double;
    _interval.text = interval == interval.truncateToDouble()
        ? interval.toStringAsFixed(0)
        : interval.toString();
    _parallel.text = settings['maxSourcesInParallel'].toString();
    _threads.text = settings[_downloadThreadsKey]?.toString() ?? '';
    _downloadLimit.text = settings['autoDownloadNewChaptersLimit'].toString();
    setState(() {
      _saved = settings;
      _switches = {
        for (final key in [..._downloadSwitches.keys, ..._updateSwitches.keys])
          key: settings[key] as bool,
      };
      _loadError = null;
    });
  }

  Future<Map<String, dynamic>> _querySettings(
    SuwayomiClient client,
    bool includeThreads,
  ) {
    return client.execute(
      'query ServerSettings { settings { ${_fields(includeThreads)} } }',
    );
  }

  Future<void> _load({bool notify = false}) async {
    final client = _client;
    if (client == null || _pending != null) return;
    final version = _connectionVersion;
    setState(() {
      _pending = '正在加载设置';
      _loadError = null;
    });
    try {
      Map<String, dynamic> data;
      try {
        data = await _querySettings(client, !_threadsUnsupported);
      } catch (error) {
        if (_threadsUnsupported || !_unknownDownloadThreads(error)) rethrow;
        if (!_isCurrent(version)) return;
        data = await _querySettings(client, false);
      }
      if (!_isCurrent(version)) return;
      _applySettings(_readSettings(data['settings']));
      if (notify) _notify('设置已刷新');
    } catch (error) {
      if (!_isCurrent(version)) return;
      if (_saved == null) {
        setState(() => _loadError = '无法加载服务器设置：$error');
      } else {
        _notify('刷新失败：$error');
      }
    } finally {
      if (_isCurrent(version)) setState(() => _pending = null);
    }
  }

  Future<bool> _confirm(
    String title,
    String message,
    String action, {
    bool destructive = false,
  }) async {
    final version = _connectionVersion;
    final confirmed = await showBlurredDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final colors = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            FilledButton(
              style: destructive
                  ? FilledButton.styleFrom(
                      backgroundColor: colors.error,
                      foregroundColor: colors.onError,
                    )
                  : null,
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(action),
            ),
          ],
        );
      },
    );
    return confirmed == true && _isCurrent(version) && _pending == null;
  }

  Future<void> _refresh() async {
    if (_changes.isNotEmpty &&
        !await _confirm('刷新服务器设置？', '刷新后将丢弃尚未保存的修改。', '刷新')) {
      return;
    }
    if (!mounted) return;
    await _load(notify: true);
  }

  Future<void> _save() async {
    final client = _client;
    final changes = _changes;
    if (client == null || _pending != null || changes.isEmpty) return;
    final version = _connectionVersion;
    setState(() => _pending = '正在保存设置');
    try {
      Future<Map<String, Object>> save(bool includeThreads) async {
        final data = await client.execute(
          'mutation SaveServerSettings(\$input: SetSettingsInput!) { '
          'setSettings(input: \$input) { settings { ${_fields(includeThreads)} } } }',
          variables: {
            'input': {'settings': changes}
          },
        );
        final payload = data['setSettings'] as Map<String, dynamic>;
        return _readSettings(payload['settings']);
      }

      Map<String, Object> saved;
      var skippedThreads = false;
      try {
        saved = await save(_supportsThreads);
      } catch (error) {
        if (!_supportsThreads || !_unknownDownloadThreads(error)) rethrow;
        if (!_isCurrent(version)) return;
        skippedThreads = changes.containsKey(_downloadThreadsKey);
        changes.remove(_downloadThreadsKey);
        saved = changes.isEmpty
            ? _readSettings((await _querySettings(client, false))['settings'])
            : await save(false);
        if (!_isCurrent(version)) return;
        _threadsUnsupported = true;
      }
      if (!_isCurrent(version)) return;
      if (changes.entries.any((entry) => saved[entry.key] != entry.value)) {
        setState(() => _saved = saved);
        _notify('服务器未应用部分修改，请检查账户权限或设置取值。');
      } else {
        _applySettings(saved);
        if (changes.isNotEmpty) {
          _notify(skippedThreads ? '其他服务器设置已保存' : '服务器设置已保存');
        }
      }
    } catch (error) {
      if (_isCurrent(version)) _notify('保存失败：$error');
    } finally {
      if (_isCurrent(version)) setState(() => _pending = null);
    }
  }

  Future<void> _clear(_Cleanup action) async {
    if (!await _confirm(action.label, action.description, '确认清理',
        destructive: true)) {
      return;
    }
    final client = _client;
    if (client == null) return;
    final version = _connectionVersion;
    setState(() => _pending = '正在${action.label}');
    try {
      final cookies = action == _Cleanup.cookies;
      final data = await client.execute(
        cookies ? _clearCookiesMutation : _clearImagesMutation,
        variables: {'input': action.input},
      );
      if (!_isCurrent(version)) return;
      final payload =
          data[cookies ? 'clearCookiesAndCache' : 'clearCachedImages'] as Map?;
      if (payload == null) {
        _notify('服务器未返回清理结果。');
      } else if (action.input.entries.any(
        (entry) => entry.value && payload[entry.key] != true,
      )) {
        _notify('部分缓存未能清理，请稍后重试。');
      } else {
        _notify('${action.label}完成');
      }
    } catch (error) {
      if (_isCurrent(version)) _notify('清理失败：$error');
    } finally {
      if (_isCurrent(version)) setState(() => _pending = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pending;
    final enabled = _client != null && pending == null;
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      appBar: AppBar(
        title: const Text('服务器设置'),
        actions: [
          IconButton(
            tooltip: '刷新服务器设置',
            onPressed: enabled ? _refresh : null,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _client == null
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.cloud_off_outlined, size: 48),
                    SizedBox(height: 12),
                    Text(
                      '尚未连接 Suwayomi 服务器。连接后即可管理更新、下载和缓存。',
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            )
          : Column(
              children: [
                if (pending != null)
                  LinearProgressIndicator(semanticsLabel: pending),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    children: [
                      _section(
                        context,
                        '更新与下载策略',
                        _saved != null
                            ? _policyForm(context, enabled)
                            : [
                                Text(_loadError ?? '正在加载服务器设置…'),
                                if (_loadError != null)
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: TextButton(
                                      onPressed: enabled ? _refresh : null,
                                      child: const Text('重试'),
                                    ),
                                  ),
                              ],
                      ),
                      const SizedBox(height: 12),
                      _section(context, '缓存与存储清理', [
                        for (final action in _Cleanup.values)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(action.icon),
                            title: Text(action.label),
                            trailing: pending == '正在${action.label}'
                                ? const SizedBox.square(
                                    dimension: 20,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                : const Icon(Icons.chevron_right),
                            enabled: enabled,
                            onTap: enabled ? () => _clear(action) : null,
                          ),
                      ]),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  List<Widget> _policyForm(BuildContext context, bool enabled) {
    const presets = [0, 6, 12, 24, 48];
    final draft = _draft;
    final interval = draft['globalUpdateInterval'] as double?;
    final parallel = draft['maxSourcesInParallel'] as int?;
    final threads = draft[_downloadThreadsKey] as int?;
    final limit = draft['autoDownloadNewChaptersLimit'] as int?;
    final intervalValid = interval != null &&
        interval.isFinite &&
        (interval == 0 || interval >= 6);
    final parallelValid = parallel != null && parallel >= 1 && parallel <= 50;
    final threadsValid =
        !_supportsThreads || (threads != null && threads >= 1 && threads <= 64);
    final limitValid = limit != null && limit >= 0 && limit <= 2147483647;
    final dirty = _changes.isNotEmpty;
    return [
      for (final entry in _downloadSwitches.entries)
        _switch(entry.key, entry.value, enabled),
      const SizedBox(height: 8),
      _numberField(
        _downloadLimit,
        '每次自动下载的新章节上限',
        '0 表示不限',
        enabled: enabled,
        valid: limitValid,
        error: '请输入 0 至 2147483647 的整数',
      ),
      const SizedBox(height: 12),
      if (_supportsThreads)
        _boundedNumber(
          _threads,
          '下载线程数',
          threads,
          64,
          enabled: enabled,
          valid: threadsValid,
        )
      else
        Text(
          '更新后端 JAR 后可启用线程数调节',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
        ),
      const Divider(height: 32),
      _numberField(
        _interval,
        '定时全局更新间隔',
        '0 表示关闭，启用时至少 6 小时',
        suffix: '小时',
        enabled: enabled,
        valid: intervalValid,
        error: '请输入 0 或至少 6 小时',
        decimal: true,
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final hours in presets)
            ChoiceChip(
              label: Text(hours == 0 ? '关闭' : '${hours}h'),
              selected: interval == hours,
              onSelected: enabled
                  ? (_) => setState(() => _interval.text = '$hours')
                  : null,
            ),
        ],
      ),
      const SizedBox(height: 12),
      _boundedNumber(
        _parallel,
        '同时下载数',
        parallel,
        50,
        enabled: enabled,
        valid: parallelValid,
      ),
      const SizedBox(height: 8),
      for (final entry in _updateSwitches.entries)
        _switch(entry.key, entry.value, enabled),
      const SizedBox(height: 12),
      Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton.icon(
            icon: const Icon(Icons.save_outlined),
            label: Text(_pending == '正在保存设置' ? '正在保存…' : '保存设置'),
            onPressed: enabled &&
                    dirty &&
                    intervalValid &&
                    parallelValid &&
                    threadsValid &&
                    limitValid
                ? _save
                : null,
          ),
          if (dirty)
            Text(
              '有未保存的修改',
              style: TextStyle(color: Theme.of(context).colorScheme.primary),
            ),
        ],
      ),
    ];
  }

  Widget _boundedNumber(
    TextEditingController controller,
    String label,
    int? value,
    int max, {
    required bool enabled,
    required bool valid,
  }) {
    return Column(
      children: [
        _numberField(
          controller,
          label,
          null,
          enabled: enabled,
          valid: valid,
          error: '请输入 1 至 $max 的整数',
        ),
        Slider(
          value: (value ?? 1).clamp(1, max).toDouble(),
          min: 1,
          max: max.toDouble(),
          divisions: max - 1,
          semanticFormatterCallback: (value) => '$label：${value.round()}',
          onChanged: enabled
              ? (value) => setState(() => controller.text = '${value.round()}')
              : null,
        ),
      ],
    );
  }

  Widget _switch(String key, String label, bool enabled) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      value: _switches[key]!,
      onChanged:
          enabled ? (value) => setState(() => _switches[key] = value) : null,
    );
  }

  Widget _numberField(
    TextEditingController controller,
    String label,
    String? hint, {
    required bool enabled,
    required bool valid,
    required String error,
    String? suffix,
    bool decimal = false,
  }) {
    return TextField(
      controller: controller,
      enabled: enabled,
      keyboardType: TextInputType.numberWithOptions(decimal: decimal),
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        border: const OutlineInputBorder(),
        labelText: label,
        helperText: valid ? hint : null,
        errorText: valid ? null : error,
        suffixText: suffix,
      ),
    );
  }

  Widget _section(BuildContext context, String title, List<Widget> children) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }
}
