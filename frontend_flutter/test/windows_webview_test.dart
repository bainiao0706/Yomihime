import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/windows_webview.dart';

void main() {
  group('sanitizeWebViewProxy', () {
    test('accepts valid host:port and [ipv6]:port values', () {
      expect(sanitizeWebViewProxy('127.0.0.1:7890'), '127.0.0.1:7890');
      expect(sanitizeWebViewProxy('  localhost:8080  '), 'localhost:8080');
      expect(sanitizeWebViewProxy('proxy.example.com.:3128'),
          'proxy.example.com.:3128');
      expect(sanitizeWebViewProxy('[::1]:1080'), '[::1]:1080');
      expect(sanitizeWebViewProxy('127.0.0.1:1'), '127.0.0.1:1');
      expect(sanitizeWebViewProxy('127.0.0.1:65535'), '127.0.0.1:65535');
    });

    test('rejects null, empty, scheme-prefixed, and malformed values', () {
      expect(sanitizeWebViewProxy(null), isNull);
      expect(sanitizeWebViewProxy(''), isNull);
      expect(sanitizeWebViewProxy('   '), isNull);
      expect(sanitizeWebViewProxy('http://127.0.0.1:7890'), isNull);
      expect(sanitizeWebViewProxy('https://proxy.example.com:443'), isNull);
      expect(
          sanitizeWebViewProxy('http=127.0.0.1:7890;https=127.0.0.1:7890'),
          isNull);
      expect(sanitizeWebViewProxy('127.0.0.1'), isNull);
      expect(sanitizeWebViewProxy('127.0.0.1:0'), isNull);
      expect(sanitizeWebViewProxy('127.0.0.1:65536'), isNull);
      expect(sanitizeWebViewProxy('127.0.0.1:7890 --no-sandbox'), isNull);
      expect(sanitizeWebViewProxy('bad host:8080'), isNull);
      expect(sanitizeWebViewProxy('127.0.0.1:abc'), isNull);
    });
  });
}
