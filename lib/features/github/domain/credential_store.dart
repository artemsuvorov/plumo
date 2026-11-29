/// Where GitHub credentials live on this device (ADR-017, section 6): only
/// platform secure storage, with no file or plaintext fallback (owner,
/// 2026-11-29). Never the vault, `.plumo/`, the data root, Git config, a
/// URL, a log, or the UI.
library;

import 'dart:convert';

import 'github_models.dart';

/// Platform secure storage: named entries holding short text. One write
/// replaces one entry as a whole.
abstract interface class SecureStore {
  /// The entry's text, or null when there is none. Throws
  /// [SecureStoreFailure] when the store cannot be used.
  Future<String?> read(String name);

  /// Replaces the entry. Throws [SecureStoreFailure], including when the
  /// value is larger than the platform allows; it is then never split or
  /// truncated.
  Future<void> write(String name, String value);

  /// Removes the entry; nothing happens when there is none.
  Future<void> delete(String name);

  /// Whether an earlier write in this process was not confirmed, so that
  /// nothing the store holds may be used until the app restarts
  /// ([SecureStoreUnconfirmed]).
  bool get writesUnconfirmed;
}

class SecureStoreFailure implements Exception {
  const SecureStoreFailure(this.message);

  /// Never contains the value.
  final String message;

  @override
  String toString() => 'SecureStoreFailure($message)';
}

/// A write or deletion whose persistence the platform did not confirm. It
/// may or may not be on disk, and the store's in-memory state may already
/// hold it, so nothing the store says in this process can be trusted until
/// the app restarts (owner, 2026-11-29). It is never proof that nothing was
/// written.
final class SecureStoreUnconfirmed extends SecureStoreFailure {
  const SecureStoreUnconfirmed(super.message);

  @override
  String toString() => 'SecureStoreUnconfirmed($message)';
}

/// The one record of one GitHub account on this device: the whole token
/// pair and a generation that every refresh increments (ADR-017, section
/// 6). Stored as one entry, so a write replaces the pair or nothing.
final class GitHubCredentialRecord {
  const GitHubCredentialRecord({
    required this.userId,
    required this.tokens,
    required this.generation,
  });

  /// The immutable numeric GitHub user ID (owner, 2026-11-29).
  final int userId;
  final GitHubTokenPair tokens;
  final int generation;

  static const int _version = 1;

  /// Compact JSON with no padding: a GitHub pair is a few hundred bytes,
  /// well within Windows' 2,560-byte credential limit.
  String encode() => jsonEncode(<String, Object?>{
    'v': _version,
    'user': userId,
    'gen': generation,
    'at': tokens.accessToken,
    'atx': tokens.accessExpiresAt.toUtc().millisecondsSinceEpoch,
    'rt': tokens.refreshToken,
    'rtx': tokens.refreshExpiresAt.toUtc().millisecondsSinceEpoch,
  });

  /// Null when [text] is not a record of [userId]; such an entry counts as
  /// none (Reconnect required).
  static GitHubCredentialRecord? decode(String text, {required int userId}) {
    try {
      final Object? j = jsonDecode(text);
      if (j is! Map<String, Object?> ||
          j['v'] != _version ||
          j['user'] != userId) {
        return null;
      }
      final Object? gen = j['gen'];
      final Object? at = j['at'];
      final Object? atx = j['atx'];
      final Object? rt = j['rt'];
      final Object? rtx = j['rtx'];
      if (gen is! int ||
          at is! String ||
          at.isEmpty ||
          atx is! int ||
          rt is! String ||
          rt.isEmpty ||
          rtx is! int) {
        return null;
      }
      return GitHubCredentialRecord(
        userId: userId,
        generation: gen,
        tokens: GitHubTokenPair(
          accessToken: at,
          accessExpiresAt: DateTime.fromMillisecondsSinceEpoch(
            atx,
            isUtc: true,
          ),
          refreshToken: rt,
          refreshExpiresAt: DateTime.fromMillisecondsSinceEpoch(
            rtx,
            isUtc: true,
          ),
        ),
      );
    } on FormatException {
      return null;
    }
  }

  @override
  String toString() => 'GitHubCredentialRecord($userId, gen $generation)';
}

/// What reading an account's record found.
sealed class CredentialRead {
  const CredentialRead();
}

final class CredentialFound extends CredentialRead {
  const CredentialFound(this.record);

  final GitHubCredentialRecord record;
}

/// No record, or one that does not decode: Reconnect required.
final class CredentialMissing extends CredentialRead {
  const CredentialMissing({this.unreadable = false});

  /// An entry was there but could not be decoded.
  final bool unreadable;
}

/// The store could not be used at all.
final class CredentialStoreUnavailable extends CredentialRead {
  const CredentialStoreUnavailable(this.message, {this.unconfirmed = false});

  final String message;

  /// Because an earlier write was not confirmed ([SecureStoreUnconfirmed]).
  final bool unconfirmed;
}

/// "A refresh was sent" (ADR-017, section 6): the generation and the time,
/// no secret. Written before a refresh request, removed once its outcome
/// is persisted.
final class RefreshMarker {
  const RefreshMarker({required this.generation, required this.startedAt});

  final int generation;
  final DateTime startedAt;

  String encode() => jsonEncode(<String, Object?>{
    'gen': generation,
    'at': startedAt.toUtc().millisecondsSinceEpoch,
  });

  static RefreshMarker? decode(String text) {
    try {
      final Object? j = jsonDecode(text);
      if (j is Map<String, Object?> && j['gen'] is int && j['at'] is int) {
        return RefreshMarker(
          generation: j['gen']! as int,
          startedAt: DateTime.fromMillisecondsSinceEpoch(
            j['at']! as int,
            isUtc: true,
          ),
        );
      }
    } on FormatException {
      // Below.
    }
    return null;
  }
}

/// GitHub's records over a [SecureStore]: one entry per account
/// (`Plumo/github/<userId>`) and its marker beside it.
final class GitHubCredentials {
  const GitHubCredentials(this.store);

  final SecureStore store;

  static String recordName(int userId) => 'Plumo/github/$userId';
  static String markerName(int userId) => 'Plumo/github/$userId/refreshing';

  Future<CredentialRead> load(int userId) async {
    final String? text;
    try {
      text = await store.read(recordName(userId));
    } on SecureStoreFailure catch (e) {
      return CredentialStoreUnavailable(
        e.message,
        unconfirmed: e is SecureStoreUnconfirmed,
      );
    }
    if (text == null) {
      return const CredentialMissing();
    }
    final GitHubCredentialRecord? r = GitHubCredentialRecord.decode(
      text,
      userId: userId,
    );
    return r == null
        ? const CredentialMissing(unreadable: true)
        : CredentialFound(r);
  }

  /// Persists [record] as one entry. Throws [SecureStoreFailure].
  Future<void> save(GitHubCredentialRecord record) =>
      store.write(recordName(record.userId), record.encode());

  Future<RefreshMarker?> marker(int userId) async {
    final String? text = await store.read(markerName(userId));
    return text == null ? null : RefreshMarker.decode(text);
  }

  Future<void> setMarker(int userId, RefreshMarker marker) =>
      store.write(markerName(userId), marker.encode());

  Future<void> clearMarker(int userId) => store.delete(markerName(userId));

  /// Removes the record and its marker (Disconnect on this device).
  Future<void> forget(int userId) async {
    await store.delete(recordName(userId));
    await store.delete(markerName(userId));
  }
}

/// A [SecureStore] in memory, for tests and for builds without secure
/// storage (never used in the app as a fallback).
final class MemorySecureStore implements SecureStore {
  final Map<String, String> entries = <String, String>{};

  /// When set, every call fails with it.
  SecureStoreFailure? failure;

  @override
  bool get writesUnconfirmed => failure is SecureStoreUnconfirmed;

  @override
  Future<String?> read(String name) async {
    if (failure != null) {
      throw failure!;
    }
    return entries[name];
  }

  @override
  Future<void> write(String name, String value) async {
    if (failure != null) {
      throw failure!;
    }
    entries[name] = value;
  }

  @override
  Future<void> delete(String name) async {
    if (failure != null) {
      throw failure!;
    }
    entries.remove(name);
  }
}
