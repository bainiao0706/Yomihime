import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/windows_webview.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';

/// Renders all CatalogueSource filters/categories declared inside an extension APK.
class SuwayomiSourceFilterDrawer extends StatefulWidget {
  const SuwayomiSourceFilterDrawer({
    super.key,
    required this.sourceName,
    required this.filters,
    required this.onApply,
    required this.onReset,
  });

  final String sourceName;
  final List<SuwayomiFilterItem> filters;
  final VoidCallback onApply;
  final VoidCallback onReset;

  @override
  State<SuwayomiSourceFilterDrawer> createState() =>
      _SuwayomiSourceFilterDrawerState();
}

class _SuwayomiSourceFilterDrawerState
    extends State<SuwayomiSourceFilterDrawer> {
  int _resetGeneration = 0;

  int get _totalModified =>
      widget.filters.fold<int>(0, (sum, f) => sum + f.modifiedCount);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: cs.surface,
        surfaceTintColor: Colors.transparent,
        title: Text('${widget.sourceName} · 分类与筛选'),
        actions: [
          if (_totalModified > 0)
            TextButton(
              onPressed: () {
                for (final f in widget.filters) {
                  f.reset();
                }
                setState(() => _resetGeneration++);
                widget.onReset();
              },
              child: const Text('重置'),
            ),
        ],
      ),
      body: widget.filters.isEmpty
          ? const Center(child: Text('该插件未定义分类或筛选器'))
          : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                for (final item in widget.filters)
                  _buildFilterItem(context, item, 'root-${item.position}'),
              ],
            ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          decoration: BoxDecoration(
            color: cs.surface,
            border: Border(top: BorderSide(color: cs.outlineVariant, width: 0.6)),
          ),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () {
                    for (final f in widget.filters) {
                      f.reset();
                    }
                    setState(() => _resetGeneration++);
                    widget.onReset();
                    Navigator.of(context).pop();
                  },
                  child: const Text('重置并恢复热门'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  icon: const Icon(Icons.filter_alt_outlined, size: 18),
                  label: Text(
                    _totalModified > 0 ? '应用筛选 ($_totalModified)' : '按当前分类拉取',
                  ),
                  onPressed: () {
                    widget.onApply();
                    Navigator.of(context).pop();
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFilterItem(
    BuildContext context,
    SuwayomiFilterItem item,
    String keyPrefix,
  ) {
    final cs = Theme.of(context).colorScheme;
    switch (item.typeName) {
      case 'HeaderFilter':
        if (item.name.trim().isEmpty) return const SizedBox(height: 6);
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 4),
          child: Text(
            item.name,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: cs.primary,
                  fontWeight: FontWeight.w600,
                ),
          ),
        );
      case 'SeparatorFilter':
        return const Divider(height: 16);
      case 'SelectFilter':
        if (item.values.isEmpty) return const SizedBox.shrink();
        final safeVal = item.selectState.clamp(0, item.values.length - 1);
        return ListTile(
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          title: Text(item.name),
          trailing: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 210),
            child: DropdownButton<int>(
              isExpanded: true,
              value: safeVal,
              underline: const SizedBox.shrink(),
              items: [
                for (var i = 0; i < item.values.length; i++)
                  DropdownMenuItem<int>(
                    value: i,
                    child: Text(
                      item.values[i],
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (v) {
                if (v == null) return;
                setState(() => item.selectState = v);
              },
            ),
          ),
        );
      case 'SortFilter':
        if (item.values.isEmpty) return const SizedBox.shrink();
        final cur = item.sortState ??
            item.defaultSort ??
            const SuwayomiSortSelection(index: 0, ascending: false);
        final safeIdx = cur.index.clamp(0, item.values.length - 1);
        return ListTile(
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          title: Text(item.name),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 155),
                child: DropdownButton<int>(
                  isExpanded: true,
                  value: safeIdx,
                  underline: const SizedBox.shrink(),
                  items: [
                    for (var i = 0; i < item.values.length; i++)
                      DropdownMenuItem<int>(
                        value: i,
                        child: Text(
                          item.values[i],
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    setState(() {
                      item.sortState = SuwayomiSortSelection(
                        index: v,
                        ascending: cur.ascending,
                      );
                    });
                  },
                ),
              ),
              IconButton(
                tooltip: cur.ascending ? '切换为降序' : '切换为升序',
                icon: Icon(
                  cur.ascending ? Icons.arrow_upward : Icons.arrow_downward,
                  size: 18,
                ),
                onPressed: () {
                  setState(() {
                    item.sortState = SuwayomiSortSelection(
                      index: safeIdx,
                      ascending: !cur.ascending,
                    );
                  });
                },
              ),
            ],
          ),
        );
      case 'CheckBoxFilter':
        return CheckboxListTile(
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          title: Text(item.name),
          value: item.checkBoxState,
          onChanged: (v) {
            if (v == null) return;
            setState(() => item.checkBoxState = v);
          },
        );
      case 'TriStateFilter':
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  item.name,
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              Wrap(
                spacing: 4,
                children: [
                  for (final st in SuwayomiTriState.values)
                    ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(
                        st.label,
                        style: const TextStyle(fontSize: 11),
                      ),
                      selected: item.triState == st,
                      onSelected: (_) => setState(() => item.triState = st),
                    ),
                ],
              ),
            ],
          ),
        );
      case 'TextFilter':
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: TextFormField(
            key: ValueKey('tf-$_resetGeneration-$keyPrefix'),
            initialValue: item.textState,
            decoration: InputDecoration(
              isDense: true,
              labelText: item.name,
              border: const OutlineInputBorder(),
            ),
            onChanged: (v) => item.textState = v,
          ),
        );
      case 'GroupFilter':
        final mod = item.modifiedCount;
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 4),
          child: ExpansionTile(
            title: Text(
              mod > 0 ? '${item.name} (已选 $mod)' : item.name,
              style: TextStyle(
                fontSize: 14,
                fontWeight: mod > 0 ? FontWeight.w600 : FontWeight.normal,
                color: mod > 0 ? cs.primary : null,
              ),
            ),
            children: [
              for (final child in item.children)
                _buildFilterItem(
                  context,
                  child,
                  '$keyPrefix-${child.position}',
                ),
            ],
          ),
        );
      default:
        return const SizedBox.shrink();
    }
  }
}

/// Reads and configures all settings declared inside an extension APK
/// (ConfigurableSource preferences, built-in login fields, and site WebView/Cookie login).
class SuwayomiSourceSettingsPage extends StatefulWidget {
  const SuwayomiSourceSettingsPage({super.key, required this.source});

  final SuwayomiSource source;

  @override
  State<SuwayomiSourceSettingsPage> createState() =>
      _SuwayomiSourceSettingsPageState();
}

class _SuwayomiSourceSettingsPageState
    extends State<SuwayomiSourceSettingsPage> {
  final service = SuwayomiService.instance;
  late SuwayomiSource _source = widget.source;
  List<SuwayomiSourcePreference> _preferences = [];
  List<SuwayomiSourceCookie> _cookies = [];
  bool _loading = true;
  bool _saving = false;
  bool _changed = false;
  String? _notice;
  String? _error;
  Timer? _cookiePollTimer;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _cookiePollTimer?.cancel();
    _cookiePollTimer = null;
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final (src, prefs) =
          await service.client.getSourcePreferences(_source.id);
      final cookies = await service.client.getSourceCookies(_source.id);
      if (!mounted) return;
      setState(() {
        _source = src;
        _preferences = prefs;
        _cookies = cookies;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _applyPrefChange({
    required int position,
    SuwayomiSourcePreference? target,
    bool? switchState,
    bool? checkBoxState,
    String? editTextState,
    String? listState,
    List<String>? multiSelectState,
  }) async {
    final targetPref =
        target ?? _preferences.where((p) => p.position == position).firstOrNull;
    setState(() {
      _saving = true;
      _error = null;
      _notice = null;
    });
    try {
      final updated = await service.client.updateSourcePreference(
        sourceId: _source.id,
        position: position,
        key: targetPref?.key,
        preferenceType: targetPref?.typeName,
        switchState: switchState,
        checkBoxState: checkBoxState,
        editTextState: editTextState,
        listState: listState,
        multiSelectState: multiSelectState,
      );
      _changed = true;
      if (!mounted) return;
      final isAsyncLogin = targetPref != null &&
          targetPref.isLoginRelated &&
          (editTextState != null || switchState == true);
      setState(() {
        _preferences = updated;
        _notice = isAsyncLogin
            ? '已提交插件配置；若插件正在后台执行登录校验，状态将在数秒后自动刷新'
            : '已保存插件配置并重载图源实例';
      });
      if (isAsyncLogin) {
        final client = service.client;
        Future.delayed(const Duration(milliseconds: 2500), () async {
          if (!mounted || !identical(client, service.client)) return;
          try {
            final (src, prefs) =
                await client.getSourcePreferences(_source.id);
            if (!mounted || !identical(client, service.client)) return;
            setState(() {
              _source = src;
              _preferences = prefs;
            });
          } catch (_) {}
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '保存失败：$e');
    }
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _editTextPref(SuwayomiSourcePreference pref) async {
    final isMultiline = pref.isMultilineText;
    final ctrl = TextEditingController(
      text: pref.stringValue ?? pref.defaultString ?? '',
    );
    var obscure = pref.isSensitiveText;
    String? result;
    try {
      result = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(pref.dialogTitle?.trim().isNotEmpty == true
              ? pref.dialogTitle!
              : pref.title),
          content: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if ((pref.dialogMessage?.trim().isNotEmpty ?? false) ||
                    (pref.summary?.trim().isNotEmpty ?? false)) ...[
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 200),
                    child: SingleChildScrollView(
                      child: SelectableText(
                        (pref.dialogMessage?.trim().isNotEmpty ?? false)
                            ? pref.dialogMessage!.trim()
                            : pref.displaySubtitle,
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: ctrl,
                  obscureText: obscure,
                  keyboardType: isMultiline && !obscure
                      ? TextInputType.multiline
                      : TextInputType.text,
                  maxLines: obscure ? 1 : (isMultiline ? 8 : 3),
                  minLines: obscure ? 1 : (isMultiline ? 4 : 1),
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    labelText: pref.title,
                    alignLabelWithHint: isMultiline && !obscure,
                    suffixIcon: (pref.isSensitiveText || isMultiline)
                        ? IconButton(
                            tooltip: obscure ? '显示内容' : '隐藏内容',
                            icon: Icon(obscure
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined),
                            onPressed: () =>
                                setDialogState(() => obscure = !obscure),
                          )
                        : null,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            if (pref.defaultString != null)
              TextButton(
                onPressed: () => ctrl.text = pref.defaultString!,
                child: const Text('恢复默认'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    } finally {
      ctrl.dispose();
    }
    if (result != null) {
      await _applyPrefChange(
        position: pref.position,
        target: pref,
        editTextState: result,
      );
    }
  }

  Future<void> _editListPref(SuwayomiSourcePreference pref) async {
    var selected = pref.stringValue ?? pref.defaultString;
    final count = pref.entries.length < pref.entryValues.length
        ? pref.entries.length
        : pref.entryValues.length;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(pref.title),
          content: SizedBox(
            width: 400,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: count,
                itemBuilder: (_, idx) {
                  final val = pref.entryValues[idx];
                  return RadioListTile<String>(
                    title: Text(pref.entries[idx]),
                    subtitle: val != pref.entries[idx]
                        ? Text(val, style: const TextStyle(fontSize: 11))
                        : null,
                    value: val,
                    groupValue: selected,
                    onChanged: (v) {
                      setDialogState(() => selected = v);
                      Navigator.pop(ctx, v);
                    },
                  );
                },
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
          ],
        ),
      ),
    );
    if (result != null) {
      await _applyPrefChange(
        position: pref.position,
        target: pref,
        listState: result,
      );
    }
  }

  Future<void> _editMultiSelectPref(SuwayomiSourcePreference pref) async {
    final chosen = Set<String>.from(pref.multiValues);
    final count = pref.entries.length < pref.entryValues.length
        ? pref.entries.length
        : pref.entryValues.length;
    final result = await showDialog<List<String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(pref.dialogTitle?.trim().isNotEmpty == true
              ? pref.dialogTitle!
              : pref.title),
          content: SizedBox(
            width: 400,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: count,
                itemBuilder: (_, idx) {
                  final val = pref.entryValues[idx];
                  final checked = chosen.contains(val);
                  return CheckboxListTile(
                    title: Text(pref.entries[idx]),
                    value: checked,
                    onChanged: (b) {
                      setDialogState(() {
                        if (b == true) {
                          chosen.add(val);
                        } else {
                          chosen.remove(val);
                        }
                      });
                    },
                  );
                },
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, chosen.toList()),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (result != null) {
      await _applyPrefChange(
        position: pref.position,
        target: pref,
        multiSelectState: result,
      );
    }
  }

  String _cleanNullBytes(String s) {
    final units = s.codeUnits.where((c) => c != 0).toList();
    return String.fromCharCodes(units).trim();
  }

  bool _domainMatchesHost(String host, String cookieDomain) {
    final h = host.toLowerCase();
    final d = cookieDomain.toLowerCase().replaceFirst(RegExp(r'^\.+'), '');
    if (h.isEmpty || d.isEmpty) return false;
    return h == d || h.endsWith('.$d') || d.endsWith('.$h');
  }

  Future<void> _openWebViewLogin() async {
    final loginUrl = _source.loginUrl;
    if (loginUrl == null) return;
    if (!Platform.isWindows || !(await isWindowsWebViewAvailable())) {
      if (!mounted) return;
      setState(() => _error = '未检测到 Windows Edge WebView2 运行时，请使用「手动配置 Cookie」');
      return;
    }

    setState(() {
      _error = null;
      _notice = '已打开登录窗口，请在网页完成登录；关闭登录窗口后将自动同步 Cookie 到后端…';
    });

    try {
      final host = Uri.parse(loginUrl).host;
      final proxy = sanitizeWebViewProxy(await getProxy());
      final userDataFolder = '${App.dataPath}\\webview';
      ensureWebViewDataFolder(userDataFolder);
      var lastUrl = loginUrl;
      final customUa = service.customUserAgent.trim();
      final wv = await WindowsWebViewWindow.open(
        url: loginUrl,
        userDataFolder: userDataFolder,
        title: '${_source.name} - 登录完成后直接关闭此窗口即可同步',
        proxy: proxy,
        userAgent: customUa.isNotEmpty ? customUa : null,
        onUrlChanged: (u) {
          if (u.startsWith('http://') || u.startsWith('https://')) {
            lastUrl = u;
          }
        },
      );
      var latestCookies = <Map<String, dynamic>>[];
      var polling = false;
      final client = service.client;

      Future<void> pollCookies() async {
        if (polling || wv.isClosed) return;
        polling = true;
        try {
          final seen = <String>{};
          final collected = <Map<String, dynamic>>[];
          final urls = <String>{loginUrl, lastUrl};
          for (final targetUrl in urls) {
            final targetHost = Uri.tryParse(targetUrl)?.host ?? host;
            final list = await wv.getCookies(targetUrl);
            for (final c in list) {
              final domain = _cleanNullBytes(c.domain ?? targetHost);
              final name = _cleanNullBytes(c.name);
              final value = _cleanNullBytes(c.value?.toString() ?? '');
              final path = _cleanNullBytes(c.path ?? '/');
              if (name.isEmpty) continue;
              if (_domainMatchesHost(host, domain)) {
                final normalizedPath = path.isEmpty ? '/' : path;
                final key = '$domain\x00$normalizedPath\x00$name';
                if (!seen.add(key)) continue;
                collected.add({
                  'name': name,
                  'value': value,
                  'domain': domain,
                  'path': normalizedPath,
                });
              }
            }
          }
          if (collected.isNotEmpty) {
            latestCookies = collected;
          }
        } catch (_) {
        } finally {
          polling = false;
        }
      }

      _cookiePollTimer?.cancel();
      _cookiePollTimer = Timer.periodic(
        const Duration(milliseconds: 1200),
        (_) => pollCookies(),
      );
      try {
        await wv.onClose;
      } finally {
        _cookiePollTimer?.cancel();
        _cookiePollTimer = null;
      }

      if (latestCookies.isEmpty) {
        if (!mounted) return;
        setState(() => _notice = '登录窗口已关闭，未捕获到新的站点 Cookie');
        return;
      }

      if (!mounted) return;
      setState(() => _saving = true);
      final saved = await client.setSourceCookies(
        sourceId: _source.id,
        url: loginUrl,
        cookies: latestCookies,
      );
      if (!identical(client, service.client)) return;
      _changed = true;
      if (!mounted) return;
      setState(() {
        _cookies = saved;
        _saving = false;
        _notice = '已成功同步 ${saved.length} 条登录 Cookie 到插件后端';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = '网页登录同步 Cookie 失败：$e';
      });
    }
  }

  Future<void> _pasteCookieDialog() async {
    final ctrl = TextEditingController();
    String? pasted;
    try {
      pasted = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${_source.name} · 手动配置登录 Cookie'),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '粘贴浏览器抓包或开发者工具中的 Cookie：',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                maxLines: 4,
                decoration: const InputDecoration(
                  hintText: 'name1=value1; name2=value2',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('保存并应用'),
          ),
        ],
      ),
    );
    } finally {
      ctrl.dispose();
    }
    if (pasted == null || pasted.isEmpty || !mounted) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await service.client.setSourceCookies(
        sourceId: _source.id,
        url: _source.loginUrl,
        cookieHeader: pasted,
      );
      _changed = true;
      if (!mounted) return;
      setState(() {
        _cookies = saved;
        _notice = '已保存 ${saved.length} 条登录 Cookie';
      });
    } catch (e) {
      if (mounted) setState(() => _error = '保存 Cookie 失败：$e');
    }
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _clearCookies() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final cleared = await service.client.clearSourceCookies(_source.id);
      _changed = true;
      if (!mounted) return;
      setState(() {
        _cookies = const [];
        _notice = '已清除 $cleared 个域名下的登录 Cookie';
      });
    } catch (e) {
      if (mounted) setState(() => _error = '清除 Cookie 失败：$e');
    }
    if (mounted) setState(() => _saving = false);
  }

  Widget _buildPreferenceTile(SuwayomiSourcePreference pref) {
    final sub = pref.displaySubtitle;
    switch (pref.typeName) {
      case 'SwitchPreference':
        return SwitchListTile(
          title: Text(pref.title),
          subtitle: sub.isNotEmpty ? Text(sub) : null,
          value: pref.boolValue,
          onChanged: (!pref.enabled || _saving)
              ? null
              : (v) => _applyPrefChange(
                    position: pref.position,
                    target: pref,
                    switchState: v,
                  ),
        );
      case 'CheckBoxPreference':
        return CheckboxListTile(
          title: Text(pref.title),
          subtitle: sub.isNotEmpty ? Text(sub) : null,
          value: pref.boolValue,
          onChanged: (!pref.enabled || _saving)
              ? null
              : (v) {
                  if (v != null) {
                    _applyPrefChange(
                      position: pref.position,
                      target: pref,
                      checkBoxState: v,
                    );
                  }
                },
        );
      case 'ListPreference':
        return ListTile(
          enabled: pref.enabled && !_saving,
          leading: const Icon(Icons.list_alt_outlined),
          title: Text(pref.title),
          subtitle: sub.isNotEmpty ? Text(sub) : null,
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _editListPref(pref),
        );
      case 'MultiSelectListPreference':
        return ListTile(
          enabled: pref.enabled && !_saving,
          leading: const Icon(Icons.checklist_outlined),
          title: Text(pref.title),
          subtitle: sub.isNotEmpty ? Text(sub) : null,
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _editMultiSelectPref(pref),
        );
      case 'EditTextPreference':
      default:
        if (pref.isReadOnlyInfo) {
          return ListTile(
            leading: const Icon(Icons.info_outline),
            title: Text(pref.title),
            subtitle: sub.isNotEmpty ? SelectableText(sub) : null,
          );
        }
        return ListTile(
          enabled: !_saving,
          leading: Icon(
            pref.isLoginRelated ? Icons.key_outlined : Icons.edit_outlined,
          ),
          title: Text(pref.title),
          subtitle: sub.isNotEmpty ? Text(sub) : null,
          trailing: const Icon(Icons.edit, size: 18),
          onTap: () => _editTextPref(pref),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final visiblePrefs = _preferences.where((p) => p.visible).toList();
    final hiddenCount = _preferences.length - visiblePrefs.length;
    final hasBuiltInLogin = visiblePrefs.any((p) => p.isLoginRelated);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          Navigator.of(context).pop(_changed);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.of(context).pop(_changed),
          ),
          title: Text(
            '${_source.displayName.isNotEmpty ? _source.displayName : _source.name} · 插件与登录设置',
          ),
          actions: [
            IconButton(
              tooltip: '重新读取配置',
              icon: const Icon(Icons.refresh),
              onPressed: _loading ? null : _load,
            ),
          ],
        ),
        body: Column(
          children: [
            if (_loading || _saving)
              const LinearProgressIndicator(minHeight: 2),
            if (_error != null)
              Container(
                width: double.infinity,
                color: cs.errorContainer,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(
                  _error!,
                  style: TextStyle(color: cs.onErrorContainer, fontSize: 12),
                ),
              ),
            if (_notice != null)
              Container(
                width: double.infinity,
                color: cs.primaryContainer.withValues(alpha: 0.5),
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(
                  _notice!,
                  style: TextStyle(color: cs.onPrimaryContainer, fontSize: 12),
                ),
              ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        if (visiblePrefs.isNotEmpty)
                          Card(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 14, 16, 4),
                                  child: Row(
                                    children: [
                                      Icon(Icons.tune,
                                          size: 18, color: cs.primary),
                                      const SizedBox(width: 8),
                                      Text(
                                        '插件设置（${visiblePrefs.length} 项）',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleMedium,
                                      ),
                                    ],
                                  ),
                                ),
                                if (hiddenCount > 0)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        16, 0, 16, 6),
                                    child: Text(
                                      '另有 $hiddenCount 项条件子设置，开启对应开关或切换为“自定义”后会自动显示。',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                const Divider(height: 1),
                                for (var i = 0;
                                    i < visiblePrefs.length;
                                    i++) ...[
                                  if (i > 0) const Divider(height: 1),
                                  _buildPreferenceTile(visiblePrefs[i]),
                                ],
                              ],
                            ),
                          )
                        else
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Text(
                                '该插件 APK 未在 setupPreferenceScreen 中声明自定义偏好设置项。',
                                style: TextStyle(color: cs.onSurfaceVariant),
                              ),
                            ),
                          ),
                        if (_source.loginUrl != null) ...[
                          const SizedBox(height: 16),
                          Card(
                            clipBehavior: Clip.antiAlias,
                            child: ExpansionTile(
                              initiallyExpanded: !hasBuiltInLogin,
                              leading: Icon(Icons.cookie_outlined,
                                  size: 18, color: cs.primary),
                              title: Text(
                                _cookies.isNotEmpty
                                    ? '浏览器 Cookie 登录（已存 ${_cookies.length} 条）'
                                    : '浏览器 Cookie 登录',
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              subtitle: Text(
                                hasBuiltInLogin
                                    ? '上方已提供插件内置登录配置；仅当站点依赖浏览器 Cookie 鉴权时使用此处。'
                                    : '站点地址：${_source.loginUrl}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                              childrenPadding:
                                  const EdgeInsets.fromLTRB(16, 0, 16, 16),
                              expandedCrossAxisAlignment:
                                  CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 10,
                                  runSpacing: 8,
                                  children: [
                                    FilledButton.icon(
                                      icon: const Icon(Icons.web, size: 18),
                                      label: const Text('内置网页登录'),
                                      onPressed:
                                          _saving ? null : _openWebViewLogin,
                                    ),
                                    OutlinedButton.icon(
                                      icon: const Icon(Icons.paste, size: 18),
                                      label: const Text('手动配置 Cookie'),
                                      onPressed:
                                          _saving ? null : _pasteCookieDialog,
                                    ),
                                    if (_cookies.isNotEmpty)
                                      TextButton.icon(
                                        icon: const Icon(Icons.logout,
                                            size: 18),
                                        label: Text(
                                            '清除已存 Cookie (${_cookies.length})'),
                                        onPressed:
                                            _saving ? null : _clearCookies,
                                      ),
                                  ],
                                ),
                                if (_cookies.isNotEmpty) ...[
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      for (final c in _cookies)
                                        Chip(
                                          visualDensity: VisualDensity.compact,
                                          label: Text(
                                            '${c.name} (${c.domain})',
                                            style:
                                                const TextStyle(fontSize: 11),
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
