import 'dart:io';

class SuwayomiWinNotify {
  const SuwayomiWinNotify._();

  static const String _toastScript = r'''
$ErrorActionPreference = 'Stop'
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
$rawTitle = if ($null -ne $env:YOMIHIME_TOAST_TITLE) { $env:YOMIHIME_TOAST_TITLE } else { '' }
$rawBody = if ($null -ne $env:YOMIHIME_TOAST_BODY) { $env:YOMIHIME_TOAST_BODY } else { '' }
$t = [System.Security.SecurityElement]::Escape($rawTitle)
$b = [System.Security.SecurityElement]::Escape($rawBody)
$template = '<toast><visual><binding template="ToastGeneric"><text>' + $t + '</text><text>' + $b + '</text></binding></visual></toast>'
$xml = New-Object Windows.Data.Xml.Dom.XmlDocument
$xml.LoadXml($template)
$toast = [Windows.UI.Notifications.ToastNotification]::new($xml)
try {
  [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('Yomihime').Show($toast)
} catch {
  [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe').Show($toast)
}
''';

  static final RegExp _illegalXmlChars = RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]');

  static String _sanitize(String raw) => raw.replaceAll(_illegalXmlChars, '');

  static Future<void> show({
    required String title,
    required String body,
  }) async {
    if (!Platform.isWindows) return;
    final cleanTitle = _sanitize(title);
    final cleanBody = _sanitize(body);
    if (cleanTitle.isEmpty && cleanBody.isEmpty) return;
    try {
      await Process.run(
        'powershell.exe',
        const [
          '-NoProfile',
          '-NonInteractive',
          '-WindowStyle',
          'Hidden',
          '-ExecutionPolicy',
          'Bypass',
          '-Command',
          _toastScript,
        ],
        environment: {
          'YOMIHIME_TOAST_TITLE': cleanTitle,
          'YOMIHIME_TOAST_BODY': cleanBody,
        },
      ).timeout(const Duration(seconds: 15));
    } catch (_) {
      // Notification errors must never crash the app.
    }
  }

  static Future<void> showLibraryUpdateSummary({
    required int newChaptersCount,
    required List<String> newMangaTitles,
    required int errorCount,
    bool hideDetails = false,
  }) {
    if (hideDetails) {
      return show(
        title: 'Yomihime',
        body: '书架更新完成，点击查看最新内容',
      );
    }
    final cleanTitles = newMangaTitles
        .map((title) => title.trim())
        .where((title) => title.isNotEmpty)
        .toList();
    final sampleTitles = cleanTitles.take(3).join('、');
    final titlesSummary = cleanTitles.length > 3
        ? '$sampleTitles 等 ${cleanTitles.length} 部作品'
        : sampleTitles;

    if (newChaptersCount <= 0 && errorCount <= 0) {
      return show(
        title: 'Yomihime 书架更新完成',
        body: '检查完成，暂无新章节',
      );
    }

    if (newChaptersCount > 0 && errorCount <= 0) {
      return show(
        title: 'Yomihime 发现 $newChaptersCount 话新章节',
        body: titlesSummary.isNotEmpty
            ? titlesSummary
            : '书架中有 $newChaptersCount 话新章节等待阅读',
      );
    }

    if (newChaptersCount <= 0 && errorCount > 0) {
      return show(
        title: 'Yomihime 书架更新完成（$errorCount 项失败）',
        body: '有 $errorCount 部作品检查更新失败，请在「更多 → 库更新错误」查看',
      );
    }

    final body = titlesSummary.isNotEmpty
        ? '$titlesSummary；另有 $errorCount 部作品检查失败'
        : '发现 $newChaptersCount 话新章节；另有 $errorCount 部作品检查失败';
    return show(
      title: 'Yomihime 更新完成：+$newChaptersCount 话，失败 $errorCount',
      body: body,
    );
  }
}
