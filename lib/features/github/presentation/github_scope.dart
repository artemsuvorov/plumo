/// GitHub for the views below it (M7); absent where the app has no GitHub
/// setup, as in most widget tests.
library;

import 'package:material_ui/material_ui.dart';

import '../../vaults/domain/vault.dart';
import '../application/github_accounts.dart';
import '../application/github_vault_setup.dart';

class GitHubScope extends InheritedWidget {
  const GitHubScope({
    super.key,
    required this.accounts,
    required this.setup,
    required this.openUrl,
    required this.vaultOf,
    required super.child,
  });

  final GitHubAccounts accounts;
  final GitHubVaultSetup setup;

  /// Opens a page in the system browser, never an embedded web view
  /// (ADR-017, section 1).
  final Future<bool> Function(Uri uri) openUrl;

  /// The registered vault of an ID, or null when it is gone.
  final Future<Vault?> Function(VaultId vault) vaultOf;

  static GitHubScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GitHubScope>();

  @override
  bool updateShouldNotify(GitHubScope oldWidget) =>
      accounts != oldWidget.accounts ||
      setup != oldWidget.setup ||
      openUrl != oldWidget.openUrl;
}
