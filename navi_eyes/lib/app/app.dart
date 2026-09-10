import 'package:flutter/material.dart';

import '../screens/home_screen.dart';

class NaviEyesApp extends StatelessWidget {
  const NaviEyesApp({super.key});

  @override
  Widget build(BuildContext context) {
    const primaryColor = Color(0xFF0B5D5E);

    return MaterialApp(
      title: 'NAVI-EYES',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: primaryColor),
        scaffoldBackgroundColor: const Color(0xFFF5F7F4),
        visualDensity: VisualDensity.standard,
      ),
      home: const HomeScreen(),
    );
  }
}
