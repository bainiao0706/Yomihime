import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/suwayomi/suwayomi_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingExecuteClient extends SuwayomiClient {
  _RecordingExecuteClient({required super.baseUrl});

  String? lastQuery;
  Map<String, dynamic>? lastVariables;
  Map<String, dynamic> nextResponse = {
    'setDefaultUserAgent': {
      'userAgent': 'CustomUA/1.0',
      'customUserAgent': 'CustomUA/1.0',
      'forceOverride': true,
    },
  };

  @override
  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    bool allowRefresh = true,
  }) async {
    lastQuery = query;
    lastVariables = variables;
    return nextResponse;
  }
}

class _FakeUaServerClient extends SuwayomiClient {
  _FakeUaServerClient({
    required super.baseUrl,
    super.authMode,
    super.username,
    super.password,
    super.customUserAgent,
  });

  bool connected = true;
  Object? uaSyncError;
  Completer<void>? uaSyncEntered;
  Completer<({String userAgent, String customUserAgent, bool forceOverride})>?
      uaSyncGate;
  final List<({String userAgent, bool? forceOverride})> uaCalls = [];

  @override
  Future<SuwayomiServerInfo> bootstrap() async => connected
      ? const SuwayomiServerInfo(
          name: 'Test',
          version: 'v2.0',
          buildType: 'test',
          username: '',
          connected: true,
        )
      : SuwayomiServerInfo.disconnected;

  @override
  Future<({String userAgent, String customUserAgent, bool forceOverride})>
      setDefaultUserAgent({
    required String userAgent,
    bool? forceOverride,
  }) async {
    uaCalls.add((userAgent: userAgent, forceOverride: forceOverride));
    if (uaSyncEntered != null && !uaSyncEntered!.isCompleted) {
      uaSyncEntered!.complete();
    }
    if (uaSyncGate != null) {
      return uaSyncGate!.future;
    }
    if (uaSyncError != null) {
      throw uaSyncError!;
    }
    return (
      userAgent: userAgent.isNotEmpty ? userAgent : webUA,
      customUserAgent: userAgent,
      forceOverride: forceOverride ?? false,
    );
  }

  @override
  Future<List<SuwayomiCategory>> getCategories() async => const [];
  @override
  Future<List<SuwayomiManga>> getLibraryMangas() async => const [];
  @override
  Future<List<SuwayomiChapter>> getRecentUpdates({int first = 80}) async =>
      const [];
  @override
  Future<List<SuwayomiUpdateError>> getLibraryUpdateErrors() async => const [];
  @override
  Future<List<SuwayomiChapter>> getHistory({int first = 200}) async => const [];
  @override
  Future<List<SuwayomiSource>> getSources() async => const [];
  @override
  Future<List<SuwayomiExtension>> getExtensions({bool refresh = false}) async =>
      const [];
  @override
  Future<List<SuwayomiExtensionStore>> getExtensionStores() async => const [];
  @override
  Future<(bool, List<SuwayomiDownloadItem>)> getDownloadStatus() async =>
      (false, const <SuwayomiDownloadItem>[]);
  @override
  Future<List<SuwayomiChapter>> getDownloadedChapters({
    int first = 200,
    int maxTotal = 2000,
  }) async =>
      const [];
  @override
  Future<(String, bool)> getDownloadSettings() async => ('', false);
  @override
  Stream<(bool, List<SuwayomiDownloadItem>)> observeDownloads({
    void Function(List<int> finishedChapterIds)? onFinished,
  }) =>
      const Stream.empty();
}

void main() {
  group('effectiveWebUA helper', () {
    tearDown(() {
      customGlobalUA = '';
    });

    test('falls back to webUA when empty or whitespace', () {
      customGlobalUA = '';
      expect(effectiveWebUA, webUA);

      customGlobalUA = '   ';
      expect(effectiveWebUA, webUA);
    });

    test('returns trimmed customGlobalUA when set', () {
      customGlobalUA = '  MyReader/1.2.3  ';
      expect(effectiveWebUA, 'MyReader/1.2.3');
    });
  });

  group('SuwayomiClient.setDefaultUserAgent', () {
    test('sends exact GraphQL mutation and input payload', () async {
      final client = _RecordingExecuteClient(baseUrl: 'http://127.0.0.1:4567');
      final res = await client.setDefaultUserAgent(
        userAgent: '  CustomUA/1.0  ',
        forceOverride: true,
      );

      expect(res.userAgent, 'CustomUA/1.0');
      expect(res.customUserAgent, 'CustomUA/1.0');
      expect(res.forceOverride, isTrue);
      expect(
        client.lastQuery,
        contains('mutation SetDefaultUserAgent(\$input: SetDefaultUserAgentInput!)'),
      );
      expect(client.lastQuery, contains('setDefaultUserAgent(input: \$input)'));
      expect(client.lastQuery, contains('userAgent'));
      expect(client.lastQuery, contains('customUserAgent'));
      expect(client.lastQuery, contains('forceOverride'));
      expect(client.lastVariables, {
        'input': {
          'userAgent': 'CustomUA/1.0',
          'forceOverride': true,
        },
      });
    });

    test('omits forceOverride when null and passes blank userAgent on reset',
        () async {
      final client = _RecordingExecuteClient(baseUrl: 'http://127.0.0.1:4567');
      client.nextResponse = {
        'setDefaultUserAgent': {
          'userAgent': webUA,
          'customUserAgent': '',
          'forceOverride': false,
        },
      };
      final res = await client.setDefaultUserAgent(userAgent: '   ');

      expect(res.userAgent, webUA);
      expect(res.customUserAgent, '');
      expect(res.forceOverride, isFalse);
      expect(client.lastVariables, {
        'input': {'userAgent': ''},
      });
    });
  });

  group('SuwayomiService global User-Agent sync', () {
    final service = SuwayomiService.instance;
    late Map<String, _FakeUaServerClient> clients;
    var seq = 0;

    String nextUrl(String label) => 'http://$label-${++seq}.local:4567';

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      customGlobalUA = '';
      clients = {};
      service.debugClientFactory = ({
        required String baseUrl,
        required SuwayomiAuthMode authMode,
        required String username,
        required String password,
        required String customUserAgent,
      }) {
        return clients.putIfAbsent(
          baseUrl,
          () => _FakeUaServerClient(
            baseUrl: baseUrl,
            authMode: authMode,
            username: username,
            password: password,
            customUserAgent: customUserAgent,
          ),
        );
      };
      await service.stopManagedServer();
      await service.setCustomUserAgent('');
      await service.setForceOverrideUserAgent(false);
    });

    tearDown(() async {
      await service.stopManagedServer();
      service.debugClientFactory = null;
      customGlobalUA = '';
    });

    test('does not push empty UA on connect when both local values are default',
        () async {
      final urlA = nextUrl('default-a');
      await service.saveConnection(
        url: urlA,
        mode: SuwayomiAuthMode.none,
        user: '',
        pass: '',
      );
      final clientA = clients[urlA]!;
      expect(service.status.connected, isTrue);
      expect(clientA.uaCalls, isEmpty);
      expect(service.lastUserAgentSyncError, isNull);
    });

    test(
        'updates customGlobalUA, client UA, prefs, and syncs to backend when connected',
        () async {
      final urlA = nextUrl('sync-a');
      await service.saveConnection(
        url: urlA,
        mode: SuwayomiAuthMode.none,
        user: '',
        pass: '',
      );
      final clientA = clients[urlA]!;

      await service.setCustomUserAgent('  YomihimeUA/2.0  ');
      expect(service.customUserAgent, 'YomihimeUA/2.0');
      expect(customGlobalUA, 'YomihimeUA/2.0');
      expect(effectiveWebUA, 'YomihimeUA/2.0');
      expect(clientA.customUserAgent, 'YomihimeUA/2.0');
      expect(clientA.uaCalls.last,
          (userAgent: 'YomihimeUA/2.0', forceOverride: false));
      expect(service.lastUserAgentSyncError, isNull);

      await service.setForceOverrideUserAgent(true);
      expect(service.forceOverrideUserAgent, isTrue);
      expect(clientA.uaCalls.last,
          (userAgent: 'YomihimeUA/2.0', forceOverride: true));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('suwayomi_custom_user_agent'), 'YomihimeUA/2.0');
      expect(prefs.getBool('suwayomi_force_override_user_agent'), isTrue);

      // Explicitly clearing UA while connected sends blank userAgent to reset backend.
      await service.setCustomUserAgent('');
      expect(service.customUserAgent, '');
      expect(customGlobalUA, '');
      expect(effectiveWebUA, webUA);
      expect(clientA.uaCalls.last, (userAgent: '', forceOverride: true));
    });

    test('records lastUserAgentSyncError without throwing on backend failure',
        () async {
      final urlA = nextUrl('fail-a');
      await service.saveConnection(
        url: urlA,
        mode: SuwayomiAuthMode.none,
        user: '',
        pass: '',
      );
      final clientA = clients[urlA]!;
      clientA.uaSyncError = Exception('mutation not found');

      await service.setCustomUserAgent('FailUA/1.0');
      expect(service.customUserAgent, 'FailUA/1.0');
      expect(customGlobalUA, 'FailUA/1.0');
      expect(service.lastUserAgentSyncError, contains('mutation not found'));

      // Recovery clears error.
      clientA.uaSyncError = null;
      await service.setForceOverrideUserAgent(true);
      expect(service.lastUserAgentSyncError, isNull);
    });

    test('does not throw or call backend when disconnected', () async {
      final urlA = nextUrl('offline-a');
      await service.saveConnection(
        url: urlA,
        mode: SuwayomiAuthMode.none,
        user: '',
        pass: '',
      );
      final clientA = clients[urlA]!;
      clientA.uaSyncError = Exception('temporary error');
      await service.setCustomUserAgent('TempUA/1.0');
      expect(service.lastUserAgentSyncError, isNotNull);

      clientA.connected = false;
      expect(await service.checkConnection(), isFalse);
      clientA.uaCalls.clear();

      await service.setCustomUserAgent('OfflineUA/1.0');
      await service.setForceOverrideUserAgent(true);
      expect(customGlobalUA, 'OfflineUA/1.0');
      expect(clientA.customUserAgent, 'OfflineUA/1.0');
      expect(clientA.uaCalls, isEmpty);
      expect(service.lastUserAgentSyncError, isNull);
    });

    test('pushes non-default UA on reconnect and respects M-02 epoch check',
        () async {
      await service.setCustomUserAgent('StickyUA/3.0');
      await service.setForceOverrideUserAgent(true);

      final urlA = nextUrl('epoch-a');
      final urlB = nextUrl('epoch-b');
      await service.saveConnection(
        url: urlA,
        mode: SuwayomiAuthMode.none,
        user: '',
        pass: '',
      );
      final clientA = clients[urlA]!;
      expect(clientA.uaCalls, [
        (userAgent: 'StickyUA/3.0', forceOverride: true),
      ]);

      // Start a slow UA sync on server A, then switch to server B while it is in flight.
      final enteredA = Completer<void>();
      final gateA = Completer<
          ({String userAgent, String customUserAgent, bool forceOverride})>();
      clientA.uaSyncEntered = enteredA;
      clientA.uaSyncGate = gateA;
      final staleSync = service.setCustomUserAgent('RaceUA/1.0');
      await enteredA.future;

      await service.saveConnection(
        url: urlB,
        mode: SuwayomiAuthMode.none,
        user: '',
        pass: '',
      );
      final clientB = clients[urlB]!;
      expect(service.lastUserAgentSyncError, isNull);
      expect(clientB.uaCalls.last,
          (userAgent: 'RaceUA/1.0', forceOverride: true));

      // Failing stale sync from server A must not pollute server B session state.
      gateA.completeError(Exception('stale server A error'));
      await staleSync;
      expect(service.lastUserAgentSyncError, isNull);
    });
  });
}
