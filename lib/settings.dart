import 'package:flutter/material.dart';
import 'package:docman/docman.dart';
import 'package:shared_preferences/shared_preferences.dart';

final ValueNotifier<bool> darkMode = ValueNotifier(true);
final ValueNotifier<DocumentFile?> selectedDirectory = ValueNotifier(null);

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _isPickingDirectory = false;

  Future<void> _pickDirectory() async {
    setState(() => _isPickingDirectory = true);
    try {
      final directory = await DocMan.pick.directory(
        initDir: selectedDirectory.value?.uri,
      );
      if (directory != null) {
        selectedDirectory.value = directory;

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('selectedDirectory', directory.uri);
      }
    } on Exception catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not select directory: $error')),
      );
    } finally {
      if (mounted) {
        setState(() => _isPickingDirectory = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Settings")),
      body: ListView(
        children: [
          ValueListenableBuilder<bool>(
            valueListenable: darkMode,
            builder: (context, value, child) => SwitchListTile(
              title: const Text("Dark Mode"),
              value: value,
              onChanged: (value) => darkMode.value = value,
            ),
          ),
          ValueListenableBuilder<DocumentFile?>(
            valueListenable: selectedDirectory,
            builder: (context, directory, child) => ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: const Text('Library directory'),
              subtitle: Text(directory?.name ?? 'No directory selected'),
              trailing: TextButton.icon(
                onPressed: _isPickingDirectory ? null : _pickDirectory,
                icon: _isPickingDirectory
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.folder_open),
                label: Text(_isPickingDirectory ? 'Opening' : 'Choose'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
