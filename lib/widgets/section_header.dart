/// lib/widgets/section_header.dart
library;
import 'package:material_ui/material_ui.dart';

class SectionHeader extends StatelessWidget {
  final String title;
  const SectionHeader({super.key, required this.title});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Text(title, style: Theme.of(context).textTheme.titleLarge),
    );
  }
}