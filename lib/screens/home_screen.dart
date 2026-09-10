import 'package:flutter/material.dart';

import '../models/home_action.dart';
import '../widgets/accessible_action_button.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  static const _actions = <HomeAction>[
    HomeAction(
      label: 'Iniciar asistencia',
      description:
          'Combinará progresivamente navegación y reconocimiento del entorno.',
      icon: Icons.accessibility_new,
    ),
    HomeAction(
      label: 'Navegar a un destino',
      description:
          'Permitirá elegir un destino y recibir indicaciones peatonales.',
      icon: Icons.navigation,
    ),
    HomeAction(
      label: 'Reconocer entorno',
      description: 'Permitirá identificar obstáculos y objetos cercanos.',
      icon: Icons.center_focus_strong,
    ),
    HomeAction(
      label: 'Reconocer color',
      description: 'Permitirá identificar el color de un objeto.',
      icon: Icons.color_lens,
    ),
    HomeAction(
      label: 'Configuración',
      description: 'Permitirá ajustar las preferencias de accesibilidad.',
      icon: Icons.settings,
    ),
  ];

  void _showPhaseNotice(BuildContext context, HomeAction action) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            '${action.label} estará disponible en una fase posterior.',
          ),
          showCloseIcon: true,
        ),
      );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('NAVI-EYES')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Semantics(
            header: true,
            child: Text(
              'Asistencia para tu movilidad',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Prototipo académico de apoyo. No sustituye el bastón blanco, el perro guía ni la orientación profesional.',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 24),
          for (final action in _actions) ...[
            AccessibleActionButton(
              action: action,
              onPressed: () => _showPhaseNotice(context, action),
            ),
            const SizedBox(height: 14),
          ],
        ],
      ),
    ),
  );
}
