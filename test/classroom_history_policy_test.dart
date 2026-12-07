import 'package:deepseek_glass/api/classroom_history_policy.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ChatMessage ask(String text, {String? evidence}) =>
      ChatMessage(role: 'user', content: text, classroomEvidence: evidence);
  ChatMessage reply(String text) =>
      ChatMessage(role: 'assistant', content: text);

  test(
    'classroom requests and unverified downstream legacy turns never replay',
    () {
      final transcript = [
        ask('ordinary before'),
        reply('ordinary text'),
        ask('classroom question', evidence: ''),
        reply('private classroom derivative'),
        ask('legacy ordinary after class'),
        reply('may include private derivative'),
      ];
      final wire = classroomSafeHistory(transcript);
      expect(wire.map((m) => m.content), ['ordinary before', 'ordinary text']);
      expect(transcript, hasLength(6));
    },
  );
  test(
    'new ordinary turns remain usable after a protected history barrier',
    () {
      final isolated = ChatMessage(
        role: 'user',
        content: 'new question',
        isolatedFromClassroom: true,
      );
      final legacy = [
        ask('classroom', evidence: 'private'),
        reply('private result'),
        ask('unverified'),
        reply('unverified result'),
        ChatMessage.fromJson(isolated.toJson()),
        reply('clean result'),
        ask('other unverified'),
        reply('other unverified result'),
      ];
      expect(classroomSafeHistory(legacy).map((m) => m.content), [
        'new question',
        'clean result',
      ]);
      expect(canReplayClassroomSafeTurn(legacy, 0), isFalse);
      expect(canReplayClassroomSafeTurn(legacy, 4), isTrue);
      expect(canReplayClassroomSafeTurn(legacy, 6), isFalse);
    },
  );
}
