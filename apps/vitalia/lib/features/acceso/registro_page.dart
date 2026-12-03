import 'package:flutter/material.dart';
import '../../core/tema_vitalia.dart';
import '../../core/auth_api.dart';
import 'credenciales_paciente.dart';

class RegistroPage extends StatefulWidget {
  const RegistroPage({super.key, required this.api});
  final AuthApi api;
  @override
  State<RegistroPage> createState() => _RegistroPageState();
}

class _RegistroPageState extends State<RegistroPage> {
  static const _mainRegistration =
      bool.fromEnvironment('VITALIA_SIL_MAIN_MODE');

  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  final _code = TextEditingController();
  bool _awaitingCode = false;
  bool _busy = false;
  String? _message;
  bool _processed = false;
  bool _hidden = true;
  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _confirmation.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _register() async {
    if (_busy || _processed || !(_form.currentState?.validate() ?? false))
      return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      if (_awaitingCode) {
        await widget.api.completeRegistration(_email.text, _password.text, _code.text);
      } else {
        await widget.api.register(_email.text, _password.text);
      }
      if (mounted)
        setState(() {
          _processed = true;
          _awaitingCode = false;
          _message =
              'Solicitud recibida. Si este correo es nuevo, inicia sesión con la '
              'contraseña que acabas de ingresar. Si ya tenías una cuenta, usa la '
              'contraseña anterior o la opción «Olvidé mi contraseña», si está disponible. '
              'Para recibir informes, inicia sesión y selecciona «Vincular mi cuenta». '
              'Entrega el código al operador del laboratorio que verifica tu identidad.';
        });
    } on RegistrationVerificationRequired catch (e) {
      if (mounted) setState(() { _awaitingCode = true; _message = e.message; });
    } on AuthFailure catch (e) {
      if (mounted) setState(() => _message = e.message);
    } finally {
      if (mounted) {
        if (!_awaitingCode) {
          _password.clear();
          _confirmation.clear();
          _code.clear();
        }
        setState(() => _busy = false);
      }
    }
  }

  void _changeEmailOrPassword() {
    setState(() { _awaitingCode = false; _code.clear(); _password.clear(); _confirmation.clear(); _message = null; });
  }

  Future<void> _resend() async {
    if (_busy || !_awaitingCode) return;
    setState(() { _busy = true; _message = null; _code.clear(); });
    try { await widget.api.register(_email.text, _password.text); }
    on RegistrationVerificationRequired catch (e) {
      if (mounted) setState(() => _message = e.message);
    } on AuthFailure catch (e) {
      if (mounted) setState(() => _message = e.message);
    } finally { if (mounted) setState(() => _busy = false); }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Registro')),
        body: Stack(fit: StackFit.expand, children: [
          Positioned.fill(
              child: ExcludeSemantics(
                  child: Image.asset(
            'assets/branding/vitalia-fondo-acceso.png',
            fit: BoxFit.cover,
          ))),
          const Positioned.fill(child: ColoredBox(color: Color(0x33FFFFFF))),
          SafeArea(
              child: Center(
                  child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: SizedBox(
                width: 500,
                child: Card(
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(24)),
                  child: Padding(
                    padding: EdgeInsets.all(
                        MediaQuery.sizeOf(context).width < 420 ? 20 : 32),
                    child: Form(
                        key: _form,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const VitaliaBrandMark(height: 88),
                            const SizedBox(height: 16),
                            Text('Comienza con Vitalia',
                                textAlign: TextAlign.center,
                                style:
                                    Theme.of(context).textTheme.headlineSmall),
                            const SizedBox(height: 8),
                            const Text(
                                _mainRegistration
                                    ? 'Registra tu correo y confirma el código que recibirás. Si recibiste una invitación, puedes activar tu cuenta desde el acceso.'
                                    : 'Crea tu cuenta para reunir tus exámenes y consultar su revisión profesional.',
                                textAlign: TextAlign.center),
                            const SizedBox(height: 24),
                            if (!_processed) ...[
                              Semantics(
                                  identifier: 'patient-registration-email',
                                  child: TextFormField(
                                      controller: _email,
                                      enabled: !_busy && !_awaitingCode,
                                      autocorrect: false,
                                      keyboardType: TextInputType.emailAddress,
                                      textInputAction: TextInputAction.next,
                                      decoration: const InputDecoration(
                                          labelText: 'Correo electrónico',
                                          prefixIcon: Icon(Icons.mail_outline)),
                                      autofillHints: const [AutofillHints.email],
                                      validator: (value) => validatePatientEmail(
                                          value, demo: silPatientDemo))),
                              const SizedBox(height: 20),
                              Semantics(
                                  identifier: 'patient-registration-password',
                                  child: TextFormField(
                                      controller: _password,
                                      enabled: !_busy && !_awaitingCode,
                                      obscureText: _hidden,
                                      autocorrect: false,
                                      enableSuggestions: false,
                                      textInputAction: TextInputAction.next,
                                      autofillHints: const [
                                        AutofillHints.newPassword
                                      ],
                                      decoration: InputDecoration(
                                          labelText: 'Contraseña',
                                          prefixIcon:
                                              const Icon(Icons.lock_outline),
                                          suffixIcon: IconButton(
                                            tooltip: _hidden
                                                ? 'Mostrar contraseñas'
                                                : 'Ocultar contraseñas',
                                            onPressed: _busy
                                                ? null
                                                : () => setState(
                                                    () => _hidden = !_hidden),
                                            icon: Icon(_hidden
                                                ? Icons.visibility_outlined
                                                : Icons.visibility_off_outlined),
                                          ),
                                          helperText: 'Al menos 12 caracteres.',
                                          helperMaxLines: 2),
                                      validator: validateNewPatientPassword)),
                              const SizedBox(height: 20),
                              Semantics(
                                  identifier: 'patient-registration-confirmation',
                                  child: TextFormField(
                                      controller: _confirmation,
                                      enabled: !_busy && !_awaitingCode,
                                      obscureText: _hidden,
                                      autocorrect: false,
                                      enableSuggestions: false,
                                      textInputAction: TextInputAction.done,
                                      onFieldSubmitted: (_) => _register(),
                                      decoration: const InputDecoration(
                                          labelText: 'Confirmar contraseña',
                                          prefixIcon: Icon(Icons.lock_outline)),
                                      validator: (v) => v == _password.text
                                          ? null
                                          : 'Las contraseñas no coinciden.')),
                              if (_awaitingCode) ...[
                                const SizedBox(height: 20),
                                Semantics(identifier: 'patient-registration-code',
                                  child: TextFormField(
                                    controller: _code, enabled: !_busy,
                                    keyboardType: TextInputType.number,
                                    autofillHints: const [AutofillHints.oneTimeCode],
                                    maxLength: 8,
                                    decoration: const InputDecoration(
                                      labelText: 'Código de verificación',
                                      helperText: '8 dígitos · Vence en 10 minutos.'),
                                    validator: (value) => RegExp(r'^\d{8}$').hasMatch(value?.trim() ?? '')
                                      ? null : 'Ingresa los 8 dígitos del correo.',
                                    onFieldSubmitted: (_) => _register(),
                                  )),
                                Wrap(alignment: WrapAlignment.spaceBetween, children: [
                                  TextButton(onPressed: _busy ? null : _resend,
                                    child: const Text('Reenviar código')),
                                  TextButton(onPressed: _busy ? null : _changeEmailOrPassword,
                                    child: const Text('Cambiar datos')),
                                ]),
                              ],
                              const SizedBox(height: 24),
                            ],
                            if (_message != null) ...[
                              Semantics(
                                  liveRegion: true,
                                  child: Container(
                                    padding: const EdgeInsets.all(16),
                                    decoration: BoxDecoration(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Text(_message!),
                                  )),
                              const SizedBox(height: 16),
                            ],
                            if (!_processed)
                              FilledButton(
                                  onPressed: _busy ? null : _register,
                                  child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (_busy)
                                          const SizedBox(
                                              width: 18,
                                              height: 18,
                                              child: CircularProgressIndicator(
                                                  strokeWidth: 2))
                                        else
                                          const Icon(Icons.person_add_outlined),
                                        const SizedBox(width: 10),
                                        Flexible(
                                            child: Text(_busy
                                                ? 'Procesando…'
                                                : _awaitingCode ? 'Verificar y crear cuenta' : 'Crear cuenta')),
                                      ])),
                            const SizedBox(height: 8),
                            TextButton(
                                onPressed: _busy
                                    ? null
                                    : () => Navigator.pop(context,
                                        _processed ? _email.text.trim() : null),
                                child: Text(_processed
                                    ? 'Volver a iniciar sesión'
                                    : 'Ya tengo cuenta. Volver al acceso')),
                          ],
                        )),
                  ),
                )),
          ))),
        ]),
      );
}
