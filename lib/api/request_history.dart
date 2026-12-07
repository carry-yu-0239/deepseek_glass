import '../models/chat_message.dart';

Map<String, dynamic> assistantParam(
  ChatMessage reply, {
  bool prefix = false,
  bool thinking = false,
}) {
  final unsigned = reply.blocks
      .where(
        (block) =>
            block['type'] == 'web_fetch_tool_result' &&
            block['kind'] == 'read_link' &&
            (block['content'] as Map?)?['type'] == 'web_fetch_result' &&
            (block['signature']?.toString().trim().isEmpty ?? true),
      )
      .map((b) => b['tool_use_id'])
      .toSet();
  final content = <Map<String, dynamic>>[];
  Map<String, dynamic>? current;
  for (final block in reply.blocks) {
    final type = block['type'];
    if (type == 'text') {
      final text = block['text']?.toString() ?? '';
      if (text.isEmpty) continue;
      if (current != null) {
        current['text'] = '${current['text']}$text';
      } else {
        final separator = content.isNotEmpty && content.last['type'] == 'text'
            ? '\n\n'
            : '';
        current = {'type': 'text', 'text': '$separator$text'};
        content.add(current);
      }
      continue;
    }
    if (prefix &&
        type == 'thinking' &&
        (block['thinking']?.toString().trim().isEmpty ?? true))
      continue;
    current = null;
    if (prefix &&
        thinking &&
        type == 'thinking' &&
        (block['signature']?.toString().trim().isNotEmpty ?? false)) {
      content.add({
        'type': type,
        'thinking': block['thinking'],
        'signature': block['signature'],
      });
    } else if (type == 'server_tool_use' &&
        block['kind'] == 'read_link' &&
        !unsigned.contains(block['id'])) {
      content.add({
        for (final key in ['type', 'id', 'name', 'input', 'kind'])
          key: block[key],
      });
    } else if (type == 'web_fetch_tool_result' &&
        block['kind'] == 'read_link' &&
        !unsigned.contains(block['tool_use_id'])) {
      content.add(block);
    }
  }
  if (!content.any((b) => b['type'] == 'text') &&
      reply.content.trim().isNotEmpty) {
    content.add({'type': 'text', 'text': reply.content});
  }
  return {'role': 'assistant', 'content': content};
}

List<Map<String, dynamic>> requestHistory(
  List<ChatMessage> history, {
  ChatMessage? prefix,
  bool thinking = false,
}) {
  if (history.isEmpty || !history.last.isUser) throw ArgumentError('缺少本轮提问');
  final result = <Map<String, dynamic>>[];
  for (var i = 0; i + 1 < history.length - 1; i++) {
    final question = history[i], reply = history[i + 1];
    if (question.isUser &&
        question.hasRequestInput &&
        !reply.isUser &&
        reply.content.trim().isNotEmpty &&
        (reply.status == MessageStatus.completed || reply.canContinue)) {
      result.addAll([question.toApiJson(), assistantParam(reply)]);
      i++;
    }
  }
  result.add(history.last.toApiJson());
  if (prefix?.canContinue ?? false) {
    result.add(assistantParam(prefix!, prefix: true, thinking: thinking));
  }
  return result;
}
