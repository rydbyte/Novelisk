import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'theme.dart';
import 'pages/home.dart';
import 'pages/settings.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  darkMode.value = prefs.getBool('darkMode') ?? true;
  font.value = prefs.getString('font') ?? 'DroidSans';

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([darkMode, font]),
      builder: (context, _) {
        return MaterialApp(
          home: const Home(),
          title: 'Novelisk',
          debugShowCheckedModeBanner: false,
          themeMode: darkMode.value ? ThemeMode.dark : ThemeMode.light,
          theme: buildTheme(Brightness.light, font.value),
          darkTheme: buildTheme(Brightness.dark, font.value),
        );
      },
    );
  }
}
