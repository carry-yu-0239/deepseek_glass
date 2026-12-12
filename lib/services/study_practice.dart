import 'study_map.dart';

class Drill {
  const Drill(this.topic, this.start, this.step, this.target);
  final String topic;
  final int start, step, target;
  bool get frame => topic == '栈帧';
  String get id => '$topic/$start/$step';
  int get answer => frame ? start - step : start + step;
  String get prompt => frame
      ? '栈向低地址增长，SP 为 $start。建立栈帧仅分配 $step 字节后，SP 是多少？'
      : 'CALL 从地址 $start 开始，长 $step 字节，跳转到 $target。返回地址是多少？';
  String get hint => frame ? '向低地址增长意味着分配空间时栈指针减小。' : '返回时继续执行 CALL 的下一条指令。';
  String get solution => '$start ${frame ? "−" : "+"} $step = $answer';
  List<int> get choices => [answer, start, target]..sort();
  StudyNote record(StudyNote note, [int? choice]) {
    final previous = note.progress[id] ?? '';
    final mark = choice == null
        ? '提示'
        : choice != answer
        ? '未答对'
        : previous.isEmpty
        ? '独立答对'
        : previous.endsWith('提示')
        ? '提示后答对'
        : '重做答对';
    final history = previous.split(' · ').where((v) => v.isNotEmpty).toSet()
      ..remove(mark)
      ..add(mark);
    return StudyNote(
      note.title,
      note.body,
      note.sources,
      progress: {...note.progress, id: history.join(' · ')},
    );
  }
}

const drills = [
  Drill('返回地址', 100, 5, 300),
  Drill('返回地址', 240, 2, 80),
  Drill('返回地址', 512, 4, 128),
  Drill('返回地址', 810, 3, 900),
  Drill('栈帧', 1024, 16, 1040),
  Drill('栈帧', 800, 32, 832),
  Drill('栈帧', 2048, 64, 2112),
  Drill('栈帧', 512, 8, 520),
];
List<String> topics(StudyNote n) => [
  if (RegExp(r'\bcall\b|返回地址', caseSensitive: false).hasMatch(n.title)) '返回地址',
  if (n.title.contains('栈帧')) '栈帧',
];
int independent(StudyNote n, String topic) => drills
    .where(
      (d) => d.topic == topic && n.progress[d.id]?.contains('独立答对') == true,
    )
    .length;
