import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:html/parser.dart' as parser;
import 'package:http/http.dart' as http;

Future<void> download(String fileUrl, String name) async {
  await Dio().download(fileUrl, '/storage/emulated/0/Download/$name');
}

final Map<String, Map<String, dynamic>> _config = {
  'lnori': {
    'url': 'https://lnori.com/library',
    'elementToSelect': 'catalog-grid',
    'title': (article) => article.attributes['data-t'] ?? '',
    'author': (article) => article.attributes['data-a'] ?? '',
    'cover': (article) => article.children[1].attributes['data-bg'] ?? '',
    'years': (article) => article.attributes['data-d'] ?? '',
    'volumes': (article) => article.attributes['data-v'] ?? '',
    'tags': (article) => article.attributes['data-t'] ?? '',
    'download': (article) async {
      final response = await http.Client().get(
        Uri.parse('https://lnori.com')
            .resolve(article.querySelector('a')?.attributes['href']),
        headers: {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
        },
      );
      var document = parser.parse(response.body);
      var btnLink = document
          .getElementsByClassName('btn-read')
          .first
          .attributes['href'];

      final response2 = await http.Client().get(
        Uri.parse('https://lnori.com').resolve(btnLink!),
        headers: {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
        },
      );

      final finalBook = parser.parse(response2.body);
      var appDataJson = finalBook.getElementById('app-data')?.text;

      final data = jsonDecode(appDataJson!) as Map<String, dynamic>;
      final props = (data['additionalProperty'] as List<dynamic>?) ?? [];
      final epubProp = props.cast<Map<String, dynamic>>().firstWhere(
        (p) => p['name'] == 'epub_filename',
        orElse: () => <String, dynamic>{},
      );
      final epubName = epubProp['value'] as String?;
      final downloadLink = Uri.https(
        'files.lnori.com',
        '/$epubName',
      ).toString();
      await download(downloadLink, epubName!);
    },
  },
  'novelRoll': {
    'url': 'https://novelroll.com/top?period=all',
    'elementToSelect': 'grid-cols-1',
    'title': (article) =>
        article
            .querySelector('a[data-card-link-type="title"]')
            ?.attributes['title'] ??
        '',
    'author': (article) => article.querySelector('.author')?.text.trim() ?? '',
    'cover': (article) => article.querySelector('img')?.attributes['src'] ?? '',
    'years': (article) => article.attributes['data-d'] ?? '',
    'volumes': (article) =>
        article
            .querySelector('a[data-card-link-type="chapter"]')
            ?.attributes['title'] ??
        '',
    'tags': (article) => article.attributes['data-t'] ?? '',
  },
};

Future<List<Map<String, dynamic>>> extractData(String type) async {
  final site = _config[type]!;
  final response = await http.Client().get(
    Uri.parse(site['url']!),
    headers: {
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    },
  );
  var document = parser.parse(response.body);
  final List<Map<String, dynamic>> listToReturn = [];
  var grid = document.getElementsByClassName(site['elementToSelect'] as String);
  for (final data in grid) {
    for (final article in data.children) {
      if ((site['title'](article) as String).trim().isNotEmpty) {
        listToReturn.add({
          'title': site['title'](article),
          'author': site['author'](article),
          'coverUrl': site['cover'](article),
          'year': site['years'](article),
          'volumes': site['volumes'](article),
          'tags': site['tags'](article),
          'download': () => site['download']?.call(article),
        });
      }
    }
  }
  return listToReturn;
}

// ignore: camel_case_types
class discover extends StatefulWidget {
  const discover({super.key, required this.index});

  final int index;

  @override
  State<discover> createState() => _Discover();
}

class _Discover extends State<discover> {
  final List<String> _sites = ['lnori', 'novelRoll'];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_sites[widget.index])),
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: extractData(_sites[widget.index]),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          if (snapshot.hasError ||
              !snapshot.hasData ||
              snapshot.data!.isEmpty) {
            return const Center(
              child: Text('No books found or failed to load.'),
            );
          }

          final books = snapshot.data!;
          return GridView.builder(
            padding: const EdgeInsets.only(left: 8.0, right: 8.0),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              childAspectRatio: 0.5,
              mainAxisSpacing: 5,
            ),
            itemCount: books.length,
            itemBuilder: (context, gridIndex) {
              final book = books[gridIndex];
              return InkWell(
                onTap: () {
                  showModalBottomSheet(
                    context: context,
                    builder: (BuildContext context) {
                      return SizedBox(
                        height: 480,
                        width: MediaQuery.sizeOf(context).width,
                        child: Column(
                          spacing: 5,
                          mainAxisAlignment: .center,
                          children: [
                            TextButton(
                              onPressed: () {
                                book['download']();
                              },
                              child: const Text('Download'),
                            ),
                          ],
                        ),
                      );
                    },
                  );
                },
                child: Card(
                  child: Column(
                    spacing: 8,
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8.0),
                          child: Image.network(
                            book['coverUrl']!,
                            fit: BoxFit.cover,
                            cacheWidth: 300,
                          ),
                        ),
                      ),
                      SizedBox(
                        height: 50,
                        child: Column(
                          children: [
                            Text(
                              book['title']!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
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
