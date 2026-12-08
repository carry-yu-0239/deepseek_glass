import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

/// A restore is built in a fresh, unpublished profile. The active pointer is
/// a single preference. Existing store instances keep their original profile.
class StorageProfile {
  const StorageProfile._(this.id);
  static const original = StorageProfile._('');
  static const _active = 'glassseek_active_profile_v1';
  static final _valid = RegExp(r'^[0-9a-f-]{36}$');
  static Future<void> _writes = Future.value();

  final String id;
  String get prefix => id.isEmpty ? '' : 'glassseek_profile_${id}_';
  String key(String name) => '$prefix$name';

  static StorageProfile staging() => StorageProfile._(const Uuid().v4());

  static Future<StorageProfile> readActive() async {
    final prefs = await SharedPreferences.getInstance();
    final id = prefs.getString(_active);
    if (id == null) return original;
    if (!_valid.hasMatch(id)) throw const FormatException('Invalid profile');
    return StorageProfile._(id);
  }

  Future<void> publish({required StorageProfile replacing}) {
    final operation = _writes.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if ((await readActive()).id != replacing.id) {
        throw StateError('Storage profile changed');
      }
      try {
        if (!await prefs.setString(_active, id)) {
          throw StateError('Cannot publish restored storage');
        }
      } catch (_) {
        await prefs.reload();
        rethrow;
      }
    });
    _writes = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<void> discardPreferences() async {
    if (id.isEmpty || (await readActive()).id == id) {
      throw StateError('Cannot discard active storage');
    }
    final prefs = await preferences();
    for (final name in prefs.getKeys()) {
      await prefs.remove(name);
    }
  }

  Future<ProfilePreferences> preferences() async =>
      ProfilePreferences(await SharedPreferences.getInstance(), this);
}

class ProfilePreferences {
  ProfilePreferences(this._prefs, this._profile);
  final SharedPreferences _prefs;
  final StorageProfile _profile;

  Set<String> getKeys() => {
    for (final key in _prefs.getKeys())
      if (key.startsWith(_profile.prefix) &&
          (_profile.id.isNotEmpty || !key.startsWith('glassseek_profile_')))
        key.substring(_profile.prefix.length),
  };
  bool containsKey(String key) => _prefs.containsKey(_profile.key(key));
  String? getString(String key) => _prefs.getString(_profile.key(key));
  bool? getBool(String key) => _prefs.getBool(_profile.key(key));
  double? getDouble(String key) => _prefs.getDouble(_profile.key(key));
  Future<bool> setString(String key, String value) =>
      _prefs.setString(_profile.key(key), value);
  Future<bool> setBool(String key, bool value) =>
      _prefs.setBool(_profile.key(key), value);
  Future<bool> setDouble(String key, double value) =>
      _prefs.setDouble(_profile.key(key), value);
  Future<bool> remove(String key) => _prefs.remove(_profile.key(key));
  Future<void> reload() => _prefs.reload();
}
