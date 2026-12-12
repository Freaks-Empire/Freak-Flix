/// lib/app.dart
library;
import 'package:material_ui/material_ui.dart';
import 'dart:ui'; // Required for PointerDeviceKind
import 'package:provider/provider.dart';
import 'providers/settings_provider.dart';
import 'providers/profile_provider.dart'; // Import
// Import



import 'package:go_router/go_router.dart';
import 'router.dart';

class FreakFlixApp extends StatefulWidget {
  const FreakFlixApp({super.key});

  @override
  State<FreakFlixApp> createState() => _FreakFlixAppState();
}

class _FreakFlixAppState extends State<FreakFlixApp> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    // Initialize Router
    final settings = context.read<SettingsProvider>();
    final profiles = context.read<ProfileProvider>();
    _router = createRouter(settings, profiles);
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final dark = settings.isDarkMode;
    
    // Theme Config
    final themeData = ThemeData(
        brightness: Brightness.light,
        colorSchemeSeed: Colors.redAccent,
        useMaterial3: true,
      );
    final darkThemeData = ThemeData(
        brightness: Brightness.dark,
        colorSchemeSeed: Colors.redAccent,
        useMaterial3: true,
      );

    return MaterialApp.router(
      title: 'Freak-Flix',
      scrollBehavior: CustomScrollBehavior(),
      debugShowCheckedModeBanner: false,
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      theme: themeData,
      darkTheme: darkThemeData,
      routerConfig: _router,
    );
  }
}

class CustomScrollBehavior extends MaterialScrollBehavior {
  @override
  Set<PointerDeviceKind> get dragDevices => {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
      };
}

