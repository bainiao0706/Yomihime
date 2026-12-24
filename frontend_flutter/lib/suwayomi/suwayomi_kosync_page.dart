import 'package:flutter/material.dart';

import '../utils/show_blurred_dialog.dart';
import 'suwayomi_client.dart';
import 'suwayomi_service.dart';

const _statusFields = 'isLoggedIn serverAddress username';
const _checksum = 'koreaderSyncChecksumMethod';
const _forward = 'koreaderSyncStrategyForward';
const _backward = 'koreaderSyncStrategyBackward';
const _tolerance = 'koreaderSyncPercentageTolerance';
const _settingsFields = '$_checksum $_forward $_backward $_tolerance';

const _accountQuery = 'query { koSyncStatus { $_statusFields } }';
const _settingsQuery = 'query { userSettings { $_settingsFields } }';
const _connectMutation = '''
  mutation ConnectKoSync(\$input: ConnectKoSyncAccountInput!) {
    connectKoSyncAccount(input: \$input) { message status { $_statusFields } }
  }
''';
const _logoutMutation = '''
  mutation LogoutKoSync {
    logoutKoSyncAccount(input: {}) { status { $_statusFields } }
  }
''';
const _settingsMutation = '''
  mutation SaveKoSyncSettings(\$input: SetUserSettingsInput!) {
    setUserSettings(input: \$input) { userSettings { $_settingsFields } }
  }
''';

const _strategies = {
  'PROMPT': '询问',
  'KEEP_LOCAL': '保留本地进度',
  'KEEP_REMOTE': '采用远端进度',
  'DISABLED': '关闭',
};

class SuwayomiKoSyncPage extends StatefulWidget {
  const SuwayomiKoSyncPage({super.key});

  @override
  State<SuwayomiKoSyncPage> createState() => _SuwayomiKoSyncPageState();
}

class _SuwayomiKoSyncPageState extends State<SuwayomiKoSyncPage> {
  final _service = SuwayomiService.instance;
  final _accountForm = GlobalKey<FormState>();
  final _address = TextEditingController(text: 'https://sync.koreader.rocks/');
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _toleranceInput = TextEditingController();
  Map<String, dynamic>? _settings;
  bool? _connected;
  bool _busy = false;
  String? _accountError;
  String? _settingsError;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _address.dispose();
    _username.dispose();
    _password.dispose();
    _toleranceInput.dispose();
    super.dispose();
  }

  bool _isCurrent(SuwayomiClient client) =>
      mounted && identical(client, _service.client);

  void _notice(String message) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _run(
    String failure,
    Future<void> Function(SuwayomiClient client) action,
  ) async {
    if (_busy) return;
    final client = _service.client;
    setState(() => _busy = true);
    try {
      await action(client);
    } catch (_) {
      if (_isCurrent(client)) _notice(failure);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _readStatus(Map<String, dynamic> status) {
    _connected = status['isLoggedIn'] as bool;
    if (status['serverAddress'] case final String address) {
      _address.text = address;
    }
    if (status['username'] case final String username) {
      _username.text = username;
    }
  }

  void _readSettings(Map<String, dynamic> settings) {
    _settings = settings;
    _toleranceInput.text = settings[_tolerance].toString();
  }

  Future<void> _refresh() => _run('刷新失败', (client) async {
        final (account, settings) = await (
          _load(client, _accountQuery, 'koSyncStatus'),
          _load(client, _settingsQuery, 'userSettings'),
        ).wait;
        if (!_isCurrent(client)) return;
        setState(() {
          _accountError = account == null ? '无法获取连接状态' : null;
          _settingsError = settings == null ? '无法读取同步设置' : null;
          if (account != null) _readStatus(account);
          if (settings != null) _readSettings(settings);
        });
      });

  Future<Map<String, dynamic>?> _load(
    SuwayomiClient client,
    String query,
    String field,
  ) async {
    try {
      final data = await client.execute(query);
      return data[field] as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> _connect() async {
    if (!_accountForm.currentState!.validate()) return;
    await _run('连接账号失败，请检查服务器地址和账号信息', (client) async {
      final data = await client.execute(
        _connectMutation,
        variables: {
          'input': {
            'serverAddress': _address.text.trim(),
            'username': _username.text.trim(),
            'password': _password.text,
          },
        },
      );
      if (!_isCurrent(client)) return;
      final payload = data['connectKoSyncAccount'] as Map<String, dynamic>;
      setState(() {
        _readStatus(payload['status'] as Map<String, dynamic>);
        _accountError = null;
        if (_connected == true) _password.clear();
      });
      _notice(_connected == true
          ? '已连接 KoSync 账号'
          : payload['message'] as String? ?? '连接账号失败');
    });
  }

  Future<void> _logout() async {
    final client = _service.client;
    final confirmed = await showBlurredDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('退出 KoSync 连接？'),
        content: const Text('退出后将暂停此账号的 KOReader 阅读进度同步。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('退出连接'),
          ),
        ],
      ),
    );
    if (confirmed != true || !_isCurrent(client)) return;
    await _run('退出连接失败', (client) async {
      final data = await client.execute(_logoutMutation);
      if (!_isCurrent(client)) return;
      final payload = data['logoutKoSyncAccount'] as Map<String, dynamic>;
      setState(() {
        _readStatus(payload['status'] as Map<String, dynamic>);
        _accountError = null;
        _password.clear();
      });
      _notice('已退出 KoSync 连接');
    });
  }

  Future<void> _saveSetting(String field, Object value) =>
      _run('保存同步设置失败', (client) async {
        final data = await client.execute(
          _settingsMutation,
          variables: {
            'input': {
              'userSettings': {field: value},
            },
          },
        );
        if (!_isCurrent(client)) return;
        final payload = data['setUserSettings'] as Map<String, dynamic>;
        final settings = payload['userSettings'] as Map<String, dynamic>;
        setState(() {
          _settings = settings;
          if (field == _tolerance) {
            _toleranceInput.text = settings[_tolerance].toString();
          }
        });
      });

  void _saveTolerance() {
    final value = double.tryParse(_toleranceInput.text.trim());
    if (value == null || !value.isFinite || value < 1e-15 || value > 1) {
      _notice('请输入 1e-15 到 1 之间的进度容差');
      return;
    }
    _saveSetting(_tolerance, value);
  }

  Widget _account() {
    final connected = _connected == true;
    final editable = !_busy && !connected;
    final status = switch ((_accountError, _connected)) {
      (final String error, _) => error,
      (_, true) => '已连接',
      (_, false) => '未连接',
      _ => '正在检查连接',
    };
    final colors = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final isDark = colors.brightness == Brightness.dark;
    final (background, foreground) = _accountError != null
        ? (colors.errorContainer, colors.onErrorContainer)
        : connected
            ? (isDark
                ? (const Color(0xff103c29), const Color(0xffa4f4c3))
                : (const Color(0xffd0f8de), const Color(0xff075631)))
            : (colors.surfaceContainerHighest, colors.onSurfaceVariant);
    return Form(
      key: _accountForm,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: isDark ? .18 : .10),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(Icons.sync_outlined, size: 17, color: colors.primary),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '同步账号',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: background,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: foreground,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        status,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: foreground,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Divider(
            height: 1,
            color: colors.outlineVariant.withValues(alpha: .35),
          ),
          const SizedBox(height: 14),
          TextFormField(
            controller: _address,
            readOnly: !editable,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: '服务器地址',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            validator: (text) {
              final uri = Uri.tryParse(text?.trim() ?? '');
              if (uri == null ||
                  !(uri.isScheme('http') || uri.isScheme('https')) ||
                  uri.host.isEmpty) {
                return '请输入有效的 HTTP 或 HTTPS 地址';
              }
              return null;
            },
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _username,
            readOnly: !editable,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: '用户名',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            validator: (text) =>
                text?.trim().isNotEmpty == true ? null : '请输入用户名',
          ),
          if (!connected) ...[
            const SizedBox(height: 12),
            TextFormField(
              controller: _password,
              enabled: !_busy,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: '密码',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              validator: (text) => text?.isNotEmpty == true ? null : '请输入密码',
              onFieldSubmitted: (_) => _connect(),
            ),
          ],
          const SizedBox(height: 16),
          if (connected)
            OutlinedButton.icon(
              onPressed: _busy ? null : _logout,
              icon: const Icon(Icons.link_off, size: 18),
              label: const Text('退出连接'),
            )
          else
            FilledButton.icon(
              onPressed: editable ? _connect : null,
              icon: const Icon(Icons.link, size: 18),
              label: const Text('连接账号'),
            ),
        ],
      ),
    );
  }

  Widget _settingMenu(
    String field,
    String label,
    Map<String, String> options,
  ) {
    final value = _settings?[field] as String?;
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          isExpanded: true,
          isDense: true,
          value: options.containsKey(value) ? value : null,
          items: [
            for (final option in options.entries)
              DropdownMenuItem(value: option.key, child: Text(option.value)),
          ],
          onChanged: _busy
              ? null
              : (value) {
                  if (value != null) _saveSetting(field, value);
                },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('KOReader 同步'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _busy ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_busy) const LinearProgressIndicator(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: Builder(
                      builder: (context) {
                        final colors = theme.colorScheme;
                        final isAmoled = colors.surface == Colors.black;
                        final isDark = colors.brightness == Brightness.dark;
                        final shape = RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                          side: BorderSide(
                            color: colors.outlineVariant.withValues(
                              alpha: isAmoled ? .62 : .42,
                            ),
                          ),
                        );
                        final cardColor = isAmoled
                            ? const Color(0xFF0B0B0E)
                            : colors.surfaceContainerLow;
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Card(
                              margin: EdgeInsets.zero,
                              elevation: 0,
                              color: cardColor,
                              shape: shape,
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: _account(),
                              ),
                            ),
                            const SizedBox(height: 12),
                            Card(
                              margin: EdgeInsets.zero,
                              elevation: 0,
                              color: cardColor,
                              shape: shape,
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Row(
                                      children: [
                                        Container(
                                          width: 30,
                                          height: 30,
                                          decoration: BoxDecoration(
                                            color: colors.primary.withValues(
                                              alpha: isDark ? .18 : .10,
                                            ),
                                            borderRadius:
                                                BorderRadius.circular(9),
                                          ),
                                          child: Icon(
                                            Icons.tune_outlined,
                                            size: 17,
                                            color: colors.primary,
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Text(
                                          '同步设置',
                                          style: theme.textTheme.titleMedium
                                              ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    Divider(
                                      height: 1,
                                      color: colors.outlineVariant
                                          .withValues(alpha: .35),
                                    ),
                                    const SizedBox(height: 14),
                                    if (_settingsError case final error?)
                                      Padding(
                                        padding:
                                            const EdgeInsets.only(bottom: 12),
                                        child: Text(
                                          error,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                            color: colors.error,
                                          ),
                                        ),
                                      ),
                                    if (_settings != null) ...[
                                      _settingMenu(_checksum, '校验方式', const {
                                        'BINARY': '文件内容',
                                        'FILENAME': '文件名',
                                      }),
                                      const SizedBox(height: 12),
                                      _settingMenu(
                                        _forward,
                                        '远端进度较新时',
                                        _strategies,
                                      ),
                                      const SizedBox(height: 12),
                                      _settingMenu(
                                        _backward,
                                        '远端进度较旧时',
                                        _strategies,
                                      ),
                                      const SizedBox(height: 12),
                                      TextField(
                                        controller: _toleranceInput,
                                        enabled: !_busy,
                                        keyboardType: const TextInputType
                                            .numberWithOptions(
                                          decimal: true,
                                          signed: true,
                                        ),
                                        decoration: InputDecoration(
                                          labelText: '进度容差',
                                          helperText:
                                              '使用 0–1 的比例，例如 0.05 表示 5%',
                                          border: const OutlineInputBorder(),
                                          isDense: true,
                                          suffixIcon: IconButton(
                                            tooltip: '保存进度容差',
                                            onPressed:
                                                _busy ? null : _saveTolerance,
                                            icon: const Icon(Icons.check),
                                          ),
                                        ),
                                        onSubmitted: (_) => _saveTolerance(),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
