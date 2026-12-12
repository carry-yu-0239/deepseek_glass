import 'package:deepseek_glass/services/study_map.dart';
import 'package:deepseek_glass/services/study_practice.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'revision, merge and course isolation survive encrypted store reload',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final store = StudyMap('a');
      const n = StudyNote('CALL', '笔记', {'C1': '课程一'});
      final first = drills.first.record(n, 105);
      final merged = first
          .edit('返回地址', '手工修改')
          .merge(const StudyNote('栈帧', '第二课', {'C2': '课程二'}));
      await store.save([merged]);
      expect(await StudyMap('b').load(), isEmpty);
      final saved = (await StudyMap('a').load()).single;
      expect(saved.sources.keys, containsAll(['C1', 'C2']));
      expect(saved.body, contains('手工修改'));
      expect(independent(saved, '返回地址'), 1);
      await store.clear();
      expect(await store.load(), isEmpty);
    },
  );
  test('wrong attempts and hints never count as independent successes', () {
    var n = const StudyNote('栈帧', '', {});
    final d = drills[4];
    expect(d.answer, 1008);
    n = d.record(n, 1024);
    n = d.record(n, 1008);
    expect(independent(n, '栈帧'), 0);
    n = drills[5].record(drills[5].record(n), 768);
    expect(independent(n, '栈帧'), 0);
    n = drills[6].record(n, 1984);
    n = drills[6].record(n, 1984);
    expect(independent(n, '栈帧'), 1);
    expect(independent(n, '返回地址'), 0);
  });
}
