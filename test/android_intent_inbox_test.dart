import 'dart:async';

import 'package:deepseek_glass/application/android_intent_inbox.dart';
import 'package:deepseek_glass/models/message_location_link.dart';
import 'package:deepseek_glass/services/android_bridge.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

String _link(String message) => MessageLocationLink(
  'session',
  message,
  'revision',
  offset: 4,
).uri.toString();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'latest target and link precede shares and each share rechecks gates',
    () {
      final route = <String>[];
      var navigable = false;
      var picking = false;
      final inbox = AndroidIntentInbox(
        isMounted: () => true,
        canNavigate: () => navigable,
        isPicking: () => picking,
        isReadOnly: () => false,
        onSession: (id) => route.add('session:$id'),
        onLink: (link) => route.add('link:${link.messageId}:${link.offset}'),
        onShare: (share) {
          route.add('share:${share.text}');
          if (share.text == 'first') picking = true;
        },
      );
      addTearDown(inbox.dispose);

      inbox.openSession('older');
      inbox.openSession('newer');
      inbox.openLink(_link('older'));
      inbox.openLink(_link('newer'));
      inbox.openLink('not-a-valid-link');
      inbox.importShare(const AndroidIncomingShare(text: 'first'));
      inbox.importShare(const AndroidIncomingShare(text: 'second'));
      inbox.drain();
      expect(route, isEmpty);

      navigable = true;
      inbox.drain();
      expect(route, ['session:newer', 'link:newer:4', 'share:first']);
      inbox.drain();
      expect(route, hasLength(3));
      picking = false;
      inbox.drain();
      inbox.drain();
      expect(route, [
        'session:newer',
        'link:newer:4',
        'share:first',
        'share:second',
      ]);
    },
  );

  test(
    'a read-only history discards queued shares without blocking local link navigation',
    () {
      final route = <String>[];
      var readOnly = false;
      var navigable = false;
      final inbox = AndroidIntentInbox(
        isMounted: () => true,
        canNavigate: () => navigable,
        isPicking: () => false,
        isReadOnly: () => readOnly,
        onSession: (id) => route.add(id),
        onLink: (link) => route.add(link.messageId),
        onShare: (share) => route.add(share.text),
      );
      addTearDown(inbox.dispose);
      inbox.importShare(const AndroidIncomingShare(text: 'pre-restore share'));
      inbox.openLink(_link('local-link'));
      readOnly = true;
      navigable = true;
      inbox.importShare(const AndroidIncomingShare(text: 'post-restore share'));
      inbox.drain();
      readOnly = false;
      inbox.drain();
      expect(route, ['local-link']);
    },
  );

  test(
    'cold reads wait for restore and drain shares before taking cold link',
    () async {
      const channel = MethodChannel('glassseek/android');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(channel, null);
      });
      final route = <String>[];
      final delivered = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        route.add('native:${call.method}');
        return switch (call.method) {
          'takeOpenSession' => 'cold',
          'takeIncoming' => [
            {'text': 'native-first'},
            {'text': 'native-second'},
          ],
          'takeMessageLink' => _link('native-link'),
          _ => throw StateError('Unexpected native method ${call.method}'),
        };
      });

      final restore = Completer<void>();
      var navigable = false;
      final inbox = AndroidIntentInbox(
        isMounted: () => true,
        canNavigate: () => navigable,
        isPicking: () => false,
        isReadOnly: () => false,
        onSession: (id) => route.add('session:$id'),
        onLink: (link) {
          route.add('link:${link.messageId}');
          if (link.messageId == 'native-link') delivered.complete();
        },
        onShare: (share) => route.add('share:${share.text}'),
      );
      inbox.start();
      final starting = inbox.restoreAfter(restore.future);
      inbox.importShare(const AndroidIncomingShare(text: 'warm'));
      inbox.openLink(_link('warm-link'));
      expect(route, isEmpty);
      navigable = true;
      restore.complete();
      await starting;
      await delivered.future;
      expect(route, [
        'native:takeOpenSession',
        'native:takeIncoming',
        'session:cold',
        'link:warm-link',
        'share:warm',
        'share:native-first',
        'share:native-second',
        'native:takeMessageLink',
        'link:native-link',
      ]);
      inbox.dispose();
      inbox.openLink(_link('ignored'));
      expect(route.last, 'link:native-link');
    },
  );
}
