part of 'settings_page.dart';

/// Management page for offline translation / OCR model files: download (with
/// progress and mirror fallback), custom download endpoint, per-file custom URL
/// overrides, local file import, delete, and entry to custom detector/language
/// models.
class TranslationModelsPage extends StatefulWidget {
  const TranslationModelsPage({super.key, this.sourceLang});

  final String? sourceLang;

  @override
  State<TranslationModelsPage> createState() => _TranslationModelsPageState();
}

class _TranslationModelsPageState extends State<TranslationModelsPage> {
  @override
  void initState() {
    TranslationModelStore.instance.addListener(_update);
    super.initState();
  }

  @override
  void dispose() {
    TranslationModelStore.instance.removeListener(_update);
    super.dispose();
  }

  void _update() {
    if (mounted) setState(() {});
  }

  static String _componentName(String id) {
    return switch (id) {
      'text_detector' => "文本检测".tl,
      'ocr_ja' => "日语识别（漫画专用）".tl,
      'ocr_zh_v5' => "中文识别（简体 + 繁体）".tl,
      'ocr_zh' => "中文 / 拉丁字母识别".tl,
      'ocr_en' => "英语识别".tl,
      'ocr_ko' => "韩语识别".tl,
      _ => id,
    };
  }

  static String _modelArch(String id) {
    return switch (id) {
      'text_detector' => 'PaddlePaddle PP-OCRv4 Mobile Det · DBNet',
      'ocr_ja' => 'manga-ocr · Vision Encoder-Decoder',
      'ocr_zh_v5' => 'PaddlePaddle PP-OCRv5 Mobile Rec · 18k 字符',
      'ocr_zh' => 'PaddlePaddle PP-OCRv4 Mobile Rec',
      'ocr_en' => 'PaddlePaddle PP-OCRv3 English Rec',
      'ocr_ko' => 'PaddlePaddle PP-OCRv1 Mobile v2.0 Korean Rec',
      _ => 'ONNX',
    };
  }

  static String _formatSize(int bytes) {
    if (bytes >= 1 << 30) {
      return "${(bytes / (1 << 30)).toStringAsFixed(2)} GB";
    }
    if (bytes >= 1 << 20) {
      return "${(bytes / (1 << 20)).toStringAsFixed(1)} MB";
    }
    return "${(bytes / (1 << 10)).toStringAsFixed(0)} KB";
  }

  void _showMessage(String msg) {
    if (!mounted) return;
    if (Scaffold.maybeOf(context) != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  int _selectedEndpointIndex() {
    final ep = TranslationModelStore.hfEndpoint;
    if (ep == 'https://huggingface.co') return 0;
    if (ep == 'https://hf-mirror.com') return 1;
    return 2;
  }

  Future<void> _editCustomEndpoint() async {
    final controller =
        TextEditingController(text: TranslationModelStore.hfEndpoint);
    String? errorText;
    final saved = await showBlurredDialog<String>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('自定义 HuggingFace 镜像地址'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: '镜像地址',
                    hintText: 'https://hf-mirror.com',
                    errorText: errorText,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (_) {
                    if (errorText != null) {
                      setDialogState(() => errorText = null);
                    }
                  },
                ),
                const SizedBox(height: 8),
                Text(
                  '将自动替换内置模型链接中的 {hf} 占位符。',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () =>
                  Navigator.of(dialogCtx).pop('https://huggingface.co'),
              child: const Text('恢复官方'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final input = controller.text.trim();
                if (!TranslationSources.isValidUrl(input)) {
                  setDialogState(() => errorText = '请输入有效的 http/https 地址');
                  return;
                }
                Navigator.of(dialogCtx).pop(input);
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (saved != null && mounted) {
      TranslationModelStore.setHfEndpoint(saved);
      _showMessage('已更新模型下载源');
    }
  }

  Future<void> _openComponentConfig(ModelComponent component) async {
    await showBlurredDialog<void>(
      context: context,
      builder: (dialogCtx) => _ModelComponentConfigDialog(
        component: component,
        title: _componentName(component.id),
        architecture: _modelArch(component.id),
        onNotice: _showMessage,
      ),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    var requiredIds = TranslationModels.requiredFor(
      widget.sourceLang ?? TranslationConfig.global.sourceLang,
    ).map((c) => c.id).toSet();
    final endpointIdx = _selectedEndpointIndex();
    final currentEndpoint = TranslationModelStore.hfEndpoint;

    return Scaffold(
      body: SmoothCustomScrollView(
        slivers: [
          SliverAppbar(title: Text("翻译模型".tl)),
          SelectSetting(
            leading: const Icon(Icons.cloud_download_outlined),
            title: "模型下载源".tl,
            values: const ["HuggingFace", "hf-mirror.com", "自定义镜像"],
            initialValue: endpointIdx,
            onChanged: (index) {
              if (index == 0) {
                TranslationModelStore.setHfEndpoint('https://huggingface.co');
              } else if (index == 1) {
                TranslationModelStore.setHfEndpoint('https://hf-mirror.com');
              } else {
                _editCustomEndpoint();
              }
            },
          ).toSliver(),
          ListTile(
            leading: const Icon(Icons.link_rounded),
            title: const Text('当前镜像地址'),
            subtitle: Text(
              currentEndpoint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.edit_outlined, size: 18),
            onTap: _editCustomEndpoint,
          ).toSliver(),
          ListTile(
            leading: const Icon(Icons.tune_rounded),
            title: const Text('自定义检测与语言模型'),
            subtitle: const Text('添加自定义源语言 OCR 模型或替换检测模型'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => context.to(() => const TranslationLanguagesPage()),
          ).toSliver(),
          ListTile(
            leading: const Icon(Icons.storage_outlined),
            title: Text("模型占用空间".tl),
            subtitle: Text(
              _formatSize(TranslationModelStore.instance.installedSizeBytes),
            ),
          ).toSliver(),
          _buildSectionHeader(context, "文本检测".tl).toSliver(),
          for (var component in TranslationModels.all)
            if (component.id == 'text_detector')
              _buildComponent(context, component, requiredIds).toSliver(),
          _buildSectionHeader(context, "文本识别".tl).toSliver(),
          for (var component in TranslationModels.all)
            if (component.id != 'text_detector')
              _buildComponent(context, component, requiredIds).toSliver(),
          const SliverPadding(padding: EdgeInsets.only(bottom: 16)),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(BuildContext context, String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: context.colorScheme.primary,
            ),
      ),
    );
  }

  Widget _buildComponent(
    BuildContext context,
    ModelComponent component,
    Set<String> requiredIds,
  ) {
    var store = TranslationModelStore.instance;
    var state = store.stateOf(component);
    var installed = component.isInstalled;
    final hasCustom = TranslationModelStore.hasCustomUrl(component);

    Widget configBtn = IconButton(
      tooltip: '链接与自定义模型',
      icon: Icon(
        Icons.tune_rounded,
        size: 20,
        color: hasCustom ? context.colorScheme.primary : null,
      ),
      onPressed: () => _openComponentConfig(component),
    );

    Widget trailing;
    if (state.downloading) {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              value: state.progress <= 0 ? null : state.progress,
            ),
          ),
          const SizedBox(width: 8),
          Text("${(state.progress * 100).toStringAsFixed(0)}%"),
          IconButton(
            icon: const Icon(Icons.close),
            onPressed: () => store.cancelDownload(component),
          ),
        ],
      );
    } else if (installed) {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          configBtn,
          Icon(Icons.check_circle, color: context.colorScheme.primary),
          IconButton(
            icon: const Icon(Icons.delete_outline),
            onPressed: () {
              showConfirmDialog(
                context: context,
                title: "删除".tl,
                content: "删除已下载的模型文件？".tl,
                btnColor: context.colorScheme.error,
                onConfirm: () {
                  store.delete(component);
                },
              );
            },
          ),
        ],
      );
    } else {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          configBtn,
          Button.filled(
            onPressed: () => store.download(component),
            child: Text("下载".tl),
          ).fixHeight(32),
        ],
      );
    }

    String subtitle =
        "${_modelArch(component.id)} · ${_formatSize(component.approxSizeBytes)}";
    if (hasCustom) {
      subtitle += " · 已自定义链接";
    }
    if (requiredIds.contains(component.id) && !installed) {
      subtitle += " · ${"当前设置需要".tl}";
    }
    if (state.error != null) {
      subtitle += "\n${"下载失败".tl}: ${state.error}";
    }
    return ListTile(
      title: Text(_componentName(component.id)),
      subtitle: Text(subtitle),
      isThreeLine: state.error != null,
      trailing: trailing,
      onTap: () => _openComponentConfig(component),
    );
  }
}

class _ModelComponentConfigDialog extends StatefulWidget {
  const _ModelComponentConfigDialog({
    required this.component,
    required this.title,
    required this.architecture,
    required this.onNotice,
  });

  final ModelComponent component;
  final String title;
  final String architecture;
  final ValueChanged<String> onNotice;

  @override
  State<_ModelComponentConfigDialog> createState() =>
      _ModelComponentConfigDialogState();
}

class _ModelComponentConfigDialogState
    extends State<_ModelComponentConfigDialog> {
  late final Map<String, TextEditingController> _controllers;
  final Map<String, String?> _errors = {};
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    _controllers = {
      for (final file in widget.component.files)
        file.name: TextEditingController(
          text: TranslationModelStore.customUrlOf(
                widget.component.id,
                file.name,
              ) ??
              '',
        ),
    };
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _importLocal(ModelFile file) async {
    if (_importing) return;
    setState(() => _importing = true);
    try {
      final isOnnx = file.name.toLowerCase().endsWith('.onnx');
      final picked = await FilePicker.platform.pickFiles(
        dialogTitle: '导入本地文件：${file.name}',
        type: FileType.custom,
        allowedExtensions: isOnnx ? const ['onnx'] : const ['txt', 'json'],
      );
      final path = picked?.files.single.path;
      if (path == null || path.isEmpty) return;
      await TranslationModelStore.instance
          .importLocalFile(widget.component, file, path);
      if (!mounted) return;
      widget.onNotice('已导入 ${file.name}');
      setState(() {});
    } catch (e) {
      if (!mounted) return;
      widget.onNotice('导入失败：$e');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  void _save() {
    var hasError = false;
    for (final file in widget.component.files) {
      final val = _controllers[file.name]!.text.trim();
      if (val.isNotEmpty) {
        final expanded = val.replaceFirst(
          '{hf}',
          TranslationModelStore.hfEndpoint,
        );
        if (!TranslationSources.isValidUrl(expanded)) {
          _errors[file.name] = '请输入有效的 http/https 地址';
          hasError = true;
        } else {
          _errors[file.name] = null;
        }
      } else {
        _errors[file.name] = null;
      }
    }
    if (hasError) {
      setState(() {});
      return;
    }
    for (final file in widget.component.files) {
      TranslationModelStore.setCustomUrl(
        widget.component.id,
        file.name,
        _controllers[file.name]!.text,
      );
    }
    widget.onNotice('已保存自定义模型链接');
    Navigator.of(context).pop();
  }

  void _resetAll() {
    for (final file in widget.component.files) {
      _controllers[file.name]!.clear();
      _errors[file.name] = null;
      TranslationModelStore.setCustomUrl(widget.component.id, file.name, null);
    }
    widget.onNotice('已恢复默认下载链接');
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(widget.title),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 540,
          maxHeight: MediaQuery.sizeOf(context).height * 0.68,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.architecture,
                style: TextStyle(fontSize: 12.5, color: colors.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              for (final file in widget.component.files) ...[
                _buildFileCard(file, colors),
                const SizedBox(height: 10),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _importing ? null : _resetAll,
          child: const Text('恢复默认'),
        ),
        TextButton(
          onPressed: _importing ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _importing ? null : _save,
          child: const Text('保存'),
        ),
      ],
    );
  }

  Widget _buildFileCard(ModelFile file, ColorScheme colors) {
    final target = File(widget.component.filePath(file.name));
    final exists = target.existsSync() && target.lengthSync() > 0;
    final defaultUrl = file.urls.first.replaceFirst(
      '{hf}',
      TranslationModelStore.hfEndpoint,
    );
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: colors.outlineVariant.withValues(alpha: 0.5),
          width: 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  file.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13.5,
                  ),
                ),
              ),
              if (exists)
                Icon(Icons.check_circle_rounded, size: 16, color: colors.primary),
              const SizedBox(width: 6),
              TextButton.icon(
                onPressed: _importing ? null : () => _importLocal(file),
                icon: const Icon(Icons.folder_open_outlined, size: 15),
                label: const Text('导入本地'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  defaultUrl,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: colors.onSurfaceVariant),
                ),
              ),
              IconButton(
                tooltip: '复制默认链接',
                icon: const Icon(Icons.copy_rounded, size: 16),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: defaultUrl));
                  widget.onNotice('已复制 ${file.name} 下载链接');
                },
              ),
            ],
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _controllers[file.name],
            decoration: InputDecoration(
              isDense: true,
              labelText: '自定义下载链接（留空使用默认）',
              hintText: 'https://...',
              errorText: _errors[file.name],
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) {
              if (_errors[file.name] != null) {
                setState(() => _errors[file.name] = null);
              }
            },
          ),
        ],
      ),
    );
  }
}
