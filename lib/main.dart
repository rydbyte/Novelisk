import 'package:ereader/settings.dart';
import 'package:flutter/material.dart';
import 'package:docman/docman.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'home.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final savedUri = prefs.getString('selectedDirectory');
  if (savedUri != null) {
    try {
      final directory = await DocumentFile.fromUri(savedUri);
      if (directory != null) {
        selectedDirectory.value = directory;
      }
    } catch (e) {
      debugPrint('Failed to restore folder: $e');
    }
  }

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    final darkScheme = ColorScheme.fromSeed(
      seedColor: Colors.black,
      brightness: Brightness.dark,
    );
    final lightScheme = ColorScheme.fromSeed(
      seedColor: Colors.black,
      brightness: Brightness.light,
    );

    return ValueListenableBuilder<bool>(
      valueListenable: darkMode,
      builder: (context, mode, _) {
        return MaterialApp(
          home: const HomePage(),
          title: 'Novelisk',
          debugShowCheckedModeBanner: false,
          themeMode: mode ? ThemeMode.dark : ThemeMode.light,
          theme: ThemeData(
            colorScheme: lightScheme,
            fontFamily: 'DroidSans',
            appBarTheme: AppBarTheme(
              scrolledUnderElevation: 0,
              backgroundColor: lightScheme.surface,
            ),
          ),
          darkTheme: ThemeData(
            colorScheme: darkScheme,
            fontFamily: 'DroidSans',
            appBarTheme: AppBarTheme(
              scrolledUnderElevation: 0,
              backgroundColor: darkScheme.surface,
            ),
          ),
        );
      },
    );
  }
}
