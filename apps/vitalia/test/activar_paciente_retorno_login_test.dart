import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vitalia_health/app/vitalia_mvp_app.dart';
import 'package:vitalia_health/core/auth_api.dart';

const _email = 'ana.perez.demo@example.invalid';
const _password = 'Clave-Segura-Demo-2026!';

class _ActivationApi extends AuthApi {
  _ActivationApi({this.expectPatient = true});

  final bool expectPatient;
  int activated = 0;

  @override
  Future<void> silMainActivateOperator({
    required String email,
    required String code,
    required String password,
    bool patient = false,
  }) async {
    expect(patient, expectPatient);
    expect(email, _email);
    expect(code, 'a' * 43);
    expect(password, _password);
    activated++;
  }
}

Future<void> _activateAndReturn(WidgetTester t, _ActivationApi api) async {
  expect(find.text(api.expectPatient
      ? 'Activar acceso de paciente'
      : 'Activar acceso de operador'), findsOneWidget);
  final fields = find.byType(TextField);
  expect(fields, findsNWidgets(4));
  await t.enterText(fields.at(0), _email);
  await t.enterText(fields.at(1), 'a' * 43);
  await t.enterText(fields.at(2), _password);
  await t.enterText(fields.at(3), _password);
  await t.ensureVisible(find.text('Activar acceso'));
  await t.tap(find.text('Activar acceso'));
  await t.pumpAndSettle();
  expect(api.activated, 1);
  expect(find.text('Acceso activado'), findsOneWidget);

  await t.tap(find.text('Ir al inicio de sesión'));
  await t.pumpAndSettle();
  expect(find.text(api.expectPatient
      ? 'Acceso de pacientes'
      : 'Acceso del laboratorio'), findsOneWidget);

  final loginFields = find.byType(TextFormField);
  expect(loginFields, findsNWidgets(2));
  expect(t.widget<TextFormField>(loginFields.at(0)).controller!.text, _email);
  expect(t.widget<TextFormField>(loginFields.at(1)).enabled, isTrue);

  // Regresión: la contraseña debe aceptar escritura inmediatamente,
  // sin recargar la página ni crear otra cuenta.
  await t.enterText(loginFields.at(1), _password);
  await t.pumpAndSettle();
  expect(t.widget<TextFormField>(loginFields.at(1)).controller!.text, _password);
  expect(find.text('Escribe tu contraseña.'), findsNothing);
}

class _RegistrationApi extends AuthApi {
  int submitted = 0;

  @override
  Future<void> register(String email, String password) async {
    expect(email, _email);
    expect(password, _password);
    submitted++;
    if (submitted == 1) throw const AuthFailure('Intenta de nuevo.');
  }
}

class _VerifiedRegistrationApi extends AuthApi {
  int sent = 0;
  int completed = 0;
  @override
  Future<void> register(String email, String password) async {
    expect(email, 'registro@laboratorio.cl');
    expect(password, _password);
    sent++;
    throw const RegistrationVerificationRequired();
  }
  @override
  Future<void> completeRegistration(String email, String password, String code) async {
    expect(email, 'registro@laboratorio.cl');
    expect(password, _password);
    if (code != '12345678') throw const AuthFailure('Código incorrecto', 422);
    completed++;
  }
}

void _mobile(WidgetTester t) {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(390, 760);
  t.platformDispatcher.textScaleFactorTestValue = 1.25;
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
}

Future<void> _tapMobile(WidgetTester t, String label) async {
  final target = find.text(label).last;
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target.hitTestable());
  await t.pumpAndSettle();
}

void main() {
  // El proyecto prueba también el modo general: ejecutar estas rutas
  // específicas solo en el job que habilita VITALIA_SIL_MAIN_MODE.
  const mainMode = bool.fromEnvironment('VITALIA_SIL_MAIN_MODE', defaultValue: false);
  testWidgets('ruta directa: tras activar paciente se puede escribir clave sin refrescar', (t) async {
    final api = _ActivationApi();
    await t.pumpWidget(VitaliaMvpApp(
      api: api,
      initialRoute: '/activar-portal',
    ));
    await t.pumpAndSettle();
    await _activateAndReturn(t, api);
    await t.pumpWidget(const SizedBox());
    api.close();
  }, skip: !mainMode);

  testWidgets('inicio: regresar de activación reabre login con correo y campo editable', (t) async {
    final api = _ActivationApi();
    await t.pumpWidget(VitaliaMvpApp(api: api));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Activar acceso con invitación'));
    await t.pumpAndSettle();
    await t.tap(find.text('Activar acceso con invitación').hitTestable());
    await t.pumpAndSettle();
    await _activateAndReturn(t, api);
    await t.pumpWidget(const SizedBox());
    api.close();
  }, skip: !mainMode);

  testWidgets('registro móvil informa error, permite reintentar y conserva el correo al volver', (t) async {
    _mobile(t);
    final api = _RegistrationApi();
    addTearDown(api.close);
    await t.pumpWidget(VitaliaMvpApp(api: api));
    await t.pumpAndSettle();
    await _tapMobile(t, 'Registrarse');
    final fields = find.byType(TextFormField);
    Future<void> enter(int index, String value) async {
      await t.ensureVisible(fields.at(index));
      await t.enterText(fields.at(index), value);
    }

    await enter(0, _email);
    await enter(1, _password);
    await enter(2, 'Contraseña distinta');
    await _tapMobile(t, 'Crear cuenta');
    expect(find.text('Las contraseñas no coinciden.'), findsOneWidget);
    expect(api.submitted, 0);
    await enter(2, _password);
    await _tapMobile(t, 'Crear cuenta');
    expect(find.text('Intenta de nuevo.'), findsOneWidget);
    await enter(1, _password);
    await enter(2, _password);
    await _tapMobile(t, 'Crear cuenta');
    expect(api.submitted, 2);
    await _tapMobile(t, 'Volver a iniciar sesión');
    expect(t.widget<TextFormField>(fields.first).controller!.text, _email);
    await enter(1, _password);
    expect(t.widget<TextFormField>(fields.at(1)).controller!.text, _password);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('registro verifica correo antes de crear la cuenta y permite reenviar', (t) async {
    _mobile(t);
    final api = _VerifiedRegistrationApi();
    addTearDown(api.close);
    await t.pumpWidget(VitaliaMvpApp(api: api));
    await t.pumpAndSettle();
    await _tapMobile(t, 'Registrarse');
    final fields = find.byType(TextFormField);
    Future<void> enter(int i, String value) async {
      await t.ensureVisible(fields.at(i));
      await t.enterText(fields.at(i), value);
    }
    await enter(0, 'registro@laboratorio.cl');
    await enter(1, _password);
    await enter(2, _password);
    await _tapMobile(t, 'Crear cuenta');
    expect(api.sent, 1);
    expect(api.completed, 0);
    expect(find.text('Código de verificación'), findsOneWidget);
    expect(t.widget<TextFormField>(fields.first).enabled, isFalse);
    await enter(3, '00000000');
    await _tapMobile(t, 'Verificar y crear cuenta');
    expect(find.text('Código incorrecto'), findsOneWidget);
    await _tapMobile(t, 'Reenviar código');
    expect(api.sent, 2);
    await enter(3, '12345678');
    await _tapMobile(t, 'Verificar y crear cuenta');
    expect(api.completed, 1);
    await _tapMobile(t, 'Volver a iniciar sesión');
    expect(t.widget<TextFormField>(fields.first).controller!.text, 'registro@laboratorio.cl');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  }, skip: !mainMode);

  testWidgets('activación móvil anuncia confirmación incorrecta y permite corregirla', (t) async {
    _mobile(t);
    final api = _ActivationApi(expectPatient: false);
    addTearDown(api.close);
    final semantics = t.ensureSemantics();
    try {
      await t.pumpWidget(VitaliaMvpApp(api: api, initialRoute: '/activar-operador'));
      await t.pumpAndSettle();
      final fields = find.byType(TextField);
      Future<void> enter(int index, String value) async {
        await t.ensureVisible(fields.at(index));
        await t.enterText(fields.at(index), value);
      }

      await enter(0, _email);
      await enter(1, 'a' * 43);
      await enter(2, _password);
      await enter(3, 'Contraseña distinta');
      await _tapMobile(t, 'Activar acceso');
      expect(find.text('Las contraseñas no coinciden.'), findsOneWidget);
      expect(find.ancestor(
        of: find.text('Las contraseñas no coinciden.'),
        matching: find.byWidgetPredicate((widget) =>
          widget is Semantics && widget.properties.liveRegion == true),
      ), findsWidgets);
      expect(api.activated, 0);
      await enter(3, _password);
      await _tapMobile(t, 'Activar acceso');
      expect(api.activated, 1);
      await _tapMobile(t, 'Ir al inicio de sesión');
      expect(find.text('Acceso del laboratorio'), findsOneWidget);
      expect(t.widget<TextFormField>(find.byType(TextFormField).first).controller!.text, _email);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    } finally {
      semantics.dispose();
    }
  }, skip: !mainMode);

  for (final directLink in [true, false]) {
    testWidgets('operador retorna al acceso del laboratorio (enlace directo: $directLink)', (t) async {
      final api = _ActivationApi(expectPatient: false);
      addTearDown(api.close);
      await t.pumpWidget(VitaliaMvpApp(
        api: api,
        initialRoute: directLink ? '/activar-operador' : '/laboratorio',
      ));
      await t.pumpAndSettle();
      if (!directLink) {
        final activate = find.text('Activar cuenta de operador invitado');
        await t.ensureVisible(activate);
        await t.tap(activate.hitTestable());
        await t.pumpAndSettle();
      }
      await _activateAndReturn(t, api);
      await t.pumpWidget(const SizedBox());
    }, skip: !mainMode);
  }
}
