import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Local to this installation. A single encrypted entry lets logout erase
/// every conversation without enumerating or touching other secure keys.
class ChatDrafts extends ChangeNotifier {
  ChatDrafts({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'silarah.chat.drafts.v1';
  final FlutterSecureStorage _storage;
  final _entries = <String, String>{};
  String? _owner;
  Future<void> _pending = Future.value();
  Future<void> _ready = Future.value();
  Timer? _delay;
  int _epoch = 0;
  bool _dirty = false;

  // Serialize writes, especially when a back gesture, a send and a logout
  // happen close together. Storage errors must never log message contents.
  Future<void> _enqueue(Future<void> Function() action) {
    return _pending = _pending.then((_) async {
      try {
        await action();
      } catch (_) {
        // The memory copy is still usable if the device key is unavailable.
      }
    });
  }

  Future<void> open(String user) {
    if (_owner == user) return _ready;
    final epoch = ++_epoch;
    _delay?.cancel();
    _entries.clear();
    _dirty = false;
    _owner = user;
    return _ready = _enqueue(() async {
      final raw = await _storage.read(key: _key);
      if (raw == null || epoch != _epoch) return;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['owner'] != user) {
        await _storage.delete(key: _key);
        return;
      }
      _entries.addAll(Map<String, String>.from(data['entries'] as Map));
      if (_entries.isNotEmpty) notifyListeners();
    });
  }

  String? get owner => _owner;
  String? read(String user, String pair) =>
      user == _owner ? _entries[pair] : null;
  bool has(String pair) => _entries.containsKey(pair);

  /// Call after open completes. Ignore callbacks belonging to an old login.
  void save(String user, String pair, String text) {
    if (_owner != user) return;
    final before = _entries[pair];
    final value = text.trim().isEmpty ? null : text;
    if (before == value) return;
    if (value == null) {
      _entries.remove(pair);
    } else {
      _entries[pair] = value;
    }
    _dirty = true;
    _delay?.cancel();
    if (value == null) {
      unawaited(flush());
    } else {
      _delay = Timer(const Duration(milliseconds: 350), flush);
    }
    if ((before == null) != (value == null)) notifyListeners();
  }

  void discard(String pair) {
    final user = _owner;
    if (user != null) save(user, pair, '');
  }

  Future<void> flush() {
    _delay?.cancel();
    if (!_dirty) return _pending;
    _dirty = false;
    final snapshot = _entries.isEmpty
        ? null
        : jsonEncode({'owner': _owner, 'entries': _entries});
    return _enqueue(() => snapshot == null
        ? _storage.delete(key: _key)
        : _storage.write(key: _key, value: snapshot));
  }

  void signOut() {
    ++_epoch;
    _delay?.cancel();
    _owner = null;
    _dirty = false;
    _entries.clear();
    unawaited(_enqueue(() => _storage.delete(key: _key)));
    notifyListeners();
  }

  @override
  void dispose() {
    ++_epoch;
    unawaited(flush());
    super.dispose();
  }
}
