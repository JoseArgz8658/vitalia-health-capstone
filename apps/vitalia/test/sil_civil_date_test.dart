import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vitalia_health/features/laboratorio/sil_civil_date.dart';

void main() {
  test('valida la fecha civil y conserva el día al enviarlo', () {
    final now = DateTime(2026, 3, 1);
    final date = silPastCivilDate('29/02/2024', now: now)!;
    expect(silCivilLabel(date), '29/02/2024');
    expect(date.toIso8601String(), '2024-02-29T00:00:00.000Z');
    expect(silPastCivilDate('29/02/2025', now: now), isNull);
    expect(silPastCivilDate('02/03/2026', now: now), isNull);
    expect(silCivilIso(silPastCivilDate('2026-03-01', now: now)!), '2026-03-01');
  });

  testWidgets('el calendario SIL muestra el mes en español de Chile', (tester) async {
    final date = TextEditingController(text: '15/01/2024');
    addTearDown(date.dispose);
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('es', 'CL'),
      supportedLocales: const [Locale('es', 'CL')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(body: Builder(builder: (context) => TextButton(
        onPressed: () => silPickCivilDate(context, date),
        child: const Text('Abrir fecha'),
      ))),
    ));
    await tester.tap(find.text('Abrir fecha'));
    await tester.pumpAndSettle();
    expect(find.textContaining(RegExp('enero', caseSensitive: false)), findsWidgets);
    await tester.tap(find.text('Usar fecha'));
    await tester.pumpAndSettle();
    expect(date.text, '15/01/2024');
  });
}
