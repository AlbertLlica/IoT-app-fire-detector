import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/material.dart';

/// Colores de la app (tema oscuro con acentos de fuego).
class AppColors {
  static const fire = Color(0xFFFF6B2C);
  static const ember = Color(0xFFFFB547);
  static const danger = Color(0xFFFF4D4F);
  static const ok = Color(0xFF3DDC97);
  static const bg = Color(0xFF0F1115);
  static const surface = Color(0xFF181B22);
  static const surfaceHigh = Color(0xFF20242D);
  static const line = Color(0xFF2B303B);
  static const muted = Color(0xFF9AA3B2);
}

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.fire,
    brightness: Brightness.dark,
  ).copyWith(
    primary: AppColors.fire,
    secondary: AppColors.ember,
    surface: AppColors.surface,
    error: AppColors.danger,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.bg,
    cardTheme: CardThemeData(
      color: AppColors.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.line),
      ),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.bg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.surfaceHigh,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AppColors.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AppColors.line),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 46),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 46),
        side: const BorderSide(color: AppColors.line),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

/// Tarjeta con título e icono.
class SectionCard extends StatelessWidget {
  const SectionCard({
    super.key,
    required this.title,
    required this.icon,
    required this.child,
    this.trailing,
  });

  final String title;
  final IconData icon;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, size: 20, color: AppColors.fire),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                if (trailing != null) trailing!,
              ],
            ),
            const SizedBox(height: 14),
            child,
          ],
        ),
      ),
    );
  }
}

/// Pastilla de estado con punto de color.
class StatusPill extends StatelessWidget {
  const StatusPill({super.key, required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// Muestra una imagen capturada (ruta local en móvil o blob en web).
class CapturedImage extends StatelessWidget {
  const CapturedImage({super.key, required this.path, this.height = 160});

  final String path;
  final double height;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: FutureBuilder<Uint8List>(
        key: ValueKey(path),
        future: XFile(path).readAsBytes(),
        builder: (context, snap) {
          if (!snap.hasData) {
            return Container(
              height: height,
              color: AppColors.surfaceHigh,
              alignment: Alignment.center,
              child: snap.hasError
                  ? const Icon(Icons.broken_image_outlined, color: AppColors.muted)
                  : const CircularProgressIndicator(strokeWidth: 2),
            );
          }
          return Image.memory(
            snap.data!,
            height: height,
            width: double.infinity,
            fit: BoxFit.cover,
            gaplessPlayback: true,
          );
        },
      ),
    );
  }
}

/// Un evento del registro (mensaje MQTT, captura, subida…).
class DetectorEvent {
  DetectorEvent(this.kind, this.title, [this.detail]) : at = DateTime.now();

  final EventKind kind;
  final String title;
  final String? detail;
  final DateTime at;
}

enum EventKind { alert, info, upload, error }

extension on EventKind {
  (IconData, Color) get style => switch (this) {
        EventKind.alert => (Icons.local_fire_department, AppColors.danger),
        EventKind.upload => (Icons.cloud_done_outlined, AppColors.ok),
        EventKind.error => (Icons.error_outline, AppColors.ember),
        EventKind.info => (Icons.info_outline, AppColors.muted),
      };
}

class EventTile extends StatelessWidget {
  const EventTile({super.key, required this.event});

  final DetectorEvent event;

  @override
  Widget build(BuildContext context) {
    final (icon, color) = event.kind.style;
    final t = event.at;
    final hora =
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 16, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(event.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                if (event.detail != null)
                  Text(
                    event.detail!,
                    style: const TextStyle(color: AppColors.muted, fontSize: 12),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          Text(hora, style: const TextStyle(color: AppColors.muted, fontSize: 12)),
        ],
      ),
    );
  }
}
