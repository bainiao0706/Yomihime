import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/suwayomi/suwayomi_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingDownloadPathClient extends SuwayomiClient {
  _RecordingDownloadPathClient({required super.baseUrl});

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
      'setDownloadPathPolicy': {
        'createSourceFolder': false,
        'createMangaFolder': true,
        'pathTemplate': '{manga}/{chapterNumber}_{chapter}',
        'includeComicInfo': false,
        'previewPath': '示例漫画/12_第12话',
      },
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('SuwayomiClient.setDownloadPathPolicy sends expected GraphQL mutation',
      () async {
    final client = _RecordingDownloadPathClient(baseUrl: 'http://127.0.0.1:4567');
    final result = await client.setDownloadPathPolicy(
      createSourceFolder: false,
      createMangaFolder: true,
      pathTemplate: '{manga}/{chapterNumber}_{chapter}',
      includeComicInfo: false,
    );
    expect(result.createSourceFolder, isFalse);
    expect(result.createMangaFolder, isTrue);
    expect(result.pathTemplate, '{manga}/{chapterNumber}_{chapter}');
    expect(result.includeComicInfo, isFalse);
    expect(result.previewPath, '示例漫画/12_第12话');
    expect(client.lastQuery, contains('setDownloadPathPolicy'));
    expect(
      client.lastVariables?['input'],
      {
        'createSourceFolder': false,
        'createMangaFolder': true,
        'pathTemplate': '{manga}/{chapterNumber}_{chapter}',
        'includeComicInfo': false,
      },
    );
  });

  test('SuwayomiService previews paths and persists policy locally', () async {
    SharedPreferences.setMockInitialValues({});
    final service = SuwayomiService.instance;
    await service.setDownloadPathPolicy(
      createSourceFolder: false,
      createMangaFolder: false,
      pathTemplate: '',
      includeComicInfo: false,
    );
    expect(service.previewDownloadPath(), '示例漫画 - 汉化组_第12话');
    expect(
      service.previewDownloadPath(createSourceFolder: true),
      'ExampleSource/示例漫画 - 汉化组_第12话',
    );
    expect(
      service.previewDownloadPath(
        pathTemplate: '../../C:/{author}/{manga}/{chapter}:*?',
      ),
      '示例作者/示例漫画/第12话___',
    );

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('suwayomi_dl_create_source_folder'), isFalse);
    expect(prefs.getBool('suwayomi_dl_create_manga_folder'), isFalse);
    expect(prefs.getBool('suwayomi_dl_include_comic_info'), isFalse);

    await service.setDownloadNotifyOnComplete(false);
    expect(prefs.getBool('suwayomi_dl_notify_on_complete'), isFalse);
  });
}
