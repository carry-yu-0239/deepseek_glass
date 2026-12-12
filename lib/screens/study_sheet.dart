import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import '../api/deepseek_client.dart';
import '../services/study.dart';
import '../services/study_practice.dart';
import '../services/study_map.dart';

class StudySheet extends StatefulWidget {
  const StudySheet({
    super.key,
    required this.course,
    required this.client,
    required this.credential,
    this.focus,
    this.selection,
    this.reply,
  });
  final StudyCourse course;
  final StudyHit? focus;
  final String? selection, reply;
  final DeepSeekClient Function() client;
  final String? Function() credential;
  @override
  State<StudySheet> createState() => _StudySheetState();
}

class _StudySheetState extends State<StudySheet> {
  StudyCourse get course => widget.course;
  late final input = TextEditingController(
    text: clipStudy(widget.selection ?? widget.focus?.raw ?? '', 240),
  );
  final abort = Completer<void>();
  List<StudyHit> hits = [];
  String question = '', answer = '', notice = '';
  bool busy = false;
  late final store = StudyMap(course.project.id);
  List<StudyNote> notes = [];
  (int, String)? expanded;
  bool reviewing = false;
  final excluded = <String>{};
  bool get fromChat => widget.reply != null;
  bool showReply = false;
  StudyNote? latest;
  Future<void> resume() async {
    try {
      final saved = await store.load();
      if (mounted && course.permits(course.owner))
        setState(() => latest = saved.firstOrNull);
    } catch (_) {
      // Opening the map will surface a storage error.
    }
  }

  Future<bool> verify(Iterable<String> keys) async {
    for (final key in keys) {
      if (await course.resolve(key) == null) {
        notice = '来源已失效';
        hits.removeWhere((h) => h.key == key);
        return false;
      }
    }
    return mounted && course.permits(course.owner);
  }

  void review([StudyNote? add]) => run(() async {
    final current = await store.load();
    if (add != null) {
      if (!await verify(add.sources.keys)) return;
      current.insert(0, add);
      await store.save(current);
    }
    notes = current;
    latest = notes.firstOrNull;
    reviewing = true;
  });
  void change(void Function(List<StudyNote>) modify) => run(() async {
    final next = notes.toList();
    modify(next);
    await store.save(next);
    notes = next;
    latest = notes.firstOrNull;
  });
  Future<void> edit(int index) async {
    final n = notes[index];
    final updated = await prism.showFormSheet<StudyNote>(
      context: context,
      builder: (_) => _EditNote(note: n),
    );
    if (mounted && updated != null) change((list) => list[index] = updated);
  }

  String? activeDrill;
  Widget practice(int index, StudyNote note, String topic) {
    final count = independent(note, topic);
    final questions = drills.where((d) => d.topic == topic).toList();
    final next = questions
        .where((d) => !note.progress.containsKey(d.id))
        .firstOrNull;
    final selected = questions.where((q) => q.id == activeDrill).firstOrNull;
    final d = selected ?? next ?? questions.first;
    final history = note.progress[d.id] ?? '';
    final hinted = history.endsWith('提示');
    final done = history.isNotEmpty && !hinted;
    void record([int? value]) => change((list) {
      activeDrill = d.id;
      list[index] = d.record(note, value);
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$topic · 不同题独立答对 $count/4 · ${count < 2 ? "待复习" : "建议隔日再练"}',
          style: prism.AppTextStyle.headline.of(context),
        ),
        Text(d.prompt),
        if (hinted) Text(d.hint),
        if (done) Text('$history · ${d.solution}'),
        Wrap(
          children: [
            for (final option in d.choices)
              button('$option', () => record(option)),
            if (!done && !hinted) button('看提示', () => record()),
            button(
              '换一题',
              () => setState(
                () => activeDrill =
                    questions[(questions.indexOf(d) + 1) % questions.length].id,
              ),
            ),
          ],
        ),
      ],
    );
  }

  List<Widget> mapView(TextStyle title) {
    final saved = course.savedAnswers();
    return [
      Text('复习地图', style: title),
      if (notes.isEmpty) const Text('在检索结果中标记疑问，或从资料库加入收藏的聊天答案。'),
      for (final (i, n) in notes.indexed) ...[
        const SizedBox(height: 16),
        Text(n.title, style: title),
        if (n.body.isNotEmpty) Text(n.body),
        for (final e in n.sources.entries)
          sourceRow(
            e.value,
            () => open(e.key),
            () => change((list) {
              list[i] = StudyNote(
                n.title,
                n.body,
                Map.of(n.sources)..remove(e.key),
                progress: n.progress,
              );
            }),
          ),
        Wrap(
          children: [
            for (final topic in topics(n))
              button(
                '练习 · $topic',
                () => setState(() {
                  expanded = expanded == (i, topic) ? null : (i, topic);
                  activeDrill = null;
                }),
              ),
            button('编辑', () => edit(i)),
            if (i > 0)
              button(
                '上移',
                () => change((list) => list.insert(i - 1, list.removeAt(i))),
              ),
            if (i > 0)
              button(
                '并入上一条',
                () => change((list) {
                  list[i - 1] = list[i - 1].merge(list.removeAt(i));
                }),
              ),
            button('移除', () => change((list) => list.removeAt(i))),
          ],
        ),
        for (final topic in topics(n))
          if (expanded == (i, topic)) practice(i, n, topic),
      ],
      if (saved.isNotEmpty) ...[
        Text('资料库 · 收藏的聊天答案', style: title),
        for (final h in saved)
          button(
            '加入 · ${h.label}',
            () => review(StudyNote(h.label, '', {h.key: '查看收藏原文'})),
          ),
      ],
    ];
  }

  @override
  void initState() {
    super.initState();
    if (widget.focus != null || fromChat) {
      search();
    } else {
      resume();
    }
  }

  @override
  void dispose() {
    abort.complete();
    input.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      notice = '';
    });
    try {
      if (!course.permits(course.owner)) throw StateError('scope');
      await action();
    } catch (_) {
      notice = '操作失败，请检查来源、权限或网络后重试';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void search() => run(() async {
    question = clipStudy(input.text.trim(), 240);
    answer = '';
    excluded.clear();
    hits = [];
    if (question.isEmpty) {
      notice = '请输入问题';
      return;
    }
    hits = await course.search(question, widget.focus);
    if (hits.isEmpty) notice = '课程证据不足，请补充课堂或资料';
  });
  void ask() => run(() async {
    final key = widget.credential();
    if (key == null || key.isEmpty) {
      notice = '请先配置 DeepSeek 密钥';
      return;
    }
    for (final h in hits) {
      if (await course.resolve(h.key) == null) {
        notice = '来源已失效，请重新检索';
        return;
      }
    }
    if (!mounted || widget.credential() != key) return;
    answer = await explainStudy(
      widget.client(),
      key,
      question,
      hits,
      abort.future,
    );
  });
  void open(String key) => run(() async {
    final h = await course.resolve(key);
    if (!mounted) return;
    if (h == null) {
      notice = '来源已失效';
      hits.removeWhere((h) => h.key == key);
      return;
    }
    prism.showFormSheet<void>(
      context: context,
      builder: (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(h.label, style: prism.AppTextStyle.headline.of(ctx)),
            prism.SelectableText(h.raw, style: prism.AppTextStyle.body.of(ctx)),
            prism.TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('返回工作台'),
            ),
          ],
        ),
      ),
    );
  });
  Widget button(String label, VoidCallback action) =>
      prism.TextButton(onPressed: busy ? null : action, child: Text(label));
  Widget sourceRow(
    String label,
    VoidCallback preview,
    VoidCallback remove, {
    bool removed = false,
  }) => Row(
    children: [
      Expanded(
        child: Align(
          alignment: Alignment.centerLeft,
          child: button(label, preview),
        ),
      ),
      button(removed ? '恢复' : '移除引用', remove),
    ],
  );

  Widget desk(TextStyle title) {
    final included = hits.where((h) => !excluded.contains(h.key)).toList();
    final intro = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(question, style: title),
        const SizedBox(height: 8),
        Text(
          widget.reply!,
          style: prism.AppTextStyle.body
              .of(context)
              .copyWith(overflow: TextOverflow.clip),
          maxLines: showReply || widget.reply!.runes.length <= 60 ? null : 3,
          overflow: showReply || widget.reply!.runes.length <= 60
              ? TextOverflow.clip
              : TextOverflow.ellipsis,
        ),
        if (widget.reply!.runes.length > 60)
          button(
            showReply ? '收起回答' : '展开回答',
            () => setState(() => showReply = !showReply),
          ),
        const SizedBox(height: 12),
        if (included.isNotEmpty)
          prism.FilledButton(
            onPressed: busy
                ? null
                : () => review(
                    StudyNote(
                      clipStudy(question, 52),
                      question.runes.length > 52 ? question : '',
                      {for (final h in included) h.key: h.label},
                    ),
                  ),
            child: Text('存到复习 · ${included.length} 条引用'),
          )
        else if (!busy && hits.isNotEmpty)
          const Text('恢复至少一条引用后保存'),
        if (!busy && hits.isEmpty) button('重新检索', search),
      ],
    );
    final evidence = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('课堂原文 · 本地匹配', style: title),
        Text(
          '点开查看原文。以下是按问题找到的相关内容。',
          style: prism.AppTextStyle.footnote.of(context),
        ),
        for (final h in hits) ...[
          const SizedBox(height: 12),
          sourceRow(
            h.label,
            () => open(h.key),
            () => setState(() {
              if (!excluded.add(h.key)) excluded.remove(h.key);
            }),
            removed: excluded.contains(h.key),
          ),
          if (!excluded.contains(h.key)) Text(h.excerpt),
        ],
      ],
    );
    return LayoutBuilder(
      builder: (_, box) {
        if (box.maxWidth >= 680)
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: SingleChildScrollView(child: intro)),
              const SizedBox(width: 28),
              Expanded(flex: 2, child: SingleChildScrollView(child: evidence)),
            ],
          );
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [intro, const SizedBox(height: 16), evidence],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = prism.AppTextStyle.headline.of(context);
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * .82,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: Text(
                    fromChat
                        ? course.project.name
                        : '${course.project.name} · 学习工作台',
                    style: title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Flexible(
                  flex: 3,
                  child: button(
                    reviewing
                        ? (fromChat ? '回到问题' : '课程提问')
                        : (fromChat ? '复习地图' : '复习地图 · 查看'),
                    () => reviewing
                        ? setState(() => reviewing = false)
                        : review(),
                  ),
                ),
                Flexible(
                  flex: 3,
                  child: prism.TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(fromChat ? '返回聊天' : '返回课堂'),
                  ),
                ),
              ],
            ),
            if (busy) const prism.ActivityIndicator(size: 16),
            if (notice.isNotEmpty)
              Semantics(liveRegion: true, child: Text(notice)),
            Expanded(
              child: fromChat && !reviewing
                  ? desk(title)
                  : ListView(
                      key: ValueKey(reviewing),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      children: reviewing
                          ? mapView(title)
                          : [
                              if (latest case final note?)
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: button(
                                    '继续复习 · ${note.title}',
                                    () => review(),
                                  ),
                                ),
                              prism.TextField(
                                controller: input,
                                minLines: 1,
                                maxLines: 3,
                                decoration: const prism.InputDecoration(
                                  hintText: '输入概念或疑问',
                                  border: prism.AppShape.input,
                                ),
                              ),
                              Wrap(
                                children: [
                                  button('本地检索', search),
                                  if (hits.isNotEmpty)
                                    button('用 Flash 解释并举例', ask),
                                ],
                              ),
                              if (hits.isNotEmpty) ...[
                                Text(
                                  '仅点击解释时发送下方问题和节选 · 无推理',
                                  style: prism.AppTextStyle.footnote.of(
                                    context,
                                  ),
                                ),
                                Text(question, style: title),
                                if (answer.isNotEmpty)
                                  prism.SelectableText(
                                    answer,
                                    style: prism.AppTextStyle.body.of(context),
                                  ),
                                button(
                                  '标记到复习地图',
                                  () => review(
                                    StudyNote(
                                      clipStudy(question, 52),
                                      [
                                        if (question.runes.length > 52)
                                          question,
                                        answer,
                                      ].join('\n'),
                                      {
                                        for (final (i, h) in hits.indexed)
                                          h.key: '[${i + 1}] ${h.label}',
                                      },
                                    ),
                                  ),
                                ),
                                for (final (i, h) in hits.indexed) ...[
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: button(
                                      '[${i + 1}] ${h.label}',
                                      () => open(h.key),
                                    ),
                                  ),
                                  Text(h.excerpt),
                                ],
                              ],
                            ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EditNote extends StatefulWidget {
  const _EditNote({required this.note});
  final StudyNote note;
  @override
  State<_EditNote> createState() => _EditNoteState();
}

class _EditNoteState extends State<_EditNote> {
  late final title = TextEditingController(text: widget.note.title);
  late final body = TextEditingController(text: widget.note.body);
  @override
  void dispose() {
    title.dispose();
    body.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.all(18),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        prism.TextField(
          key: const ValueKey('study-title'),
          controller: title,
          decoration: const prism.InputDecoration(
            hintText: '概念或疑问',
            border: prism.AppShape.input,
          ),
        ),
        const SizedBox(height: 10),
        prism.TextField(
          controller: body,
          minLines: 3,
          maxLines: 8,
          decoration: const prism.InputDecoration(
            hintText: '写下自己的理解',
            border: prism.AppShape.input,
          ),
        ),
        prism.TextButton(
          onPressed: () {
            if (title.text.trim().isNotEmpty)
              Navigator.pop(
                context,
                widget.note.edit(title.text.trim(), body.text),
              );
          },
          child: const Text('保存笔记'),
        ),
      ],
    ),
  );
}
