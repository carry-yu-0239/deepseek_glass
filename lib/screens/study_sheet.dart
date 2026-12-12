import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import '../api/deepseek_client.dart';
import '../services/study.dart';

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
    final title = prism.AppTextStyle.headline.of(context);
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
                    style: title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                prism.TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('返回课堂'),
                ),
              ],
            ),
            if (busy) const prism.ActivityIndicator(size: 16),
            if (notice.isNotEmpty) Text(notice),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 12),
                children: [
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
                      if (hits.isNotEmpty) button('用 Flash 解释并举例', ask),
                    ],
                  ),
                  if (hits.isNotEmpty) ...[
                    Text(
                      '仅点击解释时发送下方问题和节选 · 无推理',
                      style: prism.AppTextStyle.footnote.of(context),
                    ),
                    Text(question, style: title),
                    if (answer.isNotEmpty)
                      prism.SelectableText(
                        answer,
                        style: prism.AppTextStyle.body.of(context),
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
