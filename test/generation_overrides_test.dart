import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_overrides.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/workspace.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'turn overrides session, project and global without widening classroom search',
    () {
      const global = GenerationSettings(search: true);
      const project = GenerationOverrides(
        model: 'deepseek-v4-pro',
        search: true,
        effort: 'low',
      );
      const chat = GenerationOverrides(effort: 'max', readLinks: false);
      final defaultChat = GenerationOverrides.resolve(
        global: global,
        project: project,
        chat: chat,
      );
      expect(defaultChat.model, 'deepseek-v4-pro');
      expect(defaultChat.effort, 'max');
      expect(defaultChat.readLinks, isFalse);
      expect(defaultChat.search, isTrue);
      final classDefault = GenerationOverrides.resolve(
        global: global,
        project: project,
        chat: chat,
        classroom: true,
      );
      expect(classDefault.search, isFalse);
      final override = GenerationOverrides.resolve(
        global: global,
        project: project,
        chat: chat,
        classroom: true,
        turnThinking: false,
        turnSearch: true,
      );
      expect(override.search, isTrue);
      expect(override.thinking, isFalse);
    },
  );

  test(
    'preferences survive a saved session and project without mutating the prior revision',
    () {
      final base = ChatSession(id: 'example');
      const defaults = GenerationOverrides(
        model: 'deepseek-v4-pro',
        thinking: false,
      );
      final saved = base.historySnapshot(overrides: defaults);
      expect(base.overrides.isEmpty, isTrue);
      expect(ChatSession.fromJson(saved.toJson()).overrides, defaults);
      final project = ChatProject(id: 'p', name: '项目', overrides: defaults);
      expect(ChatProject.fromJson(project.toJson()).overrides, defaults);
      expect(
        GenerationOverrides.fromJson({
          'model': 'unknown',
          'thinking': 'false',
        }).isEmpty,
        isTrue,
      );
    },
  );
}
