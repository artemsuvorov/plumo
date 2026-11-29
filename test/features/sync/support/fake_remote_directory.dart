import 'package:plumo/features/sync/domain/remote_access.dart';
import 'package:plumo/features/sync/domain/remote_directory.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';

/// A provider for sync's own tests (F5): its locations, what each holds,
/// and its access are set per test. A location with no contents set holds
/// nothing.
final class FakeRemoteDirectory implements RemoteDirectory {
  final List<RemoteLocation> listed = <RemoteLocation>[];
  final Map<RemoteLocation, RemoteContents> contents =
      <RemoteLocation, RemoteContents>{};
  RemoteAccessState access = const RemoteAccessReady(NoCredentials());

  /// Thrown by every read when set.
  RemoteDirectoryFailure? failure;

  @override
  String get providerName => 'Test';

  @override
  Future<List<RemoteLocation>> locations() async {
    if (failure case final RemoteDirectoryFailure f) {
      throw f;
    }
    return listed;
  }

  @override
  Future<RemoteContents> contentsOf(RemoteLocation location) async {
    if (failure case final RemoteDirectoryFailure f) {
      throw f;
    }
    return contents[location] ?? const RemoteHoldsNothing();
  }

  @override
  Future<RemoteAccessState> prepareFor(RemoteLocation location) async => access;
}
