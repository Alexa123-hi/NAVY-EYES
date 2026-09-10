import 'package:flutter/material.dart';

import '../config/app_theme.dart';
import '../screens/home_screen.dart';

class NaviEyesApp extends StatelessWidget {
  const NaviEyesApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'NAVI-EYES',
    debugShowCheckedModeBanner: false,
    theme: AppTheme.light,
    home: const HomeScreen(),
  );
}
