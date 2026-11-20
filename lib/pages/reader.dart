import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:epubx/epubx.dart' hide Image;
import 'package:flutter_widget_from_html/flutter_widget_from_html.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:analog_clock/analog_clock.dart';

class Reader extends StatefulWidget {
  const Reader({super.key, required this.path, required this.cover});

  final String path;
  final Uint8List? cover;

  @override
  State<Reader> createState() => _Reader();
}

class _Reader extends State<Reader> {
  EpubBook? _book;
  PageController _pageController = PageController();
  SharedPreferences? _prefs;
  int _selectedIndex = 0;
  bool _on = false;
  Timer? _saveDebounce;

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
  }

  Future<void> _initPrefs() async {
    _prefs = await SharedPreferences.getInstance();
    _selectedIndex = _prefs!.getInt('page_${widget.path}') ?? 0;
    _pageController.dispose();
    _pageController = PageController(initialPage: _selectedIndex);
  }

  void onPageChanged(int index) {
    setState(() => _selectedIndex = index);
    _prefs?.setInt('page_${widget.path}', index);
  }

  @override
  void initState() {
    super.initState();
    _loadBook();
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 600),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (Widget child, Animation<double> animation) {
        return FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            scale: Tween<double>(begin: 1.08, end: 1.0).animate(animation),
            child: child,
          ),
        );
      },
      child: _book == null
          ? Scaffold(
              key: const ValueKey('loading_cover'),
              body: Center(
                child: widget.cover != null
                    ? Image.memory(
                        widget.cover!,
                        fit: BoxFit.contain,
                        cacheWidth: 500,
                      )
                    : const CircularProgressIndicator(),
              ),
            )
          : DefaultTabController(
              key: const ValueKey('reader_content'),
              initialIndex: 0,
              length: _book!.Chapters?.length ?? 0,
              child: Scaffold(
                body: Stack(
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onDoubleTap: () {
                        setState(() {
                          _on = !_on;
                        });
                      },
                      child: PageView.builder(
                        onPageChanged: onPageChanged,
                        controller: _pageController,
                        allowImplicitScrolling: true,
                        itemCount: _book!.Chapters?.length,
                        itemBuilder: (BuildContext context, int index) {
                          final chapter = _book?.Chapters![index];
                          final savedScroll =
                              _prefs?.getDouble(
                                'scroll_${widget.path}_$index',
                              ) ??
                              0.0;

                          return PrimaryScrollController(
                            controller: ScrollController(
                              initialScrollOffset: savedScroll,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20.0,
                              ),
                              child: NotificationListener<ScrollNotification>(
                                onNotification: (scrollNotification) {
                                  if (scrollNotification
                                          is ScrollUpdateNotification &&
                                      scrollNotification.dragDetails != null) {
                                    final offset =
                                        scrollNotification.metrics.pixels;

                                    _saveDebounce?.cancel();
                                    _saveDebounce = Timer(
                                      const Duration(milliseconds: 300),
                                      () {
                                        _prefs?.setDouble(
                                          'scroll_${widget.path}_$index',
                                          offset,
                                        );
                                      },
                                    );
                                  }
                                  return false;
                                },
                                child: HtmlWidget(
                                  chapter?.HtmlContent ?? '',
                                  buildAsync: true,
                                  renderMode: RenderMode.listView,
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
                                          child: Center(
                                            child: CircularProgressIndicator(),
                                          ),
                                        ),
                                        errorWidget: (_, _, _) =>
                                            const Icon(Icons.broken_image),
                                      );
                                    }
                                    return null;
                                  },
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: AnimatedSlide(
                        offset: _on ? const Offset(0, 0) : const Offset(0, -2),
                        duration: const Duration(milliseconds: 250),
                        curve: Curves.easeInOut,
                        child: AppBar(
                          backgroundColor: Theme.of(context)
                              .colorScheme
                              .surface,
                          title: Text(_book?.Title ?? ''),
                          elevation: 0,
                          scrolledUnderElevation: 0,
                        ),
                      ),
                    ),
                  ],
                ),
                bottomNavigationBar: BottomAppBar(
                  elevation: 0,
                  height: 40,
                  color: Theme.of(context).colorScheme.surface,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      AnalogClock(
                        decoration: BoxDecoration(
                          border: Border.all(
                            width: 1.0,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                          color: Colors.transparent,
                          shape: BoxShape.circle,
                        ),
                        width: 20.0,
                        isLive: true,
                        hourHandColor: Theme.of(context).colorScheme.onSurface,
                        minuteHandColor: Theme.of(context)
                            .colorScheme
                            .onSurface,
                        digitalClockColor: Theme.of(context)
                            .colorScheme
                            .onSurface,
                        showSecondHand: true,
                        showNumbers: false,
                        showDigitalClock: false,
                        numberColor: Theme.of(context).colorScheme.onSurface,
                      ),
                      Text('${_selectedIndex + 1}'),
                      Text(
                        '${((_selectedIndex + 1) / _book!.Chapters!.length * 100).round()}%',
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}
