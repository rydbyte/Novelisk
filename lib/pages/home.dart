import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'settings.dart';

class Home extends StatefulWidget {
  const Home({super.key});

  @override
  State<Home> createState() => _Home();
}

class _Home extends State<Home> {
  int selectedIndex = 1;
  bool isNavigatingFromTap = false;

  final PageController controller = PageController(initialPage: 1);

  @override
  void dispose() {
    super.dispose();
  }

  void onPageChanged(int index) {
    if (!isNavigatingFromTap) {
      setState(() => selectedIndex = index);
    }
  }

  Future<void> onTabTapped(int index) async {
    setState(() {
      selectedIndex = index;
      isNavigatingFromTap = true;
    });
    await controller.animateToPage(
      index,
      duration: const Duration(milliseconds: 300),
      curve: Curves.decelerate,
    );
    if (!mounted) return;
    isNavigatingFromTap = false;
  }

  Future<String?> loadDescription() async {
    return null;
  }

  Future<List<FileSystemEntity>> loadBooks() async {
    final docs = await getDownloadsDirectory();
    final dir = Directory(docs!.path);
    return dir
        .list()
        .where((item) => item.path.toLowerCase().endsWith('.epub'))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      initialIndex: 1,
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          scrolledUnderElevation: 0,
          title: SearchBar(
            hintText: 'Search...',
            leading: const Icon(Icons.search),
          ),
          actions: [
            IconButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (context) => const Settings()),
              ),
              icon: const Icon(Icons.settings),
            ),
          ],
        ),
        body: PageView(
          onPageChanged: onPageChanged,
          controller: controller,
          children: [
            FutureBuilder<List<FileSystemEntity>>(
              future: loadBooks(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError ||
                    !snapshot.hasData ||
                    snapshot.data!.isEmpty) {
                  return const Center(child: Text('No .epub books found'));
                }
                final books = snapshot.data!;
                return GridView.builder(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 5,
                  ),
                  itemCount: books.length,
                  itemBuilder: (context, index) => Center(
                    child: Text(
                      books[index].path.split(Platform.pathSeparator).last,
                    ),
                  ),
                );
              },
            ),
            Center(child: Text('Wauth')),
            Center(child: Text('Discorver')),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: selectedIndex,
          onDestinationSelected: onTabTapped,
          destinations: const [
            NavigationDestination(icon: Icon(Icons.storage), label: 'Books'),
            NavigationDestination(
              icon: Icon(Icons.watch_later),
              label: 'Watch',
            ),
            NavigationDestination(icon: Icon(Icons.explore), label: 'Discover'),
          ],
        ),
      ),
    );
  }
}
