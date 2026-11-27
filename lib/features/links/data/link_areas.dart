import 'dart:io';

import '../../data_root/domain/data_area.dart';
import 'file_link_offer_store.dart';
import 'file_link_update_journals.dart';

/// The link-update journals' area of the data root (ADR-016, section 1;
/// ADR-013): they hold notes' original contents, so they are durable.
final class LinkJournalArea implements DataArea {
  LinkJournalArea(this._journals, {required this.path});

  final FileLinkUpdateJournals _journals;

  /// The journals' folder, relative to the root.
  final String path;

  @override
  String get name => 'link-journals';

  @override
  AreaGroup get group => AreaGroup.durable;

  @override
  List<String> get paths => <String>[path];

  @override
  Future<void> prepare() => _journals.closeForMove();

  @override
  Future<AreaValidation> validate(String root) async => validationOf(
    await FileLinkUpdateJournals.problemsIn(
      Directory(resolveAreaPath(root, path)),
    ),
    group,
  );
}

/// The pending link-update offers' area of the data root (ADR-016,
/// section 1).
final class LinkOfferArea implements DataArea {
  LinkOfferArea(this._offers, {required this.path});

  final FileLinkOfferStore _offers;

  /// The offers' folder, relative to the root.
  final String path;

  @override
  String get name => 'link-offers';

  @override
  AreaGroup get group => AreaGroup.durable;

  @override
  List<String> get paths => <String>[path];

  @override
  Future<void> prepare() => _offers.closeForMove();

  @override
  Future<AreaValidation> validate(String root) async => validationOf(
    await FileLinkOfferStore.problemsIn(Directory(resolveAreaPath(root, path))),
    group,
  );
}
