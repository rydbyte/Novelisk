import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xml/xml.dart';

// ───────────────────────── Forgiving EPUB parser ─────────────────────────
// Missing files listed in the manifest are skipped instead of throwing.

class _Item {
  final String path, type, props;

  _Item(this.path, this.type, this.props);
}

Iterable<XmlElement> _all(XmlNode n, String name) =>
    n.descendants.whereType<XmlElement>().where((e) => e.name.local == name);

class _Epub {
  final Map<String, ArchiveFile> _f = {};
  String title = '';
  final List<String> spine = [];
  final List<(String, int)> toc = []; // (title, spine index)

  _Epub(Uint8List bytes) {
    for (final f in ZipDecoder()
        .decodeBytes(bytes)
        .files) {
      if (f.isFile) _f[f.name.toLowerCase()] = f;
    }
    _parse();
  }

  bool has(String p) => _f.containsKey(p.toLowerCase());

  Uint8List? bytes(String p) {
    final f = _f[p.toLowerCase()];
    if (f == null) return null;
    return Uint8List.fromList(f.content as List<int>);
  }

  String? text(String p) {
    final b = bytes(p);
    if (b == null) return null;
    return utf8.decode(b, allowMalformed: true).replaceFirst('\uFEFF', '');
  }

  static String resolve(String base, String href) {
    final h = href
        .split('#')
        .first
        .trim();
    if (h.isEmpty) return base;
    try {
      return Uri.decodeFull(Uri
          .parse('/$base')
          .resolve(h)
          .path).substring(1);
    } catch (_) {
      return h;
    }
  }

  void _parse() {
    String? opfPath;
    final c = text('META-INF/container.xml');
    if (c != null) {
      try {
        opfPath = _all(XmlDocument.parse(c), 'rootfile')
            .firstOrNull
            ?.getAttribute('full-path');
      } catch (_) {}
    }
    if (opfPath == null || !has(opfPath)) {
      opfPath = _f.keys
          .where((k) => k.endsWith('.opf'))
          .firstOrNull;
    }
    if (opfPath == null) throw const FormatException('No .opf file found');

    final opf = XmlDocument.parse(text(opfPath)!);

    final items = <String, _Item>{};
    for (final e in _all(opf, 'item')) {
      final id = e.getAttribute('id');
      final href = e.getAttribute('href');
      if (id == null || href == null) continue;
      items[id] =
          _Item(resolve(opfPath, href), e.getAttribute('media-type') ?? '',
              e.getAttribute('properties') ?? '');
    }

    title = _all(opf, 'title')
        .map((e) => e.innerText.trim())
        .firstWhere((t) => t.isNotEmpty, orElse: () => '');

    bool isPage(_Item i) =>
        has(i.path) && (i.type.isEmpty || i.type.contains('html'));

    for (final r in _all(opf, 'itemref')) {
      final it = items[r.getAttribute('idref')];
      if (it != null && isPage(it)) spine.add(it.path);
    }
    if (spine.isEmpty) {
      for (final it in items.values) {
        if (isPage(it)) spine.add(it.path);
      }
    }

    _readToc(items);
  }

  void _readToc(Map<String, _Item> items) {
    void add(String title, String base, String? href) {
      if (href == null) return;
      final p = resolve(base, href).toLowerCase();
      final i = spine.indexWhere((s) => s.toLowerCase() == p);
      final t = title.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (i != -1 && t.isNotEmpty) toc.add((t, i));
    }

    for (final it in items.values) {
      if (!it.props.split(' ').contains('nav')) continue;
      final h = text(it.path);
      if (h == null) continue;
      try {
        for (final a in _all(XmlDocument.parse(h), 'a')) {
          add(a.innerText, it.path, a.getAttribute('href'));
        }
      } catch (_) {}
    }
    if (toc.isEmpty) {
      for (final it in items.values) {
        if (!it.path.toLowerCase().endsWith('.ncx')) continue;
        final x = text(it.path);
        if (x == null) continue;
        try {
          for (final np in _all(XmlDocument.parse(x), 'navPoint')) {
            add(_all(np, 'text').firstOrNull?.innerText ?? '', it.path,
                _all(np, 'content').firstOrNull?.getAttribute('src'));
          }
        } catch (_) {}
      }
    }
    if (toc.isEmpty) {
      for (var i = 0; i < spine.length; i++) {
        toc.add(('Section ${i + 1}', i));
      }
    }
  }
}

// ───────────────────────────── Themes ─────────────────────────────

class _Theme {
  final Color bg, fg;

  const _Theme(this.bg, this.fg);

  Color get bar => Color.lerp(bg, fg, 0.10)!;
}

const _themes = [
  _Theme(Color(0xFFFFFFFF), Color(0xFF1B1B1B)), // Day
  _Theme(Color(0xFFF1E4C3), Color(0xFF3B2F1E)), // Sepia
  _Theme(Color(0xFF000000), Color(0xFF8C8C8C)), // Night
  _Theme(Color(0xFF1E2A33), Color(0xFFB9C4CC)), // Blue-gray
];

// ───────────────────────────── Reader ─────────────────────────────

class ReaderPage extends StatefulWidget {
  const ReaderPage({super.key, required this.file});
  final File file;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  _Epub? _epub;
  String? _error;
  bool _loading = true;
  bool _bars = false;

  int _ch = 0; // current chapter (spine index)
  double _frac = 0; // scroll fraction inside the chapter
  final ValueNotifier<double> _fracNotifier = ValueNotifier(0.0);
  double? _drag; // slider value while dragging
  ScrollController _sc = ScrollController();
  String _html = '';
  final Map<String, Uint8List> _imageCache = {};

  // Sliding window chapter cache
  final Map<int, String> _chapterCache = {};
  static const int _preloadPrevious = 3;
  static const int _preloadNext = 5;

  int _themeIdx = 2;
  double _font = 18;

  String get _posKey => 'epub_pos_${widget.file.path.hashCode}';

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _load();
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _sc.dispose();
    _fracNotifier.dispose();
    super.dispose();
  }

  /// Gets chapter text using sliding window cache
  String _getChapterText(int index) {
    final e = _epub;
    if (e == null || index < 0 || index >= e.spine.length) return '';
    if (_chapterCache.containsKey(index)) return _chapterCache[index]!;
    final text = e.text(e.spine[index]) ?? '';
    _chapterCache[index] = text;
    return text;
  }

  /// Evicts chapters outside window and preloads previous 3 & next 5 chapters
  void _updateChapterWindow(int current) {
    final e = _epub;
    if (e == null) return;

    // Evict faraway chapters to save RAM
    _chapterCache.removeWhere((i, _) => i < current - 5 || i > current + 8);

    // Preload previous 3 and next 5 chapters in background
    Future.microtask(() {
      final start = (current - _preloadPrevious).clamp(0, e.spine.length - 1);
      final end = (current + _preloadNext).clamp(0, e.spine.length - 1);

      for (var i = start; i <= end; i++) {
        if (!_chapterCache.containsKey(i)) {
          final t = e.text(e.spine[i]);
          if (t != null) _chapterCache[i] = t;
        }
      }
    });
  }

  Future<void> _load() async {
    var frac = 0.0;
    try {
      final prefs = await SharedPreferences.getInstance();
      _themeIdx = (prefs.getInt('reader_theme') ?? _themeIdx).clamp(
          0, _themes.length - 1);
      _font = prefs.getDouble('reader_font') ?? _font;

      final epub = _Epub(await widget.file.readAsBytes());
      if (epub.spine.isEmpty) throw const FormatException(
          'no readable chapters');
      _epub = epub;

      final s = prefs.getString(_posKey)?.split(':');
      if (s != null && s.length == 2) {
        final i = int.tryParse(s[0]) ?? 0;
        if (i >= 0 && i < epub.spine.length) _ch = i;
        frac = double.tryParse(s[1]) ?? 0;
      }
      _frac = frac;
      _html = _getChapterText(_ch);
      _updateChapterWindow(_ch);
    } catch (e) {
      _error = 'Could not open this book: $e';
    }
    if (!mounted) return;
    setState(() => _loading = false);
    _jump(frac);
  }

  // HTML layout takes a few frames to settle, so retry briefly.
  Future<void> _jump(double f) async {
    if (f <= 0) return;
    final sc = _sc;
    for (var i = 0; i < 15; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
      if (!mounted || sc != _sc) return;
      if (sc.hasClients && sc.position.maxScrollExtent > 0) {
        sc.jumpTo(sc.position.maxScrollExtent * f);
        return;
      }
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_posKey, '$_ch:$_frac');
  }

  void _go(int i, {double frac = 0}) {
    final e = _epub;
    if (e == null || i < 0 || i >= e.spine.length) return;
    final old = _sc;
    _frac = frac;
    _fracNotifier.value = frac;
    setState(() {
      _ch = i;
      _html = _getChapterText(i);
      _sc = ScrollController();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    _jump(frac);
    _save();
    _updateChapterWindow(i);
  }

  void _page(int dir) {
    if (!_sc.hasClients) return;
    final p = _sc.position;
    const dur = Duration(milliseconds: 200);
    if (dir > 0) {
      if (p.pixels >= p.maxScrollExtent - 2) {
        _go(_ch + 1);
      } else {
        _sc.animateTo(
          (p.pixels + p.viewportDimension * 0.92).clamp(0.0, p.maxScrollExtent),
          duration: dur,
          curve: Curves.easeOut,
        );
      }
    } else {
      if (p.pixels <= 2) {
        _go(_ch - 1, frac: 1);
      } else {
        _sc.animateTo(
          (p.pixels - p.viewportDimension * 0.92).clamp(0.0, p.maxScrollExtent),
          duration: dur,
          curve: Curves.easeOut,
        );
      }
    }
  }

  void _setBars(bool v) {
    setState(() => _bars = v);
    SystemChrome.setEnabledSystemUIMode(
        v ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky);
  }

  Future<void> _setTheme(int i) async {
    setState(() => _themeIdx = i);
    (await SharedPreferences.getInstance()).setInt('reader_theme', i);
  }

  Future<void> _setFont(double delta) async {
    setState(() => _font = (_font + delta).clamp(12.0, 34.0));
    (await SharedPreferences.getInstance()).setDouble('reader_font', _font);
  }

  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    if (n is! ScrollUpdateNotification && n is! ScrollEndNotification)
      return false;
    final max = n.metrics.maxScrollExtent;
    final f = max > 0 ? (n.metrics.pixels / max).clamp(0.0, 1.0) : 0.0;
    _frac = f;
    _fracNotifier.value = f;
    if (n is ScrollEndNotification) _save();
    return false;
  }

  double get _progress {
    final count = _epub?.spine.length ?? 1;
    return ((_ch + _frac) / count).clamp(0.0, 1.0);
  }

  Uint8List? _imageFor(String chapterPath, String src) {
    final path = _Epub.resolve(chapterPath, src);
    final cached = _imageCache[path];
    if (cached != null) return cached;
    final data = _epub?.bytes(path);
    if (data == null) return null; // missing image: skip it, don't crash
    return _imageCache[path] = data;
  }

  @override
  Widget build(BuildContext context) {
    final t = _themes[_themeIdx];

    if (_loading) {
      return Scaffold(
        backgroundColor: t.bg,
        body: Center(child: CircularProgressIndicator(color: t.fg)),
      );
    }
    if (_error != null) {
      return Scaffold(
        backgroundColor: t.bg,
        appBar: AppBar(backgroundColor: t.bg, foregroundColor: t.fg),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(_error!, style: TextStyle(color: t.fg)),
          ),
        ),
      );
    }

    final epub = _epub!;
    final count = epub.spine.length;
    final pad = MediaQuery.paddingOf(context);
    final chapterPath = epub.spine[_ch];
    final pct = (_progress * 100).round();

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: t.bg,
      drawerEnableOpenDragGesture: false,
      drawer: Drawer(
        backgroundColor: t.bar,
        child: SafeArea(
          child: ListView(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text('Contents',
                    style: TextStyle(color: t.fg,
                        fontSize: 20,
                        fontWeight: FontWeight.w600)),
              ),
              for (final (title, idx) in epub.toc)
                ListTile(
                  selected: idx == _ch,
                  selectedColor: t.fg,
                  selectedTileColor: t.fg.withValues(alpha: 0.12),
                  title: Text(title, style: TextStyle(color: t.fg)),
                  onTap: () {
                    Navigator.pop(context);
                    _go(idx);
                  },
                ),
            ],
          ),
        ),
      ),
      body: Stack(
        children: [
          // ── Text ──
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTapUp: (d) {
                final x = d.globalPosition.dx / MediaQuery
                    .sizeOf(context)
                    .width;
                if (!_bars && x < 0.3) {
                  _page(-1);
                } else if (!_bars && x > 0.7) {
                  _page(1);
                } else {
                  _setBars(!_bars);
                }
              },
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScroll,
                child: SingleChildScrollView(
                  key: ValueKey(_ch),
                  controller: _sc,
                  padding: const EdgeInsets.fromLTRB(20, 36, 20, 48),
                  child: Html(
                    data: _html,
                    style: {
                      'html': Style(
                          margin: Margins.zero, padding: HtmlPaddings.zero),
                      'body': Style(
                        margin: Margins.zero,
                        padding: HtmlPaddings.zero,
                        color: t.fg,
                        backgroundColor: Colors.transparent,
                        fontSize: FontSize(_font),
                        lineHeight: LineHeight(1.55),
                        fontFamily: 'serif',
                      ),
                      'a': Style(color: t.fg,
                          textDecoration: TextDecoration.underline),
                      'p': Style(margin: Margins.symmetric(vertical: 6)),
                    },
                    extensions: [
                      TagExtension(
                        tagsToExtend: {'img'},
                        builder: (ctx) {
                          final src = ctx.attributes['src'];
                          final bytes = src == null ? null : _imageFor(
                              chapterPath, src);
                          if (bytes == null) return const SizedBox.shrink();
                          return Center(
                            child: Image.memory(
                              bytes,
                              fit: BoxFit.contain,
                              errorBuilder: (_, _, _) => const SizedBox.shrink(),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // ── Small footer (always visible, like Moon+) ──
          Positioned(
            left: 0,
            right: 0,
            bottom: 10,
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: _bars ? 0 : 1,
                duration: const Duration(milliseconds: 200),
                child: ValueListenableBuilder<double>(
                  valueListenable: _fracNotifier,
                  builder: (context, frac, _) {
                    final progress = ((_ch + frac) / count).clamp(0.0, 1.0);
                    final pct = (progress * 100).round();
                    return Text(
                      '${_ch + 1}/$count   ·   $pct%',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: t.fg.withValues(alpha: 0.5), fontSize: 12),
                    );
                  },
                ),
              ),
            ),
          ),

          // ── Top bar ──
          AnimatedPositioned(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
            left: 0,
            right: 0,
            top: _bars ? 0 : -(pad.top + 80),
            child: Material(
              color: t.bar,
              elevation: 4,
              child: Padding(
                padding: EdgeInsets.only(top: pad.top),
                child: SizedBox(
                  height: 56,
                  child: Row(
                    children: [
                      BackButton(color: t.fg),
                      Expanded(
                        child: Text(
                          epub.title.isNotEmpty ? epub.title : 'Book',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: t.fg, fontSize: 17),
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.list, color: t.fg),
                        tooltip: 'Contents',
                        onPressed: () =>
                            _scaffoldKey.currentState?.openDrawer(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // ── Bottom bar ──
          AnimatedPositioned(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
            left: 0,
            right: 0,
            bottom: _bars ? 0 : -(pad.bottom + 200),
            child: Material(
              color: t.bar,
              elevation: 8,
              child: Padding(
                padding: EdgeInsets.fromLTRB(12, 8, 12, 8 + pad.bottom),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Text('$pct%', style: TextStyle(color: t.fg,
                            fontSize: 13)),
                        Expanded(
                          child: Slider(
                            value: (_drag ?? _progress).clamp(0.0, 1.0),
                            activeColor: t.fg,
                            inactiveColor: t.fg.withValues(alpha: 0.25),
                            onChanged: (v) => setState(() => _drag = v),
                            onChangeEnd: (v) {
                              _drag = null;
                              final target = v * count;
                              final i = target.floor().clamp(0, count - 1);
                              _go(i, frac: (target - i).clamp(0.0, 1.0));
                            },
                          ),
                        ),
                        Text('${_ch + 1}/$count',
                            style: TextStyle(color: t.fg, fontSize: 13)),
                      ],
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            for (var i = 0; i < _themes.length; i++)
                              GestureDetector(
                                onTap: () => _setTheme(i),
                                child: Container(
                                  width: 32,
                                  height: 32,
                                  margin: const EdgeInsets.only(right: 10),
                                  decoration: BoxDecoration(
                                    color: _themes[i].bg,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: i == _themeIdx
                                          ? t.fg
                                          : t.fg.withValues(alpha: 0.3),
                                      width: i == _themeIdx ? 2.5 : 1,
                                    ),
                                  ),
                                  child: Center(
                                    child: Text('A',
                                        style: TextStyle(
                                            color: _themes[i].fg,
                                            fontSize: 14,
                                            fontWeight: FontWeight.bold)),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        Row(
                          children: [
                            TextButton(
                              onPressed: () => _setFont(-2),
                              child: Text('A−',
                                  style: TextStyle(color: t.fg, fontSize: 16)),
                            ),
                            Text('${_font.round()}',
                                style: TextStyle(color: t.fg, fontSize: 13)),
                            TextButton(
                              onPressed: () => _setFont(2),
                              child: Text('A+',
                                  style: TextStyle(color: t.fg, fontSize: 20)),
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
        ],
      ),
    );
  }
}