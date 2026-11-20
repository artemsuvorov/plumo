import 'dart:convert';

import '../../vaults/domain/vault_path.dart';
import 'relocated_links.dart';

/// A rename or move whose links wait for the user (ADR-011, section 8,
/// step 2), as kept across restarts. It holds no note content: only what
/// moved and the vault's notes just before, from which the update is
/// planned again whenever the user asks.
final class PendingRelocation {
  const PendingRelocation({
    required this.id,
    required this.created,
    required this.relocation,
    this.notChecked,
  });

  /// Unique among the vault's pending relocations; sorts by creation.
  final String id;
  final DateTime created;
  final Relocation relocation;

  /// Set when the links could not be checked, with the reason to show.
  final String? notChecked;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'created': created.toUtc().toIso8601String(),
    'from': '${relocation.from}',
    'to': '${relocation.to}',
    'notesBefore': <String>[
      for (final VaultPath note in relocation.notesBefore) '$note',
    ],
    'notChecked': notChecked,
  };

  static PendingRelocation fromJson(Map<String, Object?> json) =>
      PendingRelocation(
        id: json['id']! as String,
        created: DateTime.parse(json['created']! as String),
        relocation: Relocation(
          from: VaultPath.parse(json['from']! as String),
          to: VaultPath.parse(json['to']! as String),
          notesBefore: <VaultPath>[
            for (final Object? note in json['notesBefore']! as List<Object?>)
              VaultPath.parse(note! as String),
          ],
        ),
        notChecked: json['notChecked'] as String?,
      );
}

/// The stored form of a vault's pending relocations, with a format
/// version. Throws [FormatException] for anything else.
String encodePendingRelocations(List<PendingRelocation> pending) => jsonEncode(
  <String, Object?>{
    'format': 1,
    'pending': <Object?>[for (final PendingRelocation p in pending) p.toJson()],
  },
);

List<PendingRelocation> decodePendingRelocations(String stored) {
  try {
    final Map<String, Object?> json =
        jsonDecode(stored) as Map<String, Object?>;
    if (json['format'] != 1) {
      throw FormatException('unknown format ${json['format']}');
    }
    return <PendingRelocation>[
      for (final Object? p in json['pending']! as List<Object?>)
        PendingRelocation.fromJson(p! as Map<String, Object?>),
    ];
  } on FormatException {
    rethrow;
  } on Object catch (error) {
    throw FormatException('incomplete or damaged ($error)');
  }
}

/// What [LinkOfferStore.load] found.
final class LoadedRelocations {
  const LoadedRelocations(this.pending, {this.problem});

  final List<PendingRelocation> pending;

  /// Set when stored relocations could not be read; they were moved aside
  /// unchanged, and this says so and where.
  final String? problem;
}

/// Where pending relocations are kept: app support storage, never a vault
/// (ADR-007).
abstract interface class LinkOfferStore {
  Future<LoadedRelocations> load(String vault);

  /// Replaces the vault's pending relocations. Throws [OfferSaveFailed].
  Future<void> save(String vault, List<PendingRelocation> pending);
}

/// Pending relocations could not be saved; they then last until the app
/// closes. [message] can be shown.
final class OfferSaveFailed implements Exception {
  const OfferSaveFailed(this.message);

  final String message;

  @override
  String toString() => 'OfferSaveFailed: $message';
}
