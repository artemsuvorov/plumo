/// Checking a move's destination before anything is created there, and
/// then creating and probing it (ADR-016, section 7, step 0).
///
/// [checkDestination] only reads. [createDestination] creates the folder
/// if it is new, proves that a file can be written, flushed, renamed, and
/// deleted there, and on failure removes only what it created.
library;

import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../data/file_failures.dart';
import '../domain/data_root_records.dart';
import '../domain/root_manifest.dart';
import '../domain/volume_facts.dart';

/// Why a folder cannot be a move's destination.
enum DestinationProblem {
  /// Not an absolute path on a drive letter.
  notALocalPath,

  /// A network share or mapped network drive: refused in the first
  /// release (owner, 2026-11-22).
  networkShare,

  /// An optical drive, or a drive Windows cannot tell.
  notALocalDrive,

  /// The drive is not there.
  driveMissing,

  /// The folder above it is not there; only the last folder is created.
  parentMissing,

  /// A file is in its place.
  notAFolder,

  /// It is a link or junction.
  isALink,

  /// It is not empty.
  notEmpty,

  /// The data folder in use, a folder inside it, or one that holds it.
  sourceFolder,

  /// Inside a vault, or holding one: the data root and vaults stay apart.
  vaultFolder,

  /// Plumo's own program folder, inside it, or holding it.
  programFolder,

  /// The folder of the bootstrap, a folder that holds it, or a folder
  /// inside it other than the default data folder.
  bootstrapFolder,

  /// The data's paths there would be too long for Windows.
  pathTooLong,

  /// The drive has too little free space, or its free space is unknown.
  notEnoughSpace,

  /// A probe file could not be written, flushed, renamed, and deleted.
  notWritable,
}

/// Worth telling the user, but no reason to refuse.
enum DestinationWarning {
  /// A removable drive or a RAM disk: the data is missing whenever the
  /// drive is.
  removableDrive,

  /// FAT32 or exFAT: no permissions or journal.
  fatFileSystem,
}

/// What the destination checks found.
sealed class DestinationCheck {
  const DestinationCheck();
}

final class DestinationRefused extends DestinationCheck {
  const DestinationRefused(this.problem, this.detail);

  final DestinationProblem problem;

  /// For diagnostics, not for the user.
  final String detail;

  @override
  String toString() => 'DestinationRefused($problem: $detail)';
}

final class DestinationAccepted extends DestinationCheck {
  const DestinationAccepted({required this.warnings, required this.exists});

  final Set<DestinationWarning> warnings;

  /// Whether the folder is already there (empty); otherwise
  /// [createDestination] creates it.
  final bool exists;

  @override
  String toString() => 'DestinationAccepted($warnings, exists: $exists)';
}

/// The folders a destination must keep away from.
final class DestinationRules {
  const DestinationRules({
    this.source,
    required this.bootstrapFolder,
    required this.programFolder,
    required this.defaultRoot,
    this.vaultFolders = const <String>[],
  });

  /// The data root being moved; null for a new, empty root.
  final String? source;

  /// `%LOCALAPPDATA%\Plumo`, which holds the bootstrap and instance lock.
  final String bootstrapFolder;

  /// The folder of Plumo's executable.
  final String programFolder;

  /// `%LOCALAPPDATA%\Plumo\Data`, the one root allowed inside
  /// [bootstrapFolder] (ADR-016, section 3).
  final String defaultRoot;

  /// Every vault's folder.
  final List<String> vaultFolders;
}

/// Windows' MAX_PATH less its terminator: native code such as SQLite may
/// not accept a longer path, whatever `dart:io` does.
const int maxPathLength = 259;

/// Characters reserved past the longest path copied, for the names
/// subsystems add later: SQLite's `-journal`, and an atomic write's
/// `.<token>.plumo-tmp`.
const int _laterNames = 24;

/// Paths at least this long are reserved for later files, even in a root
/// that has none yet: an index folder and its write-ahead log.
const int _reservedRelativePath = 64;

/// Free space required beyond the data: a tenth more, and 64 MiB.
int requiredFreeBytes(int dataBytes) =>
    dataBytes + dataBytes ~/ 10 + (64 << 20);

/// Checks [destination] for a move of [manifest], the source's content,
/// under [rules]. Reads only: nothing is created or changed anywhere.
Future<DestinationCheck> checkDestination(
  String destination, {
  required DestinationRules rules,
  required RootManifest manifest,
  required VolumeInspector volumes,
}) async {
  DestinationRefused refuse(DestinationProblem problem, String detail) =>
      DestinationRefused(problem, detail);

  if (destination.startsWith(r'\\') || destination.startsWith('//')) {
    return refuse(DestinationProblem.networkShare, 'a UNC path');
  }
  if (!_isDriveLetterPath(destination)) {
    return refuse(DestinationProblem.notALocalPath, 'not on a drive letter');
  }
  final String target = p.normalize(destination);
  final String drive = p.rootPrefix(target);
  if (await FileSystemEntity.type(drive) != FileSystemEntityType.directory) {
    return refuse(DestinationProblem.driveMissing, drive);
  }

  final FileSystemEntityType type = await FileSystemEntity.type(
    target,
    followLinks: false,
  );
  final String parent = p.dirname(target);
  if (parent == target) {
    // A drive's own root holds system folders and is never empty.
    return refuse(DestinationProblem.notEmpty, 'a drive root');
  }
  switch (type) {
    case FileSystemEntityType.link:
      return refuse(DestinationProblem.isALink, target);
    case FileSystemEntityType.directory:
      break;
    case FileSystemEntityType.notFound:
      if (await FileSystemEntity.type(parent) !=
          FileSystemEntityType.directory) {
        return refuse(DestinationProblem.parentMissing, parent);
      }
    default:
      return refuse(DestinationProblem.notAFolder, target);
  }

  // Compared as given and as resolved, so that a junction or a short name
  // above the destination cannot hide where it is.
  final List<String> asTarget = <String>{
    target,
    await _resolved(target),
  }.toList();
  Future<bool> near(String folder, {bool containsOnly = false}) async {
    for (final String other in <String>{folder, await _resolved(folder)}) {
      for (final String t in asTarget) {
        if (p.isWithin(t, other)) {
          return true;
        }
        if (!containsOnly && (p.equals(t, other) || p.isWithin(other, t))) {
          return true;
        }
      }
    }
    return false;
  }

  final String? source = rules.source;
  if (source != null && await near(source)) {
    return refuse(DestinationProblem.sourceFolder, source);
  }
  for (final String vault in rules.vaultFolders) {
    if (await near(vault)) {
      return refuse(DestinationProblem.vaultFolder, vault);
    }
  }
  if (await near(rules.programFolder)) {
    return refuse(DestinationProblem.programFolder, rules.programFolder);
  }
  final bool isDefault = <String>{
    rules.defaultRoot,
    await _resolved(rules.defaultRoot),
  }.any((String d) => asTarget.any((String t) => p.equals(t, d)));
  if (isDefault
      ? await near(rules.bootstrapFolder, containsOnly: true)
      : await near(rules.bootstrapFolder)) {
    return refuse(DestinationProblem.bootstrapFolder, rules.bootstrapFolder);
  }

  if (type == FileSystemEntityType.directory) {
    final String? content = await _contentOf(target);
    if (content != null) {
      return refuse(DestinationProblem.notEmpty, content);
    }
  }

  final int longest = max(
    manifest.longestPath + _laterNames,
    _reservedRelativePath,
  );
  final int length = asTarget.map((String t) => t.length).reduce(max);
  if (length + 1 + longest > maxPathLength) {
    return refuse(
      DestinationProblem.pathTooLong,
      '${length + 1 + longest} characters',
    );
  }

  final VolumeFacts facts = await volumes.inspect(
    type == FileSystemEntityType.directory ? target : parent,
  );
  switch (facts.kind) {
    case DriveKind.network:
      return refuse(DestinationProblem.networkShare, '$facts');
    case DriveKind.optical || DriveKind.unknown:
      return refuse(DestinationProblem.notALocalDrive, '$facts');
    case DriveKind.fixed || DriveKind.removable || DriveKind.ramDisk:
      break;
  }
  final int needed = requiredFreeBytes(manifest.totalBytes);
  final int? free = facts.freeBytes;
  if (free == null || free < needed) {
    return refuse(
      DestinationProblem.notEnoughSpace,
      '${free ?? 'unknown'} bytes free, $needed needed',
    );
  }
  return DestinationAccepted(
    warnings: <DestinationWarning>{
      if (facts.kind == DriveKind.removable || facts.kind == DriveKind.ramDisk)
        DestinationWarning.removableDrive,
      if (facts.isFat) DestinationWarning.fatFileSystem,
    },
    exists: type == FileSystemEntityType.directory,
  );
}

/// What creating a checked destination gave.
sealed class DestinationCreation {
  const DestinationCreation();
}

final class DestinationReady extends DestinationCreation {
  const DestinationReady({required this.created});

  /// Whether this call created the folder.
  final bool created;

  @override
  String toString() => 'DestinationReady(created: $created)';
}

final class DestinationNotWritable extends DestinationCreation {
  const DestinationNotWritable(this.kind, this.detail);

  final FileFailureKind kind;
  final String detail;

  @override
  String toString() => 'DestinationNotWritable($kind: $detail)';
}

/// Creates [destination], which [checkDestination] accepted, if it is
/// new, and probes it. On failure removes the probe and, if it created
/// the folder and nothing else is in it, the folder; anything else is
/// left as it is.
Future<DestinationCreation> createDestination(
  String destination,
  DestinationAccepted accepted, {
  Random? random,
}) async {
  final Directory folder = Directory(destination);
  bool created = false;
  if (!accepted.exists) {
    try {
      // Not recursive: the checks found the folder above it.
      await folder.create();
      created = true;
    } on FileSystemException catch (error) {
      return DestinationNotWritable(
        classifyFileFailure(error),
        describeFileFailure(error),
      );
    }
  }
  final String token = (random ?? Random.secure())
      .nextInt(1 << 32)
      .toRadixString(16);
  final File probe = File(p.join(destination, '.plumo-probe-$token'));
  final File renamed = File('${probe.path}-renamed');
  try {
    final RandomAccessFile handle = await probe.open(mode: FileMode.write);
    try {
      await handle.writeFrom(<int>[0x50, 0x6c, 0x75, 0x6d, 0x6f]);
      await handle.flush();
    } finally {
      await handle.close();
    }
    await probe.rename(renamed.path);
    await renamed.delete();
    return DestinationReady(created: created);
  } on FileSystemException catch (error) {
    for (final File leftover in <File>[probe, renamed]) {
      try {
        if (await leftover.exists()) {
          await leftover.delete();
        }
      } on FileSystemException {
        // Reported below with the original failure.
      }
    }
    if (created) {
      try {
        await folder.delete();
      } on FileSystemException {
        // Not empty, or not removable: left as it is.
      }
    }
    return DestinationNotWritable(
      classifyFileFailure(error),
      describeFileFailure(error),
    );
  }
}

bool _isDriveLetterPath(String path) =>
    RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path) && !path.contains('\u0000');

/// [path] with links and short names resolved, as far as it exists: the
/// deepest existing folder is resolved and the rest appended.
Future<String> _resolved(String path) async {
  String existing = p.normalize(path);
  final List<String> rest = <String>[];
  while (await FileSystemEntity.type(existing) ==
      FileSystemEntityType.notFound) {
    final String up = p.dirname(existing);
    if (up == existing) {
      return p.normalize(path);
    }
    rest.insert(0, p.basename(existing));
    existing = up;
  }
  try {
    final String real = await Directory(existing).resolveSymbolicLinks();
    return p.joinAll(<String>[real, ...rest]);
  } on FileSystemException {
    return p.normalize(path);
  }
}

/// Null if [folder] is empty for a move: nothing in it, or only an empty
/// root lock file a move that was given up left behind (lock files are
/// never deleted). Otherwise names what is there.
Future<String?> _contentOf(String folder) async {
  final List<FileSystemEntity> entries;
  try {
    entries = await Directory(folder).list(followLinks: false).toList();
  } on FileSystemException catch (error) {
    return describeFileFailure(error);
  }
  for (final FileSystemEntity entry in entries) {
    final bool emptyLock =
        p.basename(entry.path) == DataRootFileNames.rootLock &&
        entry is File &&
        await entry.length() == 0;
    if (!emptyLock) {
      return p.basename(entry.path);
    }
  }
  return null;
}
