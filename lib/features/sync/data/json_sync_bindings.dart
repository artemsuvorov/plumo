/// The sync bindings of this device, one JSON file each in the sync area of
/// the data root (ADR-015, section 1; ADR-016). Beside each binding is its
/// Git directory, `<bindingId>.git`, which the Git adapter owns.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/atomic_file.dart';
import '../../../core/write_gate.dart';
import '../../vaults/domain/vault.dart';
import '../domain/sync_binding.dart';
import '../domain/vault_identity.dart';

final class JsonSyncBindings implements SyncBindingStore {
  JsonSyncBindings(this.folder);

  static const int formatVersion = 1;
  static const String _suffix = '.binding.json';

  /// The sync area's folder.
  final Directory folder;
  final WriteGate _gate = WriteGate();

  /// The Git directory of [bindingId], inside the sync area.
  String gitDirOf(String bindingId) => p.join(folder.path, '$bindingId.git');

  /// Stops new saves and waits for one in flight, for a data-root move.
  Future<void> closeForMove() => _gate.close();

  /// Every binding, in the order of their IDs. Reads only.
  @override
  Future<BindingsRead> load() async {
    if (!await folder.exists()) {
      return const BindingsRead(<SyncBinding>[], <String, String>{});
    }
    final List<SyncBinding> bindings = <SyncBinding>[];
    final Map<String, String> problems = <String, String>{};
    final List<File> files = <File>[
      await for (final FileSystemEntity e in folder.list(followLinks: false))
        if (e is File && e.path.endsWith(_suffix)) e,
    ]..sort((File a, File b) => a.path.compareTo(b.path));
    for (final File f in files) {
      final String name = p.basename(f.path);
      try {
        final SyncBinding b = _decode(jsonDecode(await f.readAsString()));
        if ('${b.bindingId}$_suffix' != name) {
          throw const FormatException('the file name is not its binding ID');
        }
        bindings.add(b);
      } on Object catch (error) {
        problems[name] = '$error';
      }
    }
    return BindingsRead(bindings, problems);
  }

  /// Writes [binding], replacing its earlier version atomically.
  @override
  Future<void> save(SyncBinding binding) => _gate.run(() async {
    await folder.create(recursive: true);
    final String text = const JsonEncoder.withIndent('  ')
        .convert(_encode(binding));
    await writeFileAtomically(
      File(p.join(folder.path, '${binding.bindingId}$_suffix')),
      utf8.encode('$text\n'),
    );
  });

  static Map<String, Object?> _encode(SyncBinding b) => <String, Object?>{
    'format': formatVersion,
    'bindingId': b.bindingId,
    'vault': b.vault.value,
    'vaultId': b.vaultId.value,
    'remoteUrl': b.remoteUrl,
    'firstRevision': b.firstRevision,
    'lastPushed': b.lastPushed,
    'uncertainPush': switch (b.uncertainPush) {
      null => null,
      final UncertainPush u => <String, Object?>{
        'expected': u.expected,
        'intended': u.intended,
      },
    },
    'historySetAside': b.historySetAside,
    'reconnectReview': b.reconnectReview,
    if (b.hosted case final HostedRemote h)
      'hosted': <String, Object?>{
        'provider': h.provider,
        'account': h.accountId,
        'repository': h.repositoryId,
        'name': h.displayName,
      },
  };

  static SyncBinding _decode(Object? json) {
    final Map<String, Object?> m = json! as Map<String, Object?>;
    final int format = m['format']! as int;
    if (format > formatVersion) {
      throw FormatException('written by a newer Plumo (format $format)');
    }
    final String id = m['bindingId']! as String;
    if (!StableVaultId.isValid(id)) {
      throw const FormatException('not a binding ID');
    }
    final String vaultId = m['vaultId']! as String;
    if (!StableVaultId.isValid(vaultId)) {
      throw const FormatException('not a vault ID');
    }
    final Map<String, Object?>? u = m['uncertainPush'] as Map<String, Object?>?;
    return SyncBinding(
      bindingId: id,
      vault: VaultId(m['vault']! as String),
      vaultId: StableVaultId(vaultId),
      remoteUrl: m['remoteUrl'] as String?,
      firstRevision: m['firstRevision'] as String?,
      lastPushed: m['lastPushed'] as String?,
      uncertainPush: u == null
          ? null
          : UncertainPush(
              expected: u['expected'] as String?,
              intended: u['intended']! as String,
            ),
      historySetAside: m['historySetAside'] as String?,
      reconnectReview: switch (m['reconnectReview']) {
        final List<Object?> paths => <String>[
          for (final Object? p in paths) p! as String,
        ],
        _ => null,
      },
      hosted: switch (m['hosted']) {
        null => null,
        final Map<String, Object?> h => HostedRemote(
          provider: h['provider']! as String,
          accountId: h['account']! as int,
          repositoryId: h['repository']! as int,
          displayName: h['name']! as String,
        ),
        _ => throw const FormatException('not a hosted remote'),
      },
    );
  }
}
