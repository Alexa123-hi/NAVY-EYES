import 'package:flutter/material.dart';

import '../models/home_action.dart';

class AccessibleActionButton extends StatelessWidget {
  const AccessibleActionButton({
    required this.action,
    required this.onPressed,
    super.key,
  });

  final HomeAction action;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: action.label,
    hint: action.description,
    excludeSemantics: true,
    child: FilledButton(
      onPressed: onPressed,
      child: Row(
        children: [
          Icon(action.icon, size: 32),
          const SizedBox(width: 18),
          Expanded(
            child: Text(
              action.label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const Icon(Icons.chevron_right, size: 30),
        ],
      ),
    ),
  );
}
