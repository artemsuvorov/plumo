import 'package:material_ui/material_ui.dart';

import '../features/vaults/application/vault_service.dart';
import '../features/vaults/presentation/vault_list_page.dart';
import '../features/vaults/presentation/vault_list_view_model.dart';
import 'app_shell.dart';

class PlumoApp extends StatefulWidget {
  const PlumoApp({
    super.key,
    required this.vaultService,
    this.pickDirectory,
    this.storageNotice,
  });

  final VaultService vaultService;
  final DirectoryPicker? pickDirectory;
  final String? storageNotice;

  @override
  State<PlumoApp> createState() => _PlumoAppState();
}

class _PlumoAppState extends State<PlumoApp> {
  late final VaultListViewModel _vaults = VaultListViewModel(
    widget.vaultService,
  );

  @override
  void initState() {
    super.initState();
    _vaults.load();
  }

  @override
  void dispose() {
    _vaults.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Plumo',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blueGrey),
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.blueGrey,
          brightness: Brightness.dark,
        ),
      ),
      home: AppShell(
        home: VaultListPage(
          viewModel: _vaults,
          pickDirectory: widget.pickDirectory,
          storageNotice: widget.storageNotice,
        ),
      ),
    );
  }
}
