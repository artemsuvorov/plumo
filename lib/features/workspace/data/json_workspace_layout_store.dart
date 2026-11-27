import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/atomic_file.dart';
import '../../../core/write_gate.dart';
import '../../notes/domain/editor_mode.dart';
import '../../vaults/domain/vault.dart';
import '../../vaults/domain/vault_path.dart';
import '../domain/workspace_layout_store.dart';
import '../domain/workspace_snapshot.dart';

/// [WorkspaceLayoutStore] with one versioned JSON file per vault in a
/// folder of app support storage, replaced atomically on save.
///
/// A file that cannot be read as a layout is renamed aside, never
/// overwritten, and the default layout is used. A file written by a newer
/// version of the app is left untouched and not written for the rest of
/// the session, so going back to that version finds it intact.
class JsonWorkspaceLayoutStore implements WorkspaceLayoutStore {
  JsonWorkspaceLayoutStore(this._folder, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  static const int formatVersion = 1;

  final Directory _folder;
  final DateTime Function() _clock;

  /// Vaults whose file must not be written this session.
  final Set<String> _keep = <String>{};
  final WriteGate _gate = WriteGate();

  /// Stops new writes and waits for those in flight, for a data-root move
  /// (ADR-016). A write after it throws [StoreClosedForMove]; sweeps are
  /// skipped.
  Future<void> closeForMove() => _gate.close();

  /// The saved layouts in [folder] that cannot be used, by file name, with
  /// why. Reads only; [load] would set a damaged file aside. A layout from
  /// a newer Plumo is kept as it is, and copies already set aside are not
  /// layouts.
  static Future<Map<String, String>> problemsIn(Directory folder) async {
    final Map<String, String> problems = <String, String>{};
    if (!await folder.exists()) {
      return problems;
    }
    await for (final FileSystemEntity entry in folder.list()) {
      final String name = p.basename(entry.path);
      if (entry is! File || !_layoutName.hasMatch(name)) {
        continue;
      }
      try {
        final Map<String, Object?> json =
            jsonDecode(await entry.readAsString())! as Map<String, Object?>;
        if ((json['version']! as int) <= formatVersion) {
          _decode(json);
        }
      } on Object catch (error) {
        problems[name] = '$error';
      }
    }
    return problems;
  }

  static final RegExp _layoutName = RegExp(r'^[0-9a-f]{32}\.json$');

  File _fileOf(VaultId vault) =>
      File(p.join(_folder.path, '${vault.value}.json'));

  /// Deletes the saved layout of [vault] (and any unreadable copy set
  /// aside), for a vault being removed.
  Future<void> forget(VaultId vault) => _gate.run(() => _forget(vault));

  Future<void> _forget(VaultId vault) async {
    if (!await _folder.exists()) {
      return;
    }
    final String name = '${vault.value}.json';
    await for (final FileSystemEntity entry in _folder.list()) {
      final String base = p.basename(entry.path);
      if (entry is File && (base == name || base.startsWith('$name.'))) {
        await entry.delete();
      }
    }
  }

  /// Deletes the saved layouts of vaults not in [known]. Best effort.
  void sweep(Set<VaultId> known) => _gate.runSyncIfOpen(() => _sweep(known));

  void _sweep(Set<VaultId> known) {
    if (!_folder.existsSync()) {
      return;
    }
    final Set<String> keep = <String>{for (final VaultId id in known) id.value};
    for (final FileSystemEntity entry in _folder.listSync()) {
      final String id = p.basename(entry.path).split('.').first;
      if (entry is File && !keep.contains(id)) {
        try {
          entry.deleteSync();
        } on FileSystemException {
          // Tried again on the next start.
        }
      }
    }
  }

  @override
  Future<LayoutLoad> load(VaultId vault) async {
    final File file = _fileOf(vault);
    final String text;
    try {
      if (!await file.exists()) {
        return const LayoutLoad(null);
      }
      text = await file.readAsString();
    } on FileSystemException catch (error) {
      return LayoutLoad(
        null,
        problem: 'The saved layout could not be read (${error.message}).',
      );
    }
    final Map<String, Object?> json;
    try {
      json = jsonDecode(text)! as Map<String, Object?>;
      final int version = json['version']! as int;
      if (version > formatVersion) {
        _keep.add(vault.value);
        return const LayoutLoad(
          null,
          problem:
              'The layout was saved by a newer version of Plumo; it is '
              'kept, and changes to the layout are not saved this time.',
        );
      }
      return LayoutLoad(_decode(json));
    } on Object {
      return LayoutLoad(null, problem: await _setAside(vault, file));
    }
  }

  @override
  Future<void> save(VaultId vault, WorkspaceSnapshot snapshot) =>
      _gate.run(() => _save(vault, snapshot));

  Future<void> _save(VaultId vault, WorkspaceSnapshot snapshot) async {
    if (_keep.contains(vault.value)) {
      throw const LayoutNotSaved(
        'the saved layout is kept unchanged in this session',
      );
    }
    final String text = const JsonEncoder.withIndent('  ')
        .convert(<String, Object?>{
          'version': formatVersion,
          'sidebar': <String, Object?>{
            'width': ?snapshot.sidebarWidth,
            'visible': snapshot.sidebarVisible,
          },
          // Added in M4; files without it open with the panel hidden.
          'panel': <String, Object?>{
            'width': ?snapshot.panelWidth,
            'visible': snapshot.panelVisible,
          },
          'activeGroup': snapshot.activeGroup,
          'root': _encode(snapshot.root),
        });
    try {
      await _folder.create(recursive: true);
      await writeFileAtomically(_fileOf(vault), utf8.encode('$text\n'));
    } on FileSystemException catch (error) {
      throw LayoutNotSaved(error.message);
    }
  }

  static Map<String, Object?> _encode(LayoutSpec spec) => switch (spec) {
    GroupSpec(:final List<TabSpec> tabs, :final int active) =>
      <String, Object?>{
        'type': 'group',
        'tabs': <Object>[
          for (final TabSpec tab in tabs)
            <String, Object?>{
              'path': tab.path.toString(),
              'mode': ?tab.mode?.name,
            },
        ],
        'active': active,
      },
    SplitSpec(
      :final SplitAxis axis,
      :final double ratio,
      :final LayoutSpec first,
      :final LayoutSpec second,
    ) =>
      <String, Object?>{
        'type': 'split',
        'axis': axis.name,
        'ratio': ratio,
        'first': _encode(first),
        'second': _encode(second),
      },
  };

  static WorkspaceSnapshot _decode(Map<String, Object?> json) {
    final Map<String, Object?> sidebar =
        (json['sidebar'] as Map<String, Object?>?) ?? const <String, Object?>{};
    final Map<String, Object?> panel =
        (json['panel'] as Map<String, Object?>?) ?? const <String, Object?>{};
    return WorkspaceSnapshot(
      root: _decodeSpec(json['root']! as Map<String, Object?>),
      activeGroup: (json['activeGroup'] as int?) ?? 0,
      sidebarWidth: (sidebar['width'] as num?)?.toDouble(),
      sidebarVisible: (sidebar['visible'] as bool?) ?? true,
      panelWidth: (panel['width'] as num?)?.toDouble(),
      panelVisible: (panel['visible'] as bool?) ?? false,
    );
  }

  static LayoutSpec _decodeSpec(Map<String, Object?> json) {
    switch (json['type']) {
      case 'group':
        return GroupSpec(<TabSpec>[
          for (final Object? item in json['tabs']! as List<Object?>)
            _decodeTab(item! as Map<String, Object?>),
        ], active: (json['active'] as int?) ?? 0);
      case 'split':
        final SplitAxis axis = SplitAxis.values.byName(json['axis']! as String);
        final double ratio = (json['ratio']! as num).toDouble();
        if (!(ratio > 0 && ratio < 1)) {
          throw FormatException('ratio $ratio is not between 0 and 1');
        }
        return SplitSpec(
          axis,
          ratio,
          _decodeSpec(json['first']! as Map<String, Object?>),
          _decodeSpec(json['second']! as Map<String, Object?>),
        );
      default:
        throw FormatException('unknown layout part ${json['type']}');
    }
  }

  static TabSpec _decodeTab(Map<String, Object?> json) {
    // A vault path only; anything else (absolute, "..") is rejected here.
    final VaultPath path = VaultPath.parse(json['path']! as String);
    if (path.isRoot) {
      throw const FormatException('a tab without a note');
    }
    return TabSpec(
      path,
      // An unknown mode falls back to the default for that tab only.
      mode: EditorMode.values.asNameMap()[json['mode']],
    );
  }

  /// Renames a damaged file so it is kept for inspection.
  Future<String> _setAside(VaultId vault, File file) async {
    final String stamp = _clock()
        .toUtc()
        .toIso8601String()
        .replaceAll(RegExp(r'[^0-9]'), '')
        .substring(0, 14);
    final String aside = '${file.path}.unreadable-$stamp';
    try {
      await file.rename(aside);
      return 'The saved layout was damaged and has been kept as $aside. '
          'The workspace starts with a default layout.';
    } on FileSystemException catch (error) {
      _keep.add(vault.value);
      return 'The saved layout is damaged and could not be set aside '
          '(${error.message}). The workspace starts with a default layout, '
          'and changes to it are not saved this time.';
    }
  }
}
