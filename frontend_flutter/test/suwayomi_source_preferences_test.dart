import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/suwayomi/suwayomi_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:pica_comic/suwayomi/suwayomi_source_sheets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final previousHttpOverrides = HttpOverrides.current;
  setUpAll(() {
    HttpOverrides.global = null;
  });
  tearDownAll(() {
    HttpOverrides.global = previousHttpOverrides;
  });

  late HttpServer server;
  late String serverUrl;
  late List<Map<String, dynamic>> capturedRequests;
  late List<Map<String, dynamic>> serverPrefs;
  late bool swapChecked;

  Map<String, dynamic> switchPrefJson({
    required String key,
    required String title,
    required bool value,
  }) =>
      {
        '__typename': 'SwitchPreference',
        'key': key,
        'title': title,
        'summary': null,
        'visible': true,
        'enabled': true,
        'switchValue': value,
        'switchDefault': false,
      };

  setUp(() async {
    capturedRequests = [];
    swapChecked = false;
    serverPrefs = [
      switchPrefJson(key: 'pref_a', title: 'Alpha Switch', value: false),
      switchPrefJson(key: 'pref_b', title: 'Beta Switch', value: false),
    ];

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    serverUrl = 'http://127.0.0.1:${server.port}';
    server.listen((req) async {
      final rawBody = await utf8.decoder.bind(req).join();
      final body = jsonDecode(rawBody) as Map<String, dynamic>;
      capturedRequests.add(body);
      final query = body['query'] as String? ?? '';
      final vars = (body['variables'] as Map<String, dynamic>?) ?? const {};

      Map<String, dynamic> reply;
      if (query.contains('SourcePrefs')) {
        reply = {
          'data': {
            'source': {
              'id': '1001',
              'name': 'TestSource',
              'displayName': 'Test Source',
              'lang': 'zh',
              'iconUrl': '',
              'supportsLatest': false,
              'isNsfw': false,
              'isConfigurable': true,
              'baseUrl': serverUrl,
              'homeUrl': serverUrl,
              'preferences': serverPrefs,
            },
          },
        };
      } else if (query.contains('SourceCookies')) {
        reply = {
          'data': {
            'source': {'cookies': const []},
          },
        };
      } else if (query.contains('UpdateSourcePref')) {
        final input = vars['input'] as Map<String, dynamic>;
        final change = input['change'] as Map<String, dynamic>;
        final pos = change['position'] as int;
        final expectedKey = change['key'] as String?;
        final expectedType = change['preferenceType'] as String?;

        if (pos < 0 || pos >= serverPrefs.length) {
          reply = {
            'errors': [
              {'message': 'Preference position $pos out of bounds'},
            ],
          };
        } else {
          final actual = serverPrefs[pos];
          final actualKey = actual['key'] as String?;
          final actualType = actual['__typename'] as String?;
          if (expectedKey != null && actualKey != expectedKey) {
            swapChecked = true;
            reply = {
              'errors': [
                {
                  'message':
                      "Preference key mismatch at position $pos: expected '$expectedKey' but found '$actualKey'",
                },
              ],
            };
          } else if (expectedType != null &&
              actualType?.toLowerCase() != expectedType.trim().toLowerCase()) {
            reply = {
              'errors': [
                {
                  'message':
                      "Preference type mismatch at position $pos: expected '$expectedType' but found '$actualType'",
                },
              ],
            };
          } else {
            if (change.containsKey('switchState')) {
              actual['switchValue'] = change['switchState'] as bool;
            }
            reply = {
              'data': {
                'updateSourcePreference': {
                  'preferences': serverPrefs,
                },
              },
            };
          }
        }
      } else {
        reply = {'data': const {}};
      }

      req.response
        ..statusCode = HttpStatus.ok
        ..persistentConnection = false
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(reply))
        ..close();
    });

    SuwayomiService.instance.client = SuwayomiClient(baseUrl: serverUrl);
  });

  tearDown(() async {
    await server.close(force: true);
  });

  test(
      'updateSourcePreference sends key and preferenceType when provided, and omits them for legacy/empty calls',
      () async {
    final client = SuwayomiService.instance.client;

    // Full call with key, preferenceType (with surrounding whitespace), and typed state.
    await client.updateSourcePreference(
      sourceId: '1001',
      position: 0,
      key: 'pref_a',
      preferenceType: ' SwitchPreference ',
      switchState: true,
    );
    final reqWithMeta = capturedRequests.last;
    final changeWithMeta =
        ((reqWithMeta['variables'] as Map<String, dynamic>)['input']
            as Map<String, dynamic>)['change'] as Map<String, dynamic>;
    expect(changeWithMeta, {
      'position': 0,
      'key': 'pref_a',
      'preferenceType': 'SwitchPreference',
      'switchState': true,
    });

    // Legacy call omitting key and preferenceType.
    await client.updateSourcePreference(
      sourceId: '1001',
      position: 1,
      switchState: true,
    );
    final reqLegacy = capturedRequests.last;
    final changeLegacy =
        ((reqLegacy['variables'] as Map<String, dynamic>)['input']
            as Map<String, dynamic>)['change'] as Map<String, dynamic>;
    expect(changeLegacy.containsKey('key'), isFalse);
    expect(changeLegacy.containsKey('preferenceType'), isFalse);
    expect(changeLegacy, {'position': 1, 'switchState': true});

    // Empty key / blank preferenceType must also be omitted.
    await client.updateSourcePreference(
      sourceId: '1001',
      position: 0,
      key: '',
      preferenceType: '   ',
      switchState: false,
    );
    final reqEmpty = capturedRequests.last;
    final changeEmpty =
        ((reqEmpty['variables'] as Map<String, dynamic>)['input']
            as Map<String, dynamic>)['change'] as Map<String, dynamic>;
    expect(changeEmpty.containsKey('key'), isFalse);
    expect(changeEmpty.containsKey('preferenceType'), isFalse);
    expect(changeEmpty, {'position': 0, 'switchState': false});
  });

  testWidgets(
      'SuwayomiSourceSettingsPage submits key + preferenceType and surfaces error without corrupting swapped same-type pref',
      (tester) async {
    final source = SuwayomiSource.fromJson(
      {
        'id': '1001',
        'name': 'TestSource',
        'displayName': 'Test Source',
        'lang': 'zh',
        'iconUrl': '',
        'supportsLatest': false,
        'isNsfw': false,
        'isConfigurable': true,
        'baseUrl': serverUrl,
        'homeUrl': serverUrl,
      },
      (p) => p ?? '',
    );

    Future<void> waitForFinder(Finder finder) async {
      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while (DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(milliseconds: 20));
          if (finder.evaluate().isNotEmpty) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(
      MaterialApp(
        home: SuwayomiSourceSettingsPage(source: source),
      ),
    );
    await waitForFinder(find.text('Alpha Switch'));

    expect(find.text('Alpha Switch'), findsOneWidget);
    expect(find.text('Beta Switch'), findsOneWidget);

    // Toggle pref_a (position 0).
    await tester.tap(find.text('Alpha Switch'));
    await waitForFinder(find.textContaining('已保存插件配置'));

    final firstUpdate = capturedRequests
        .where((r) => (r['query'] as String).contains('UpdateSourcePref'))
        .single;
    final firstChange =
        ((firstUpdate['variables'] as Map<String, dynamic>)['input']
            as Map<String, dynamic>)['change'] as Map<String, dynamic>;
    expect(firstChange, {
      'position': 0,
      'key': 'pref_a',
      'preferenceType': 'SwitchPreference',
      'switchState': true,
    });
    expect(serverPrefs[0]['switchValue'], isTrue);
    expect(serverPrefs[1]['switchValue'], isFalse);

    // Simulate backend reordering same-type preferences between load and submit.
    serverPrefs = [serverPrefs[1], serverPrefs[0]];
    expect(serverPrefs[0]['key'], 'pref_b');
    expect(serverPrefs[0]['switchValue'], isFalse);

    // User toggles Alpha Switch again (still displayed at stale position 0).
    await tester.tap(find.text('Alpha Switch'));
    await waitForFinder(find.textContaining('保存失败'));

    final updates = capturedRequests
        .where((r) => (r['query'] as String).contains('UpdateSourcePref'))
        .toList();
    expect(updates, hasLength(2));
    final secondChange =
        ((updates[1]['variables'] as Map<String, dynamic>)['input']
            as Map<String, dynamic>)['change'] as Map<String, dynamic>;
    expect(secondChange, {
      'position': 0,
      'key': 'pref_a',
      'preferenceType': 'SwitchPreference',
      'switchState': false,
    });

    // Server detected the key mismatch and rejected the stale write.
    expect(swapChecked, isTrue);
    // pref_b on server was NOT corrupted.
    expect(serverPrefs[0]['key'], 'pref_b');
    expect(serverPrefs[0]['switchValue'], isFalse);
    // pref_a on server also remains true.
    expect(serverPrefs[1]['key'], 'pref_a');
    expect(serverPrefs[1]['switchValue'], isTrue);
    // UI surfaces the error message.
    expect(find.textContaining('保存失败'), findsOneWidget);
    expect(find.textContaining('Preference key mismatch'), findsOneWidget);
    // Local switch values remain uncorrupted (Alpha=true, Beta=false).
    final alphaTile = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Alpha Switch'),
    );
    final betaTile = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Beta Switch'),
    );
    expect(alphaTile.value, isTrue);
    expect(betaTile.value, isFalse);
  });
}
