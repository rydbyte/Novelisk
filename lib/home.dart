import 'dart:typed_data';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:flutter/material.dart';
import 'package:docman/docman.dart';
import 'package:archive/archive.dart';
import 'package:xml/xml.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_image_compress/flutter_image_compress.dart';

import 'settings.dart';
import 'reader.dart';

class Book {
  final String title;
  final DocumentFile doc;
  late final Future<Uint8List?> cover = loadCover(doc);

  Book(this.title, this.doc);
}

final List<Book> books = [];

Uint8List? extractCover(Uint8List bytes) {
  try {
    final files = {
      for (final f in ZipDecoder()
          .decodeBytes(bytes)
          .files)
        if (f.isFile) f.name.toLowerCase(): f,
    };
    String text(String p) =>
        String.fromCharCodes(files[p.toLowerCase()]!.content as List<int>);

    final opfPath = XmlDocument
        .parse(text('META-INF/container.xml'))
        .findAllElements('rootfile')
        .first
        .getAttribute('full-path')!;
    final dir = opfPath.contains('/') ? opfPath.substring(
        0, opfPath.lastIndexOf('/') + 1) : '';
    final opf = XmlDocument.parse(text(opfPath));

    final items = opf.findAllElements('item').toList();
    String? href;
    for (final i in items) {
      if ((i.getAttribute('properties') ?? '').contains('cover-image'))
        href = i.getAttribute('href');
    }
    if (href == null) {
      final id = opf
          .findAllElements('meta')
          .where((m) => m.getAttribute('name') == 'cover')
          .map((m) => m.getAttribute('content'))
          .firstOrNull;
      for (final i in items) {
        if (i.getAttribute('id') == id) href = i.getAttribute('href');
      }
    }
    final isImg = RegExp(r'\.(jpe?g|png|gif|webp)$', caseSensitive: false);
    final candidates = [
      ...?href == null ? null : [href],
      ...items.map((i) => i.getAttribute('href') ?? '')
          .where((h) => isImg.hasMatch(h) && h.toLowerCase().contains('cover')),
      ...items.map((i) => i.getAttribute('href') ?? '').where(isImg.hasMatch),
    ];
    for (final h in candidates) {
      final f = files[Uri.decodeFull('$dir$h').toLowerCase()];
      if (f != null) return Uint8List.fromList(f.content as List<int>);
    }
  } catch (_) {}
  return null;
}

Future<File> _getCoverFile(String docUri) async {
  final dir = await getApplicationDocumentsDirectory();
  final coverDir = Directory('${dir.path}/covers');
  if (!await coverDir.exists()) {
    await coverDir.create(recursive: true);
  }
  return File('${coverDir.path}/${docUri.hashCode}.jpg');
}

Future<Uint8List?> loadCover(DocumentFile doc) async {
  try {
    final coverFile = await _getCoverFile(doc.uri);

    // 1. Instant load from disk cache if already extracted before!
    if (await coverFile.exists()) {
      return await coverFile.readAsBytes();
    }

    // 2. Otherwise extract from EPUB and save to disk for future restarts
    final file = await doc.cache();
    if (file == null) return null;

    final raw = await compute(extractCover, await file.readAsBytes());
    if (raw == null) return null;

    final compressed = await FlutterImageCompress.compressWithList(
      raw,
      minWidth: 300,
      minHeight: 450,
      quality: 80,
      format: CompressFormat.jpeg,
    );

    await coverFile.writeAsBytes(compressed); // Save to disk cache

    return compressed;
  } catch (_) {
    return null;
  }
}

Future<void> loadBooks() async {
  final directory = selectedDirectory.value;
  if (directory == null) return;

  final docs = await directory.listDocuments();

  books.clear();
  for (final doc in docs) {
    if (doc.name.toLowerCase().endsWith('.epub')) {
      final title = doc.name.substring(0, doc.name.length - 5);
      books.add(Book(title, doc));
    }
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePage();
}

class _HomePage extends State<HomePage> {
  @override
  void initState() {
    super.initState();
    loadBooks().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("Library"),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: "Open Settings.",
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (context) => const SettingsPage()),
              );
              await loadBooks();
              if (mounted) setState(() {});
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: SearchAnchor.bar(
              barHintText: "Search books...",
              barLeading: const Icon(Icons.search),
              suggestionsBuilder: (context, controller) {
                final query = controller.text.toLowerCase();

                // Filter books based on search input
                final filteredBooks = books.where((book) {
                  return book.title.toLowerCase().contains(query);
                }).toList();

                return filteredBooks.map((book) {
                  return ListTile(
                    leading: const Icon(Icons.book),
                    title: Text(book.title),
                    onTap: () async {
                      controller.closeView(book.title);

                      final file = await book.doc.cache();
                      if (!context.mounted) return;
                      if (file == null) return;

                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => ReaderPage(file: file),
                        ),
                      );
                    },
                  );
                }).toList();
              }
              ),
          ),
          Expanded(
            child: GridView.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 7,
                mainAxisSpacing: 7,
              ),
              itemCount: books.length,
              itemBuilder: (context, index) {
                final book = books[index];

                return Card(
                  clipBehavior: Clip.antiAlias,
                  // clips the image to the rounded corners
                  elevation: 2,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: InkWell(
                    onTap: () async {
                      const BottomSheetExample();
                    },
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: FutureBuilder<Uint8List?>(
                            future: book.cover,
                            builder: (context, snapshot) {
                              Widget child;
                              if (snapshot.connectionState == ConnectionState.waiting) {
                                child = const Center(
                                  key: ValueKey('loading'),
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                );
                              } else if (snapshot.data != null) {
                                child = Image.memory(
                                  snapshot.data!,
                                  key: const ValueKey('cover'),
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true,
                                  cacheWidth: 300, // decode at roughly display size to save memory
                                );
                              } else {
                                child = Container(
                                  key: const ValueKey('placeholder'),
                                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                                  child: Icon(
                                    Icons.menu_book,
                                    size: 48,
                                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                                  ),
                                );
                              }
                              return AnimatedSwitcher(
                                duration: const Duration(milliseconds: 250),
                                child: child,
                              );
                            },
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(8),
                          child: Text(
                            book.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class BottomSheetExample extends StatelessWidget {
  const BottomSheetExample({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ElevatedButton(
        child: const Text('showModalBottomSheet'),
        onPressed: () {
          showModalBottomSheet<void>(
            context: context,
            builder: (BuildContext context) {
              return SizedBox(
                height: 200,
                child: Center(
                  child: Column(
                    mainAxisAlignment: .center,
                    mainAxisSize: .min,
                    children: <Widget>[
                      const Text('Modal BottomSheet'),
                      ElevatedButton(
                        child: const Text('Close BottomSheet'),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}