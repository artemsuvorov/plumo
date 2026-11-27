import 'dart:io';

import '../../data_root/domain/data_area.dart';
import 'json_app_settings_store.dart';

/// The settings' area of the data root (ADR-016, section 1).
final class SettingsArea implements DataArea {
  SettingsArea(this._store, {required this.path});

  final JsonAppSettingsStore _store;

  /// The settings file, relative to the root.
  final String path;

  @override
  String get name => 'settings';

  @override
  AreaGroup get group => AreaGroup.durable;

  @override
  List<String> get paths => <String>[path];

  @override
  Future<void> prepare() => _store.closeForMove();

  @override
  Future<AreaValidation> validate(String root) async {
    final String? problem = await JsonAppSettingsStore.problemIn(
      File(resolveAreaPath(root, path)),
    );
    return problem == null
        ? const AreaValid()
        : AreaInvalid('the settings $problem');
  }
}
