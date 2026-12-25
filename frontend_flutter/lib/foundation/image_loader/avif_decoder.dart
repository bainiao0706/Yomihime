import 'dart:ffi' show DynamicLibrary;
import 'dart:io' show File, Platform;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_avif_platform_interface/flutter_avif_platform_interface.dart';

int _avifDecoderSeq = 0;
FlutterAvif? _fallbackAvifApi;

/// Ensures `FlutterAvifPlatform.api` is initialized on Windows even if the
/// process working directory differed from the executable directory when
/// `dart_plugin_registrant.dart` ran.
FlutterAvif _ensureAvifApi() {
  try {
    return FlutterAvifPlatform.api;
  } catch (_) {
    final cached = _fallbackAvifApi;
    if (cached != null) return cached;
    if (!Platform.isWindows) rethrow;
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = <String>[
      '$exeDir${Platform.pathSeparator}flutter_avif.dll',
      'flutter_avif.dll',
    ];
    Object? lastError;
    for (final path in candidates) {
      try {
        final api = FlutterAvifImpl(DynamicLibrary.open(path));
        _fallbackAvifApi = api;
        try {
          FlutterAvifPlatform.api = api;
        } catch (_) {}
        return api;
      } catch (e) {
        lastError = e;
      }
    }
    throw StateError('无法加载 flutter_avif.dll: $lastError');
  }
}

/// Returns `true` when [bytes] begins with an ISO BMFF `ftyp` box declaring
/// an AVIF (`avif`, `avis`, `avio`) brand.
bool isAvifBytes(Uint8List bytes) {
  if (bytes.length < 12) return false;
  // Bytes 4..7 must be ASCII "ftyp".
  if (bytes[4] != 0x66 ||
      bytes[5] != 0x74 ||
      bytes[6] != 0x79 ||
      bytes[7] != 0x70) {
    return false;
  }
  final boxSize =
      (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
  final scanEnd =
      boxSize >= 12 && boxSize <= bytes.length ? boxSize : bytes.length;
  // Major brand (8..11) and compatible brands (16, 20, ...).
  bool matchesBrand(int offset) {
    if (offset + 4 > bytes.length) return false;
    return bytes[offset] == 0x61 && // 'a'
        bytes[offset + 1] == 0x76 && // 'v'
        bytes[offset + 2] == 0x69 && // 'i'
        (bytes[offset + 3] == 0x66 || // 'f'
            bytes[offset + 3] == 0x73 || // 's'
            bytes[offset + 3] == 0x6F); // 'o'
  }

  if (matchesBrand(8)) return true;
  for (var offset = 16; offset + 4 <= scanEnd; offset += 4) {
    if (matchesBrand(offset)) return true;
  }
  return false;
}

class _OwnedRawImageCodec implements ui.Codec {
  _OwnedRawImageCodec(this._codec, this._descriptor, this._buffer);

  final ui.Codec _codec;
  final ui.ImageDescriptor _descriptor;
  final ui.ImmutableBuffer _buffer;
  bool _disposed = false;

  @override
  int get frameCount => _codec.frameCount;

  @override
  int get repetitionCount => _codec.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() => _codec.getNextFrame();

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _codec.dispose();
    _descriptor.dispose();
    _buffer.dispose();
  }
}

/// Decodes AVIF image bytes into a Flutter engine [ui.Codec] using the bundled
/// `flutter_avif` native decoder (`libavif` + `dav1d`).
///
/// The underlying [ui.ImageDescriptor] and [ui.ImmutableBuffer] are retained
/// until the returned codec's [ui.Codec.dispose] is invoked.
Future<ui.Codec> decodeAvifToCodec(Uint8List bytes) async {
  final key = 'yomihime_avif_${_avifDecoderSeq++}';
  final api = _ensureAvifApi();
  var initialized = false;
  try {
    final info = await api.initMemoryDecoder(key: key, avifBytes: bytes);
    initialized = true;
    if (info.imageCount <= 0) {
      throw StateError(
        'AVIF decoder returned empty image sequence (count=${info.imageCount})',
      );
    }
    final frame = await api.getNextFrame(key: key);
    if (frame.width <= 0 || frame.height <= 0 || frame.data.isEmpty) {
      throw StateError(
        'AVIF decoder returned empty frame (${frame.width}x${frame.height}, bytes=${frame.data.length})',
      );
    }
    final expectedBytes = frame.width * frame.height * 4;
    if (frame.data.length < expectedBytes) {
      throw StateError(
        'AVIF frame buffer too small (${frame.data.length} < $expectedBytes for ${frame.width}x${frame.height})',
      );
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(frame.data);
    ui.ImageDescriptor? descriptor;
    try {
      descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: frame.width,
        height: frame.height,
        rowBytes: frame.width * 4,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      final codec = await descriptor.instantiateCodec();
      return _OwnedRawImageCodec(codec, descriptor, buffer);
    } catch (_) {
      descriptor?.dispose();
      buffer.dispose();
      rethrow;
    }
  } finally {
    if (initialized) {
      try {
        await api.disposeDecoder(key: key);
      } catch (_) {}
    }
  }
}
