import 'dart:io';
import 'dart:isolate';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter/foundation.dart';
import 'package:archive/archive.dart';
import 'package:epubx/epubx.dart' hide Image;
import 'package:path/path.dart' as path;

import 'settings.dart';
import 'reader.dart';

Uint8List? _coverFromZip(Archive archive) {
  const exts = ['.jpg', '.jpeg', '.png', '.gif', '.webp'];
  final images = archive.files
      .where((f) => f.isFile && exts.any(f.name.toLowerCase().endsWith))
      .toList();
  if (images.isEmpty) return null;

  Uint8List bytesOf(ArchiveFile f) =>
      Uint8List.fromList(f.content as List<int>);

  ArchiveFile? byBasename(String href) {
    final target = path.basename(Uri.decodeFull(href)).toLowerCase();
    return images
        .where((f) => path.basename(f.name).toLowerCase() == target)
        .firstOrNull;
  }

  final opf = archive.files
      .where((f) => f.isFile && f.name.toLowerCase().endsWith('.opf'))
      .firstOrNull;
  if (opf != null) {
    final xml = utf8.decode(opf.content as List<int>, allowMalformed: true);
    String? href;

    final epub3 = RegExp(
      r'<item\b[^>]*properties="[^"]*cover-image[^"]*"[^>]*>',
      caseSensitive: false,
    ).firstMatch(xml)?.group(0);
    href = epub3 == null
        ? null
        : RegExp(r'href="([^"]+)"').firstMatch(epub3)?.group(1);

    if (href == null) {
      final meta = RegExp(
        r'<meta\b[^>]*name="cover"[^>]*>',
        caseSensitive: false,
      ).firstMatch(xml)?.group(0);
      final id = meta == null
          ? null
          : RegExp(r'content="([^"]+)"').firstMatch(meta)?.group(1);
      if (id != null) {
        final item = RegExp('<item\\b[^>]*id="${RegExp.escape(id)}"[^>]*>')
            .firstMatch(xml)
            ?.group(0);
        href = item == null
            ? null
            : RegExp(r'href="([^"]+)"').firstMatch(item)?.group(1);
      }
    }

    if (href != null) {
      final f = byBasename(href);
      if (f != null) return bytesOf(f);
    }
  }

  for (final key in ['cover', 'poster', 'title']) {
    final f = images
        .where((f) => path.basename(f.name).toLowerCase().contains(key))
        .firstOrNull;
    if (f != null) return bytesOf(f);
  }

  return null;
}

Future<String> loadDescription(String query) async {
  try {
    query = Uri.encodeComponent(query);
    final searchRes = await http.get(
      Uri.parse('https://openlibrary.org/search.json?title=$query&limit=1'),
    );

    if (searchRes.statusCode == 200) {
      final Map<String, dynamic> searchJson = jsonDecode(searchRes.body);

      final String? workKey = searchJson['docs'].first['key'];

      if (workKey != null) {
        final workUrl = 'https://openlibrary.org$workKey.json';
        final workRes = await http.get(Uri.parse(workUrl));

        if (workRes.statusCode == 200) {
          final Map<String, dynamic> workJson = jsonDecode(workRes.body);
          final descriptionData = workJson['description'];

          if (descriptionData is String) {
            return descriptionData;
          } else if (descriptionData is Map &&
              descriptionData['value'] != null) {
            return descriptionData['value'].toString();
          }
        }
      }
    }
  } catch (e) {
    debugPrint('Error fetching description: $e');
  }

  return 'No description';
}

Future<BookInfo> _parseSingleBook(String filePath) async {
  final bytes = await File(filePath).readAsBytes();
  final fallbackTitle = path.basenameWithoutExtension(filePath);
  String title = fallbackTitle;
  Uint8List? cover;

  try {
    final ref = await EpubReader.openBook(bytes);
    ref.Title?.trim() != null ? title = ref.Title!.trim() : title;
  } catch (e) {
    debugPrint('[$fallbackTitle] title failed: $e');
  }

  try {
    cover = _coverFromZip(ZipDecoder().decodeBytes(bytes));
  } catch (e) {
    debugPrint('[$fallbackTitle] cover failed: $e');
  }

  return BookInfo(path: filePath, title: title, cover: cover);
}

Future<List<BookInfo>> loadBooks() async {
  final List<String> epubPaths = [];

  if (Platform.isAndroid) {
    if (!await Permission.manageExternalStorage.isGranted) {
      await Permission.manageExternalStorage.request();
    }
    if (!await Permission.storage.isGranted) {
      await Permission.storage.request();
    }
    final dir = Directory('/storage/emulated/0/Download');
    if (await dir.exists()) {
      await for (final item in dir.list(recursive: true)) {
        if (item.path.toLowerCase().endsWith('.epub')) epubPaths.add(item.path);
      }
    }
  } else {
    final dir = await getDownloadsDirectory();
    if (dir != null && await dir.exists()) {
      await for (final item in dir.list()) {
        if (item.path.toLowerCase().endsWith('.epub')) epubPaths.add(item.path);
      }
    }
  }

  final results = <BookInfo>[];
  const batchSize = 3;
  for (var i = 0; i < epubPaths.length; i += batchSize) {
    final batch = epubPaths.skip(i).take(batchSize);
    results.addAll(
      await Future.wait(
        batch.map((p) => Isolate.run(() => _parseSingleBook(p))),
      ),
    );
  }
  return results;
}

class BookInfo {
  final String path;
  final String title;
  final Uint8List? cover;

  BookInfo({required this.path, required this.title, this.cover});
}

class Home extends StatefulWidget {
  const Home({super.key});

  @override
  State<Home> createState() => _Home();
}

class _Home extends State<Home> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  int _selectedIndex = 1;
  bool _isNavigatingFromTap = false;
  String _searchQuery = '';

  final PageController _controller = PageController(initialPage: 1);
  late final Future<List<BookInfo>> _bookList;

  @override
  void initState() {
    super.initState();
    _bookList = loadBooks();
  }

  @override
  void dispose() {
    super.dispose();
  }

  void onPageChanged(int index) {
    if (!_isNavigatingFromTap) {
      setState(() => _selectedIndex = index);
    }
  }

  Future<void> onTabTapped(int index) async {
    setState(() {
      _selectedIndex = index;
      _isNavigatingFromTap = true;
    });
    await _controller.animateToPage(
      index,
      duration: const Duration(milliseconds: 300),
      curve: Curves.decelerate,
    );
    if (!mounted) return;
    _isNavigatingFromTap = false;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    return DefaultTabController(
      initialIndex: 1,
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: SearchBar(
            hintText: 'Search...',
            leading: const Icon(Icons.search_outlined),
            onChanged: (value) {
              setState(() {
                _searchQuery = value;
              });
            },
          ),
          actions: [
            IconButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (context) => const Settings()),
              ),
              icon: const Icon(Icons.settings_outlined),
            ),
          ],
        ),
        body: PageView(
          onPageChanged: onPageChanged,
          controller: _controller,
          children: [
            FutureBuilder<List<BookInfo>>(
              future: _bookList,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }

                if (snapshot.hasError ||
                    !snapshot.hasData ||
                    snapshot.data!.isEmpty) {
                  return const Center(child: Text('No books found'));
                }

                List<BookInfo> books = snapshot.data!;
                if (_searchQuery != '') {
                  books = snapshot.data!.where((book) {
                    return book.title.toLowerCase().contains(
                      _searchQuery.toLowerCase(),
                    );
                  }).toList();
                }
                return GridView.builder(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    childAspectRatio: 0.7,
                    mainAxisSpacing: 5,
                  ),
                  itemCount: books.length,
                  itemBuilder: (context, index) => Center(
                    child: Card(
                      clipBehavior: .hardEdge,
                      child: InkWell(
                        onTap: () {
                          showModalBottomSheet(
                            context: context,
                            builder: (BuildContext context) {
                              return SizedBox(
                                height: 460,
                                width: MediaQuery.sizeOf(context).width,
                                child: Column(
                                  spacing: 17,
                                  mainAxisAlignment: .center,
                                  mainAxisSize: .min,
                                  children: [
                                    books[index].cover != null
                                        ? Expanded(
                                            flex: 3,
                                            child: ClipRRect(
                                              borderRadius:
                                                  BorderRadius.circular(8.0),
                                              child: Image.memory(
                                                books[index].cover!,
                                                fit: BoxFit.contain,
                                                cacheWidth: 300,
                                              ),
                                            ),
                                          )
                                        : const Icon(Icons.book, size: 48),
                                    Text(
                                      books[index].title,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 23,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    Expanded(
                                      flex: 1,
                                      child: SingleChildScrollView(
                                        scrollDirection: Axis.vertical,
                                        child: FutureBuilder<String>(
                                          future: loadDescription(
                                            books[index].title,
                                          ),
                                          builder: (context, snapshot) {
                                            if (snapshot.connectionState ==
                                                ConnectionState.waiting) {
                                              return const Center(
                                                child: SizedBox(
                                                  width: 24,
                                                  height: 24,
                                                  child:
                                                      CircularProgressIndicator(
                                                        strokeWidth: 2,
                                                      ),
                                                ),
                                              );
                                            }

                                            final descriptionText =
                                                snapshot.data ??
                                                'No description';

                                            return Text(
                                              descriptionText,
                                              textAlign: TextAlign.center,
                                              style: const TextStyle(
                                                fontSize: 14,
                                              ),
                                            );
                                          },
                                        ),
                                      ),
                                    ),
                                    ElevatedButton(
                                      onPressed: () {
                                        Navigator.push(
                                          context,
                                          MaterialPageRoute<void>(
                                            builder: (context) =>
                                                Reader(path: books[index].path),
                                          ),
                                        );
                                      },
                                      style: ButtonStyle(
                                        elevation:
                                            const WidgetStatePropertyAll<
                                              double
                                            >(1),
                                      ),
                                      child: const Text(
                                        'Read',
                                        style: TextStyle(fontSize: 16),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          );
                        },
                        child: Column(
                          spacing: 2.0,
                          children: [
                            books[index].cover != null
                                ? Expanded(
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(8.0),
                                      child: Image.memory(
                                        books[index].cover!,
                                        fit: BoxFit.contain,
                                        cacheWidth: 300,
                                      ),
                                    ),
                                  )
                                : const Icon(Icons.book, size: 48),
                            Text(
                              books[index].title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
            Center(child: Text('Listen')),
            Center(child: Text('Discorver')),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _selectedIndex,
          onDestinationSelected: onTabTapped,
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.book_outlined),
              label: 'Books',
            ),
            NavigationDestination(
              icon: Icon(Icons.library_music_outlined),
              label: 'Music',
            ),
            NavigationDestination(
              icon: Icon(Icons.explore_outlined),
              label: 'Discover',
            ),
          ],
        ),
      ),
    );
  }
}
