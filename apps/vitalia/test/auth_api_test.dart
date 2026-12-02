import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vitalia_health/core/auth_api.dart';

void main() {
  test('SIL HTTPS usa API del mismo origen aunque la compilación omita SAME_ORIGIN', () {
    final result = vitaliaApiBaseForOrigin(
      page: Uri.parse('https://laboratorio.tail.example.ts.net/#/informes'),
      silMain: true,
      sameOrigin: false,
      configured: 'http://127.0.0.1:3000',
    );
    expect(result.toString(), 'https://laboratorio.tail.example.ts.net');
  });

  test('Flutter local HTTP conserva API de desarrollo sin proxy', () {
    final result = vitaliaApiBaseForOrigin(
      page: Uri.parse('http://localhost:51234/#/informes'),
      silMain: true,
      sameOrigin: false,
      configured: 'http://127.0.0.1:3000',
    );
    expect(result.toString(), 'http://127.0.0.1:3000');
  });

  test('configuración de mismo origen usa proxy web Nginx', () {
    final result = vitaliaApiBaseForOrigin(
      page: Uri.parse('http://127.0.0.1:5173/'),
      silMain: true,
      sameOrigin: true,
      configured: 'http://127.0.0.1:3000',
    );
    expect(result.toString(), 'http://127.0.0.1:5173');
  });

  test('registro informa validación del servidor sin revelar la cuenta', () async {
    final api = AuthApi(
      baseUrl: 'http://127.0.0.1:3000',
      client: MockClient((_) async => http.Response('{"error":{"code":"INVALID_REGISTRATION"}}', 400)),
    );
    await expectLater(
      api.register('paciente@example.invalid', 'contraseña-larga'),
      throwsA(isA<AuthFailure>().having(
        (error) => error.message, 'message',
        contains('mínimo 12 caracteres'),
      )),
    );
    api.close();
  });

  test('registro informa rechazo de correo no autorizado', () async {
    final api = AuthApi(
      client: MockClient((_) async => http.Response(
        '{"error":{"code":"EVALUATION_EMAIL_REQUIRED"}}',
        400,
      )),
    );
    addTearDown(api.close);
    await expectLater(
      api.register('prueba@example.com', 'contraseña-larga'),
      throwsA(isA<AuthFailure>().having(
        (error) => error.message, 'message', contains('Solicita una invitación al laboratorio'),
      )),
    );
  });

  test('registro público distingue solicitud del código de confirmación', () async {
    final requests = <Map<String, dynamic>>[];
    final api = AuthApi(
      client: MockClient((request) async {
        expect(request.url.path, '/api/auth/register');
        requests.add(jsonDecode(request.body) as Map<String,dynamic>);
        return switch (requests.length) {
          1 => http.Response('{"verificationRequired":true}', 202),
          2 => http.Response('{"error":{"code":"REGISTRATION_CODE_INVALID"}}', 422),
          _ => http.Response('{"message":"Solicitud de registro procesada."}', 202),
        };
      }),
    );
    addTearDown(api.close);
    const email = 'registro@laboratorio.cl';
    const password = 'contraseña-larga';
    await expectLater(api.register(email,password),
      throwsA(isA<RegistrationVerificationRequired>()));
    expect(requests.single, {'email':email,'password':password});
    await expectLater(api.completeRegistration(email,password,'00000000'),
      throwsA(isA<AuthFailure>().having((e)=>e.status,'status',422)));
    await api.completeRegistration(email,password,'12345678');
    expect(requests.last, {'email':email,'password':password,'verificationCode':'12345678'});
    expect(api.hasSession,isFalse);
  });

  test('registro descarta un 200 inesperado del proxy', () async {
    final api = AuthApi(
      client: MockClient((_) async => http.Response('<html></html>', 200)),
    );
    addTearDown(api.close);
    await expectLater(
      api.register('prueba@example.invalid', 'contraseña-larga'),
      throwsA(isA<AuthFailure>().having(
        (error) => error.message, 'message',
        contains('no confirmó la solicitud de registro'),
      )),
    );
  });

  test('login confirma identidad con me y logout elimina sesión', () async {
    final paths = <String>[];
    final api = AuthApi(
      client: MockClient((request) async {
        paths.add(request.url.path);
        if (request.url.path.endsWith('login')) {
          expect(jsonDecode(request.body), {
            'email': 'test@example.com',
            'password': '  clave larga  ',
            'mode': 'paciente',
          });
          return http.Response(
            jsonEncode({
              'token': 'token',
              'expiresAt': DateTime.now()
                  .add(const Duration(minutes: 30))
                  .toIso8601String(),
            }),
            200,
          );
        }
        expect(request.headers['Authorization'], 'Bearer token');
        if (request.url.path.endsWith('logout')) return http.Response('', 204);
        return http.Response(
          jsonEncode({
            'user': {'email': 'test@example.com', 'role': 'paciente'},
          }),
          200,
        );
      }),
    );
    final user = await api.login(' test@example.com ', '  clave larga  ');
    expect(user['role'], 'paciente');
    expect(api.hasSession, true);
    await api.logout();
    expect(api.hasSession, false);
    expect(paths, ['/api/auth/login', '/api/auth/me', '/api/auth/logout']);
    api.close();
  });
  test('credenciales inválidas no crean sesión', () async {
    final api = AuthApi(
      client: MockClient((_) async => http.Response('{}', 401)),
    );
    await expectLater(
      api.login('a@b.cl', 'incorrecta'),
      throwsA(isA<AuthFailure>()),
    );
    expect(api.hasSession, false);
    api.close();
  });
  test('registro envía solo email y password, sin rol', () async {
    final api = AuthApi(
      client: MockClient((request) async {
        expect(jsonDecode(request.body), {
          'email': 'a@b.cl',
          'password': 'doce caracteres',
        });
        return http.Response(
          '{"message":"Solicitud de registro procesada."}',
          202,
        );
      }),
    );
    await api.register('a@b.cl', 'doce caracteres');
    expect(api.hasSession, false);
    api.close();
  });
  test('me rechaza rol desconocido y descarta token', () async {
    final api = AuthApi(
      client: MockClient((request) async {
        if (request.url.path.endsWith('login'))
          return http.Response(
            jsonEncode({
              'token': 'token',
              'expiresAt': DateTime.now()
                  .add(const Duration(minutes: 30))
                  .toIso8601String(),
            }),
            200,
          );
        return http.Response('{"user":{"role":"otro"}}', 200);
      }),
    );
    await expectLater(
      api.login('a@b.cl', 'clave'),
      throwsA(isA<AuthFailure>()),
    );
    expect(api.hasSession, false);
    api.close();
  });
}
