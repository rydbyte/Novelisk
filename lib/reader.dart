import 'dart:io';
import 'dart:typed_data';

import 'package:epubx/epubx.dart' as epub;
import 'package:ereader/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _BookPage {
  final String href; // path inside the epub, e.g. "Text/ch1.xhtml"
  final String html;
  _BookPage(this.href, this.html);
}

class _TocEntry {
  final String title;
  final int pageIndex;
  final int depth;
  _TocEntry(this.title, this.pageIndex, this.depth);
}

class ReaderPage extends StatefulWidget {
  const ReaderPage({super.key, required this.file});
  final File file;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> {
  static const double _fontSize = 16;

  PageController? _pageController;
  final List<_BookPage> _pages = [];
  final List<_TocEntry> _toc = [];
  Map<String, epub.EpubByteContentFile> _images = {};
  final Map<String, Uint8List> _imageCache = {};

  String _bookTitle = 'EPUB Reader';
  bool _loading = true;
  String? _error;

  int _pageIndex = 0;
  double _scrollFraction = 0;
  double _restoreFraction = 0; // only used for the first build of the saved page

  String get _storageKey => 'epub_pos_${widget.file.path.hashCode}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _pageController?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final book = await epub.EpubReader.readBook(
        await widget.file.readAsBytes(),
      );

      _bookTitle = (book.Title?.trim().isNotEmpty ?? false)
          ? book.Title!.trim()
          : 'EPUB Reader';
      _images = book.Content?.Images ?? {};

      // Build pages in spine (reading) order.
      final htmlFiles = book.Content?.Html ?? {};
      final manifest = {
        for (final item
        in book.Schema?.Package?.Manifest?.Items ?? <epub.EpubManifestItem>[])
          item.Id: item.Href,
      };
      for (final ref
      in book.Schema?.Package?.Spine?.Items ?? <epub.EpubSpineItemRef>[]) {
        final href = manifest[ref.IdRef];
        final content = href == null ? null : htmlFiles[href]?.Content;
        if (href != null && content != null) {
          _pages.add(_BookPage(href, content));
        }
      }
      if (_pages.isEmpty) {
        // Fallback if the spine is missing/broken.
        for (final e in htmlFiles.entries) {
          final c = e.value.Content;
          if (c != null) _pages.add(_BookPage(e.key, c));
        }
      }

      // Flatten the table of contents.
      void walk(List<epub.EpubChapter> chapters, int depth) {
        for (final ch in chapters) {
          final idx = _pages.indexWhere((p) => p.href == ch.ContentFileName);
          if (idx != -1) {
            _toc.add(_TocEntry(ch.Title?.trim() ?? 'Untitled', idx, depth));
          }
          walk(ch.SubChapters ?? [], depth + 1);
        }
      }

      walk(book.Chapters ?? [], 0);

      // Restore saved position ("pageIndex:scrollFraction").
      final saved = prefs.getString(_storageKey)?.split(':');
      if (saved != null && saved.length == 2) {
        final i = int.tryParse(saved[0]) ?? 0;
        if (i >= 0 && i < _pages.length) _pageIndex = i;
        _restoreFraction = double.tryParse(saved[1]) ?? 0;
        _scrollFraction = _restoreFraction;
      }

      _pageController = PageController(initialPage: _pageIndex);
    } catch (e) {
      _error = 'Could not open this book: $e';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _savePosition() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_storageKey, '$_pageIndex:$_scrollFraction');
  }

  double get _progress => _pages.isEmpty
      ? 0
      : ((_pageIndex + _scrollFraction) / _pages.length).clamp(0.0, 1.0);

  Uint8List? _imageFor(String chapterHref, String src) {
    final resolved = Uri.decodeFull(Uri.parse(chapterHref).resolve(src).path)
        .replaceFirst(RegExp(r'^/'), '');

    final cached = _imageCache[resolved];
    if (cached != null) return cached;

    var file = _images[resolved];
    if (file == null) {
      // Fallback: match by file name only.
      final name = resolved.split('/').last;
      for (final e in _images.entries) {
        if (e.key.split('/').last == name) {
          file = e.value;
          break;
        }
      }
    }
    final data = file?.Content;
    if (data == null) return null;
    return _imageCache[resolved] = Uint8List.fromList(data);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        body: Center(
          child: CircularProgressIndicator(
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
      );
    }
    if (_error != null || _pageController == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text(_error ?? 'Unknown error')),
      );
    }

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
      builder: (context, isDarkMode, _) {
        final scheme = isDarkMode ? darkScheme : lightScheme;

        return Scaffold(
          backgroundColor: scheme.surface,
          appBar: AppBar(
            title: Text(
              '$_bookTitle (${(_progress * 100).round()}%)',
              style: TextStyle(color: scheme.onSurface, fontSize: 16),
            ),
            backgroundColor: scheme.surface,
            iconTheme: IconThemeData(color: scheme.onSurface),
            elevation: 0,
          ),
          drawer: Drawer(
            child: Container(
              color: scheme.surface,
              child: ListView(
                padding: EdgeInsets.zero,
                children: [
                  DrawerHeader(
                    decoration: BoxDecoration(color: scheme.primaryContainer),
                    child: Center(
                      child: Text(
                        'Table of Contents',
                        style: TextStyle(
                          color: scheme.onPrimaryContainer,
                          fontSize: 20,
                        ),
                      ),
                    ),
                  ),
                  if (_toc.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        'No table of contents.',
                        style: TextStyle(
                          color: scheme.onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                    ),
                  for (final entry in _toc)
                    ListTile(
                      contentPadding: EdgeInsets.only(
                        left: 16.0 + entry.depth * 16,
                        right: 16,
                      ),
                      title: Text(
                        entry.title,
                        style: TextStyle(color: scheme.onSurface),
                      ),
                      onTap: () {
                        Navigator.pop(context);
                        _pageController!.jumpToPage(entry.pageIndex);
                      },
                    ),
                ],
              ),
            ),
          ),
          body: SafeArea(
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) {
                // Only the vertical scroll inside a chapter, not the PageView swipe.
                if (n.metrics.axis != Axis.vertical) return false;
                final max = n.metrics.maxScrollExtent;
                final f = max > 0 ? (n.metrics.pixels / max).clamp(0.0, 1.0) : 0.0;
                if (n is ScrollEndNotification) {
                  _scrollFraction = f;
                  _savePosition();
                  setState(() {});
                } else if (n is ScrollUpdateNotification) {
                  setState(() => _scrollFraction = f);
                }
                return false;
              },
              child: PageView.builder(
                controller: _pageController,
                itemCount: _pages.length,
                onPageChanged: (i) {
                  setState(() {
                    _pageIndex = i;
                    _scrollFraction = 0;
                  });
                  _savePosition();
                },
                itemBuilder: (context, i) {
                  final page = _pages[i];
                  return _ChapterView(
                    initialFraction: i == _pageIndex ? _restoreFraction : 0,
                    child: HtmlWidget(
                      page.html,
                      textStyle: TextStyle(
                        color: scheme.onSurface,
                        fontSize: _fontSize,
                        height: 1.5,
                      ),
                      customWidgetBuilder: (element) {
                        if (element.localName == 'img') {
                          final src = element.attributes['src'];
                          final bytes = src == null ? null : _imageFor(page.href, src);
                          if (bytes == null) return const SizedBox.shrink();
                          return Center(
                            child: Image.memory(
                              bytes,
                              fit: BoxFit.contain,
                              errorBuilder: (_, _, _) => const SizedBox.shrink(),
                            ),
                          );
                        }
                        return null;
                      },
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

/// One scrollable chapter; optionally jumps to a saved scroll position once laid out.
class _ChapterView extends StatefulWidget {
  const _ChapterView({required this.child, required this.initialFraction});
  final Widget child;
  final double initialFraction;

  @override
  State<_ChapterView> createState() => _ChapterViewState();
}

class _ChapterViewState extends State<_ChapterView> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    if (widget.initialFraction > 0) _restore();
  }

  Future<void> _restore() async {
    // HTML layout can take a few frames to settle, so retry briefly.
    for (var i = 0; i < 10; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
      if (!mounted || !_scroll.hasClients) continue;
      final max = _scroll.position.maxScrollExtent;
      if (max > 0) {
        _scroll.jumpTo(max * widget.initialFraction);
        return;
      }
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(controller: _scroll, child: widget.child);
  }
}