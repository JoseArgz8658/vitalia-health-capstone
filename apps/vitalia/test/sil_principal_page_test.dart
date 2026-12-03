import 'package:vitalia_health/features/laboratorio/sil_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vitalia_health/core/auth_api.dart';
import 'package:vitalia_health/features/laboratorio/sil_principal_page.dart';
import 'package:vitalia_health/features/laboratorio/sil_workspace.dart';

class _StationApi extends AuthApi {
  final reviewActions=<Map<String,dynamic>>[];
  final staffMembershipActions=<Map<String,dynamic>>[];
  bool staffActive=true;
  bool staffReview=false;
  bool sitesForOperator=false;
  final operatorSiteActions=<Map<String,dynamic>>[];
  final operatorInvitations=<Map<String,dynamic>>[];
  final pendingCompletions=<Map<String,dynamic>>[];
  bool manualOrderCreated=false;
  static const newOrder='99999999-9999-4999-8999-999999999999';
  final savedProfiles=<Map<String,dynamic>>[];
  final pendingClosures=<Map<String,dynamic>>[];
  final requestPaths=<String>[];
  final orderQueries=<Map<String,String>>[];
  final patientQueries=<Map<String,String>>[];
  bool manyPatients=false;
  bool showPending=false;
  bool pendingWithoutDate=false;
  bool pendingWithoutIdentity=false;
  bool pendingUnreadable=false;
  bool expandedSummary=false;
  bool unavailableSummary=false;
  bool reviewPages=false;
  bool withSites=false;
  static const northSite = '44444444-4444-4444-8444-444444444444';
  static const allowedLab = '11111111-1111-4111-8111-111111111111';
  static const restrictedLab = '22222222-2222-4222-8222-222222222222';
  static const ownOrder = '33333333-3333-4333-8333-333333333333';
  static const otherOrder = '44444444-4444-4444-8444-444444444444';
  static const olderReviewOrder = '77777777-7777-4777-8777-777777777777';

  @override
  Future<Map<String, dynamic>> silMainRequest(
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final requestUri=Uri.parse(path);
    final requestPath=requestUri.path;
    requestPaths.add(requestPath);
    if (requestPath.endsWith('/orders')) orderQueries.add(requestUri.queryParameters);
    if (requestPath=='/labs/$allowedLab/orders' && body!=null){
      manualOrderCreated=true;
      return {'order':{'id':newOrder,'orderNumber':104,'status':'registered'}};
    }
    if (requestPath=='/labs/$allowedLab/orders/$newOrder/clinical'){
      return {'status':'registered','containers':[{'code':'edta','label':'Tubo EDTA'}]};
    }
    if (requestPath=='/labs/$allowedLab/summary') {
      if (unavailableSummary) throw StateError('Sin resumen de prueba');
      return {'summary': expandedSummary
        ? {
          'ordersTotal':104,'registered':20,'inReview':14,
          'published':70,'pendingRequests':8,
        }
        : {
          'ordersTotal':2,'registered':0,'inReview':2,
          'published':0,'pendingRequests':showPending?1:0,
        }};
    }
    if (requestPath=='/labs/$restrictedLab/summary') {
      return {'summary':{
        'ordersTotal':0,'registered':0,'inReview':0,
        'published':0,'pendingRequests':0,
      }};
    }
    if (reviewPages && requestPath=='/labs/$allowedLab/orders' &&
        requestUri.queryParameters['status']=='report_attached') {
      final offset=int.tryParse(requestUri.queryParameters['offset']??'0')??0;
      return offset==0
        ? {'orders':[
            {'id':ownOrder,'orderNumber':1,'status':'report_attached'},
            {'id':otherOrder,'orderNumber':2,'status':'report_attached'},
          ],'hasMore':true}
        : {'orders':[
            {'id':olderReviewOrder,'orderNumber':80,
              'status':'report_attached'},
          ],'hasMore':false};
    }
    if(requestPath=='/labs/$allowedLab/medical-requests/pending'){
      return {'pending':showPending?[{
        'id':'66666666-6666-4666-8666-666666666666',
        'fileName':'derivacion-ejemplo.pdf',
        'status':'pending',
        'extractionStatus':pendingUnreadable?'needs_ocr':'text_ready',
        'patientEmail':'prueba@example.invalid',
        'suggestions':{
          'suggestedDocumentReference':'SOL-2001',
          'suggestedPrescriberName':pendingWithoutIdentity||pendingUnreadable?null:'Persona Solicitante',
          'suggestedRequestDate':pendingWithoutDate||pendingWithoutIdentity||pendingUnreadable?null:'2024-01-01',
          'suggestedExams':pendingUnreadable?[]:[
            {'code':'glicemia','name':'Glicemia'},
            if(pendingWithoutIdentity) {'code':'hba1c','name':'Hemoglobina glicosilada (HbA1c)'},
          ],
          'suggestedPatient':pendingWithoutIdentity||pendingUnreadable?{}:{
            'fullName':'Ana Prueba','identifier':null,
            'birthDate':'1990-01-01','email':'prueba@example.invalid',
            'phone':null,'sex':null,
          },
        },
      }]:[]};
    }
    if(requestPath=='/labs/$allowedLab/medical-requests/pending/66666666-6666-4666-8666-666666666666/cancel'){
      pendingClosures.add(body??{});
      showPending=false;
      return {'pending':{'status':'cancelled'}};
    }
    if(requestPath=='/labs/$allowedLab/medical-requests/pending/66666666-6666-4666-8666-666666666666/complete'){
      pendingCompletions.add(body??{});
      return {'order':{'id':ownOrder},'pending':{'status':'completed'}};
    }
    if(requestPath=='/labs/$restrictedLab/medical-requests/pending'){
      return {'pending':[]};
    }
    if(requestPath=='/labs/$allowedLab/patients/$ownOrder/profile'){
      if(body!=null) savedProfiles.add(body);
      return {'email':'prueba@example.invalid','profile':null,'history':[]};
    }
    if(requestPath=='/labs/$allowedLab/patients'){
      patientQueries.add(requestUri.queryParameters);
      if(manyPatients){
        final offset=int.parse(requestUri.queryParameters['offset']??'0');
        final limit=int.parse(requestUri.queryParameters['limit']??'20');
        final term=(requestUri.queryParameters['search']??'').toLowerCase();
        final all=List.generate(125,(index){
          final number=index+1;
          return <String,dynamic>{
            'id':'88888888-8888-4888-8888-' + number.toString().padLeft(12,'0'),
            'email':'paciente' + number.toString() + '@example.invalid',
            'givenNames':'Paciente',
            'familyNames':number.toString(),
          };
        });
        final matches=all.where((patient)=>
            ((patient['givenNames'] as String)+' '+
             (patient['familyNames'] as String)+' '+
             (patient['email'] as String)).toLowerCase().contains(term)).toList();
        return {'patients':matches.skip(offset).take(limit).toList(),
          'hasMore':offset+limit<matches.length};
      }
      return {
        'patients':[
          {
            'id':ownOrder,
            'email':'prueba@example.invalid',
            'givenNames':'Ana',
            'familyNames':'Prueba',
          },
        ],
        'hasMore':false,
      };
    }
    if(requestPath=='/labs/$allowedLab/staff/membership' && body!=null){
      staffMembershipActions.add(body);
      staffActive=body['active']==true;
      if(!staffActive)staffReview=false;
      return {'membership':{'active':staffActive,
        'canReviewReports':staffReview}};
    }
    if(requestPath=='/labs/$allowedLab/staff/review-permission' && body!=null){
      reviewActions.add(body);
      return {'membership':{'canReviewReports':body['enabled']}};
    }
    if (requestPath=='/labs/$allowedLab/staff/sites' && body!=null) {
      operatorSiteActions.add(body);
      return {'membership':body};
    }
    if (requestPath=='/labs/$allowedLab/operator-invitations' && body!=null) {
      operatorInvitations.add(body);
      return {'invitation':{
        'code':'a' * 43,
        'email':body['email'],
      }};
    }
    if (requestPath.endsWith('/sites')) return {'sites':withSites ? [{'id':northSite,'name':'Sede Norte'}] : sitesForOperator
      ? [
          {'id':'66666666-6666-4666-8666-666666666666','name':'Sede Norte',
            'commune':'Santiago','active':true},
          {'id':'77777777-7777-4777-8777-777777777777','name':'Sede Sur',
            'commune':'Providencia','active':true},
        ] : []};
    return switch (requestPath) {
      '/labs' => {
        'laboratories': [
          {
            'id': allowedLab,
            'displayName': 'Laboratorio Norte',
            'canReviewReports': true,
            'siteAccessMode': 'all',
          },
          {
            'id': restrictedLab,
            'displayName': 'Laboratorio Sur',
            'canReviewReports': false,
          },
        ],
      },
      '/labs/$allowedLab/orders' => {
        'orders': [
          {
            'id': ownOrder,
            'orderNumber': 1,
            'status': 'report_attached',
          },
          {
            'id': otherOrder,
            'orderNumber': 2,
            'status': 'report_attached',
          },
        ],
      },
      '/labs/$allowedLab/staff' => {
        'staff':[
          {
            'accountId':'55555555-5555-4555-8555-555555555555',
            'email':'operador@laboratorio.invalid',
            'active':staffActive,
            'canReviewReports':staffReview,
            'siteAccessMode':sitesForOperator?'selected':'all',
            'siteIds':sitesForOperator
              ? ['66666666-6666-4666-8666-666666666666']:<String>[],
          },
        ],
      },
      '/labs/$restrictedLab/staff' => {'staff':[]},
      '/labs/$restrictedLab/orders' => {'orders': []},
      '/labs/$restrictedLab/patients' => {
        'patients': [
          {'id': ownOrder, 'email': 'prueba@example.invalid', 'givenNames': 'Ana', 'familyNames': 'Prueba'},
        ],
        'hasMore': false,
      },
      _ => throw StateError('Ruta inesperada: $path'),
    };
  }
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) =>
      widget is InputDecorator && widget.decoration.labelText == label,
);


Future<void> _selectSavedReferral(WidgetTester tester) async {
  final stored = find.text('Buscar derivación pendiente');
  await tester.ensureVisible(stored);
  await tester.tap(stored);
  await tester.pumpAndSettle();
  await tester.tap(find.textContaining('derivacion-ejemplo.pdf').last);
  await tester.pumpAndSettle();
}

Future<void> _findSavedReferralPatient(WidgetTester tester) async {
  final search = find.widgetWithText(FilledButton, 'Buscar paciente activado');
  await tester.ensureVisible(search);
  await tester.tap(search);
  await tester.pumpAndSettle();
}

void main() {

  testWidgets('Las estaciones mantienen navegación en Android', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final role in ['operador_laboratorio', 'administrador']) {
      final api = _StationApi();
      addTearDown(api.close);
      await tester.pumpWidget(MaterialApp(
        home: SilPrincipalPage(
          key: ValueKey(role),
          api: api,
          role: role,
          onExpired: () {},
          onLogout: () {},
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Abre Vitalia en un computador'), findsNothing);
      expect(api.requestPaths, contains('/labs'));
      expect(find.text(role == 'administrador'
          ? 'Administración de laboratorios' : 'Panel del laboratorio'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('se recupera un PDF pendiente y no se crea orden sin validación', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1000));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    final api=_StationApi()..showPending=true;
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home:SilPrincipalPage(
      api:api,role:'operador_laboratorio',
      onExpired:(){},onLogout:(){},
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton,'Recibir solicitud'));
    await tester.pumpAndSettle();
    expect(find.text('Guardar derivación pendiente'), findsNothing);
    expect(find.text('Buscar paciente activado'), findsNothing);
    final submit = find.widgetWithText(FilledButton, 'Crear orden con solicitud');
    expect(submit, findsNothing);
    await _selectSavedReferral(tester);
    expect(find.text('Documento procesado'), findsOneWidget);
    expect(find.text('Documento procesado parcialmente'), findsOneWidget);
    expect(find.text('1 examen identificado.'), findsOneWidget);
    expect(find.text('3 de 6 datos identificatorios encontrados.'), findsOneWidget);
    expect(find.text('Datos identificatorios sugeridos por el PDF'), findsOneWidget);
    expect(find.text('Ana Prueba'), findsNothing);
    await tester.ensureVisible(find.text('Datos identificatorios sugeridos por el PDF'));
    await tester.tap(find.text('Datos identificatorios sugeridos por el PDF'));
    await tester.pumpAndSettle();
    expect(find.text('Ana Prueba'), findsOneWidget);
    expect(find.text('Descargar derivación pendiente original'), findsOneWidget);
    expect(submit, findsNothing);
    final invite = find.widgetWithText(OutlinedButton, 'Emitir invitación de paciente');
    expect(invite, findsNothing);
    await tester.ensureVisible(find.text('Invitar a un paciente nuevo'));
    await tester.tap(find.text('Invitar a un paciente nuevo'));
    await tester.pumpAndSettle();
    expect(tester.widget<OutlinedButton>(invite).onPressed, isNull,
      reason: 'Antes de invitar debe cotejarse la identidad.');
    await _findSavedReferralPatient(tester);
    expect(find.text('Referencia de solicitud'), findsNothing);
    final date = find.widgetWithText(TextField, 'Fecha de solicitud médica (DD/MM/AAAA)');
    expect(tester.widget<TextField>(date).controller!.text, '01/01/2024');
    expect(tester.widget<FilledButton>(submit).onPressed, isNull,
      reason: 'La cuenta está activa, pero aún falta cotejar el PDF.');
    expect(api.pendingCompletions, isEmpty);
    final profileButton = find.text('Completar ficha del paciente');
    await tester.ensureVisible(profileButton);
    await tester.tap(profileButton);
    // The station remains busy while the admission dialog is open.
    // Its indeterminate progress indicator schedules frames until save/cancel.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Ficha e identidad'), findsOneWidget);
    expect(find.text('Nombre en el PDF: Ana Prueba'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'Ana'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'Prueba'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, '1990-01-01'), findsOneWidget);
    final save = find.widgetWithText(FilledButton, 'Guardar y verificar');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    final confirm = find.text('Confirmo el cotejo presencial del documento y los datos de esta persona.');
    await tester.ensureVisible(confirm);
    await tester.tap(confirm);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(api.savedProfiles.single['identityConfirmed'], true);
    expect(api.savedProfiles.single['reason'], 'initial_admission');
    expect(api.savedProfiles.single['profile']['firstName'], 'Ana');
    expect(api.savedProfiles.single['profile']['firstSurname'], 'Prueba');
    expect(api.savedProfiles.single['profile']['birthDate'], '1990-01-01');
    expect(api.pendingCompletions, isEmpty);
    // Fechas inexistentes no deben llegar a PostgreSQL aunque el operador
    // haya confirmado las dos casillas.
    await tester.ensureVisible(date);
    await tester.enterText(date, '2026-02-30');
    await tester.pumpAndSettle();
    for (final label in [
      'Identidad del paciente contrastada',
      'Revisé el contenido del PDF original',
    ]) {
      final check = find.text(label);
      await tester.ensureVisible(check);
      await tester.tap(check);
      await tester.pumpAndSettle();
    }
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    expect(find.textContaining('Indica una fecha válida de solicitud'), findsOneWidget);
    expect(api.pendingCompletions, isEmpty);
    await tester.ensureVisible(date);
    await tester.enterText(date, '2024-01-01');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    final review = find.text('Revisé el contenido del PDF original');
    await tester.ensureVisible(review);
    await tester.tap(review);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(submit).onPressed, isNotNull);
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(api.pendingCompletions.single['requestDate'], '2024-01-01');
    expect(tester.takeException(),isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('operador cierra derivación con motivo y doble confirmación',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1000));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    final api=_StationApi()..showPending=true;
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home:SilPrincipalPage(
      api:api,role:'operador_laboratorio',
      onExpired:(){},onLogout:(){},
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton,'Recibir solicitud'));
    await tester.pumpAndSettle();
    await _selectSavedReferral(tester);
    final close=find.text('Cerrar derivación pendiente');
    await tester.ensureVisible(close);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.text('Motivo de cierre'),findsOneWidget);
    expect(api.pendingClosures,isEmpty);
    await tester.tap(find.text('Documento ilegible o incompleto'));
    await tester.pumpAndSettle();
    expect(find.text('¿Cerrar esta derivación pendiente?'),findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(api.pendingClosures,isEmpty);
    await tester.ensureVisible(close);
    await tester.tap(close);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Documento ilegible o incompleto'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirmar cierre'));
    await tester.pumpAndSettle();
    expect(api.pendingClosures,[{'reason':'unreadable_document'}]);
    expect(api.pendingCompletions,isEmpty);
    expect(find.textContaining('No se creó ninguna orden'),findsOneWidget);
    expect(find.text('Cerrar derivación pendiente'),findsNothing);
    expect(tester.takeException(),isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('resumen diferencia PDF sin identidad y PDF sin texto', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1000));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    for (final unreadable in [false, true]) {
      final api=_StationApi()..showPending=true..pendingWithoutIdentity=true
        ..pendingUnreadable=unreadable;
      addTearDown(api.close);
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(unreadable),
        home: SilPrincipalPage(
          api:api,role:'operador_laboratorio',
          onExpired:(){},onLogout:(){},
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton,'Recibir solicitud'));
      await tester.pumpAndSettle();
      await _selectSavedReferral(tester);
      if (unreadable) {
        expect(find.text('Lectura sin texto utilizable'), findsOneWidget);
        expect(find.text('Documento procesado'), findsNothing);
      } else {
        expect(find.text('Documento procesado'), findsOneWidget);
        expect(find.text('2 exámenes identificados.'), findsOneWidget);
        expect(find.text('No se encontraron datos identificatorios del paciente.'), findsOneWidget);
        expect(find.textContaining('No detectados: Nombre completo, RUT/RUN'), findsOneWidget);
        expect(find.text('La fecha de hoy es una sugerencia, no un dato del PDF.'), findsOneWidget);
      }
      expect(find.text('Datos identificatorios sugeridos por el PDF'), findsNothing);
      expect(api.pendingCompletions, isEmpty);
      expect(tester.takeException(), isNull);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('fecha médica propone hoy cuando el PDF pendiente carece de fecha legible', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1000));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    final api=_StationApi()..showPending=true..pendingWithoutDate=true;
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home:SilPrincipalPage(
      api:api,role:'operador_laboratorio',
      onExpired:(){},onLogout:(){},
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton,'Recibir solicitud'));
    await tester.pumpAndSettle();
    await _selectSavedReferral(tester);
    await _findSavedReferralPatient(tester);
    final date=find.byWidgetPredicate((widget)=>widget is TextField &&
      widget.decoration?.labelText=='Fecha de solicitud médica (DD/MM/AAAA)');
    final today=DateTime.now().toIso8601String().substring(0,10).split('-').reversed.join('/');
    expect(tester.widget<TextField>(date).controller!.text,today);
    expect(find.text('Referencia de solicitud'),findsNothing);
    expect(find.textContaining('Vitalia lo asigna automáticamente'),findsOneWidget);
    expect(tester.takeException(),isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('desde derivación permite localizar paciente activado sin escribir UUID', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api=_StationApi()..showPending=true;
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      home:SilPrincipalPage(
        api:api,role:'operador_laboratorio',
        onExpired:(){},onLogout:(){},
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(),isNull);

    final requests=find.widgetWithText(TextButton,'Recibir solicitud');
    await tester.ensureVisible(requests);
    await tester.tap(requests);
    await tester.pumpAndSettle();

    expect(find.text('Buscar paciente activado'), findsNothing);
    await _selectSavedReferral(tester);
    await _findSavedReferralPatient(tester);
    expect(find.textContaining('Cuenta activada y vinculada'),findsOneWidget);
    // El identificador técnico queda en el estado del programa, no en el formulario.
    expect(find.text('3. Revisar la solicitud y los exámenes'), findsOneWidget);
    expect(find.text('Seleccionar paciente por identificador (avanzado)'), findsNothing);
    expect(find.text('UUID del paciente vinculado'), findsNothing);
    expect(tester.takeException(),isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('órdenes manuales buscan y seleccionan una cuenta sin identificadores técnicos', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1050));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    final api = _StationApi();
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home: SilPrincipalPage(
      api: api, role: 'operador_laboratorio',
      onExpired: (){}, onLogout: (){},
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton,'Órdenes'));
    await tester.pumpAndSettle();
    final expansion = find.text('Crear orden sin derivación PDF');
    await tester.ensureVisible(expansion);
    await tester.tap(expansion);
    await tester.pumpAndSettle();

    expect(find.text('UUID del paciente vinculado'), findsNothing);
    final oldSelector = find.byWidgetPredicate((widget) =>
        widget is DropdownButtonFormField<String> &&
        widget.decoration.labelText == 'Paciente con cuenta activada');
    expect(oldSelector, findsNothing);
    final open=find.widgetWithText(OutlinedButton,'Buscar y seleccionar paciente');
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text('Seleccionar paciente'), findsOneWidget);
    expect(api.patientQueries, isEmpty,
        reason:'Abrir el selector no descarga el directorio completo.');

    final input=find.byWidgetPredicate((widget)=>
        widget is TextField &&
        widget.decoration?.labelText == 'Nombre o correo del paciente');
    await tester.enterText(input,'prueba');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton,'Buscar'));
    await tester.pumpAndSettle();
    expect(api.patientQueries.single['limit'],'20');
    expect(api.patientQueries.single['search'],'prueba');
    expect(find.text('Ana Prueba'),findsOneWidget);
    await tester.tap(find.text('Ana Prueba'));
    await tester.pumpAndSettle();
    expect(find.text('Cambiar paciente'), findsOneWidget);
    expect(find.text('Ana Prueba'),findsOneWidget);
    expect(find.text('prueba@example.invalid'),findsOneWidget);
    final register=find.text('Registrar orden');
    await tester.ensureVisible(register);
    await tester.tap(register);
    await tester.pumpAndSettle();
    expect(api.manualOrderCreated,true);
    final next=find.text('Continuar con muestras y resultados');
    expect(next,findsOneWidget);
    await tester.ensureVisible(next);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(api.requestPaths,contains('/labs/${_StationApi.allowedLab}/orders/${_StationApi.newOrder}/clinical'));
    expect(find.text('Orden activa · Muestras por registrar'),findsOneWidget);
    expect(tester.takeException(),isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('selector móvil busca entre 125 pacientes con páginas de veinte', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    final api=_StationApi()..manyPatients=true;
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home:SilPrincipalPage(
      api:api,role:'operador_laboratorio',onExpired:(){},onLogout:(){},
    )));
    await tester.pumpAndSettle();
    final orders=find.text('Órdenes');
    await tester.ensureVisible(orders.first);
    await tester.tap(orders.first);
    await tester.pumpAndSettle();
    final expansion=find.text('Crear orden sin derivación PDF');
    await tester.ensureVisible(expansion.first);
    await tester.tap(expansion.first);
    await tester.pumpAndSettle();
    final open=find.widgetWithText(OutlinedButton,'Buscar y seleccionar paciente');
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();

    final input=find.byWidgetPredicate((w)=>
        w is TextField && w.decoration?.labelText=='Nombre o correo del paciente');
    await tester.enterText(input,'paciente');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton,'Buscar'));
    await tester.pumpAndSettle();
    expect(api.patientQueries.last['limit'],'20');
    expect(api.patientQueries.last['offset'],'0');
    expect(find.text('Resultados 1–20'),findsOneWidget);

    final next=find.widgetWithText(OutlinedButton,'Siguiente');
    await tester.ensureVisible(next);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(api.patientQueries.last['offset'],'20');
    expect(find.text('Resultados 21–40'),findsOneWidget);
    final selected=find.text('Paciente 21');
    await tester.ensureVisible(selected);
    await tester.tap(selected);
    await tester.pumpAndSettle();
    expect(find.text('Paciente 21'),findsOneWidget);
    expect(find.text('paciente21@example.invalid'),findsOneWidget);
    expect(find.text('UUID del paciente vinculado'),findsNothing);
    expect(tester.takeException(),isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('panel usa totales completos sin confundirlos con las últimas órdenes', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api=_StationApi()..expandedSummary=true;
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home:SilPrincipalPage(
      api:api,role:'operador_laboratorio',onExpired:(){},onLogout:(){},
    )));
    await tester.pumpAndSettle();

    expect(find.text('104'),findsWidgets);
    expect(find.text('70'),findsOneWidget);
    expect(find.text('14'),findsWidgets);
    expect(find.text('Total de órdenes'), findsOneWidget);
    expect(find.text('Accesos rápidos'), findsNothing);
    expect(find.byKey(const ValueKey('sil-summary-full')), findsOneWidget);
    expect(find.text('Revisión y publicación (14)'),findsOneWidget);
    final tabs = [
      'Resumen', 'Pacientes', 'Recibir solicitud', 'Órdenes',
      'Muestras y resultados', 'Revisión y publicación (14)',
    ];
    final tabPositions = tabs.map((label) =>
      tester.getTopLeft(find.widgetWithText(TextButton, label).first).dx).toList();
    expect(tabPositions, orderedEquals([...tabPositions]..sort()));

    final lab=_field('Laboratorio');
    await tester.ensureVisible(lab);
    await tester.tap(lab);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Laboratorio Sur').last);
    await tester.pumpAndSettle();
    expect(find.text('104'),findsNothing,
      reason:'Nunca mostrar cifras del laboratorio anterior.');
    expect(find.text('0'),findsWidgets);
    final reports = find.widgetWithText(TextButton, 'Informes');
    expect(reports, findsOneWidget);
    await tester.ensureVisible(reports);
    await tester.tap(reports);
    await tester.pumpAndSettle();
    final upload = find.text('Cargar informe para revisión');
    expect(upload, findsOneWidget);
    await tester.ensureVisible(upload);
    await tester.tap(upload);
    await tester.pumpAndSettle();
    expect(find.text('Buscar órdenes disponibles'), findsOneWidget);
    expect(find.text('Informes pendientes'), findsNothing);
    expect(find.text('Publicar informe'), findsNothing);
    expect(tester.takeException(),isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('si falla resumen muestra alcance parcial en vez de fingir totales', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api=_StationApi()..unavailableSummary=true;
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home:SilPrincipalPage(
      api:api,role:'operador_laboratorio',onExpired:(){},onLogout:(){},
    )));
    await tester.pumpAndSettle();
    expect(find.text('Cifras parciales de los registros recientes cargados.'),
      findsOneWidget);
    expect(find.byKey(const ValueKey('sil-summary-full')), findsNothing);
    expect(find.byKey(const ValueKey('sil-summary-recent')), findsOneWidget);
    expect(tester.takeException(),isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('administrador confirma suspensión y reactivación por laboratorio',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1000));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    final api=_StationApi();
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home:SilPrincipalPage(
      api:api,role:'administrador',onExpired:(){},onLogout:(){},
    )));
    await tester.pumpAndSettle();
    final operators=find.widgetWithText(TextButton,'Operadores y permisos');
    await tester.ensureVisible(operators);
    await tester.tap(operators);
    await tester.pumpAndSettle();
    final menu=find.byTooltip('Administrar acceso al laboratorio');
    await tester.ensureVisible(menu);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Suspender acceso').last);
    await tester.pumpAndSettle();
    expect(find.text('¿Suspender acceso?'),findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(api.staffMembershipActions,isEmpty);
    await tester.ensureVisible(menu);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Suspender acceso').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirmar suspensión'));
    await tester.pumpAndSettle();
    expect(api.staffMembershipActions,[{
      'accountId':'55555555-5555-4555-8555-555555555555',
      'active':false,
    }]);
    expect(find.text('Desactivada'),findsOneWidget);
    await tester.ensureVisible(menu);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reactivar acceso').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirmar reactivación'));
    await tester.pumpAndSettle();
    expect(api.staffMembershipActions.last['active'],true);
    expect(find.text('Activa'),findsWidgets);
    expect(tester.takeException(),isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('administración en una ventana estrecha abre y cancela formularios desde el directorio', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _StationApi();
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home: SilPrincipalPage(
      api: api, role: 'administrador', onExpired: () {}, onLogout: () {},
    )));
    await tester.pumpAndSettle();

    expect(find.text('Administración de laboratorios'), findsOneWidget);
    expect(find.text('Nombre del laboratorio'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Registrar laboratorio'));
    await tester.pumpAndSettle();
    expect(find.text('Nombre del laboratorio'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
    await tester.pumpAndSettle();

    final operators = find.widgetWithText(TextButton, 'Operadores y permisos');
    await tester.ensureVisible(operators);
    await tester.tap(operators);
    await tester.pumpAndSettle();
    expect(find.text('operador@laboratorio.invalid'), findsOneWidget);
    expect(find.text('Correo del operador'), findsNothing);
    final invite = find.widgetWithText(FilledButton, 'Agregar operador');
    await tester.ensureVisible(invite);
    await tester.tap(invite);
    await tester.pumpAndSettle();
    expect(find.text('Correo del operador'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));


  testWidgets('administrador asigna dos sedes y confirma el alcance en la API', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api=_StationApi()..sitesForOperator=true;
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home: SilPrincipalPage(
      api:api,role:'administrador',onExpired:(){},onLogout:(){},
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton,'Operadores y permisos'));
    await tester.pumpAndSettle();
    final edit=find.widgetWithText(OutlinedButton,'Asignar sedes').first;
    await tester.ensureVisible(edit);
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(find.text('Solo sedes seleccionadas'),findsOneWidget);
    final second=find.widgetWithText(CheckboxListTile,'Sede Sur');
    await tester.ensureVisible(second);
    await tester.tap(second);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton,'Guardar asignación'));
    await tester.pumpAndSettle();
    expect(api.operatorSiteActions,hasLength(1));
    expect(api.operatorSiteActions.single['siteAccess'],{
      'mode':'selected',
      'siteIds':[
        '66666666-6666-4666-8666-666666666666',
        '77777777-7777-4777-8777-777777777777',
      ],
    });
    expect(tester.takeException(),isNull);
  },variant:TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('administración en escritorio prioriza navegación y contenido ancho',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _StationApi();
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home: SilPrincipalPage(
      api: api, role: 'administrador', onExpired: () {}, onLogout: () {},
    )));
    await tester.pumpAndSettle();

    expect(find.byType(SilWorkspaceTopNavigation), findsOneWidget);
    expect(find.byType(SilWorkspaceSidebar), findsNothing);
    expect(find.text('Administración de laboratorios'), findsOneWidget);
    expect(find.text('Accesos de administración'), findsOneWidget);
    expect(find.text('Laboratorios registrados'), findsOneWidget);
    expect(find.text('Gestionar operadores'), findsOneWidget);
    expect(tester.takeException(), isNull);
  },variant:TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('actividad reúne métricas, sedes y auditoría visible',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1380, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _StationApi();
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home: SilPrincipalPage(
      api: api, role: 'administrador', onExpired: () {}, onLogout: () {},
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Actividad'));
    await tester.pumpAndSettle();
    expect(find.text('Actividad del laboratorio'), findsOneWidget);
    expect(find.text('Estado administrativo'), findsOneWidget);
    expect(find.text('Auditoría administrativa'), findsOneWidget);
    expect(find.text('Permisos de revisión'), findsOneWidget);
    expect(tester.takeException(), isNull);
  },variant:TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('administración muestra operadores y autoriza revisión desde un botón', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1000));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    final api=_StationApi();
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      home:SilPrincipalPage(
        api:api,role:'administrador',onExpired:(){},onLogout:(){},
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(),isNull);
    // Un único panel administrativo en el SIL principal.
    expect(find.byTooltip('Abrir módulo original de Vitalia'),findsNothing);
    expect(find.text('Administración de laboratorios'),findsOneWidget);
    expect(find.text('Registrar laboratorio'),findsWidgets);
    expect(find.byType(NavigationRail),findsNothing);
    // La gestión de personas tiene una pestaña propia, sin perder sus acciones.
    await tester.tap(find.widgetWithText(TextButton,'Operadores y permisos'));
    await tester.pumpAndSettle();
    expect(find.text('Directorio de operadores'),findsOneWidget);
    expect(find.text('operador@laboratorio.invalid'),findsOneWidget);
    final authorize=find.widgetWithText(OutlinedButton,'Autorizar revisión');
    await tester.ensureVisible(authorize);
    await tester.tap(authorize);
    await tester.pumpAndSettle();
    expect(api.reviewActions, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, 'Confirmar permiso'));
    await tester.pumpAndSettle();
    expect(api.reviewActions,[
      {
        'accountId':'55555555-5555-4555-8555-555555555555',
        'enabled':true,
      }
    ]);
    await tester.tap(find.widgetWithText(TextButton,'Actividad'));
    await tester.pumpAndSettle();
    expect(find.text('Estado administrativo'),findsOneWidget);
    expect(find.text('Ver auditoría administrativa'),findsOneWidget);
    expect(find.text('Gestión de órdenes'),findsNothing);
    expect(tester.widget<Text>(find.byKey(const ValueKey('sil-admin-metric-Operadores asociados'))).data, '1');

    final laboratory = _field('Laboratorio');
    await tester.ensureVisible(laboratory);
    await tester.tap(laboratory);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Laboratorio Sur').last);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(const ValueKey('sil-admin-metric-Operadores asociados'))).data, '0');

    await tester.tap(find.widgetWithText(TextButton, 'Operadores y permisos'));
    await tester.pumpAndSettle();
    expect(find.text('operador@laboratorio.invalid'), findsNothing);
    expect(find.textContaining('Todavía no hay operadores vinculados'),
      findsOneWidget);
    expect(api.requestPaths, containsAllInOrder([
      '/labs/${_StationApi.allowedLab}/staff',
      '/labs/${_StationApi.restrictedLab}/staff',
    ]));
    final clinicalRequests = api.requestPaths.where((path) =>
      path.endsWith('/orders') || path.endsWith('/medical-requests/pending'));
    expect(clinicalRequests, isEmpty,
      reason: 'El panel administrativo solo necesita información del personal.');
    expect(tester.takeException(),isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('revisión encuentra informes antiguos con paginación y borra confirmaciones', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api=_StationApi()..reviewPages=true;
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home:SilPrincipalPage(
      api:api,role:'operador_laboratorio',
      onExpired:(){},onLogout:(){},
    )));
    await tester.pumpAndSettle();

    final ordersTab=find.widgetWithText(TextButton, 'Órdenes');
    await tester.ensureVisible(ordersTab);
    await tester.tap(ordersTab);
    await tester.pumpAndSettle();
    expect(find.text('Cargar informe para revisión'), findsNothing);
    expect(find.text('Crear orden sin derivación PDF'), findsOneWidget);
    final reviewTab=find.text('Revisión y publicación (2)');
    await tester.ensureVisible(reviewTab);
    await tester.tap(reviewTab);
    await tester.pumpAndSettle();

    expect(find.text('Cargar informe para revisión'), findsOneWidget);
    expect(find.text('Crear orden sin derivación PDF'), findsNothing);
    Finder row(String id) => find.byKey(ValueKey('sil-review-order-$id'));
    expect(row(_StationApi.ownOrder), findsOneWidget);
    expect(row(_StationApi.otherOrder), findsOneWidget);
    expect(find.text('Página 1'),findsOneWidget);
    final publish=find.widgetWithText(FilledButton,'Publicar informe');
    expect(publish, findsNothing);

    final next=find.widgetWithText(OutlinedButton,'Revisiones siguientes');
    await tester.ensureVisible(next);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('Página 2'),findsOneWidget);
    final older = row(_StationApi.olderReviewOrder);
    expect(older, findsOneWidget);
    await tester.ensureVisible(older);
    await tester.tap(find.descendant(of: older, matching: find.text('Abrir revisión')));
    await tester.pumpAndSettle();
    expect(find.text('Descargar PDF para revisión'), findsOneWidget);
    expect(publish, findsNothing, reason: 'Se requiere descargar el original.');
    expect(find.text('Confirmo que revisé el PDF y su autorización externa'), findsNothing);

    final previous=find.widgetWithText(OutlinedButton,'Revisiones anteriores');
    await tester.ensureVisible(previous);
    await tester.tap(previous);
    await tester.pumpAndSettle();
    expect(find.text('Página 1'),findsOneWidget);
    expect(find.text('Descargar PDF para revisión'), findsNothing,
      reason: 'El informe seleccionado no debe persistir al cambiar de página.');
    expect(publish, findsNothing);
    expect(tester.takeException(),isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('perfil móvil explica la revisión y las sedes de cada laboratorio', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _StationApi()..withSites = true;
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home: SilPrincipalPage(
      api: api,
      role: 'operador_laboratorio',
      email: 'operador@example.invalid',
      onExpired: () {},
      onLogout: () {},
    )));
    await tester.pumpAndSettle();
    Future<void> openProfile() async {
      await tester.tap(find.byTooltip('Mi perfil y permisos'));
      await tester.pumpAndSettle();
    }
    await openProfile();
    final dialog = find.byType(AlertDialog);
    expect(find.descendant(of: dialog, matching: find.byWidgetPredicate((widget) =>
      widget is SelectableText && widget.data == 'operador@example.invalid')), findsOneWidget);
    expect(find.descendant(of: dialog, matching: find.text('• Sede Norte')), findsOneWidget);
    expect(find.text('Acceso a todas las sedes activas'), findsOneWidget);
    expect(find.text('Revisión y publicación habilitadas'), findsOneWidget);
    await tester.tap(find.text('Cerrar'));
    await tester.pumpAndSettle();
    final selector = find.byType(DropdownButtonFormField<String>).first;
    await tester.ensureVisible(selector);
    await tester.tap(selector);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Laboratorio Sur').last);
    await tester.pumpAndSettle();
    await openProfile();
    expect(find.text('Revisión y publicación sin permiso'), findsOneWidget);
    expect(find.text('Solicita autorización al administrador de este laboratorio.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('órdenes y revisión filtran por sede sobre los datos del laboratorio', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1366, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _StationApi()..withSites = true;
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(home: SilPrincipalPage(
      api: api,
      role: 'operador_laboratorio',
      onExpired: () {},
      onLogout: () {},
    )));
    await tester.pumpAndSettle();
    expect(find.text('Mi perfil y permisos'), findsOneWidget,
      reason: 'En escritorio los permisos deben tener un acceso visible.');
    expect(find.widgetWithText(TextButton, 'Mi perfil y permisos'), findsOneWidget);
    for (final (tab, limit) in [('Órdenes', '10'), ('Revisión y publicación (2)', '8')]) {
      final destination = find.widgetWithText(TextButton, tab);
      await tester.ensureVisible(destination);
      await tester.tap(destination);
      await tester.pumpAndSettle();
      final site = _field('Sede');
      await tester.ensureVisible(site);
      await tester.tap(site);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sede Norte').last);
      await tester.pumpAndSettle();
      final query = api.orderQueries.last;
      expect(query['siteId'], _StationApi.northSite);
      expect(query['limit'], limit);
      expect(query['offset'], '0');
    }
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  for (final width in [320.0, 390.0, 1366.0, 1920.0]) {
    testWidgets('revisión incluye los informes propios del laboratorio a ${width.toInt()} px', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final api = _StationApi();
      addTearDown(api.close);

      await tester.pumpWidget(MaterialApp(
        home: SilPrincipalPage(
          api: api,
          role: 'operador_laboratorio',
          onExpired: () {},
          onLogout: () {},
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('Panel del laboratorio'), findsOneWidget);
      final reviewTab = find.text('Revisión y publicación (2)');
      await tester.ensureVisible(reviewTab);
      await tester.tap(reviewTab);
      await tester.pumpAndSettle();
      Finder row(String id) => find.byKey(ValueKey('sil-review-order-$id'));
      final review = row(_StationApi.ownOrder);
      expect(review, findsOneWidget);
      expect(row(_StationApi.otherOrder), findsOneWidget);
      final reviewButton = find.widgetWithText(FilledButton, 'Publicar informe');
      expect(reviewButton, findsNothing);

      final laboratory = _field('Laboratorio');
      await tester.ensureVisible(laboratory);
      await tester.tap(laboratory);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Laboratorio Sur').last);
      await tester.pumpAndSettle();
      expect(review, findsNothing);
      expect(reviewButton, findsNothing);
      final patientsTab = find.text('Pacientes');
      await tester.ensureVisible(patientsTab);
      await tester.tap(patientsTab);
      await tester.pumpAndSettle();
      expect(find.text('Directorio de pacientes'), findsOneWidget);
      expect(find.text('Ana Prueba'), findsOneWidget);
      expect(find.text('Registrar y enviar invitación'), findsNothing);
      await tester.ensureVisible(find.text('Registrar acceso sin orden médica'));
      await tester.tap(find.text('Registrar acceso sin orden médica'));
      await tester.pumpAndSettle();
      expect(find.text('Registrar y enviar invitación'), findsOneWidget);
      expect(find.text('Folio del registro interno'), findsNothing);
      expect(find.text('Método de verificación'), findsOneWidget);
      expect(find.text('Vitalia generará el folio de admisión automáticamente al confirmar la identidad.'), findsOneWidget);
      final requests = find.widgetWithText(TextButton, 'Recibir solicitud');
      await tester.ensureVisible(requests);
      await tester.tap(requests);
      await tester.pumpAndSettle();
      expect(find.text('Extraer datos del PDF'), findsNothing);
      expect(find.text('Crear orden con solicitud'), findsNothing);
      final linkOrder = find.widgetWithText(SwitchListTile, 'Vincular a una orden existente');
      await tester.ensureVisible(linkOrder);
      await tester.tap(linkOrder);
      await tester.pumpAndSettle();
      expect(find.text('Registrar solicitud'), findsNothing);
      final clinicalTab = find.widgetWithText(TextButton, 'Muestras y resultados');
      await tester.ensureVisible(clinicalTab);
      await tester.tap(clinicalTab);
      await tester.pumpAndSettle();
      expect(find.text('Buscar orden para muestras y resultados'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  }
}
