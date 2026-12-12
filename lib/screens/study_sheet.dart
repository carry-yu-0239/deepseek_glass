import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import '../api/deepseek_client.dart';
import '../ui/prism_motion.dart';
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
  });
  final StudyCourse course;
  final StudyHit? focus;
  final String? selection;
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
  void review([StudyNote? add]) => run(() async {
    final current = await store.load();
    if (add != null) {
      current.insert(0, add);
      await store.save(current);
    }
    notes = current;
    reviewing = true;
  });
  void change(void Function(List<StudyNote>) modify) => run(() async {
    final next = notes.toList();
    modify(next);
    await store.save(next);
    notes = next;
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
      if (notes.isEmpty) const Text('在检索结果中标记疑问，或从资料库加入收藏的聊天答案。'),
      for (final (i, n) in notes.indexed) ...[
        const SizedBox(height: 16),
        Text(n.title, style: title),
        if (n.body.isNotEmpty) Text(n.body),
        for (final e in n.sources.entries)
          Align(
            alignment: Alignment.centerLeft,
            child: button(e.value, () => open(e.key)),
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
    if (widget.focus != null) search();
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
  @override
  Widget build(BuildContext context) {
    final title = prism.AppTextStyle.headline.of(context, emphasized: true);
    final scheme = prism.Theme.of(context).colorScheme;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * .78,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 8),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${course.project.name} · 学习工作台',
                    style: prism.AppTextStyle.title3.of(
                      context,
                      emphasized: true,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                prism.TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('返回课堂'),
                ),
              ],
            ),
            if (busy) const Center(child: prism.ActivityIndicator(size: 16)),
            if (notice.isNotEmpty)
              Semantics(
                liveRegion: true,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * .15,
                  ),
                  child: SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        notice,
                        style: prism.AppTextStyle.footnote.of(context),
                      ),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: ListView(
                key: ValueKey(reviewing),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.symmetric(vertical: 10),
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      LayoutBuilder(
                        builder: (context, bounds) {
                          if (bounds.maxWidth <
                                  MediaQuery.textScalerOf(context).scale(14) *
                                      20 ||
                              MediaQuery.disableAnimationsOf(context)) {
                            return Wrap(
                              spacing: 6,
                              children: [
                                button(
                                  '课程提问',
                                  () => setState(() => reviewing = false),
                                ),
                                button('复习地图 · 查看', () => review()),
                              ],
                            );
                          }
                          return AbsorbPointer(
                            absorbing: busy,
                            child: prism.SegmentedControl<bool>(
                              segments: const [
                                (false, '课程提问'),
                                (true, '复习地图 · 查看'),
                              ],
                              value: reviewing,
                              onChanged: (next) {
                                if (busy) return;
                                if (next) {
                                  review();
                                } else {
                                  setState(() => reviewing = false);
                                }
                              },
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 16),
                      if (!reviewing) ...[
                        prism.TextField(
                          controller: input,
                          minLines: 1,
                          maxLines: 3,
                          decoration: const prism.InputDecoration(
                            hintText: '输入概念或疑问',
                            border: prism.AppShape.input,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            ElasticControl(
                              enabled: !busy,
                              child: prism.FilledButton(
                                onPressed: busy ? null : search,
                                child: const Text('本地检索'),
                              ),
                            ),
                            if (hits.isNotEmpty) button('用 Flash 解释并举例', ask),
                          ],
                        ),
                      ],
                      if (!reviewing && hits.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          '仅点击解释时发送下方问题和节选 · 无推理',
                          style: prism.AppTextStyle.footnote.of(context),
                        ),
                        const SizedBox(height: 20),
                        Text(question, style: title),
                        const SizedBox(height: 8),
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
                                if (question.runes.length > 52) question,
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
                          const SizedBox(height: 10),
                          DecoratedBox(
                            decoration: ShapeDecoration(
                              shape: prism.AppShape.lg,
                              color: scheme.primary.withValues(alpha: .06),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: button(
                                      '[${i + 1}] ${h.label}',
                                      () => open(h.key),
                                    ),
                                  ),
                                  Text(h.excerpt),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ],
                  ),
                  if (reviewing) ...mapView(title),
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
