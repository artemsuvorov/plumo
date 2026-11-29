/// The account references of this device, `accounts.json` in the sync area
/// (ADR-017, section 6). Never a secret: provider, numeric ID, login, and
/// whether a credential is expected.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/atomic_file.dart';
import '../../../core/write_gate.dart';
import '../domain/sync_account.dart';

final class JsonSyncAccounts implements SyncAccountStore {
  JsonSyncAccounts(this.folder);

  static const int formatVersion = 1;
  static const String fileName = 'accounts.json';

  /// The sync area's folder.
  final Directory folder;
  final WriteGate _gate = WriteGate();

  File get _file => File(p.join(folder.path, fileName));

  /// Stops new saves and waits for one in flight, for a data-root move.
  Future<void> closeForMove() => _gate.close();

  @override
  Future<List<SyncAccount>> load() async {
    if (!await _file.exists()) {
      return const <SyncAccount>[];
    }
    return decode(await _file.readAsString());
  }

  @override
  Future<void> save(List<SyncAccount> accounts) => _gate.run(() async {
    await folder.create(recursive: true);
    final String text = const JsonEncoder.withIndent('  ')
        .convert(<String, Object?>{
          'format': formatVersion,
          'accounts': <Object?>[
            for (final SyncAccount a in accounts)
              <String, Object?>{
                'provider': a.provider,
                'id': a.id,
                'login': a.login,
                'connected': a.connected,
                'reconnectReason': a.reconnectReason,
              },
          ],
        });
    await writeFileAtomically(_file, utf8.encode('$text\n'));
  });

  /// Throws [FormatException] for anything that is not this format.
  static List<SyncAccount> decode(String text) {
    final Object? json = jsonDecode(text);
    if (json is! Map<String, Object?>) {
      throw const FormatException('not an account list');
    }
    final Object? format = json['format'];
    if (format is! int || format > formatVersion) {
      throw FormatException('written by a newer Plumo (format $format)');
    }
    final Object? list = json['accounts'];
    if (list is! List<Object?>) {
      throw const FormatException('no accounts');
    }
    return <SyncAccount>[
      for (final Object? e in list)
        if (e case {
          'provider': final String provider,
          'id': final int id,
          'login': final String login,
          'connected': final bool connected,
        })
          SyncAccount(
            provider: provider,
            id: id,
            login: login,
            connected: connected,
            reconnectReason:
                (e as Map<String, Object?>)['reconnectReason'] as String?,
          )
        else
          throw const FormatException('not an account'),
    ];
  }
}
