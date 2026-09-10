import 'package:flutter/material.dart';

class HomeAction {
  const HomeAction({
    required this.label,
    required this.description,
    required this.icon,
  });

  final String label;
  final String description;
  final IconData icon;
}
