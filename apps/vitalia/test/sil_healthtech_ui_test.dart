import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vitalia_health/core/auth_api.dart';
import 'package:vitalia_health/core/tema_vitalia.dart';
import 'package:vitalia_health/features/laboratorio/portal_visual_sil.dart';
import 'package:vitalia_health/features/laboratorio/sil_workspace.dart';
import 'package:vitalia_health/features/laboratorio/sil_main_clinical_panel.dart';

class _ClinicalApi extends AuthApi {
  _ClinicalApi(this.status);
  final String status;

  @override
  Future<Map<String, dynamic>> silMainRequest(String path,
      {Map<String, dynamic>? body}) async => {
    'status': status,
    'containers': [
      {'code': 'edta', 'label': 'Tubo EDTA'},
    ],
  };
}

class _ApprovedClinicalApi extends AuthApi {
  _ApprovedClinicalApi({this.resultStatus = 'approved'});
  String resultStatus;
  final List<Map<String, dynamic>> sent = [];
  @override
  Future<Map<String, dynamic>> silMainRequest(String path,
      {Map<String, dynamic>? body}) async {
    if (path.endsWith('/review')) {
      resultStatus = body!['decision'] as String;
      return {'status': resultStatus};
    }
    if (path.endsWith('/report')) {
      sent.add(body!);
      return {'report': {'status': 'report_attached'}};
    }
    return {
      'status': 'registered',
      'reportIssuer': {'name':'Operador de Prueba','email':'operador@example.invalid'},
      'containers': [{'code': 'edta', 'label': 'Tubo EDTA', 'barcode': 'LAB-1'}],
      'analytes': [{'examCode':'hba1c','analyte':'HbA1c','unit':'%'}],
      'results': {'status':resultStatus,'values': [
        {'examCode':'hba1c','analyte':'HbA1c','numericValue':5.4},
      ]},
    };
  }
}

void main() {
  testWidgets('aprobación comunica la próxima acción en la misma orden', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _ApprovedClinicalApi(resultStatus: 'pending');
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: SingleChildScrollView(child: SilMainClinicalPanel(
        api: api, labId: 'lab', initialOrderId: 'order',
        orders: const [{'id':'order','orderNumber':104}],
        canReview: true, onExpired: () {}, onOrderChanged: (_) {},
      )),
    )));
    await tester.pumpAndSettle();
    expect(find.text('Generar informe PDF'), findsNothing);
    final approve=find.text('Aprobar resultados');
    await tester.ensureVisible(approve);
    await tester.tap(approve);
    await tester.pumpAndSettle();
    expect(api.resultStatus,'approved');
    expect(find.text('Resultados aprobados · Informe por generar'), findsOneWidget);
    expect(find.text('Generar informe PDF'), findsOneWidget);
    expect(find.text('Resultados aprobados. Ya puedes generar el informe PDF.'), findsOneWidget);
    expect(tester.takeException(),isNull);
  });

  testWidgets('informe de resultados aprobados requiere confirmaciones y envía a revisión',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _ApprovedClinicalApi();
    addTearDown(api.close);
    String? generated;
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: SingleChildScrollView(child: SilMainClinicalPanel(
        api: api, labId: 'lab', initialOrderId: 'order',
        orders: const [{'id':'order','orderNumber':104}],
        canReview: true, onExpired: () {}, onOrderChanged: (_) {},
        onReportGenerated: (id) => generated = id,
      )),
    )));
    await tester.pumpAndSettle();
    final action=find.text('Generar informe PDF');
    await tester.ensureVisible(action);
    await tester.tap(action);
    // El indicador de progreso del panel permanece activo durante el diálogo.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final submit=find.widgetWithText(FilledButton,'Generar y enviar a revisión');
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    expect(find.text('Folio automático: INF-VH-000104'), findsOneWidget);
    expect(find.text('Operador responsable de emisión: Operador de Prueba'), findsOneWidget);
    final useOwnName=find.text('Usar mi nombre si yo autoricé los resultados');
    await tester.ensureVisible(useOwnName);
    await tester.tap(useOwnName);
    await tester.pump();
    final professional=find.widgetWithText(TextFormField,'Profesional que autorizó los resultados');
    expect(tester.widget<TextFormField>(professional).controller!.text,'Operador de Prueba');
    await tester.enterText(find.widgetWithText(TextFormField,'Referencia de autorización profesional'),'AUT-12345');
    await tester.enterText(find.widgetWithText(TextFormField,'Fecha de autorización (DD/MM/AAAA)'),'10/01/2024');
    for (final title in [
      'Confirmo la autorización profesional.',
      'Confirmo identidad y resultados.',
    ]) {
      final check=find.text(title);
      await tester.ensureVisible(check);
      await tester.tap(check);
      await tester.pump();
    }
    expect(tester.widget<FilledButton>(submit).onPressed, isNotNull);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(api.sent.single['resultsAuthorized'], true);
    expect(api.sent.single['patientMatchConfirmed'], true);
    expect(api.sent.single['authorizationReference'], 'AUT-12345');
    expect(api.sent.single['authorizedProfessionalName'], 'Operador de Prueba');
    expect(api.sent.single.containsKey('issuerIdentity'), false);
    expect(api.sent.single.containsKey('values'), false);
    expect(generated,'order');
    expect(tester.takeException(),isNull);
  });

  testWidgets('símbolo y foco utilizan la identidad verde y turquesa de Vitalia',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: temaVitalia(),
      home: const Scaffold(body: Center(
        child: VitaliaBrandMark(width: 64, height: 64),
      )),
    ));
    final mask = tester.widget<ShaderMask>(find.byType(ShaderMask));
    expect(mask.blendMode, BlendMode.srcIn);
    expect(ColoresVitalia.acento, const Color(0xFF258F92));
    expect(ColoresVitalia.foco, const Color(0xFF197C7E));
    expect(tester.takeException(), isNull);
  });

  testWidgets('navegación de los roles distingue y actualiza la sección activa',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final compact in [false, true]) {
      var active = 0;
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(compact),
        theme: temaVitalia(),
        home: Scaffold(
          body: StatefulBuilder(builder: (context, refresh) {
            final tabs = [
              SilWorkspaceTab(
                label: 'Inicio',
                icon: Icons.home_outlined,
                selected: active == 0,
                onPressed: () => refresh(() => active = 0),
              ),
              SilWorkspaceTab(
                label: 'Mis informes',
                icon: Icons.description_outlined,
                selected: active == 1,
                onPressed: () => refresh(() => active = 1),
              ),
            ];
            return compact
                ? SilWorkspaceBottomNavigation(label: 'Navegación', tabs: tabs)
                : SilWorkspaceTopNavigation(label: 'Navegación', tabs: tabs);
          }),
        ),
      ));
      await tester.pumpAndSettle();

      TextButton button(String label) =>
          tester.widget<TextButton>(find.widgetWithText(TextButton, label));
      expect(button('Inicio').style!.backgroundColor!.resolve({}),
          ColoresVitalia.azulActivo);
      expect(button('Inicio').style!.foregroundColor!.resolve({}),
          ColoresVitalia.blanco);
      expect(button('Mis informes').style!.backgroundColor!.resolve({}),
          Colors.transparent);

      await tester.tap(find.text('Mis informes'));
      await tester.pumpAndSettle();
      expect(active, 1);
      expect(button('Mis informes').style!.backgroundColor!.resolve({}),
          ColoresVitalia.azulActivo);
      expect(button('Mis informes').style!.foregroundColor!.resolve({}),
          ColoresVitalia.blanco);
      expect(button('Inicio').style!.backgroundColor!.resolve({}),
          Colors.transparent);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('guía del proceso se adapta a una pantalla estrecha',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      theme: temaVitalia(),
      home: const Scaffold(
        body: SingleChildScrollView(child: SilWorkspaceProcessPath()),
      ),
    ));
    expect(find.text('Etapas del proceso'), findsOneWidget);
    expect(find.text('Recepción'), findsOneWidget);
    expect(find.text('Publicación'), findsOneWidget);
    expect(find.textContaining('No representa el estado'), findsOneWidget);
    expect(find.textContaining('Si el archivo está dañado'), findsOneWidget);
    await tester.ensureVisible(find.text('Publicación'));
    await tester.tap(find.text('Publicación'));
    await tester.pumpAndSettle();
    expect(find.textContaining('antes de reintentar'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final status in ['registered', 'report_published']) {
    testWidgets('muestras distingue una orden $status sin recepción', (tester) async {
      final api = _ClinicalApi(status);
      addTearDown(api.close);
      await tester.pumpWidget(MaterialApp(home: Scaffold(
        body: SingleChildScrollView(child: SilMainClinicalPanel(
          api: api, labId: 'lab', initialOrderId: 'order',
          orders: const [{'id':'order','orderNumber':1}],
          canReview: true, onExpired: () {}, onOrderChanged: (_) {},
        )),
      )));
      await tester.pumpAndSettle();
      final open = status == 'registered';
      expect(find.text('Pendiente de recepción'), open ? findsOneWidget : findsNothing);
      expect(find.text('Recibir'), open ? findsOneWidget : findsNothing);
      expect(find.textContaining('no registra recepción de muestras'),
        open ? findsNothing : findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('administración conserva contexto y cifras legibles',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      theme: temaVitalia(),
      home: const Scaffold(
        body: Column(children: [
          SilWorkspaceRoleLabel(
            label: 'Administrador',
            icon: Icons.admin_panel_settings_outlined,
          ),
          SilWorkspaceSummaryStat(
            icon: Icons.business_outlined,
            label: 'Laboratorios administrados',
            value: '2',
          ),
        ]),
      ),
    ));
    expect(find.text('Administrador'), findsOneWidget);
    expect(find.text('Laboratorios administrados'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('portada de paciente usa variante calmada accesible',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      theme: temaVitalia(),
      home: const Scaffold(
        body: SingleChildScrollView(child: PortalHeroSil(
          eyebrow: 'Tu espacio personal',
          title: 'Hola, Ana',
          subtitle: 'Tus informes publicados',
          calm: true,
          compact: true,
          showLaboratoryArt: false,
        )),
      ),
    ));
    expect(find.text('Hola, Ana'), findsOneWidget);
    expect(find.text('Tus informes publicados'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
