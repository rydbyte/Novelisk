import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

class Notes extends StatefulWidget {
  const Notes({super.key, required this.existing});

  final String existing;

  @override
  State<Notes> createState() => _Notes();
}

class _Notes extends State<Notes> {
  final _titleController = TextEditingController();
  final _textController = TextEditingController();

  Future<void> loadText() async {
    if (widget.existing != '') {
      final rawName = path.basenameWithoutExtension(widget.existing);
      _titleController.text = rawName.startsWith('specnotes')
          ? rawName.replaceFirst('specnotes', '')
          : rawName;

      final file = File(widget.existing);
      if (await file.exists()) {
        _textController.text = await file.readAsString();
      }
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _textController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    loadText();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: PreferredSize(
        preferredSize: const Size(100, 30),
        child: AppBar(
          backgroundColor: Colors.transparent,
          title: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () async {
                  final titleText = _titleController.text.trim();
                  if (titleText.isEmpty) return;

                  final dir = await getApplicationDocumentsDirectory();
                  final newPath = path.join(
                    dir.path,
                    'specnotes$titleText.txt',
                  );

                  if (widget.existing != '') {
                    final file = File(widget.existing);
                    if (widget.existing != newPath) {
                      await file.rename(newPath);
                    }
                    await File(newPath).writeAsString(_textController.text);
                  } else {
                    final file = File(newPath);
                    await file.writeAsString(_textController.text);
                  }

                  if (context.mounted) {
                    Navigator.pop(context, true);
                  }
                },
                child: const Text('Save', style: TextStyle(fontSize: 19)),
              ),
            ],
          ),
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.only(
          top: 16,
          left: 16.0,
          right: 16.0,
          bottom: 16.0,
        ),
        child: Column(
          children: [
            TextField(
              controller: _titleController,
              decoration: const InputDecoration(
                hintText: 'Title',
                border: InputBorder.none,
              ),
              style: Theme.of(context).textTheme.headlineSmall,
              maxLines: 1,
            ),
            const Divider(),
            Expanded(
              child: TextField(
                controller: _textController,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                decoration: const InputDecoration(
                  hintText: 'Start writing your note...',
                  border: InputBorder.none,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
