import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter/foundation.dart';
import 'package:archive/archive.dart';
import 'package:epubx/epubx.dart' hide Image;
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart';

import 'settings.dart';
import 'reader.dart';
import 'discover.dart';
import 'notes.dart';

Future<void> toggleBottom(String name, bool toggle, String type) async {
  final prefs = await SharedPreferences.getInstance();
  final list = prefs.getStringList(type) ?? [];

  if (toggle) {
    list.add(name);
  } else {
    list.remove(name);
  }

  await prefs.setStringList(type, list);
}

Future<List<String>> loadNotes() async {
  final dir = await getApplicationDocumentsDirectory();
  List<String> returnList = [];
  await for (var file in Directory(dir.path).list()) {
    final fileName = path.basename(file.path);
    if (fileName.endsWith('.txt') && fileName.startsWith('specnotes')) {
      returnList.add(file.path);
    }
  }

  return returnList;
}

Future<List<String>> loadStatus(String status) async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getStringList(status) ?? [];
}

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

Future<String> loadDescription(
  String query,
  Map<String, dynamic> descriptionCache,
) async {
  query = Uri.encodeComponent(query);

  if (descriptionCache.containsKey(query)) {
    return descriptionCache[query]!;
  } else {
    try {
      final searchRes = await http.get(
        Uri.parse(
          'https://www.googleapis.com/books/v1/volumes?q=intitle:$query&printType=books&maxResults=1&key=${const String.fromEnvironment('API_KEY')}',
        ),
      );

      if (searchRes.statusCode == 200) {
        final Map<String, dynamic> searchJson = jsonDecode(searchRes.body);
        final List items = searchJson['items'] ?? [];

        if (items.isNotEmpty) {
          final volumeInfo = items.first['volumeInfo'];
          if (volumeInfo != null && volumeInfo['description'] != null) {
            final String descriptionData = volumeInfo['description'].toString();
            descriptionCache[query] = descriptionData;
            return descriptionData;
          }
        }
      }
    } catch (e) {
      debugPrint('Error fetching description: $e');
    }

    descriptionCache[query] = 'No description';
    return 'No description';
  }
}

Future<BookInfo> _parseSingleBook(String filePath) async {
  final bytes = await File(filePath).readAsBytes();
  String title = path.basenameWithoutExtension(filePath);
  String author = '-';
  int chapters = 0;
  Uint8List? cover;

  try {
    final ref = await EpubReader.openBook(bytes);
    title = ref.Title!.trim();
    ref.Author != null ? author = ref.Author! : author;
    chapters = (await ref.getChapters()).length;
  } catch (e) {
    debugPrint('title failed: $e');
    final archive = ZipDecoder().decodeBytes(bytes);
    chapters = archive.files.where((file) {
      final name = file.name.toLowerCase();
      return file.isFile && (name.endsWith('.html') || name.endsWith('.xhtml'));
    }).length;
  }

  try {
    cover = _coverFromZip(ZipDecoder().decodeBytes(bytes));
  } catch (e) {
    debugPrint('cover failed: $e');
  }

  return BookInfo(
    path: filePath,
    title: title,
    author: author,
    chapters: chapters,
    cover: cover,
  );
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
  final String author;
  final int chapters;
  final Uint8List? cover;

  BookInfo({
    required this.path,
    required this.title,
    required this.author,
    required this.chapters,
    this.cover,
  });
}

class Home extends StatefulWidget {
  const Home({super.key});

  @override
  State<Home> createState() => _Home();
}

class _Home extends State<Home> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  bool _isNavigatingFromTap = false;
  int _selectedIndex = 1;
  int _currentButtonSelected = 1;
  String _searchQuery = '';
  String _isOnLowerTab = '';

  final Map<String, dynamic> _descriptionCache = {};
  final List<String> _sites = ['lnori', 'novelRoll'];
  late final Future<List<BookInfo>> _bookList;
  late final List _favouritesList;
  late final List _planningList;
  late final List _readingList;
  late final List _completedList;
  late final List _droppedList;
  final PageController _controller = PageController(initialPage: 1);

  Future<void> _initBottomLists() async {
    final favs = await loadStatus('favourites');
    final plans = await loadStatus('plans');
    final reading = await loadStatus('reading');
    final completed = await loadStatus('completed');
    final dropped = await loadStatus('dropped');
    if (mounted) {
      setState(() {
        _favouritesList = favs;
        _planningList = plans;
        _readingList = reading;
        _completedList = completed;
        _droppedList = dropped;
      });
    }
  }

  Future<void> _updateBookStatus(
    String title,
    String targetStatus,
    StateSetter setSheetState,
  ) async {
    final statusMap = {
      'plans': _planningList,
      'reading': _readingList,
      'completed': _completedList,
      'dropped': _droppedList,
    };

    final isAlreadyInTarget = statusMap[targetStatus]!.contains(title);

    setState(() {
      for (final entry in statusMap.entries) {
        if (entry.key == targetStatus && !isAlreadyInTarget) {
          if (!entry.value.contains(title)) {
            entry.value.add(title);
          }
        } else {
          entry.value.remove(title);
        }
      }
    });

    setSheetState(() {});

    for (final statusKey in statusMap.keys) {
      final shouldContain = statusKey == targetStatus && !isAlreadyInTarget;
      await toggleBottom(title, shouldContain, statusKey);
    }
  }

  @override
  void initState() {
    super.initState();
    _bookList = loadBooks();
    _initBottomLists();
  }

  @override
  void dispose() {
    super.dispose();
  }

  void onPageChanged(int index) {
    if (!_isNavigatingFromTap) {
      setState(() {
        _selectedIndex = index;
        _currentButtonSelected = index;
      });
    }
  }

  Future<void> onTabTapped(int index) async {
    setState(() {
      _selectedIndex = index;
      _isNavigatingFromTap = true;
      _currentButtonSelected = index;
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
        extendBodyBehindAppBar: true,
        appBar: PreferredSize(
          preferredSize: const Size(double.infinity, 56.0),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20.0),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 13, sigmaY: 7),
              child: AppBar(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20.0),
                ),
                leading: const SizedBox(width: 48),
                title: SearchBar(
                  constraints: const BoxConstraints(
                    minWidth: 230.0,
                    maxWidth: 230.0,
                    minHeight: 40.0,
                    maxHeight: 40.0,
                  ),
                  padding: const WidgetStatePropertyAll<EdgeInsets>(
                    EdgeInsets.symmetric(horizontal: 12.0),
                  ),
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
            ),
          ),
        ),
        body: PageView(
          onPageChanged: onPageChanged,
          controller: _controller,
          children: [
            // Book Library
            Stack(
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

                    if (_isOnLowerTab == 'favourites') {
                      if (_favouritesList.isEmpty) {
                        return const Center(child: Text('No Favourites Yet'));
                      }
                      books = snapshot.data!.where((book) {
                        return _favouritesList.contains(book.title);
                      }).toList();
                    }

                    if (_isOnLowerTab == 'plans') {
                      if (_planningList.isEmpty) {
                        return const Center(child: Text('Nothing Planned Yet'));
                      }
                      books = snapshot.data!.where((book) {
                        return _planningList.contains(book.title);
                      }).toList();
                    }

                    if (_isOnLowerTab == 'reading') {
                      if (_readingList.isEmpty) {
                        return const Center(
                          child: Text('Not Reading Anything Yet'),
                        );
                      }
                      books = snapshot.data!.where((book) {
                        return _readingList.contains(book.title);
                      }).toList();
                    }

                    if (_isOnLowerTab == 'completed') {
                      if (_completedList.isEmpty) {
                        return const Center(
                          child: Text('Nothing Completed Yet'),
                        );
                      }
                      books = snapshot.data!.where((book) {
                        return _completedList.contains(book.title);
                      }).toList();
                    }

                    if (_isOnLowerTab == 'dropped') {
                      if (_droppedList.isEmpty) {
                        return const Center(child: Text('Nothing Dropped Yet'));
                      }
                      books = snapshot.data!.where((book) {
                        return _droppedList.contains(book.title);
                      }).toList();
                    }

                    return GridView.builder(
                      padding: const EdgeInsets.only(
                        top: 95.0,
                        left: 8.0,
                        right: 8.0,
                        bottom: 65.0,
                      ),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            childAspectRatio: 0.5,
                            mainAxisSpacing: 5,
                          ),
                      itemCount: books.length,
                      itemBuilder: (context, index) => Center(
                        child: Card(
                          child: InkWell(
                            onTap: () {
                              showModalBottomSheet(
                                context: context,
                                builder: (BuildContext context) {
                                  return StatefulBuilder(
                                    builder: (BuildContext context, StateSetter setSheetState) {
                                      return SizedBox(
                                        height: 480,
                                        width: MediaQuery.sizeOf(context).width,
                                        child: Column(
                                          spacing: 5,
                                          mainAxisAlignment: .center,
                                          children: [
                                            Stack(
                                              children: [
                                                Align(
                                                  alignment: Alignment.center,
                                                  child: Container(
                                                    width: 170,
                                                    height: 240,
                                                    decoration: BoxDecoration(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            8.0,
                                                          ),
                                                      image:
                                                          books[index].cover !=
                                                              null
                                                          ? DecorationImage(
                                                              image:
                                                                  MemoryImage(
                                                                    books[index]
                                                                        .cover!,
                                                                  ),
                                                              fit: BoxFit.cover,
                                                            )
                                                          : null,
                                                    ),
                                                    child:
                                                        books[index].cover ==
                                                            null
                                                        ? const Center(
                                                            child: Icon(
                                                              Icons.book,
                                                              size: 48,
                                                            ),
                                                          )
                                                        : null,
                                                  ),
                                                ),

                                                Positioned(
                                                  top: 0,
                                                  right: 0,
                                                  child: PopupMenuButton<String>(
                                                    icon: const Icon(
                                                      Icons.more_vert,
                                                    ),
                                                    shape:
                                                        const RoundedSuperellipseBorder(
                                                          borderRadius:
                                                              BorderRadius.all(
                                                                Radius.circular(
                                                                  10.0,
                                                                ),
                                                              ),
                                                        ),
                                                    onSelected: (value) async {
                                                      final title =
                                                          books[index].title;
                                                      await _updateBookStatus(
                                                        title,
                                                        value,
                                                        setSheetState,
                                                      );
                                                    },
                                                    itemBuilder: (context) => [
                                                      PopupMenuItem(
                                                        value: 'plans',
                                                        child:
                                                            _planningList
                                                                .contains(
                                                                  books[index]
                                                                      .title,
                                                                )
                                                            ? Row(
                                                                mainAxisAlignment:
                                                                    MainAxisAlignment
                                                                        .spaceBetween,
                                                                children: [
                                                                  Text(
                                                                    'Plan to read',
                                                                    style: TextStyle(
                                                                      color: Theme.of(
                                                                        context,
                                                                      ).colorScheme.primaryContainer,
                                                                    ),
                                                                  ),
                                                                  const Icon(
                                                                    Icons.check,
                                                                    color: Colors
                                                                        .deepPurple,
                                                                  ),
                                                                ],
                                                              )
                                                            : const Text(
                                                                'Plan to read',
                                                                style: TextStyle(
                                                                  color: Colors
                                                                      .white,
                                                                ),
                                                              ),
                                                      ),
                                                      PopupMenuItem(
                                                        value: 'reading',
                                                        child:
                                                            _readingList
                                                                .contains(
                                                                  books[index]
                                                                      .title,
                                                                )
                                                            ? Row(
                                                                mainAxisAlignment:
                                                                    MainAxisAlignment
                                                                        .spaceBetween,
                                                                children: [
                                                                  Text(
                                                                    'Reading',
                                                                    style: TextStyle(
                                                                      color: Theme.of(
                                                                        context,
                                                                      ).colorScheme.primaryContainer,
                                                                    ),
                                                                  ),
                                                                  const Icon(
                                                                    Icons.check,
                                                                    color: Colors
                                                                        .deepPurple,
                                                                  ),
                                                                ],
                                                              )
                                                            : const Text(
                                                                'Reading',
                                                                style: TextStyle(
                                                                  color: Colors
                                                                      .white,
                                                                ),
                                                              ),
                                                      ),
                                                      PopupMenuItem(
                                                        value: 'completed',
                                                        child:
                                                            _completedList
                                                                .contains(
                                                                  books[index]
                                                                      .title,
                                                                )
                                                            ? Row(
                                                                mainAxisAlignment:
                                                                    MainAxisAlignment
                                                                        .spaceBetween,
                                                                children: [
                                                                  Text(
                                                                    'Completed',
                                                                    style: TextStyle(
                                                                      color: Theme.of(
                                                                        context,
                                                                      ).colorScheme.primaryContainer,
                                                                    ),
                                                                  ),
                                                                  const Icon(
                                                                    Icons.check,
                                                                    color: Colors
                                                                        .deepPurple,
                                                                  ),
                                                                ],
                                                              )
                                                            : const Text(
                                                                'Completed',
                                                                style: TextStyle(
                                                                  color: Colors
                                                                      .white,
                                                                ),
                                                              ),
                                                      ),
                                                      PopupMenuItem(
                                                        value: 'dropped',
                                                        child:
                                                            _droppedList
                                                                .contains(
                                                                  books[index]
                                                                      .title,
                                                                )
                                                            ? Row(
                                                                mainAxisAlignment:
                                                                    MainAxisAlignment
                                                                        .spaceBetween,
                                                                children: [
                                                                  Text(
                                                                    'Dropped',
                                                                    style: TextStyle(
                                                                      color: Theme.of(
                                                                        context,
                                                                      ).colorScheme.primaryContainer,
                                                                    ),
                                                                  ),
                                                                  const Icon(
                                                                    Icons.check,
                                                                    color: Colors
                                                                        .deepPurple,
                                                                  ),
                                                                ],
                                                              )
                                                            : const Text(
                                                                'Dropped',
                                                                style: TextStyle(
                                                                  color: Colors
                                                                      .white,
                                                                ),
                                                              ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ),
                                            Text(
                                              books[index].title,
                                              textAlign: TextAlign.center,
                                              style: const TextStyle(
                                                fontSize: 23,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                            Text(
                                              books[index].author,
                                              textAlign: TextAlign.center,
                                              style: const TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w300,
                                              ),
                                            ),
                                            Expanded(
                                              flex: 1,
                                              child: Padding(
                                                padding:
                                                    const EdgeInsetsGeometry.only(
                                                      top: 8.0,
                                                    ),
                                                child: SingleChildScrollView(
                                                  scrollDirection:
                                                      Axis.vertical,
                                                  child: FutureBuilder<String>(
                                                    future: loadDescription(
                                                      books[index].title,
                                                      _descriptionCache,
                                                    ),
                                                    builder: (context, snapshot) {
                                                      if (snapshot
                                                              .connectionState ==
                                                          ConnectionState
                                                              .waiting) {
                                                        return const Center(
                                                          child: SizedBox(
                                                            width: 24,
                                                            height: 24,
                                                            child:
                                                                CircularProgressIndicator(
                                                                  strokeWidth:
                                                                      2,
                                                                ),
                                                          ),
                                                        );
                                                      }

                                                      final descriptionText =
                                                          snapshot.data ??
                                                          'No description';

                                                      return Text(
                                                        descriptionText,
                                                        textAlign:
                                                            TextAlign.center,
                                                        style: const TextStyle(
                                                          fontSize: 14,
                                                        ),
                                                      );
                                                    },
                                                  ),
                                                ),
                                              ),
                                            ),
                                            Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 16.0,
                                                  ),
                                              child: Row(
                                                children: [
                                                  Expanded(
                                                    child: Align(
                                                      alignment:
                                                          Alignment.centerLeft,
                                                      child: IconButton(
                                                        onPressed: () async {
                                                          final title =
                                                              books[index]
                                                                  .title;
                                                          final wasFav =
                                                              _favouritesList
                                                                  .contains(
                                                                    title,
                                                                  );
                                                          setState(() {
                                                            if (wasFav) {
                                                              _favouritesList
                                                                  .remove(
                                                                    title,
                                                                  );
                                                            } else {
                                                              _favouritesList
                                                                  .add(title);
                                                            }
                                                          });
                                                          setSheetState(() {});

                                                          await toggleBottom(
                                                            title,
                                                            !wasFav,
                                                            'favourites',
                                                          );
                                                        },
                                                        icon:
                                                            _favouritesList
                                                                .contains(
                                                                  books[index]
                                                                      .title,
                                                                )
                                                            ? const Icon(
                                                                Icons.star,
                                                              )
                                                            : const Icon(
                                                                Icons
                                                                    .star_outline,
                                                              ),
                                                        style: const ButtonStyle(
                                                          elevation:
                                                              WidgetStatePropertyAll<
                                                                double
                                                              >(0),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  ElevatedButton(
                                                    onPressed: () {
                                                      Navigator.push(
                                                        context,
                                                        MaterialPageRoute<void>(
                                                          builder: (context) =>
                                                              Reader(
                                                                path:
                                                                    books[index]
                                                                        .path,
                                                                cover:
                                                                    books[index]
                                                                        .cover,
                                                              ),
                                                        ),
                                                      );
                                                    },
                                                    style: const ButtonStyle(
                                                      elevation:
                                                          WidgetStatePropertyAll<
                                                            double
                                                          >(1),
                                                    ),
                                                    child: const Text(
                                                      'Read',
                                                      style: TextStyle(
                                                        fontSize: 16,
                                                      ),
                                                    ),
                                                  ),
                                                  Expanded(
                                                    child: Align(
                                                      alignment:
                                                          Alignment.centerRight,
                                                      child: Text(
                                                        books[index].chapters
                                                            .toString(),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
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
                                          borderRadius: BorderRadius.circular(
                                            8.0,
                                          ),
                                          child: Image.memory(
                                            books[index].cover!,
                                            fit: BoxFit.cover,
                                            cacheWidth: 300,
                                          ),
                                        ),
                                      )
                                    : const Icon(Icons.book, size: 48),
                                SizedBox(
                                  height: 50,
                                  child: Text(
                                    books[index].title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                Positioned(
                  bottom: 5.0,
                  left: 16.0,
                  right: 16.0,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(25.0),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 13, sigmaY: 7),
                      child: Container(
                        constraints: const BoxConstraints(
                          minHeight: 45,
                          maxHeight: 45,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8.0,
                          vertical: 4.0,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surface
                              .withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(25.0),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.2),
                            width: 1.0,
                          ),
                        ),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              TextButton(
                                onPressed: () {
                                  setState(() {
                                    if (_isOnLowerTab == 'favourites') {
                                      _isOnLowerTab = '';
                                    } else {
                                      _isOnLowerTab = 'favourites';
                                    }
                                  });
                                },
                                style: TextButton.styleFrom(
                                  backgroundColor: _isOnLowerTab == 'favourites'
                                      ? Theme.of(context)
                                            .colorScheme
                                            .primaryContainer
                                      : Colors.transparent,
                                ),
                                child: const Text('Favourites'),
                              ),
                              TextButton(
                                onPressed: () {
                                  setState(() {
                                    if (_isOnLowerTab == 'plans') {
                                      _isOnLowerTab = '';
                                    } else {
                                      _isOnLowerTab = 'plans';
                                    }
                                  });
                                },
                                style: TextButton.styleFrom(
                                  backgroundColor: _isOnLowerTab == 'plans'
                                      ? Theme.of(context)
                                            .colorScheme
                                            .primaryContainer
                                      : Colors.transparent,
                                ),
                                child: const Text('Plan to Read'),
                              ),
                              TextButton(
                                onPressed: () {
                                  setState(() {
                                    if (_isOnLowerTab == 'reading') {
                                      _isOnLowerTab = '';
                                    } else {
                                      _isOnLowerTab = 'reading';
                                    }
                                  });
                                },
                                style: TextButton.styleFrom(
                                  backgroundColor: _isOnLowerTab == 'reading'
                                      ? Theme.of(context)
                                            .colorScheme
                                            .primaryContainer
                                      : Colors.transparent,
                                ),
                                child: const Text('Reading'),
                              ),
                              TextButton(
                                onPressed: () {
                                  setState(() {
                                    if (_isOnLowerTab == 'completed') {
                                      _isOnLowerTab = '';
                                    } else {
                                      _isOnLowerTab = 'completed';
                                    }
                                  });
                                },
                                style: TextButton.styleFrom(
                                  backgroundColor: _isOnLowerTab == 'completed'
                                      ? Theme.of(context)
                                            .colorScheme
                                            .primaryContainer
                                      : Colors.transparent,
                                ),
                                child: const Text('Completed'),
                              ),
                              TextButton(
                                onPressed: () {
                                  setState(() {
                                    if (_isOnLowerTab == 'dropped') {
                                      _isOnLowerTab = '';
                                    } else {
                                      _isOnLowerTab = 'dropped';
                                    }
                                  });
                                },
                                style: TextButton.styleFrom(
                                  backgroundColor: _isOnLowerTab == 'dropped'
                                      ? Theme.of(context)
                                            .colorScheme
                                            .primaryContainer
                                      : Colors.transparent,
                                ),
                                child: const Text('Dropped'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            // Notes Area
            Stack(
              children: [
                FutureBuilder(
                  future: loadNotes(),
                  builder: (context, snapshot) {
                    if (snapshot.hasError ||
                        !snapshot.hasData ||
                        snapshot.data!.isEmpty) {
                      return const Center(child: Text('No notes yet'));
                    }
                    final notes = snapshot.data;
                    return ListView.builder(
                      itemCount: notes!.length,
                      itemBuilder: (BuildContext context, int index) {
                        return Padding(
                          padding: const EdgeInsets.only(left: 8, right: 8),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(25.0),
                            onTap: () async {
                              await Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                  builder: (context) =>
                                      Notes(existing: notes[index]),
                                ),
                              );
                              setState(() {});
                            },
                            child: SizedBox(
                              height: 60,
                              child: Padding(
                                padding: const EdgeInsets.only(
                                  left: 10,
                                  right: 10,
                                ),
                                child: Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          path
                                              .basenameWithoutExtension(
                                                notes[index],
                                              )
                                              .replaceFirst('specnotes', ''),
                                          style: const TextStyle(fontSize: 22),
                                        ),
                                        const Text(
                                          'Last Edited: ',
                                          style: TextStyle(fontSize: 12),
                                        ),
                                      ],
                                    ),
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      onPressed: () async {
                                        final file = File(notes[index]);
                                        if (await file.exists()) {
                                          await file.delete();
                                          setState(() {});
                                        }
                                      },
                                      icon: const Icon(Icons.delete_forever),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
                Positioned(
                  bottom: 5.0,
                  left: 10.0,
                  right: 290.0,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(25.0),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 13, sigmaY: 7),
                      child: Container(
                        constraints: const BoxConstraints(
                          minHeight: 55,
                          maxHeight: 55,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surface
                              .withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(25.0),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.2),
                            width: 1.0,
                          ),
                        ),
                        child: IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: () async {
                            await Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (context) => const Notes(existing: ''),
                              ),
                            );
                            setState(() {});
                          },
                          icon: const Icon(Icons.add),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            // Web Scrapping sites
            GridView.builder(
              itemCount: _sites.length,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 3,
              ),
              padding: const EdgeInsets.only(
                top: 95.0,
                left: 8.0,
                right: 8.0,
                bottom: 65.0,
              ),
              itemBuilder: (BuildContext context, int index) {
                return Card(
                  child: InkWell(
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (context) => discover(index: index),
                        ),
                      );
                    },
                    child: Column(
                      children: [
                        const Icon(Icons.language, size: 48),
                        Text(_sites[index]),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          height: 65,
          selectedIndex: _selectedIndex,
          onDestinationSelected: onTabTapped,
          indicatorShape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          destinations: [
            NavigationDestination(
              icon: _currentButtonSelected == 0
                  ? const Icon(Icons.book)
                  : const Icon(Icons.book_outlined),
              label: 'Library',
            ),
            NavigationDestination(
              icon: _currentButtonSelected == 1
                  ? const Icon(Icons.note_alt)
                  : const Icon(Icons.note_alt_outlined),
              label: 'Notes',
            ),
            NavigationDestination(
              icon: _currentButtonSelected == 2
                  ? const Icon(Icons.explore)
                  : const Icon(Icons.explore_outlined),
              label: 'Discover',
            ),
          ],
        ),
      ),
    );
  }
}
