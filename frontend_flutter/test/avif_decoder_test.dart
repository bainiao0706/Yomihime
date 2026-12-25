import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_avif_platform_interface/flutter_avif_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/image_loader/avif_decoder.dart';

String? _findFlutterAvifDll() {
  final releaseDll = File(
    'build${Platform.pathSeparator}windows${Platform.pathSeparator}x64${Platform.pathSeparator}runner${Platform.pathSeparator}Release${Platform.pathSeparator}flutter_avif.dll',
  );
  if (releaseDll.existsSync()) return releaseDll.path;

  final localAppData = Platform.environment['LOCALAPPDATA'];
  if (localAppData != null && localAppData.isNotEmpty) {
    final hostedDir = Directory(
      '$localAppData${Platform.pathSeparator}Pub${Platform.pathSeparator}Cache${Platform.pathSeparator}hosted${Platform.pathSeparator}pub.dev',
    );
    if (hostedDir.existsSync()) {
      for (final entity in hostedDir.listSync()) {
        if (entity is Directory &&
            entity.path.contains('flutter_avif_windows-')) {
          final dll = File(
            '${entity.path}${Platform.pathSeparator}windows${Platform.pathSeparator}flutter_avif.dll',
          );
          if (dll.existsSync()) return dll.path;
        }
      }
    }
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('isAvifBytes', () {
    test('detects major brand avif and avis', () {
      final avif = Uint8List.fromList([
        0x00, 0x00, 0x00, 0x18,
        0x66, 0x74, 0x79, 0x70, // ftyp
        0x61, 0x76, 0x69, 0x66, // avif
        0x00, 0x00, 0x00, 0x00,
        0x6D, 0x69, 0x66, 0x31,
        0x61, 0x76, 0x69, 0x66,
      ]);
      expect(isAvifBytes(avif), isTrue);

      final avis = Uint8List.fromList(avif)
        ..[11] = 0x73 // 's'
        ..[23] = 0x73;
      expect(isAvifBytes(avis), isTrue);
    });

    test('detects compatible brand avif inside mif1 container', () {
      final mif1Avif = Uint8List.fromList([
        0x00, 0x00, 0x00, 0x18,
        0x66, 0x74, 0x79, 0x70, // ftyp
        0x6D, 0x69, 0x66, 0x31, // mif1
        0x00, 0x00, 0x00, 0x00,
        0x6D, 0x69, 0x61, 0x66, // miaf
        0x61, 0x76, 0x69, 0x66, // avif
      ]);
      expect(isAvifBytes(mif1Avif), isTrue);
    });

    test('rejects JPEG, PNG, WebP, HEIC-only, and short data', () {
      expect(isAvifBytes(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0])), isFalse);
      expect(
        isAvifBytes(Uint8List.fromList([
          0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
        ])),
        isFalse,
      );
      expect(
        isAvifBytes(Uint8List.fromList([
          0x52, 0x49, 0x46, 0x46, 0x10, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50,
        ])),
        isFalse,
      );
      expect(
        isAvifBytes(Uint8List.fromList([
          0x00, 0x00, 0x00, 0x14,
          0x66, 0x74, 0x79, 0x70,
          0x68, 0x65, 0x69, 0x63, // heic
          0x00, 0x00, 0x00, 0x00,
          0x6D, 0x69, 0x66, 0x31,
        ])),
        isFalse,
      );
      expect(isAvifBytes(Uint8List(0)), isFalse);
    });
  });

  setUpAll(() {
    final dllPath = _findFlutterAvifDll();
    if (Platform.isWindows && dllPath != null) {
      FlutterAvifPlatform.api = FlutterAvifImpl(DynamicLibrary.open(dllPath));
    }
  });

  test('decodeAvifToCodec decodes bundled vettel.avif sample on Windows',
      () async {
    final dllPath = _findFlutterAvifDll();
    if (!Platform.isWindows || dllPath == null) {
      markTestSkipped('flutter_avif.dll not available in this environment');
      return;
    }

    File? sample;
    final localAppData = Platform.environment['LOCALAPPDATA'];
    if (localAppData != null && localAppData.isNotEmpty) {
      final hostedDir = Directory(
        '$localAppData${Platform.pathSeparator}Pub${Platform.pathSeparator}Cache${Platform.pathSeparator}hosted${Platform.pathSeparator}pub.dev',
      );
      if (hostedDir.existsSync()) {
        for (final entity in hostedDir.listSync()) {
          if (entity is Directory && entity.path.contains('flutter_avif-')) {
            final f = File(
              '${entity.path}${Platform.pathSeparator}example${Platform.pathSeparator}assets${Platform.pathSeparator}vettel.avif',
            );
            if (f.existsSync()) {
              sample = f;
              break;
            }
          }
        }
      }
    }
    if (sample == null) {
      markTestSkipped('No AVIF sample asset found');
      return;
    }

    final bytes = sample.readAsBytesSync();
    expect(isAvifBytes(bytes), isTrue);
    final codec = await decodeAvifToCodec(bytes);
    try {
      final frame = await codec.getNextFrame();
      expect(frame.image.width, equals(370));
      expect(frame.image.height, equals(400));
      frame.image.dispose();
    } finally {
      codec.dispose();
    }
  });

  test('decodeAvifToCodec decodes real Bilimanga AVIF cache sample if present',
      () async {
    final dllPath = _findFlutterAvifDll();
    if (!Platform.isWindows || dllPath == null) {
      markTestSkipped('flutter_avif.dll not available');
      return;
    }
    final cacheDir = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}yomihime_suwayomi_img_cache',
    );
    if (!cacheDir.existsSync()) {
      markTestSkipped('No local image cache dir');
      return;
    }
    File? avifFile;
    for (final entity in cacheDir.listSync().whereType<File>()) {
      if (entity.path.endsWith('.img') && entity.lengthSync() > 1000) {
        final header = entity.openSync(mode: FileMode.read);
        final buf = Uint8List(32);
        try {
          header.readIntoSync(buf);
        } finally {
          header.closeSync();
        }
        if (isAvifBytes(buf)) {
          avifFile = entity;
          break;
        }
      }
    }
    if (avifFile == null) {
      markTestSkipped('No cached AVIF file found');
      return;
    }
    final bytes = avifFile.readAsBytesSync();
    final codec = await decodeAvifToCodec(bytes);
    try {
      final frame = await codec.getNextFrame();
      // ignore: avoid_print
      print('BILIMANGA AVIF DECODED: ${frame.image.width}x${frame.image.height} (${avifFile.path})');
      expect(frame.image.width, greaterThan(0));
      expect(frame.image.height, greaterThan(0));
      frame.image.dispose();
    } finally {
      codec.dispose();
    }
  });
}
