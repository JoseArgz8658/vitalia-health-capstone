import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vitalia_health/core/auth_api.dart';
import 'package:vitalia_health/features/laboratorio/sil_main_clinical_panel.dart';

class _ClinicalApi extends AuthApi {
  Map<String, dynamic>? generated;
  bool withEvidence = false;

  @override
  Future<Map<String, dynamic>> silMainRequest(String path, {Map<String, dynamic>? body}) async {
    if (body != null) {
      generated = body;
      return {};
    }
    return {
      'status': 'registered',
      'containers': [
        {'label': 'Tubo de muestra', 'barcode': 'LAB-SINTÉTICO'},
      ],
      'analytes': [
        {'examCode': 'glicemia', 'analyte': 'Glucosa', 'unit': 'mg/dL'},
      ],
      'results': {
        'status': 'approved',
        'values': [
          {'examCode': 'glicemia', 'analyte': 'Glucosa', 'numericValue': 104},
        ],
      },
      'reportIssuer': {'name': 'Laura Soto'},
      'reportPatient': {'name': 'Ana Prueba', 'complete': true},
      if (withEvidence) 'reportAuthorization': {
        'source': 'pdf', 'authorizedBy': 'Luis Pérez',
        'authorizationReference': 'AUT-SINT-2024', 'authorizationDate': '2024-01-10',
      },
    };
  }
}

void main() {
  testWidgets('los aprobados son legibles y generan el informe solo con autorización confirmada', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _ClinicalApi();
    addTearDown(api.close);
    String? next;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(
      child: SilMainClinicalPanel(
        api: api, labId: 'lab', initialOrderId: 'order', canReview: true,
        orders: const [{'id': 'order', 'orderNumber': 7, 'patientName': 'Ana Prueba'}],
        onExpired: () {}, onOrderChanged: (_) {},
        onReportGenerated: (id) => next = id,
      ),
    ))));
    await tester.pumpAndSettle();
    expect(find.text('104 mg/dL'), findsOneWidget);
    expect(find.byType(TextFormField), findsNothing);
    final generate = find.text('Generar informe PDF');
    await tester.ensureVisible(generate);
    await tester.tap(generate);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Paciente: Ana Prueba'), findsOneWidget);
    expect(find.text('Resultados aprobados: 1'), findsOneWidget);
    expect(find.text('Operador responsable de emisión: Laura Soto'), findsOneWidget);
    final submit = find.widgetWithText(FilledButton, 'Generar y enviar a revisión');
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'Luis Pérez');
    await tester.enterText(fields.at(1), 'AUT-SINT-2024');
    await tester.enterText(fields.at(2), '10/01/2024');
    for (final label in ['Confirmo la autorización profesional.', 'Confirmo identidad y resultados.']) {
      final flag = find.text(label);
      await tester.ensureVisible(flag);
      await tester.tap(flag);
      await tester.pump();
    }
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(api.generated?['externallyAuthorizedAt'], '2024-01-10T00:00:00.000Z');
    expect(api.generated?['authorizedProfessionalName'], 'Luis Pérez');
    expect(next, 'order');
    expect(tester.takeException(), isNull);
  });
  testWidgets('precarga autorización cotejada y exige confirmaciones explícitas', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _ClinicalApi()..withEvidence = true;
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(
      child: SilMainClinicalPanel(
        api: api, labId: 'lab', initialOrderId: 'order', canReview: true,
        orders: const [{'id': 'order', 'orderNumber': 7, 'patientName': 'Ana Prueba'}],
        onExpired: () {}, onOrderChanged: (_) {},
      ),
    ))));
    await tester.pumpAndSettle();
    final generate = find.text('Generar informe PDF');
    await tester.ensureVisible(generate);
    await tester.tap(generate);
    // The focused text field may animate its cursor indefinitely. Advance
    // the dialog entrance animation explicitly, like the existing test.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final fields = find.byType(TextFormField);
    expect(tester.widget<TextFormField>(fields.at(0)).controller!.text, 'Luis Pérez');
    expect(tester.widget<TextFormField>(fields.at(1)).controller!.text, 'AUT-SINT-2024');
    expect(tester.widget<TextFormField>(fields.at(2)).controller!.text, '10/01/2024');
    expect(find.text('Datos recuperados del PDF cotejado. Confirma la autorización.'), findsOneWidget);
    final submit = find.widgetWithText(FilledButton, 'Generar y enviar a revisión');
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    expect(api.generated, isNull);
    expect(tester.takeException(), isNull);
  });

}
