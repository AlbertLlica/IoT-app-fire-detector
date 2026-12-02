import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_multiplatform/main.dart';

void main() {
  testWidgets('muestra el panel en modo demo', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    await tester.pumpWidget(const FireDetectorApp());
    await tester.pump();

    expect(find.text('Fire Detector'), findsOneWidget);
    expect(find.text('Simular alerta'), findsOneWidget);
    expect(find.text('Modo demo'), findsWidgets);
  });
}
