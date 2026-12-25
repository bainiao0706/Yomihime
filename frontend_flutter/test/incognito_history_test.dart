import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/sqlite_connection.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_reading_data.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    App.dataPath = (await Directory.systemTemp.createTemp('yomihime-history-')).path;
    await HistoryManager().init();
  });

  for (final existing in [false, true]) {
    test('incognito leaves SQLite and cached history intact: existing=$existing', () async {
      final id = existing ? 8 : 7;
      final db = openSqliteDatabase('${App.dataPath}/history.db');
      addTearDown(db.dispose);
      if (existing) {
        db.execute("insert into history values ('8','Book','','',123456,1,3,4,'3',10)");
        await HistoryManager().updateCache();
      }
      List<Object?> snapshot() => db.select('select * from history order by target')
          .map((row) => row.values.toList()).toList();
      final before = snapshot();
      final cached = HistoryManager().findSync('$id');
      final original = cached?.toMap();
      SuwayomiService.instance.incognitoMode = true;
      final data = SuwayomiReadingData(
        manga: SuwayomiManga.fromJson({'id': id}, (p) => p ?? ''),
        chapters: [
          for (final i in [1, 2])
            SuwayomiChapter.fromJson({'id': i, 'mangaId': id, 'sourceOrder': i}, (p) => p ?? ''),
        ],
      );
      final reader = ComicReadingPage(data, 1, 1);
      final logic = StateController.find<ComicReadingPageLogic>();
      addTearDown(() {
        logic.disposeResources();
        StateController.remove<ComicReadingPageLogic>();
      });
      reader.history.readEpisode.add(1);
      logic
        ..urls = List.filled(10, '')
        ..index = 6
        ..order = 2
        ..index = 9;
      logic.reportReadingProgress(immediate: true);
      data.dispose();
      await DatabaseGateway.instance.guardedRead(() async {});
      expect(snapshot(), before);
      expect(cached?.toMap(), original);
      expect(HistoryManager().findSync('$id')?.toMap(), original);
    });
  }
}
