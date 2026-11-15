import 'package:material_ui/material_ui.dart';

import 'layout_mode.dart';
import 'settings_page.dart';

/// Top-level scaffold: a navigation rail beside the content on wide layouts,
/// a bottom navigation bar on compact ones.
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.home});

  /// Content of the Home destination.
  final Widget home;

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
      _ => const SettingsPage(),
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
                  icon: Icon(Icons.home_outlined),
                  selectedIcon: Icon(Icons.home),
                  label: Text('Home'),
                ),
                NavigationRailDestination(
                  icon: Icon(Icons.settings_outlined),
                  selectedIcon: Icon(Icons.settings),
                  label: Text('Settings'),
                ),
              ],
            ),
            const VerticalDivider(width: 1),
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
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}
