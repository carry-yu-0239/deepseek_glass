import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class StudyNote {
  const StudyNote(
    this.title,
    this.body,
    this.sources, {
    this.progress = const {},
  });
  final String title, body;
  final Map<String, String> sources;
  final Map<String, String> progress;
  StudyNote edit(String name, String text) =>
      StudyNote(name, text, sources, progress: progress);
  StudyNote merge(StudyNote other) => StudyNote(
    title,
    [body, other.title, other.body].where((s) => s.isNotEmpty).join('\n'),
    {...sources, ...other.sources},
    progress: {...other.progress, ...progress},
  );
  Map<String, Object> toJson() => {
    'title': title,
    'body': body,
    'sources': sources,
    'progress': progress,
  };
  factory StudyNote.fromJson(Map m) => StudyNote(
    m['title'],
    m['body'],
    Map<String, String>.from(m['sources']),
    progress: Map<String, String>.from(m['progress']),
  );
}

/// Separate encrypted local notes. Never write through chat or classroom codecs.
class StudyMap {
  StudyMap(String project) : key = 'study.v1.$project';
  StudyMap.lesson(String session) : key = 'study.lesson.v1.$session';
  final String key;
  static const secure = FlutterSecureStorage();
  Future<List<StudyNote>> load() async => [
    for (final m in jsonDecode(await secure.read(key: key) ?? '[]'))
      StudyNote.fromJson(m),
  ];
  Future<void> save(List<StudyNote> notes) async {
    final data = jsonEncode(notes);
    if (utf8.encode(data).length > 256 * 1024) throw StateError('复习地图已满');
    await secure.write(key: key, value: data);
  }

  Future<void> clear() => secure.delete(key: key);
}
