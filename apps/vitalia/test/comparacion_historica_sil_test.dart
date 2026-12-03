import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vitalia_health/core/tema_vitalia.dart';
import 'package:vitalia_health/features/laboratorio/comparacion_historica_sil.dart';
import 'package:vitalia_health/core/auth_api.dart';
import 'package:vitalia_health/features/laboratorio/resumen_informes_sil_page.dart';

Widget _screen(List<Map> measurements) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ComparacionHistoricaSil(
            analyte: 'Glucosa',
            unit: 'mg/dL',
            measurements: measurements,
          ),
        ),
      ),
    );


const _firstReportId = '00000000-0000-4000-8000-000000000001';
const _secondReportId = '00000000-0000-4000-8000-000000000002';

class _HistoryOverviewApi extends AuthApi {
  @override
  Future<Map<String, dynamic>> silRequest(
    String path, {
    Map<String, dynamic>? body,
  }) async {
    expect(path, '/patient/reports/overview');
    expect((body?['reportIds'] as List).toSet(),
        {_firstReportId, _secondReportId});
    return {
      'reports': [],
      'statistics': [
        {
          'analyte': 'Glucosa',
          'unit': 'mg/dL',
          'laboratory': 'Laboratorio ficticio',
          'count': 2,
          'minimum': 91,
          'mean': 92,
          'maximum': 93,
          'measurements': [
            {
              'authorizedAt': '2026-11-02',
              'orderNumber': 'VH-000001',
              'value': 91,
            },
            {
              'authorizedAt': '2026-11-08',
              'orderNumber': 'VH-000002',
              'value': 93,
            },
          ],
        },
      ],
    };
  }
}

void main() {
  for (final size in [const Size(1366, 900), const Size(390, 844)]) {
    testWidgets('selector de informes compacto y buscable en $size', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final api = _HistoryOverviewApi();
      addTearDown(api.close);
      await tester.pumpWidget(MaterialApp(
        theme: temaVitalia(),
        home: ResumenInformesSilPage(
          api: api,
          reports: [
            {'id': _firstReportId, 'orderNumber': 'VH-000001',
              'issuingLaboratory': 'Laboratorio Norte', 'examNames': ['Glicemia'],
              'externallyAuthorizedAt': '2026-11-02'},
            {'id': _secondReportId, 'orderNumber': 'VH-000002',
              'issuingLaboratory': 'Laboratorio Norte', 'examNames': ['Glicemia'],
              'externallyAuthorizedAt': '2026-11-08'},
          ],
          onExpired: () {},
        ),
      ));
      await tester.pumpAndSettle();
      final toggle = find.byKey(const Key('patient-report-change-selection'));
      final search = find.byKey(const Key('patient-report-search'));
      expect(search, findsNothing);
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(search, findsOneWidget);
      expect(tester.getSize(search).height, inInclusiveRange(48.0, 64.0));
      await tester.ensureVisible(search);
      await tester.enterText(search, 'VH-000002');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('select-report-$_firstReportId')), findsNothing);
      final selected = find.byKey(const ValueKey('select-report-$_secondReportId'));
      expect(selected, findsOneWidget);
      expect(tester.widget<CheckboxListTile>(selected).value, true);
      await tester.tap(find.byTooltip('Limpiar búsqueda'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('select-report-$_firstReportId')), findsOneWidget);
      expect(find.text('2 de 4 seleccionados · 2 disponibles'), findsOneWidget);
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(search, findsNothing);
      expect(find.text('2 informes listos'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('grafica cronológicamente mediciones compatibles en móvil',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 680);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(_screen([
      {
        'authorizedAt': '2026-11-08',
        'orderNumber': 'VH-000002',
        'value': 93,
      },
      {
        'authorizedAt': '2026-11-02',
        'orderNumber': 'VH-000001',
        'value': 91,
      },
    ]));
    expect(find.text('Evolución visual por fecha'), findsOneWidget);
    expect(
      find.byKey(const Key('sil-comparacion-historica-grafico')),
      findsOneWidget,
    );
    expect(find.text('2/11/2026'), findsOneWidget);
    expect(find.text('8/11/2026'), findsOneWidget);
    expect(find.textContaining('no son límites clínicos'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dos mediciones en la misma fecha no simulan intervalo temporal',
      (tester) async {
    await tester.pumpWidget(_screen([
      {
        'authorizedAt': '2026-11-08',
        'orderNumber': 'VH-000001',
        'value': 91,
      },
      {
        'authorizedAt': '2026-11-08',
        'orderNumber': 'VH-000002',
        'value': 91,
      },
    ]));
    expect(find.textContaining('Las fechas coinciden'), findsOneWidget);
    expect(
      find.byKey(const Key('sil-comparacion-historica-grafico')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('una sola medición no se presenta como tendencia',
      (tester) async {
    await tester.pumpWidget(_screen([
      {
        'authorizedAt': '2026-11-08',
        'orderNumber': 'VH-000001',
        'value': 91,
      },
    ]));
    expect(find.textContaining('No hay suficientes mediciones'), findsOneWidget);
    expect(find.byKey(const Key('sil-comparacion-historica-grafico')),
        findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no grafica mediciones con fecha o valor inválido',
      (tester) async {
    await tester.pumpWidget(_screen([
      {
        'authorizedAt': '2026-11-08',
        'orderNumber': 'VH-000001',
        'value': 91,
      },
      {
        'authorizedAt': 'fecha incorrecta',
        'orderNumber': 'VH-000002',
        'value': 92,
      },
    ]));
    expect(find.textContaining('No hay suficientes mediciones'), findsOneWidget);
    expect(find.byKey(const Key('sil-comparacion-historica-grafico')),
        findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('el explorador compara automáticamente dos informes relacionados',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1366, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(MaterialApp(
      home: ResumenInformesSilPage(
        api: _HistoryOverviewApi(),
        reports: [
          {
            'id': _firstReportId,
            'orderNumber': 'VH-000001',
            'issuingLaboratory': 'Laboratorio ficticio',
            'examNames': ['Glicemia'],
            'externallyAuthorizedAt': '2026-11-02',
          },
          {
            'id': _secondReportId,
            'orderNumber': 'VH-000002',
            'issuingLaboratory': 'Laboratorio ficticio',
            'examNames': ['Glicemia'],
            'externallyAuthorizedAt': '2026-11-08',
          },
        ],
        onExpired: () {},
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('2 informes listos'), findsOneWidget);
    // La comparación se carga sin revisar una lista de casillas ni pulsar
    // manualmente para escoger fechas.
    expect(find.text('Evolución visual por fecha'), findsOneWidget);
    expect(find.byKey(const Key('sil-comparacion-historica-grafico')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

}
