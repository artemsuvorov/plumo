/// The three libgit2 calls Plumo makes directly, past git2dart, because
/// git2dart has no correct API for them (ADR-014, section 3, accepted
/// 2026-11-22; the third added 2026-11-28):
/// - status with explicit flags: git2dart 0.5.6 passes zeroed options, so
///   its status omits untracked files;
/// - `git_reference_create_matching`, the atomic compare-and-swap of a ref;
/// - `git_libgit2_opts`, only for the transport timeouts, which git2dart
///   cannot set.
///
/// Nothing else in Plumo calls libgit2 directly. Each call has its own
/// regression tests, and git2dart and git2dart_binaries stay pinned
/// (ADR-014, section 2).
library;

// git2dart marks the raw repository and object-ID pointers internal; this
// file is the accepted exception that uses them (ADR-014, section 3).
// ignore_for_file: invalid_use_of_internal_member

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:git2dart_binaries/git2dart_binaries.dart' as bin;
import 'package:path/path.dart' as p;

/// A libgit2 call that failed, with libgit2's own message and class read at
/// once (libgit2 keeps only the last error per thread).
final class Libgit2CallFailed implements Exception {
  const Libgit2CallFailed(this.doing, this.code, this.errorClass, this.message);

  /// What Plumo was doing, so an empty libgit2 message still says something
  /// (ADR-014, section 6).
  final String doing;
  final int code;
  final String errorClass;
  final String message;

  @override
  String toString() =>
      'libgit2 failed while $doing ($code, $errorClass): '
      '${message.isEmpty ? 'no message' : message}';
}

Never _fail(String doing, int code) {
  final bin.LibGit2Error? last = bin.libgit2Runtime.bindings.getLastError();
  throw Libgit2CallFailed(
    doing,
    code,
    last?.errorClass.name ?? 'GIT_ERROR_NONE',
    last?.message ?? '',
  );
}

// ---------------------------------------------------------------------------
// 1. Status
// ---------------------------------------------------------------------------

/// What Plumo asks status for (ADR-014, section 3): untracked files with
/// their folders recursed, ignored files, and staged renames detected.
final int statusFlags =
    bin.git_status_opt_t.GIT_STATUS_OPT_INCLUDE_UNTRACKED.value |
    bin.git_status_opt_t.GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS.value |
    bin.git_status_opt_t.GIT_STATUS_OPT_INCLUDE_IGNORED.value |
    bin.git_status_opt_t.GIT_STATUS_OPT_RECURSE_IGNORED_DIRS.value |
    bin.git_status_opt_t.GIT_STATUS_OPT_RENAMES_HEAD_TO_INDEX.value;

/// One status entry: libgit2's `git_status_t` bits and the paths of its
/// two deltas.
final class StatusEntry {
  const StatusEntry(this.flags, this.headToIndex, this.indexToWorkdir);

  final int flags;
  final ({String oldPath, String newPath})? headToIndex;
  final ({String oldPath, String newPath})? indexToWorkdir;

  /// The path this entry is about, in the working tree where it has one.
  String get path =>
      indexToWorkdir?.newPath ?? headToIndex?.newPath ?? headToIndex!.oldPath;

  bool has(bin.git_status_t bit) => flags & bit.value != 0;
}

/// The status of [repo]'s working tree against its index and HEAD, with
/// [statusFlags].
List<StatusEntry> statusOf(g2.Repository repo) {
  final bin.Libgit2 b = bin.libgit2Runtime.bindings;
  return using((Arena arena) {
    final Pointer<bin.git_status_options> options =
        arena<bin.git_status_options>();
    final int init = b.git_status_options_init(
      options,
      bin.GIT_STATUS_OPTIONS_VERSION,
    );
    if (init < 0) {
      _fail('preparing status options', init);
    }
    options.ref.flags = statusFlags;
    final Pointer<Pointer<bin.git_status_list>> out =
        arena<Pointer<bin.git_status_list>>();
    final int error = b.git_status_list_new(out, repo.pointer, options);
    if (error < 0) {
      _fail('reading status', error);
    }
    final Pointer<bin.git_status_list> list = out.value;
    try {
      final int count = b.git_status_list_entrycount(list);
      return <StatusEntry>[
        for (int i = 0; i < count; i++) _entryOf(b.git_status_byindex(list, i)),
      ];
    } finally {
      b.git_status_list_free(list);
    }
  });
}

StatusEntry _entryOf(Pointer<bin.git_status_entry> e) {
  ({String oldPath, String newPath})? paths(Pointer<bin.git_diff_delta> d) {
    if (d == nullptr) {
      return null;
    }
    return (
      oldPath: d.ref.old_file.path.cast<Utf8>().toDartString(),
      newPath: d.ref.new_file.path.cast<Utf8>().toDartString(),
    );
  }

  return StatusEntry(
    e.ref.statusAsInt,
    paths(e.ref.head_to_index),
    paths(e.ref.index_to_workdir),
  );
}

// ---------------------------------------------------------------------------
// 2. Compare-and-swap of a ref
// ---------------------------------------------------------------------------

const int _gitEModified = -15;

/// Points [ref] at [next] only if it points at [expected] now, atomically:
/// true when moved, false when [ref] had moved on. [expected] null creates
/// [ref], and fails (false) when it exists.
bool compareAndSwapRef(
  g2.Repository repo,
  String ref, {
  required String? expected,
  required String next,
  required String logMessage,
}) {
  final bin.Libgit2 b = bin.libgit2Runtime.bindings;
  return using((Arena arena) {
    final Pointer<Pointer<bin.git_reference>> out =
        arena<Pointer<bin.git_reference>>();
    final Pointer<Char> name = ref.toNativeUtf8(allocator: arena).cast();
    final Pointer<Char> log = logMessage.toNativeUtf8(allocator: arena).cast();
    final int error;
    if (expected == null) {
      // force 0: fails with GIT_EEXISTS if the ref exists.
      error = b.git_reference_create(
        out,
        repo.pointer,
        name,
        g2.Oid.fromSHA(repo, next).pointer,
        0,
        log,
      );
      if (error == bin.git_error_code.GIT_EEXISTS.value) {
        return false;
      }
    } else {
      error = b.git_reference_create_matching(
        out,
        repo.pointer,
        name,
        g2.Oid.fromSHA(repo, next).pointer,
        1,
        g2.Oid.fromSHA(repo, expected).pointer,
        log,
      );
      if (error == _gitEModified) {
        return false;
      }
    }
    if (error < 0) {
      _fail('moving $ref', error);
    }
    b.git_reference_free(out.value);
    return true;
  });
}

// ---------------------------------------------------------------------------
// 3. Transport timeouts
// ---------------------------------------------------------------------------

/// libgit2's network timeouts. They bound waiting on the network only: not
/// an operation deadline, not a credential callback, and not every running
/// native operation (M6, "Cancellation, transport timeouts, and
/// deadlines").
final class TransportTimeouts {
  const TransportTimeouts({required this.connect, required this.server});

  /// The values every Plumo process sets, once, for the whole library.
  static const TransportTimeouts fixed = TransportTimeouts(
    connect: Duration(seconds: 20),
    server: Duration(seconds: 60),
  );

  /// Establishing a connection.
  final Duration connect;

  /// Each read from and write to the server.
  final Duration server;

  @override
  bool operator ==(Object other) =>
      other is TransportTimeouts &&
      other.connect == connect &&
      other.server == server;

  @override
  int get hashCode => Object.hash(connect, server);

  @override
  String toString() =>
      'TransportTimeouts(connect ${connect.inMilliseconds} ms, '
      'server ${server.inMilliseconds} ms)';
}

final int _setServerConnectTimeout =
    bin.git_libgit2_opt_t.GIT_OPT_SET_SERVER_CONNECT_TIMEOUT.value;
final int _getServerConnectTimeout =
    bin.git_libgit2_opt_t.GIT_OPT_GET_SERVER_CONNECT_TIMEOUT.value;
final int _setServerTimeout =
    bin.git_libgit2_opt_t.GIT_OPT_SET_SERVER_TIMEOUT.value;
final int _getServerTimeout =
    bin.git_libgit2_opt_t.GIT_OPT_GET_SERVER_TIMEOUT.value;

typedef _OptsSetNative = Int Function(Int, VarArgs<(Int,)>);
typedef _OptsSet = int Function(int, int);
typedef _OptsGetNative = Int Function(Int, VarArgs<(Pointer<Int>,)>);
typedef _OptsGet = int Function(int, Pointer<Int>);

/// `git_libgit2_opts` is variadic, so its generated binding cannot pass a
/// value; these two bind it with the argument types of these options.
/// They look the symbol up in the libgit2 git2dart loaded.
final class _Opts {
  _Opts(DynamicLibrary library)
    : set = library.lookupFunction<_OptsSetNative, _OptsSet>(
        'git_libgit2_opts',
      ),
      get = library.lookupFunction<_OptsGetNative, _OptsGet>(
        'git_libgit2_opts',
      );

  final _OptsSet set;
  final _OptsGet get;
}

_Opts? _opts;

_Opts _loadOpts() {
  // Loads libgit2 through git2dart first, so the lookup below finds the
  // library git2dart uses, not another copy.
  bin.libgit2Runtime.bindings;
  return _opts ??= _Opts(_openLoadedLibgit2());
}

/// The libgit2 git2dart_binaries loaded: by name, as it tries first (the
/// app bundle on Android and Windows), else from the package, as it falls
/// back to in `flutter test` on a host.
DynamicLibrary _openLoadedLibgit2() {
  // The package loads its library first, with the dependencies it
  // preloads (libssh2 on Linux), so the file opened below is the one
  // already loaded, not a second copy.
  bin.libgit2Runtime.isInitialized;
  final ({String name, String? folder}) plan =
      switch (Platform.operatingSystem) {
        'windows' => (name: 'libgit2.dll', folder: 'windows'),
        'linux' => (name: 'libgit2.so', folder: 'linux'),
        'android' => (name: 'libgit2.so', folder: null),
        final String os => throw UnsupportedError('libgit2 on $os'),
      };
  try {
    return DynamicLibrary.open(plan.name);
  } on ArgumentError {
    final String? root = binariesPackageRoot();
    if (plan.folder == null || root == null) {
      rethrow;
    }
    return DynamicLibrary.open(p.join(root, plan.folder, plan.name));
  }
}

/// Where git2dart_binaries is, found as it finds itself (1.14.1), so that
/// both open the same library file: from its package URI where the
/// platform resolves one, else from the package configuration, as in
/// `flutter test` on Linux, where `Isolate.resolvePackageUriSync` is
/// unsupported (found by CI, 2026-11-30).
String? binariesPackageRoot() {
  final String? override =
      Platform.environment['GIT2DART_BINARIES_PACKAGE_ROOT'];
  if (override != null && override.isNotEmpty) {
    return Directory(override).absolute.path;
  }
  try {
    final Uri? lib = Isolate.resolvePackageUriSync(
      Uri.parse('package:git2dart_binaries/git2dart_binaries.dart'),
    );
    if (lib != null) {
      return File.fromUri(lib).parent.parent.absolute.path;
    }
  } on UnsupportedError {
    // Not in this runtime: the package configuration says where it is.
  }
  final Uri? config = _packageConfig();
  if (config == null) {
    return null;
  }
  try {
    final Object? json = jsonDecode(File.fromUri(config).readAsStringSync());
    if (json case {'packages': final List<Object?> packages}) {
      for (final Object? entry in packages) {
        if (entry case {
          'name': 'git2dart_binaries',
          'rootUri': final String rootUri,
        }) {
          return File.fromUri(config.resolveUri(Uri.parse(rootUri)))
              .absolute
              .path;
        }
      }
    }
  } on Object {
    return null;
  }
  return null;
}

Uri? _packageConfig() {
  try {
    final Uri? uri = Isolate.packageConfigSync;
    if (uri != null) {
      return uri;
    }
  } on Object {
    // Fall through to the environment and the executable's arguments.
  }
  final String? fromEnvironment = Platform.environment['DART_PACKAGE_CONFIG'];
  if (fromEnvironment != null && fromEnvironment.isNotEmpty) {
    return File(fromEnvironment).absolute.uri;
  }
  for (final String argument in Platform.executableArguments) {
    if (argument.startsWith('--packages=')) {
      return File(argument.substring('--packages='.length)).absolute.uri;
    }
  }
  return null;
}

/// Sets libgit2's process-wide transport timeouts. Plumo calls it with
/// [TransportTimeouts.fixed] once in each isolate that runs Git; the
/// values are the same everywhere, so the order does not matter. A
/// timeout must be positive: zero would mean none.
void setTransportTimeouts(TransportTimeouts timeouts) {
  final int connect = timeouts.connect.inMilliseconds;
  final int server = timeouts.server.inMilliseconds;
  if (connect <= 0 || server <= 0) {
    throw ArgumentError.value(timeouts, 'timeouts', 'must be positive');
  }
  final _Opts opts = _loadOpts();
  final int a = opts.set(_setServerConnectTimeout, connect);
  if (a < 0) {
    _fail('setting the connect timeout', a);
  }
  final int b = opts.set(_setServerTimeout, server);
  if (b < 0) {
    _fail('setting the server timeout', b);
  }
}

/// libgit2's current transport timeouts, as it reports them.
TransportTimeouts transportTimeouts() {
  final _Opts opts = _loadOpts();
  return using((Arena arena) {
    final Pointer<Int> value = arena<Int>();
    final int a = opts.get(_getServerConnectTimeout, value);
    if (a < 0) {
      _fail('reading the connect timeout', a);
    }
    final int connect = value.value;
    final int b = opts.get(_getServerTimeout, value);
    if (b < 0) {
      _fail('reading the server timeout', b);
    }
    return TransportTimeouts(
      connect: Duration(milliseconds: connect),
      server: Duration(milliseconds: value.value),
    );
  });
}

/// Sets [TransportTimeouts.fixed] unless this process has set timeouts
/// already. libgit2's defaults are zero, meaning no timeout; a process that
/// set its own values (a test) keeps them. Every Git isolate calls this
/// before its first transfer.
void ensureTransportTimeouts() {
  final TransportTimeouts now = transportTimeouts();
  if (now.connect == Duration.zero || now.server == Duration.zero) {
    setTransportTimeouts(TransportTimeouts.fixed);
  }
}
