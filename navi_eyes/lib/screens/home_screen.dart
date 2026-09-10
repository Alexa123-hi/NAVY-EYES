import 'package:flutter/material.dart';

import 'camera_preview_screen.dart';
import '../widgets/feature_action.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('NAVI-EYES'),
        backgroundColor: Colors.transparent,
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(
                  'Asistencia para tu movilidad',
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: const Color(0xFF123334),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Elige una función para comenzar.',
                style: Theme.of(
                  context,
                ).textTheme.bodyLarge?.copyWith(color: const Color(0xFF445454)),
              ),
              const SizedBox(height: 28),
              FeatureAction(
                label: 'Iniciar asistencia',
                description: 'Preparar las funciones de apoyo',
                icon: Icons.accessibility_new,
                emphasized: true,
                onPressed: () => _showComingSoon(context, 'asistencia'),
              ),
              const SizedBox(height: 14),
              FeatureAction(
                label: 'Navegar a un destino',
                description: 'Planificar una ruta peatonal',
                icon: Icons.navigation,
                onPressed: () => _showComingSoon(context, 'navegación'),
              ),
              const SizedBox(height: 14),
              FeatureAction(
                label: 'Reconocer entorno',
                description: 'Abrir la cámara para desarrollo y pruebas',
                icon: Icons.visibility,
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const CameraPreviewScreen(),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              FeatureAction(
                label: 'Reconocer color',
                description: 'Identificar el color de un objeto',
                icon: Icons.palette,
                onPressed: () => _showComingSoon(context, 'color'),
              ),
              const SizedBox(height: 14),
              FeatureAction(
                label: 'Configuración',
                description: 'Ajustar las preferencias de la aplicación',
                icon: Icons.settings,
                onPressed: () => _showComingSoon(context, 'configuración'),
              ),
              const SizedBox(height: 28),
              Semantics(
                label: 'Aviso de seguridad',
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF1D6),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFFE5B65C)),
                  ),
                  child: const Text(
                    'NAVI-EYES es una herramienta complementaria. No sustituye el bastón blanco, el perro guía ni la orientación profesional.',
                    style: TextStyle(
                      color: Color(0xFF573E12),
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showComingSoon(BuildContext context, String feature) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'La función de $feature se incorporará en una fase posterior.',
        ),
      ),
    );
  }
}
