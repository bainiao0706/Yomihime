import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/suwayomi/suwayomi_client.dart';

class _MigrationClient extends SuwayomiClient {
  _MigrationClient() : super(baseUrl: 'http://localhost');

  late String queryText;

  @override
  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    bool allowRefresh = true,
  }) async {
    queryText = query;
    return {
      'migrateManga': {
        'targetManga': {'id': 2},
        'copiedChaptersCount': 1,
        if (query.contains('unmatchedChapterNames'))
          'unmatchedChapterNames': ['第 2 话', '第 3 话'],
      },
    };
  }
}

void main() {
  test('migration returns all unmatched names alongside copied count', () async {
    final client = _MigrationClient();
    List<String>? missing;
    final result = await client.migrateManga(
      sourceMangaId: 1,
      targetMangaId: 2,
      onUnmatchedChapters: (names) => missing = names,
    );
    expect(result.$1.id, 2);
    expect(result.$3, 1);
    expect(missing, ['第 2 话', '第 3 话']);
  });

  test('existing callers retain their original selection and result', () async {
    final client = _MigrationClient();
    final result = await client.migrateManga(sourceMangaId: 1, targetMangaId: 2);
    expect(client.queryText, isNot(contains('unmatchedChapterNames')));
    expect(result.$3, 1);
  });
}
