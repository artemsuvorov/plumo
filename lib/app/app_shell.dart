import 'package:material_ui/material_ui.dart';

import '../design/design.dart';
import '../features/settings/application/settings_controller.dart';
import 'layout_mode.dart';
import 'settings_page.dart';

/// Top-level scaffold: a navigation rail beside the content on wide layouts,
/// a bottom navigation bar on compact ones.
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.home, required this.settings});

  /// Content of the Home destination.
  final Widget home;
  final SettingsController settings;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _selectedIndex = 0;

  void _selectDestination(int index) {
    setState(() {
      _selectedIndex = index;
    });
  }

  @override
  Widget build(BuildContext context) {
    final Widget page = switch (_selectedIndex) {
      0 => widget.home,
      _ => SettingsPage(settings: widget.settings),
    };

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return switch (layoutModeForWidth(constraints.maxWidth)) {
          LayoutMode.wide => _buildWide(page),
          LayoutMode.compact => _buildCompact(page),
        };
      },
    );
  }

  Widget _buildWide(Widget page) {
    return Scaffold(
      body: SafeArea(
        child: Row(
          children: <Widget>[
            NavigationRail(
              selectedIndex: _selectedIndex,
              onDestinationSelected: _selectDestination,
              labelType: NavigationRailLabelType.all,
              destinations: const <NavigationRailDestination>[
                NavigationRailDestination(
                  icon: Icon(PlumoIcons.home),
                  label: Text('Home'),
                ),
                NavigationRailDestination(
                  icon: Icon(PlumoIcons.settings),
                  label: Text('Settings'),
                ),
              ],
            ),
            const VerticalDivider(width: Strokes.hairline),
            Expanded(child: page),
          ],
        ),
      ),
    );
  }

  Widget _buildCompact(Widget page) {
    return Scaffold(
      body: SafeArea(child: page),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: _selectDestination,
        destinations: const <NavigationDestination>[
          NavigationDestination(icon: Icon(PlumoIcons.home), label: 'Home'),
          NavigationDestination(
            icon: Icon(PlumoIcons.settings),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}
