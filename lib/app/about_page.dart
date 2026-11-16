import 'package:material_ui/material_ui.dart';

import '../design/design.dart';

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('About Plumo')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(Space.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Text('Local-first Markdown notes.'),
              const SizedBox(height: Space.l),
              OutlinedButton(
                onPressed: () =>
                    showLicensePage(context: context, applicationName: 'Plumo'),
                child: const Text('Licenses'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
