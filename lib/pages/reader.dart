import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:epubx/epubx.dart' hide Image;
import 'package:archive/archive.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:flutter_widget_from_html/flutter_widget_from_html.dart';

// ignore: depend_on_referenced_packages
import 'package:cached_network_image/cached_network_image.dart';
import 'package:path/path.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';

enum TtsState { playing, paused, stopped }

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
  Timer? _timer;
  DateTime _currentTime = DateTime.now();
  int _selectedIndex = 0;
  bool _on = false;
  Timer? _saveDebounce;
  final FlutterTts _flutterTts = FlutterTts();
  TtsState _ttsState = TtsState.stopped;
  double _fontScale = 1;
  bool _isScrolling = false;

  Future<void> _loadBook() async {
    await _initPrefs();

    final bytes = await File(widget.path).readAsBytes();
    EpubBook book;

    try {
      book = await EpubReader.readBook(bytes);
    } catch (_) {
      try {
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
      } catch (_) {
        final archive = ZipDecoder().decodeBytes(bytes);
        final List<EpubChapter> chapters = [];

        for (final file in archive.files) {
          if (file.isFile &&
              (file.name.toLowerCase().endsWith('.html') ||
                  file.name.toLowerCase().endsWith('.xhtml'))) {
            final html = utf8.decode(file.content, allowMalformed: true);
            chapters.add(
              EpubChapter()
                ..Title = file.name
                    .split('/')
                    .last
                    .replaceAll(RegExp(r'\.[^.]+$'), '')
                ..HtmlContent = html,
            );
          }
        }

        book = EpubBook()
          ..Title = widget.path.split('/').last
          ..Chapters = chapters;
      }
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

  Future<void> _initTts() async {
    await _flutterTts.setLanguage('en-US');
    await _flutterTts.setSpeechRate(0.5);
    await _flutterTts.setVolume(1.0);
    await _flutterTts.setPitch(2.0);

    _flutterTts.setStartHandler(() {
      setState(() => _ttsState = TtsState.playing);
    });

    _flutterTts.setPauseHandler(() {
      setState(() => _ttsState = TtsState.paused);
    });

    _flutterTts.setCompletionHandler(() {
      setState(() => _ttsState = TtsState.stopped);
    });

    _flutterTts.setContinueHandler(() {
      setState(() => _ttsState = TtsState.playing);
    });

    _flutterTts.setErrorHandler((msg) {
      debugPrint('TTS error: $msg');
      setState(() => _ttsState = TtsState.stopped);
    });
  }

  void _initTimer() {
    if (_timer != null && _timer!.isActive) return;

    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      setState(() {
        _currentTime = DateTime.now();
      });
    });
  }

  void onPageChanged(int index) {
    setState(() => _selectedIndex = index);
    _prefs?.setInt('page_${widget.path}', index);
  }

  @override
  void initState() {
    super.initState();
    _loadBook();
    _initTts();
    _initTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _saveDebounce?.cancel();
    _pageController.dispose();
    _flutterTts.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return InteractiveViewer(
      child: AnimatedSwitcher(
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
                extendBodyBehindAppBar: true,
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
                  extendBodyBehindAppBar: true,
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
                                        scrollNotification.dragDetails !=
                                            null) {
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
                                  child: MediaQuery(
                                    data: MediaQuery.of(context).copyWith(
                                      textScaler: TextScaler.linear(_fontScale),
                                    ),
                                    child: _isScrolling
                                        ? const Padding(
                                            padding: EdgeInsets.all(24),
                                            child: Center(
                                              child:
                                                  CircularProgressIndicator(),
                                            ),
                                          )
                                        : HtmlWidget(
                                            chapter?.HtmlContent ?? '',
                                            buildAsync: true,
                                            enableCaching: true,
                                            renderMode: RenderMode.listView,
                                            customWidgetBuilder: (element) {
                                              final src =
                                                  element.attributes['src'];
                                              if (src != null &&
                                                  src.startsWith('http')) {
                                                return CachedNetworkImage(
                                                  imageUrl: src,
                                                  fit: BoxFit.contain,
                                                  placeholder: (_, _) =>
                                                      const Padding(
                                                        padding: EdgeInsets.all(
                                                          24,
                                                        ),
                                                        child: Center(
                                                          child:
                                                              CircularProgressIndicator(),
                                                        ),
                                                      ),
                                                  errorWidget: (_, _, _) =>
                                                      const Icon(
                                                        Icons.broken_image,
                                                      ),
                                                );
                                              }
                                              return null;
                                            },
                                          ),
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
                          offset: _on
                              ? const Offset(0, -0.05)
                              : const Offset(0, -2),
                          duration: const Duration(milliseconds: 250),
                          curve: Curves.easeInOut,
                          child: PreferredSize(
                            preferredSize: const Size(double.infinity, 56.0),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(20.0),
                              child: BackdropFilter(
                                filter: ImageFilter.blur(sigmaX: 13, sigmaY: 7),
                                child: AppBar(
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(20.0),
                                  ),
                                  leading: IconButton(
                                    icon: const Icon(Icons.arrow_back),
                                    onPressed: () =>
                                        Navigator.of(context).pop(),
                                  ),
                                  title: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Expanded(
                                        child: Text(
                                          _book?.Title ?? '',
                                          overflow: TextOverflow.ellipsis,
                                          maxLines: 1,
                                        ),
                                      ),
                                      IconButton(
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () async {
                                          final text = _book
                                              ?.Chapters![_selectedIndex]
                                              .HtmlContent
                                              ?.replaceAll(
                                                RegExp(r'<[^>]*>|&[^;]+;'),
                                                ' ',
                                              )
                                              .replaceAll(RegExp(r'\s+'), ' ')
                                              .trim();

                                          if (_ttsState == TtsState.playing) {
                                            await _flutterTts.pause();
                                          } else {
                                            final speakableText =
                                                text!.length > 4000
                                                ? text.substring(0, 4000)
                                                : text;
                                            await _flutterTts.speak(
                                              speakableText,
                                            );
                                          }
                                        },
                                        icon: Icon(
                                          _ttsState == TtsState.playing
                                              ? Icons.pause_circle_filled
                                              : Icons.volume_up_outlined,
                                        ),
                                      ),
                                      PopupMenuButton<String>(
                                        padding: EdgeInsets.zero,
                                        position: PopupMenuPosition.over,
                                        shape: const RoundedSuperellipseBorder(
                                          borderRadius: BorderRadius.all(
                                            Radius.circular(10.0),
                                          ),
                                        ),
                                        icon: const Icon(Icons.more_vert),
                                        itemBuilder: (context) => [
                                          PopupMenuItem(
                                            onTap: () {
                                              showDialog(
                                                context: context,
                                                builder:
                                                    (BuildContext context) {
                                                      return Dialog(
                                                        child: Column(
                                                          mainAxisSize:
                                                              MainAxisSize.min,
                                                          children: [
                                                            TextButton(
                                                              onPressed: () {},
                                                              child: const Text(
                                                                'Default',
                                                              ),
                                                            ),
                                                            TextButton(
                                                              onPressed: () {},
                                                              child: const Text(
                                                                'Nord',
                                                              ),
                                                            ),
                                                            TextButton(
                                                              onPressed: () {},
                                                              child: const Text(
                                                                'Dracula',
                                                              ),
                                                            ),
                                                            TextButton(
                                                              onPressed: () {},
                                                              child: const Text(
                                                                'Nord',
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      );
                                                    },
                                              );
                                            },
                                            child: const Text('Themes'),
                                          ),
                                          PopupMenuItem(
                                            onTap: () {},
                                            child: const Text('Visual Options'),
                                          ),
                                          PopupMenuItem(
                                            onTap: () {},
                                            child: const Text(
                                              'Control Options',
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        bottom: 10.0,
                        left: 15.0,
                        right: 15.0,
                        child: AnimatedSlide(
                          offset: _on ? const Offset(0, 0) : const Offset(0, 2),
                          duration: const Duration(milliseconds: 250),
                          curve: Curves.easeInOut,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(25.0),
                            child: BackdropFilter(
                              filter: ImageFilter.blur(sigmaX: 13, sigmaY: 7),
                              child: Container(
                                decoration: BoxDecoration(
                                  color: Theme.of(context).colorScheme.surface
                                      .withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(25.0),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.2),
                                    width: 1.0,
                                  ),
                                ),
                                child: Column(
                                  children: [
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        IconButton(
                                          visualDensity: VisualDensity.compact,
                                          onPressed: () {
                                            if (_selectedIndex > 0) {
                                              _pageController.animateToPage(
                                                _selectedIndex - 1,
                                                duration: const Duration(
                                                  milliseconds: 250,
                                                ),
                                                curve: Curves.easeInOut,
                                              );
                                            }
                                          },
                                          icon: const Icon(Icons.remove),
                                        ),
                                        Expanded(
                                          child: Slider(
                                            min: 0.0,
                                            max: _book!.Chapters!.length
                                                .toDouble(),
                                            value: (_selectedIndex.toDouble()),
                                            divisions:
                                                _book!.Chapters!.length > 1
                                                ? _book!.Chapters!.length - 1
                                                : 1,
                                            onChangeStart: (value) {
                                              setState(() {
                                                _isScrolling = true;
                                              });
                                            },
                                            onChangeEnd: (value) {
                                              setState(() {
                                                _isScrolling = false;
                                              });
                                            },
                                            onChanged: (double value) {
                                              final newIndex = value.round();
                                              setState(() {
                                                _selectedIndex = newIndex;
                                              });
                                              _pageController.animateToPage(
                                                newIndex,
                                                duration: const Duration(
                                                  milliseconds: 250,
                                                ),
                                                curve: Curves.easeInOut,
                                              );
                                            },
                                          ),
                                        ),
                                        IconButton(
                                          visualDensity: VisualDensity.compact,
                                          onPressed: () {
                                            if (_selectedIndex + 1 <
                                                _book!.Chapters!.length) {
                                              _pageController.animateToPage(
                                                _selectedIndex + 1,
                                                duration: const Duration(
                                                  milliseconds: 250,
                                                ),
                                                curve: Curves.easeInOut,
                                              );
                                            }
                                          },
                                          icon: const Icon(Icons.add),
                                        ),
                                      ],
                                    ),
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceEvenly,
                                      children: [
                                        Row(
                                          children: [
                                            Builder(
                                              builder: (innerContext) {
                                                return IconButton(
                                                  visualDensity:
                                                      VisualDensity.compact,
                                                  onPressed: () {
                                                    final scaffold =
                                                        Scaffold.of(
                                                          innerContext,
                                                        );
                                                    if (scaffold.isDrawerOpen) {
                                                      Navigator.of(innerContext)
                                                          .pop();
                                                    } else {
                                                      scaffold.openDrawer();
                                                    }
                                                  },
                                                  icon: const Icon(
                                                    Icons.list_alt,
                                                  ),
                                                );
                                              },
                                            ),
                                            IconButton(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              onPressed: () {},
                                              icon: const Icon(
                                                Icons
                                                    .screen_lock_rotation_outlined,
                                              ),
                                            ),
                                          ],
                                        ),
                                        Row(
                                          children: [
                                            IconButton(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              onPressed: () async {
                                                setState(() {
                                                  if (_fontScale < 2) {
                                                    _fontScale += .05;
                                                  }
                                                });
                                              },
                                              icon: const Icon(
                                                Icons.arrow_upward_outlined,
                                              ),
                                              padding: EdgeInsets.zero,
                                            ),
                                            Text(
                                              '${_fontScale.toStringAsFixed(2)}x',
                                              style: const TextStyle(
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                            IconButton(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              onPressed: () async {
                                                setState(() {
                                                  if (_fontScale > .5) {
                                                    _fontScale -= .05;
                                                  }
                                                });
                                              },
                                              icon: const Icon(
                                                Icons.arrow_downward_outlined,
                                              ),
                                              padding: EdgeInsets.zero,
                                            ),
                                          ],
                                        ),
                                      ],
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
                  drawer: Drawer(
                    width: 280,
                    child: ListView(
                      children: [
                        DrawerHeader(
                          child: Column(
                            children: [
                              Text(_book!.Title!),
                              const Text('Table of Contents'),
                            ],
                          ),
                        ),
                        for (int i = 0; i < _book!.Chapters!.length; i++)
                          ListTile(
                            selected: _selectedIndex == i,
                            title: Text(
                              _book!.Chapters![i].Title ?? 'Chapter ${i + 1}',
                            ),
                            onTap: () {
                              setState(() {
                                _selectedIndex = i;
                              });
                              _pageController.jumpToPage(i);
                              Navigator.of(context).pop();
                            },
                          ),
                      ],
                    ),
                  ),
                  bottomNavigationBar: BottomAppBar(
                    elevation: 0,
                    height: 40,
                    color: Theme.of(context).colorScheme.surface,
                    child: Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              DateFormat('HH:mm').format(_currentTime),
                            ),
                          ),
                        ),
                        Expanded(
                          child: Align(
                            alignment: Alignment.center,
                            child: Text(
                              '${_selectedIndex + 1}/${_book!.Chapters!.length}',
                            ),
                          ),
                        ),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Text(
                              '${((_selectedIndex + 1) / _book!.Chapters!.length * 100).toStringAsFixed(2)}%',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}
