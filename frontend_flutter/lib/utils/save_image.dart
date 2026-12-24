import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_image_gallery_saver/flutter_image_gallery_saver.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/utils/file_type.dart';
import 'package:pica_comic/utils/io_tools.dart';
import 'package:pica_comic/utils/translations.dart';
import 'package:share_plus/share_plus.dart';

import '../foundation/app.dart';

final RegExp _windowsReservedName = RegExp(
  r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$',
  caseSensitive: false,
);

String _sanitizePathSegment(String input, {String fallback = 'image'}) {
  var value = input
      .replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '')
      .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
      .trim()
      .replaceAll(RegExp(r'[. ]+$'), '');
  if (value.isEmpty) {
    return fallback;
  }
  if (_windowsReservedName.hasMatch(value)) {
    value = '_$value';
  }
  return value;
}

String _resolveSaveFileName(String rawName, FileType type) {
  final ext = type.ext.length > 1 ? type.ext : '';
  final baseName = p.basename(rawName);
  final existingExt = p.extension(baseName);
  final sanitizedBase = _sanitizePathSegment(
    existingExt.isEmpty
        ? baseName
        : baseName.substring(0, baseName.length - existingExt.length),
    fallback: 'image',
  );
  final resolvedExt = existingExt.isNotEmpty ? existingExt : ext;
  return '$sanitizedBase$resolvedExt';
}

///保存图片
void saveImage(File file, {String? subfolderName}) async {
  try {
    final imageSaver = ImageGallerySaver();
    final data = await file.readAsBytes();
    final type = detectFileType(data);
    final fileName = _resolveSaveFileName(file.name, type);
    if (App.isAndroid || App.isIOS) {
      await imageSaver.saveImage(data);
      showToast(message: "已保存".tl);
    } else if (App.isDesktop) {
      String? initialDir;
      if (appdata.appSettings.readerSaveInSubfolder &&
          subfolderName != null &&
          subfolderName.trim().isNotEmpty) {
        final sanitized = _sanitizePathSegment(subfolderName, fallback: '');
        if (sanitized.isNotEmpty) {
          final homeDir =
              Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
          final targetPath = (homeDir != null && homeDir.isNotEmpty)
              ? p.join(homeDir, 'Pictures', 'Yomihime', sanitized)
              : p.join(App.dataPath, 'saved_images', sanitized);
          try {
            final dir = Directory(targetPath);
            if (!await dir.exists()) {
              await dir.create(recursive: true);
            }
            initialDir = dir.path;
          } catch (_) {
            initialDir = null;
          }
        }
      }
      final String? path = (await getSaveLocation(
        suggestedName: fileName,
        initialDirectory: initialDir,
      ))
          ?.path;
      if (path != null) {
        final mimeType = type.mime;
        final XFile xFile =
            XFile.fromData(data, mimeType: mimeType, name: fileName);
        await xFile.saveTo(path);
        showToast(message: "已保存".tl);
      }
    }
  } catch (e, s) {
    LogManager.addLog(LogLevel.error, "Save Image", "$e\n$s");
    showToast(message: "保存失败".tl);
  }
}

Future<String> persistentCurrentImage(File file) async {
  final data = await file.readAsBytes();
  final type = detectFileType(data);
  final hash = md5.convert(data).toString();
  final ext = type.ext.length > 1 ? type.ext : '';
  final fileName = "$hash$ext";
  final newFile = File(p.join(App.dataPath, 'images', fileName));
  if (!(await newFile.exists())) {
    newFile.createSync(recursive: true);
    newFile.writeAsBytesSync(data);
  }
  return newFile.path;
}

void shareImage(File file) {
  Share.shareXFiles([XFile(file.path)]);
}
