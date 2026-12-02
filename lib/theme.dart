import 'package:flutter/material.dart';

ThemeData buildTheme(Brightness brightness, String? fontFamily) {
  const seed = Colors.deepPurple;
  return ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: brightness),
    fontFamily: fontFamily,
    appBarTheme: AppBarTheme(
      scrolledUnderElevation: 0,
      elevation: 0.0,
      backgroundColor: Colors.black.withOpacity(0.2),
      toolbarHeight: 64,
    ),
    searchBarTheme: const SearchBarThemeData(
      elevation: WidgetStatePropertyAll<double>(0),
    ),
    navigationBarTheme: const NavigationBarThemeData(
      labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,
    ),
    sliderTheme: const SliderThemeData(
      trackHeight: 5.0,
      overlayShape: RoundSliderOverlayShape(overlayRadius: 10.0),
      thumbShape: RoundSliderThumbShape(enabledThumbRadius: 6.0),
    ),
  );
}
