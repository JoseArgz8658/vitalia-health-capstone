import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vitalia_health/features/laboratorio/sil_patient_report_values.dart';

void main() {
  testWidgets('el paciente ve cifras y unidades extraídas del PDF autorizado', (tester) async {
    final data = <String, dynamic>{
      'reports': [
        {
          'orderNumber': 'VH-000017',
          'measurements': [
            {'analyte': 'Glucosa', 'value': 102.5, 'unit': 'mg/dL'},
            {'analyte': 'HbA1c', 'value': 5.4, 'unit': '%'},
          ],
        },
      ],
    };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SilPatientReportValues(overview: Future.value(data))),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Resultados detectados en tu informe'), findsOneWidget);
    expect(find.text('Glucosa'), findsOneWidget);
    expect(find.text('102,5 mg/dL'), findsOneWidget);
    expect(find.text('HbA1c'), findsOneWidget);
    expect(find.text('5,4 %'), findsOneWidget);
    expect(find.textContaining('no entrega diagnósticos'), findsOneWidget);
  });

  testWidgets('resultados caben en móvil con texto ampliado sin perder cifras', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: MediaQuery(
      data: const MediaQueryData(size: Size(320,700), textScaler: TextScaler.linear(2)),
      child: Scaffold(body: SingleChildScrollView(child: SilPatientReportValues(
        overview: Future.value({'reports':[{'measurements':[
          {'analyte':'Hemoglobina glicosilada', 'value':5.4, 'unit':'%'},
          {'analyte':'Glucosa', 'value':102.5, 'unit':'mg/dL'},
        ]}]}),
      ))),
    )));
    await tester.pumpAndSettle();
    expect(find.text('5,4 %'), findsOneWidget);
    expect(find.text('102,5 mg/dL'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no inventa valores cuando el PDF no es legible', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SilPatientReportValues(overview: Future.value({
          'reports': [
            {'measurements': []},
          ],
        })),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('No se pudieron identificar cifras'), findsOneWidget);
    expect(find.textContaining('mg/dL'), findsNothing);
  });

  testWidgets('no expone datos clínicos si falla la consulta autenticada', (tester) async {
    // El error llega después de que FutureBuilder registra su listener.
    final pending = Completer<Map<String, dynamic>>();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SilPatientReportValues(overview: pending.future)),
    ));
    pending.completeError(StateError('acceso denegado'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No fue posible consultar los datos'), findsOneWidget);
    expect(find.textContaining('acceso denegado'), findsNothing);
  });
}
