import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

final ValueNotifier<bool> darkMode = ValueNotifier(true);
final ValueNotifier<String?> font = ValueNotifier('DroidSans');

class Settings extends StatefulWidget {
  const Settings({super.key});

  @override
  State<Settings> createState() => _Settings();
}

class _Settings extends State<Settings> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Settings")),
      body: ListView(
        children: [
          ValueListenableBuilder<bool>(
            valueListenable: darkMode,
            builder: (context, value, child) => SwitchListTile(
              secondary: Icon(value ? Icons.dark_mode : Icons.light_mode),
              title: const Text("Dark Mode"),
              value: value,
              onChanged: (value) async {
                darkMode.value = value;
                final prefs = await SharedPreferences.getInstance();
                await prefs.setBool('darkMode', value);
              },
            ),
          ),
          ListTile(
            leading: const Icon(Icons.font_download),
            title: const Text('Font'),
            trailing: ValueListenableBuilder<String?>(
              valueListenable: font,
              builder: (context, value, child) => DropdownButton<String>(
                value: value,
                items: const [
                  DropdownMenuItem(
                    value: 'DroidSans',
                    child: Text('DroidSans'),
                  ),
                  DropdownMenuItem(value: 'MonoFur', child: Text('MonoFur')),
                  DropdownMenuItem(value: 'Nerdwand', child: Text('Nerdwand')),
                ],
                onChanged: (value) async {
                  font.value = value;
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.setString('font', value ?? 'DroidSans');
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
