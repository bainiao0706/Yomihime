import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/suwayomi/suwayomi_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingCfClient extends SuwayomiClient {
  _RecordingCfClient({required super.baseUrl});

  String? lastQuery;
  Map<String, dynamic>? lastVariables;

  @override
  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    bool allowRefresh = true,
  }) async {
    lastQuery = query;
    lastVariables = variables;
    return {
      'setCloudflarePolicy': {
        'conservativeMode': true,
        'minIntervalMs': 1200,
        'throttleImages': true,
      },
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('SuwayomiClient.setCloudflarePolicy sends expected GraphQL mutation',
      () async {
    final client = _RecordingCfClient(baseUrl: 'http://127.0.0.1:4567');
    final result = await client.setCloudflarePolicy(
      conservativeMode: true,
      minIntervalMs: 1200,
      throttleImages: true,
    );
    expect(result.conservativeMode, isTrue);
    expect(result.minIntervalMs, 1200);
    expect(result.throttleImages, isTrue);
    expect(client.lastQuery, contains('setCloudflarePolicy'));
    expect(
      client.lastVariables?['input'],
      {
        'conservativeMode': true,
        'minIntervalMs': 1200,
        'throttleImages': true,
      },
    );
  });

  test('SuwayomiService persists Cloudflare conservative policy locally',
      () async {
    SharedPreferences.setMockInitialValues({});
    final service = SuwayomiService.instance;
    await service.setCloudflarePolicy(
      conservativeMode: true,
      minIntervalMs: 1200,
      throttleImages: true,
    );
    expect(service.cloudflareConservativeMode, isTrue);
    expect(service.cloudflareMinIntervalMs, 1200);
    expect(service.cloudflareThrottleImages, isTrue);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('suwayomi_cf_conservative_mode'), isTrue);
    expect(prefs.getInt('suwayomi_cf_min_interval_ms'), 1200);
    expect(prefs.getBool('suwayomi_cf_throttle_images'), isTrue);
  });
}
