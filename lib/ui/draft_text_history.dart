import 'package:flutter/widgets.dart';

/// Bounded app-owned history shared by the normal and expanded draft editors.
/// A keystroke burst is a single undo step; explicit operations break bursts.
class DraftTextHistory extends ChangeNotifier {
  DraftTextHistory(TextEditingValue initial) : _current = initial;
  final _undo = <TextEditingValue>[];
  final _redo = <TextEditingValue>[];
  TextEditingValue _current;
  DateTime? _lastEdit;

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  void separate() => _lastEdit = null;

  void observe(TextEditingValue value, {DateTime? at}) {
    if (_current.text == value.text) {
      _current = value;
      return;
    }
    final time = at ?? DateTime.now();
    final editing =
        _lastEdit != null &&
        time.difference(_lastEdit!).inMilliseconds < 550 &&
        time.difference(_lastEdit!).inMilliseconds >= 0;
    if (!editing) _undo.add(_current);
    _lastEdit = time;
    _current = value;
    _redo.clear();
    while (_undo.length > 32 ||
        _undo.length > 1 &&
            _undo.fold(0, (sum, entry) => sum + entry.text.length) > 500000) {
      _undo.removeAt(0);
    }
    notifyListeners();
  }

  TextEditingValue? undo() {
    if (!canUndo) return null;
    _redo.add(_current);
    _current = _undo.removeLast().copyWith(composing: TextRange.empty);
    separate();
    notifyListeners();
    return _current;
  }

  TextEditingValue? redo() {
    if (!canRedo) return null;
    _undo.add(_current);
    _current = _redo.removeLast().copyWith(composing: TextRange.empty);
    separate();
    notifyListeners();
    return _current;
  }
}
