import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:epubx/epubx.dart' hide Image;
import 'package:flutter_widget_from_html/flutter_widget_from_html.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Reader extends StatefulWidget {
  const Reader({super.key, required this.path});

  final String path;

  @override
  State<Reader> createState() => _Reader();
}

class _Reader extends State<Reader> {
  EpubBook? _book;
  PageController _pageController = PageController();
  final ScrollController _scrollController = ScrollController();
  SharedPreferences? _prefs;
  int _selectedIndex = 0;
  double _scrollOffset = 0.0;
  Timer? _saveDebounce;
  bool _restoring = true;

  Future<void> _loadBook() async {
    await _initPrefs();

    final bytes = await File(widget.path).readAsBytes();
    EpubBook book;

    try {
      book = await EpubReader.readBook(bytes);
    } catch (_) {
      final bookRef = await EpubReader.openBook(bytes);
      final chapterRefs = await bookRef.getChapters();

      final List<EpubChapter> chapters = [];
      for (final ref in chapterRefs) {
        final htmlContent = await ref.readHtmlContent();
        chapters.add(
          EpubChapter()
            ..Title = ref.Title
            ..HtmlContent = htmlContent,
        );
      }

      final content = EpubContent();
      if (bookRef.Content?.Images != null) {
        for (final entry in bookRef.Content!.Images!.entries) {
          final imageBytes = await entry.value.readContentAsBytes();
          content.Images![entry.key] = EpubByteContentFile()
            ..Content = imageBytes
            ..FileName = entry.key;
        }
      }

      book = EpubBook()
        ..Title = bookRef.Title
        ..Author = bookRef.Author
        ..Chapters = chapters
        ..Content = content;
    }

    if (mounted) {
      setState(() {
        _book = book;
      });
    }

    _restoreScroll(_scrollOffset);
  }

  Future<void> _initPrefs() async {
    _prefs = await SharedPreferences.getInstance();
    _selectedIndex = _prefs!.getInt('page_${widget.path}') ?? 0;
    _scrollOffset =
        _prefs!.getDouble('scroll_${widget.path}_$_selectedIndex') ?? 0.0;
    // create the PageController at the saved page so the right page builds first
    _pageController.dispose();
    _pageController = PageController(initialPage: _selectedIndex);
  }

  void _restoreScroll(double offset, [int attempts = 0]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_scrollController.hasClients) {
        final max = _scrollController.position.maxScrollExtent;
        if (offset <= max || attempts >= 20) {
          _scrollController.jumpTo(offset.clamp(0.0, max));
          _restoring = false;
          return;
        }
      } else if (attempts >= 20) {
        _restoring = false;
        return;
      }
      _restoreScroll(offset, attempts + 1); // content not tall enough yet
    });
  }

  void onPageChanged(int index) {
    setState(() => _selectedIndex = index);
    _prefs?.setInt('page_${widget.path}', index);
  }

  @override
  initState() {
    super.initState();
    _loadBook();

    _scrollController.addListener(() {
      if (_restoring || !_scrollController.hasClients) return;
      final index = _selectedIndex;
      final offset = _scrollController.offset;
      _saveDebounce?.cancel();
      _saveDebounce = Timer(const Duration(milliseconds: 300), () {
        _prefs?.setDouble('scroll_${widget.path}_$index', offset);
      });
    });
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    _pageController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_book == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    return DefaultTabController(
      initialIndex: 0,
      length: _book!.Chapters?.length ?? 0,
      child: Scaffold(
        body: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTapDown: (details) {},
          child: PageView.builder(
            onPageChanged: onPageChanged,
            controller: _pageController,
            allowImplicitScrolling: true,
            itemCount: _book!.Chapters?.length,
            itemBuilder: (BuildContext context, int index) {
              final chapter = _book?.Chapters![index];

              return SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20.0,
                  vertical: 30,
                ),
                controller: index == _selectedIndex ? _scrollController : null,
                child: HtmlWidget(
                  chapter?.HtmlContent ?? '',
                  buildAsync: false,
                  renderMode: RenderMode.column,
                  customWidgetBuilder: (element) {
                    if (element.localName == 'title' ||
                        element.localName == 'head') {
                      return const SizedBox.shrink();
                    }

                    final src = element.attributes['src'];
                    if (src != null && src.startsWith('http')) {
                      return CachedNetworkImage(
                        imageUrl: src,
                        fit: BoxFit.contain,
                        placeholder: (_, _) => const Padding(
                          padding: EdgeInsets.all(24),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                        errorWidget: (_, _, _) =>
                            const Icon(Icons.broken_image),
                      );
                    }
                    return null;
                  },
                ),
              );
            },
          ),
        ),
        bottomNavigationBar: BottomAppBar(
          elevation: 0,
          height: 39,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('89%'),
              Text(
                '${_selectedIndex + 1}/${_book!.Chapters!.length.toString()}',
              ),
              Text(
                '${((_selectedIndex + 1) / _book!.Chapters!.length * 100).round().toString()}%',
              ),
            ],
          ),
        ),
      ),
    );
  }
}
