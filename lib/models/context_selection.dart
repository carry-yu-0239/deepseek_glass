/// Optional sources excluded from one submitted turn. Explicit references and
/// files remain part of the draft until the sender removes them.
enum ContextSource {
  history('历史对话'),
  project('项目自动检索'),
  transcript('课堂转录'),
  classroomFiles('课堂资料');

  const ContextSource(this.label);
  final String label;
}
