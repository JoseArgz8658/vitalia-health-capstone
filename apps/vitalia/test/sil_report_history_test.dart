import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vitalia_health/core/auth_api.dart';
import 'package:vitalia_health/core/tema_vitalia.dart';
import 'package:vitalia_health/features/laboratorio/paciente_informes_sil_page.dart';

const _mainSil = bool.fromEnvironment('VITALIA_SIL_MAIN_MODE');
const _email = 'historial@example.invalid';
const _lab = 'Laboratorio de Evaluación ' 'con un nombre largo';
const _otherLab = 'Laboratorio de Historial';

void main() {
  test('cliente real envía generación de informe por POST y rechaza rutas ajenas', () async {
    const lab = '11111111-1111-4111-8111-111111111111';
    const order = '22222222-2222-4222-8222-222222222222';
    final calls = <http.Request>[];
    http.Response ok(Object data) => http.Response(jsonEncode(data), 200,
      headers: {'content-type':'application/json'});
    final api = AuthApi(client: MockClient((request) async {
      if(request.url.path == '/api/auth/login') return ok({
        'token':'a' * 64, 'expiresAt':DateTime.now().add(const Duration(hours:1)).toIso8601String(),
      });
      if(request.url.path == '/api/auth/me') return ok({'user':{
        'id':lab,'role':'operador_laboratorio','email':_email,
      }});
      calls.add(request);
      return ok({'report':{'status':'report_attached'}});
    }));
    addTearDown(api.close);
    await api.login(_email,'clave-ficticia',mode:'operador_laboratorio');
    const path = '/labs/$lab/orders/$order/clinical/report';
    final body = <String,dynamic>{
      'authorizedProfessionalName':'Profesional de Prueba',
      'authorizationReference':'AUT-12345',
      'externallyAuthorizedAt':'2026-12-01T13:00:00Z',
      'patientMatchConfirmed':true,'resultsAuthorized':true,
    };
    final result = await api.silMainRequest(path,body:body);
    expect(result['report']['status'],'report_attached');
    expect(calls.single.method,'POST');
    expect(calls.single.url.path,'/api/sil/main$path');
    expect(calls.single.headers['authorization'],'Bearer ${'a' * 64}');
    expect(jsonDecode(calls.single.body),body);
    await expectLater(api.silMainRequest(path),throwsA(isA<AuthFailure>()));
    for(final invalid in ['$path?limit=1','$path/unknown',
      'https://externo.invalid$path','/labs/$lab/orders/invalid/clinical/report']){
      await expectLater(api.silMainRequest(invalid,body:body),throwsA(isA<AuthFailure>()));
    }
    expect(calls,hasLength(1));
  }, skip: !_mainSil);

  test('el cliente autoriza exclusivamente las rutas y filtros administrativos previstos', () async {
    const lab = '11111111-1111-4111-8111-111111111111';
    final requests = <http.Request>[];
    http.Response ok(Object value) => http.Response(jsonEncode(value), 200,
        headers: {'content-type':'application/json'});
    final api = AuthApi(baseUrl:'http://127.0.0.1:3000',
      client: MockClient((request) async {
        if(request.url.path == '/api/auth/login') return ok({
          'token':'a' * 64, 'expiresAt':DateTime.now().add(const Duration(hours:1)).toIso8601String(),
        });
        if(request.url.path == '/api/auth/me') return ok({'user':{
          'id':lab, 'role':'administrador', 'email':_email,
        }});
        requests.add(request);
        return ok({});
      }));
    addTearDown(api.close);
    await api.login(_email, 'clave-ficticia', mode:'administrador');
    await api.silMainRequest('/labs/$lab/sites', body:{'address':'Los Aromos 123'});
    await api.silMainRequest('/labs/$lab/staff/sites', body:{'mode':'all'});
    await api.silMainRequest('/labs/$lab/administrative-audit?action=site_created&actor=admin&days=7');
    await api.silMainRequest('/labs/$lab/patient-invitations/status?email=persona%40laboratorio.cl');
    expect(requests.map((r)=>r.method), ['POST','POST','GET','GET']);
    expect(requests[2].url.queryParameters, {'action':'site_created','actor':'admin','days':'7'});
    expect(requests[3].url.queryParameters, {'email':'persona@laboratorio.cl'});
    for (final path in [
      '/labs/$lab/sites/unknown',
      '/labs/$lab/sites/verify-address',
      '/labs/$lab/administrative-audit?email=otra',
      '/labs/$lab/patient-invitations/status',
      '/labs/$lab/patient-invitations/status?email=a&email=b',
      '/labs/$lab/patient-invitations/status?email=a&limit=1',
      'https://externo.invalid/labs/$lab/sites',
    ]) {
      await expectLater(api.silMainRequest(path), throwsA(isA<AuthFailure>()));
    }
    expect(requests, hasLength(4));
  }, skip: !_mainSil);

  test('consulta estado de invitación mediante ruta y filtro autorizados', () async {
    const lab = '11111111-1111-4111-8111-111111111111';
    final calls = <http.Request>[];
    http.Response ok(Object data) => http.Response(jsonEncode(data), 200,
      headers: {'content-type':'application/json'});
    final api = AuthApi(client: MockClient((request) async {
      if (request.url.path == '/api/auth/login') return ok({
        'token':'a' * 64, 'expiresAt':DateTime.now().add(const Duration(hours:1)).toIso8601String(),
      });
      if (request.url.path == '/api/auth/me') return ok({'user':{
        'id':lab,'role':'operador_laboratorio','email':_email,
      }});
      calls.add(request);
      return ok({'status':'pending'});
    }));
    addTearDown(api.close);
    await api.login(_email,'clave-ficticia',mode:'operador_laboratorio');
    final path = '/labs/$lab/patient-invitations/status';
    final result = await api.silMainRequest('$path?email=persona%40laboratorio.cl');
    expect(result['status'],'pending');
    expect(calls.single.method,'GET');
    expect(calls.single.url.queryParameters,{'email':'persona@laboratorio.cl'});
    for (final invalid in [path,'$path?email=a&email=b','$path?email=a&limit=1']) {
      await expectLater(api.silMainRequest(invalid),throwsA(isA<AuthFailure>()));
    }
    expect(calls,hasLength(1));
  }, skip: !_mainSil);

  testWidgets('historial SIL conserva filtros, pagina 54 informes y vuelve a mostrar el último',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final queries = <Map<String, String>>[];
    final data = List.generate(54, (index) => {
      'id': 'report-$index',
      'fileName': 'informe-$index.pdf',
      'orderNumber': 'VH-${(54-index).toString().padLeft(6, '0')}',
      'examNames': [if (index >= 50) 'Hemoglobina glicosilada' else 'Glicemia'],
      'issuingLaboratory': index >= 50 ? _otherLab : _lab,
      'publishedAt': '2026-11-20T12:00:00Z',
    });
    http.Response ok(Object value) => http.Response(jsonEncode(value), 200,
        headers: {'content-type': 'application/json'});
    final api = AuthApi(client: MockClient((request) async {
      final uri = request.url;
      switch (uri.path) {
        case '/api/auth/login':
          return ok({
            'token': 'a' * 64,
            'expiresAt': DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
          });
        case '/api/auth/me':
          return ok({'user': {'id': 'patient', 'role': 'paciente', 'email': _email}});
        case '/api/sil/main/patient/profile':
          return ok({'profile': {}});
        case '/api/sil/main/patient/reports':
          final query = uri.queryParameters;
          queries.add(query);
          final filtered = data.where((report) =>
              (query['laboratory'] == null || report['issuingLaboratory'] == query['laboratory']) &&
              (query['exam'] == null || (report['examNames'] as List).contains('Hemoglobina glicosilada')) &&
              (query['search'] == null || report['orderNumber'] == query['search'])).toList();
          return ok({
            'total': filtered.length,
            'reports': filtered.skip(int.parse(query['offset'] ?? '0'))
                .take(int.parse(query['limit'] ?? '50')).toList(),
            if (query.containsKey('facets')) 'filters': {
              'laboratories': [_lab, _otherLab],
              'exams': [
                {'code': 'glicemia', 'name': 'Glicemia'},
                {'code': 'hba1c', 'name': 'Hemoglobina glicosilada'},
              ],
            },
          });
        case '/api/sil/main/labs/11111111-1111-4111-8111-111111111111/orders':
          expect(uri.queryParameters['siteId'], '22222222-2222-4222-8222-222222222222');
          return ok({'orders': []});
        default:
          fail('Ruta inesperada: ${uri.path}');
      }
    }));
    addTearDown(api.close);
    await api.login(_email, 'clave-ficticia');
    await api.silMainRequest('/labs/11111111-1111-4111-8111-111111111111/orders'
        '?siteId=22222222-2222-4222-8222-222222222222');

    await tester.pumpWidget(MaterialApp(
      theme: temaVitalia(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: PacienteInformesSilPage(api: api, email: _email, onExpired: () {}, onLogout: () {}),
    ));
    await tester.pumpAndSettle();

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    await tap(find.text('Mis informes').last);
    expect(find.text('Último informe'), findsOneWidget);
    expect(find.text('Descargar PDF'), findsNWidgets(10));
    expect(find.text('54 informes · Página 1'), findsOneWidget);
    await tap(find.text('Página siguiente'));
    expect(queries.last['offset'], '10');
    expect(find.text('54 informes · Página 2'), findsOneWidget);
    final dropdowns = find.byType(DropdownButtonFormField<String>);
    expect(dropdowns, findsNothing);
    await tap(find.text('Filtros'));
    expect(dropdowns, findsWidgets);
    await tap(dropdowns.at(0));
    await tap(find.text('Últimos 90 días').last);
    await tap(dropdowns.at(1));
    await tap(find.text('Hemoglobina glicosilada').last);
    await tap(dropdowns.at(2));
    await tap(find.text(_otherLab).last);
    expect(queries.last, {
      'period': '90d', 'exam': 'hba1c', 'laboratory': _otherLab,
      'offset': '0', 'limit': '10',
    });
    expect(find.text('4 informes'), findsOneWidget);
    final search = find.byType(TextField).first;
    await tap(search);
    await tester.enterText(search, 'VH-999999');
    await tester.pumpAndSettle();
    expect(find.text('No encontramos informes que coincidan con tu búsqueda.'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, isNotNull);
    await tap(find.text('Limpiar filtros'));
    expect(queries.last, {'offset': '0', 'limit': '10'});
    expect(find.text('Último informe'), findsOneWidget);
    expect(find.text('54 informes · Página 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, skip: !_mainSil);
}
