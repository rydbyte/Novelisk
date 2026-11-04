import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:docman/docman.dart';
import 'package:epubx/epubx.dart' as epub;
import 'package:image/image.dart' as img;

import 'settings.dart';
import 'reader.dart';

class Book {
  final String title;
  final DocumentFile doc;
  late final Future<Uint8List?> cover = loadCover(doc);

  Book(this.title, this.doc);
}

final List<Book> books = [];

Future<Uint8List?> loadCover(DocumentFile doc) async {
  try {
    final file = await doc.cache();
    if (file == null) return null;
    final book = await epub.EpubReader.readBook(await file.readAsBytes());
    final cover = book.CoverImage;
    if (cover == null) return null;
    return Uint8List.fromList(img.encodePng(cover));
  } catch (_) {
    return null; // fall back to the placeholder icon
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
                      final file = await book.doc.cache();
                      if (!context.mounted) return;
                      if (file == null) {
                        return;
                      }
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => ReaderPage(file: file),
                        ),
                      );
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
