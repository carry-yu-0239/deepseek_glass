import 'dart:async';

import '../models/message_location_link.dart';
import '../services/android_bridge.dart';

/// Receives native Android intents while the app is loading or navigation is
/// blocked. The inbox owns only delivery order; the app resolves conversations
/// and message versions, imports attachments, and chooses destinations.
class AndroidIntentInbox {
  AndroidIntentInbox({
    required bool Function() isMounted,
    required bool Function() canNavigate,
    required bool Function() isPicking,
    required bool Function() isReadOnly,
    required void Function(String id) onSession,
    required void Function(MessageLocationLink link) onLink,
    required void Function(AndroidIncomingShare share) onShare,
  }) : _isMounted = isMounted,
       _canNavigate = canNavigate,
       _isPicking = isPicking,
       _isReadOnly = isReadOnly,
       _onSession = onSession,
       _onLink = onLink,
       _onShare = onShare;

  final bool Function() _isMounted, _canNavigate, _isPicking, _isReadOnly;
  final void Function(String id) _onSession;
  final void Function(MessageLocationLink link) _onLink;
  final void Function(AndroidIncomingShare share) _onShare;
  StreamSubscription<AndroidIncomingShare>? _shares;
  StreamSubscription<String>? _sessions, _links;
  final _queuedShares = <AndroidIncomingShare>[];
  String? _requestedSession;
  MessageLocationLink? _queuedLink;
  bool _disposed = false;

  bool get _alive => !_disposed && _isMounted();

  /// Subscribe before starting restore so warm intents are not lost while
  /// storage loads. Cold-start reads run separately once restore completes.
  void start() {
    if (_disposed || _shares != null) return;
    _shares = AndroidBridge.incoming.listen(importShare);
    _sessions = AndroidBridge.openSession.listen(openSession);
    _links = AndroidBridge.messageLinks.listen(openLink);
  }

  Future<void> restoreAfter(Future<void> restore) async {
    await restore;
    if (!_alive) return;
    final target = _requestedSession ?? await AndroidBridge.takeOpenSession();
    final pending = await AndroidBridge.takeIncoming();
    if (!_alive) return;
    if (target != null) _requestedSession = target;
    _queuedShares.addAll(pending);
    drain();
    unawaited(
      AndroidBridge.takeMessageLink().then((link) {
        if (link != null) openLink(link);
      }),
    );
  }

  void drain() {
    if (!_alive || !_canNavigate() || _isPicking()) return;
    if (_requestedSession case final target?) openSession(target);
    if (_queuedLink case final link?) openLink(link.uri.toString());
    final batch = List.of(_queuedShares);
    _queuedShares.clear();
    for (final share in batch) {
      importShare(share);
    }
  }

  void openSession(String id) {
    if (!_alive) return;
    if (!_canNavigate()) {
      _requestedSession = id;
      return;
    }
    _requestedSession = null;
    _onSession(id);
  }

  void openLink(String raw) {
    if (!_alive) return;
    final link = MessageLocationLink.parse(raw);
    if (link == null) return;
    if (!_canNavigate()) {
      _queuedLink = link;
      return;
    }
    _queuedLink = null;
    _onLink(link);
  }

  void importShare(AndroidIncomingShare share) {
    if (!_alive || _isReadOnly()) return;
    if (!_canNavigate() || _isPicking()) {
      _queuedShares.add(share);
      return;
    }
    _onShare(share);
  }

  void dispose() {
    _disposed = true;
    unawaited(_shares?.cancel());
    unawaited(_sessions?.cancel());
    unawaited(_links?.cancel());
  }
}
