import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/auth_api.dart';
import '../../core/tema_vitalia.dart';
import '../documentos_reales/guardar_documento.dart';
import '../perfil/perfil_page.dart';
import 'clave_recuperacion_sil_dialog.dart';
import 'resumen_informes_sil_page.dart';
import 'sil_workspace.dart';
import 'sil_patient_report_values.dart';
import 'portal_ayuda_sil.dart';

/// Solo demostración local: consulta privada de PDFs autorizados externamente.
class PacienteInformesSilPage extends StatefulWidget {
  const PacienteInformesSilPage({
    super.key,
    required this.api,
    required this.email,
    required this.onExpired,
    required this.onLogout,
  });
  final AuthApi api;
  final String email;
  final VoidCallback onExpired;
  final VoidCallback onLogout;

  @override
  State<PacienteInformesSilPage> createState() =>
      _PacienteInformesSilPageState();
}

class _PacienteInformesSilPageState extends State<PacienteInformesSilPage> {
  static const _mainSil =
      bool.fromEnvironment('VITALIA_SIL_MAIN_MODE',defaultValue:false);
  List<Map<String, dynamic>> _reports = [];
  bool _loading = true;
  String? _downloading;
  String? _error;
  final _question = TextEditingController();
  final _filter = TextEditingController();
  final Map<String, List<Map<String, String>>> _conversations = {};
  // Una lectura por informe y sesión: no descarga el PDF en el navegador.
  final Map<String, Future<Map<String, dynamic>>> _reportMeasurementRequests = {};
  String? _activeChatReport;
  final _educationAnchor = GlobalKey();
  String? _expandedReportId;
  String? _chatBusyReport;
  String? _chatError;
  late Future<Map<String, dynamic>> _profileRequest;
  bool _reportsTabSelected = false;
  int? _reportTotal;
  String? _laboratoryFilter;
  String? _examFilter;
  String? _periodFilter;
  String? _siteFilter;
  bool _showHistoryFilters = false;
  List<String> _reportSites = [];
  List<String> _laboratories = [];
  List<Map<String, dynamic>> _exams = [];
  static const _historyPageSize = 10;
  final _historyHeading = GlobalKey();
  final _historyFocus = FocusNode(skipTraversal: true);
  int _requestedOffset = 0;

  bool get _hasHistoryFilters => _filter.text.trim().isNotEmpty ||
      _laboratoryFilter != null || _examFilter != null ||
      _periodFilter != null || _siteFilter != null;
  List<Map<String, dynamic>>? _historyPage;
  int _historyOffset = 0;
  int _historyTotal = 0;
  int _historyGeneration = 0;
  bool _historyLoading = false;
  String? _historyError;
  Timer? _historyDebounce;
  bool _issuingLinkCode = false;

  @override
  void dispose() {
    _historyDebounce?.cancel();
    _historyFocus.dispose();
    _question.dispose();
    _filter.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _profileRequest = widget.api.silRequest('/patient/profile');
    _refresh();
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await (_mainSil
          ? widget.api.silMainRequest('/patient/reports?facets=1')
          : widget.api.silRequest('/patient/reports'));
      if (!mounted) return;
      final reports = (data['reports'] as List? ?? [])
          .map((value) => Map<String, dynamic>.from(value as Map))
          .toList();
      final ids = reports.map((report) => report['id']).toSet();
      setState(() {
        _reports = reports;
        _reportTotal = data['total'] as int? ?? reports.length;
        final filters = data['filters'] as Map?;
        _laboratories = (filters?['laboratories'] as List?)?.whereType<String>().toList() ??
            reports.map((report) => report['issuingLaboratory']).whereType<String>().toSet().toList();
        _reportSites = (filters?['sites'] as List?)?.whereType<String>().toList() ?? [];
        if (!_reportSites.contains(_siteFilter)) _siteFilter = null;
        _exams = (filters?['exams'] as List? ?? [])
            .map((exam) => Map<String, dynamic>.from(exam as Map)).toList();
        if (!_laboratories.contains(_laboratoryFilter)) _laboratoryFilter = null;
        if (!_exams.any((exam) => exam['code'] == _examFilter)) _examFilter = null;
        if (!_mainSil) {
          _conversations.removeWhere((id, _) => !ids.contains(id));
          if (!ids.contains(_expandedReportId)) _expandedReportId = null;
          if (!ids.contains(_activeChatReport)) {
            _activeChatReport = null;
            _question.clear();
            _chatError = null;
          }
        }
      });
    } on AuthFailure catch (error) {
      if (!mounted) return;
      if (error.status == 401) {
        widget.onExpired();
      } else {
        setState(() => _error = error.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'No se pudo consultar tus informes.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _download(Map<String, dynamic> report) async {
    if (_downloading != null) return;
    setState(() {
      _downloading = report['id'] as String;
    });
    try {
      final bytes = await widget.api.silDownloadReport(report['id'] as String);
      if (!mounted || !widget.api.hasSession) return;
      final name = report['fileName'] as String;
      final saved = await guardarArchivo(bytes, nombre: name, mime: 'application/pdf');
      if (mounted && saved) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(kIsWeb
              ? 'Descarga solicitada. Revisa tus archivos.'
              : 'Informe PDF guardado.'),
        ));
      }
    } on AuthFailure catch (error) {
      if (!mounted) return;
      if (error.status == 401) {
        widget.onExpired();
      } else {
        _showDownloadError(error.message);
      }
    } catch (_) {
      if (mounted) _showDownloadError('No se pudo guardar el PDF.');
    } finally {
      if (mounted) setState(() => _downloading = null);
    }
  }

  void _showDownloadError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
    ));
  }

  bool _simpleReading = false;

  Widget _profileField(IconData icon, String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: ColoresVitalia.fondoAzul,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: ColoresVitalia.bordeTenue),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: ColoresVitalia.azul, size: 20),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    color: ColoresVitalia.textoSecundario,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                SelectableText(
                  value,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: ColoresVitalia.texto,
                    fontSize: 14,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _editIdentity() async {
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => PerfilPage(api: widget.api, onExpired: widget.onExpired,
        isPatient: true, silIdentity: true),
    ));
    if (!mounted || !widget.api.hasSession) return;
    setState(() => _profileRequest = widget.api.silRequest('/patient/profile'));
  }

  Future<void> _verifyAccountEmail() async {
    final verified = await showDialog<bool>(
      context: context, barrierDismissible: false,
      builder: (_) => _PatientEmailVerificationDialog(api: widget.api, email: widget.email),
    );
    if (!mounted) return;
    if (!widget.api.hasSession) { widget.onExpired(); return; }
    if (verified == true) {
      setState(() => _profileRequest = widget.api.silRequest('/patient/profile'));
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Correo verificado correctamente.')));
      _openProfile();
    }
  }

  void _openProfile() {
    final request = _profileRequest;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => FutureBuilder<Map<String, dynamic>>(
        future: request,
        builder: (context, snapshot) {
          final profile = snapshot.data?['profile'] as Map?;
          final hasProfile = profile?['hasProfile'] == true;
          final name = hasProfile
              ? [profile?['givenNames'], profile?['familyNames']]
                  .whereType<String>()
                  .join(' ')
                  .trim()
              : '';
          final associations = (profile?['associations'] as List? ?? []).whereType<Map>();
          final expired = snapshot.error is AuthFailure &&
              (snapshot.error as AuthFailure).status == 401;
          return Dialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 20,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(22),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 650, maxHeight: 750),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(23),
                      decoration: const BoxDecoration(
                        borderRadius: BorderRadius.vertical(
                          top: Radius.circular(22),
                        ),
                        gradient: LinearGradient(
                          colors: [
                            Color(0xFF1C465D),
                            Color(0xFF2D7B80),
                          ],
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const CircleAvatar(
                            radius: 28,
                            backgroundColor: Color(0x33FFFFFF),
                            child: Icon(Icons.person_outline,
                                color: Colors.white, size: 29),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Mi perfil',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 23,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 5),
                                Text(
                                  name.isEmpty ? 'Tu cuenta privada' : name,
                                  style: const TextStyle(
                                    color: Color(0xFFE3F2F2),
                                    height: 1.4,
                                    fontSize: 14,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  _mainSil
                                    ? 'Cuenta activa · Vitalia Health'
                                    : 'Cuenta activa · Paciente DEMO',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(21),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (snapshot.connectionState ==
                              ConnectionState.waiting)
                            const LinearProgressIndicator()
                          else if (snapshot.hasError)
                            Text(
                              expired
                                  ? 'Tu sesión terminó. Vuelve a ingresar.'
                                  : 'No pudimos cargar tu ficha. '
                                      'Intenta abrir Mi perfil otra vez.',
                            )
                          else ...[
                            _profileField(
                              Icons.alternate_email,
                              'Correo de acceso',
                              widget.email,
                            ),
                            if (_mainSil && profile?['emailVerificationEnabled'] == true) ...[
                              const SizedBox(height: 8),
                              if (profile?['emailVerified'] == true)
                                const ListTile(contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.verified_outlined), title: Text('Correo verificado'))
                              else OutlinedButton.icon(
                                onPressed: () {
                                  Navigator.pop(dialogContext);
                                  _verifyAccountEmail();
                                },
                                icon: const Icon(Icons.mark_email_read_outlined),
                                label: const Text('Verificar mi correo'),
                              ),
                            ],
                            const SizedBox(height: 10),
                            if (hasProfile) ...[
                              _profileField(
                                Icons.person_outline,
                                'Nombre',
                                name,
                              ),
                              const SizedBox(height: 10),
                              _profileField(
                                Icons.cake_outlined,
                                'Fecha de nacimiento',
                                _date(profile?['birthDate']),
                              ),
                              if (profile?['identifier']
                                  case final String identifier
                                  when identifier.isNotEmpty) ...[
                                const SizedBox(height: 10),
                                _profileField(
                                  Icons.badge_outlined,
                                  _mainSil
                                      ? (profile?['identifierVerified'] == true
                                          ? 'RUT verificado' : 'RUT declarado')
                                      : 'Identificador de evaluación',
                                  identifier,
                                ),
                              ],
                              if (profile?['phone']
                                  case final String phone
                                  when phone.isNotEmpty) ...[
                                const SizedBox(height: 10),
                                _profileField(
                                  Icons.phone_outlined,
                                  'Teléfono',
                                  phone,
                                ),
                              ],
                            ] else ...[
                              const SizedBox(height: 14),
                              const Text(
                                'Tu cuenta web aún no tiene una ficha '
                                'asociada por el laboratorio.',
                              ),
                            ],
                          ],
                          if (_mainSil && snapshot.hasData) ...[
                            const SizedBox(height: 18),
                            Semantics(header: true, child: const Text('Laboratorios vinculados')),
                            if (associations.isEmpty)
                              const Text('Tu cuenta aún no tiene vínculos activos.'),
                            for (final association in associations)
                              _profileField(
                                Icons.business_outlined,
                                'Vínculo activo desde ${_date(association['linkedAt'])}',
                                '${association['laboratory']}',
                              ),
                          ],
                          if ((_reportTotal ?? 0) > 0) ...[
                            const SizedBox(height: 18),
                            _profileField(Icons.description_outlined, 'Informes publicados',
                              '${_reportTotal ?? _reports.length} · Último el ${_date(_reports.firstOrNull?['publishedAt'])}'),
                            TextButton(
                              onPressed: () {
                                Navigator.pop(dialogContext);
                                _scrollToReports();
                              },
                              child: const Text('Ver mis informes'),
                            ),
                          ],
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.all(13),
                            decoration: BoxDecoration(
                              color: ColoresVitalia.verdeSuave,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Text(
                              'Los datos de esta ficha los administra el '
                              'laboratorio. Si detectas un error, solicita '
                              'su revisión por un canal oficial.',
                              style: TextStyle(
                                color: ColoresVitalia.texto,
                                height: 1.45,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          Wrap(
                            alignment: WrapAlignment.end,
                            spacing: 8,
                            runSpacing: 7,
                            children: [
                              if (_mainSil && !expired)
                                TextButton.icon(
                                  onPressed: () {
                                    Navigator.pop(dialogContext);
                                    _editIdentity();
                                  },
                                  icon: const Icon(Icons.edit_outlined),
                                  label: const Text('Completar o editar ficha'),
                                ),
                              if (!expired)
                                OutlinedButton.icon(
                                  onPressed: () {
                                    Navigator.pop(dialogContext);
                                    PortalAyudaSil.contacto(
                                      this.context,
                                      _reports,
                                    );
                                  },
                                  icon: const Icon(Icons.support_agent_outlined),
                                  label: const Text('Ayuda con mis datos'),
                                ),
                              FilledButton(
                                onPressed: () {
                                  Navigator.pop(dialogContext);
                                  if (expired && mounted) widget.onExpired();
                                },
                                child: Text(
                                  expired ? 'Volver a ingresar' : 'Cerrar',
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _toggleChat(String reportId) {
    if (_chatBusyReport != null) return;
    final opening = _activeChatReport != reportId;
    setState(() {
      _activeChatReport = opening ? reportId : null;
      _question.clear();
      _chatError = null;
    });
    if (opening) _scrollToEducation();
  }

  void _scrollToEducation() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final anchor = _educationAnchor.currentContext;
      if (anchor != null) Scrollable.ensureVisible(anchor, alignment: 0.15);
    });
  }

  Future<void> _openEducation(Map<String, dynamic> report) async {
    if (_chatBusyReport != null) return;
    final id = report['id'] as String;
    final visible = _mainSil
        ? (_historyPage ?? _reports.take(_historyPageSize))
        : _reports;
    final needsSearch = _historyLoading || _historyError != null || !visible.any((row) => row['id'] == id) ||
        (!_mainSil && _hasHistoryFilters);
    setState(() {
      _reportsTabSelected = true;
      _activeChatReport = id;
      _question.clear();
      _chatError = null;
      if (needsSearch) {
        _laboratoryFilter = null;
        _examFilter = null;
        _periodFilter = null;
        _siteFilter = null;
        _filter.text = report['orderNumber'] as String;
      }
    });
    if (_mainSil && needsSearch) await _loadHistory(0);
    _scrollToEducation();
  }

  Future<void> _askChat(String reportId) async {
    final question = _question.text.trim();
    if (_chatBusyReport != null || question.length < 3 || question.length > 400) {
      return;
    }
    setState(() {
      _chatBusyReport = reportId;
      _chatError = null;
    });
    try {
      final result = await widget.api.silRequest(
        '/patient/reports/$reportId/chat',
        body: {'question': question, if (_simpleReading) 'simple': true},
      );
      if (!mounted || !widget.api.hasSession || _activeChatReport != reportId) {
        return;
      }
      final response = Map<String, dynamic>.from(result['response'] as Map);
      final answer = response['answer'] as String?;
      if (answer == null || answer.isEmpty) {
        throw const AuthFailure(
            'El asistente no entregó una respuesta válida.');
      }
      setState(() {
        final turns = _conversations.putIfAbsent(reportId, () => []);
        turns.add({'role': 'user', 'text': question});
        turns.add({
          'role': 'assistant',
          'text': answer,
          'source': response['source'] as String? ?? 'catalogo',
        });
        if (turns.length > 20) turns.removeRange(0, turns.length - 20);
        _question.clear();
      });
    } on AuthFailure catch (error) {
      if (!mounted) return;
      if (error.status == 401) {
        widget.onExpired();
      } else {
        setState(() => _chatError = error.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _chatError =
            'No se pudo completar la consulta educativa. Prueba nuevamente.');
      }
    } finally {
      if (mounted) setState(() => _chatBusyReport = null);
    }
  }

  Widget _chatPanel(Map<String, dynamic> report) {
    final id = report['id'] as String;
    final turns = _conversations[id] ?? const <Map<String, String>>[];
    final working = _chatBusyReport == id;
    final canAsk = !working && _question.text.trim().length >= 3;
    final exams = _examNames(report);
    final prompts = [
      if (exams.isNotEmpty) ('Qué mide', '¿Qué mide la prueba ${exams.first}?'),
      ('Mis resultados', '¿Cuáles son mis resultados?'),
      ('Rango de referencia', '¿Qué significa rango de referencia?'),
    ];
    final morePrompts = [
      ('Observaciones del informe', '¿Qué dice la observación de la derivación?'),
      ('¿Qué datos veo?', '¿Qué datos tengo?'),
      ('¿Quién pidió el examen?', '¿Quién me pidió estos exámenes?'),
      ('Pruebas de la orden', '¿Qué exámenes incluye esta orden?'),
      (
        'Explícamelo en palabras sencillas',
        'Explícame en palabras sencillas qué miden estas pruebas.'
      ),
    ];
    Widget promptChip(String label, String prompt) => Semantics(
      identifier: label == 'Rango de referencia' ? 'sil-education-reference' : null,
      child: ActionChip(
        label: Text(label),
        onPressed: working ? null : () => setState(() {
          _question.text = prompt;
          _question.selection = TextSelection.collapsed(offset: prompt.length);
        }),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 24),
        Text('Entiende tus exámenes',
            key: _educationAnchor,
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 10),
        if (_mainSil) ...[
          SilPatientReportValues(
            overview: _reportMeasurementRequests.putIfAbsent(
              id,
              () => widget.api.silMainRequest('/patient/reports/overview',
                  body: {'reportIds': [id]}),
            ),
          ),
          const SizedBox(height: 12),
        ],
        Text(
          '¿Qué te gustaría saber?',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 4),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('Explicación sencilla'),
          value: _simpleReading,
          onChanged: working
              ? null
              : (value) => setState(() => _simpleReading = value),
        ),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final (label, prompt) in prompts) promptChip(label, prompt),
          ],
        ),
        ExpansionTile(
          key: ValueKey('education-more-$id'),
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 8),
          shape: const Border(),
          collapsedShape: const Border(),
          title: const Text('Más preguntas'),
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final (label, prompt) in morePrompts)
                    promptChip(label, prompt),
                ],
              ),
            ),
          ],
        ),
        for (final turn in turns) ...[
          Align(
            alignment: turn['role'] == 'user'
                ? Alignment.centerRight
                : Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 700),
              child: Card(
                color: turn['role'] == 'user'
                    ? Theme.of(context).colorScheme.primaryContainer
                    : Theme.of(context).colorScheme.surface,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (turn['role'] == 'assistant') ...[
                        Text(
                          switch (turn['source']) {
                            'modelo_local' => 'Modelo de IA local',
                            'politica' => 'Alcance de la consulta',
                            'informe' => 'Datos de este informe',
                            'ayuda' => 'Ayuda de Vitalia',
                            _ => 'Biblioteca educativa de Vitalia',
                          },
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                        const SizedBox(height: 5),
                      ],
                      Text(turn['text'] ?? ''),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 5),
        ],
        if (_chatError != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: Semantics(
              liveRegion: true,
              child: Text(_chatError!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          ),
        if (working)
          const LinearProgressIndicator(semanticsLabel: 'Consultando el informe'),
        TextField(
          controller: _question,
          onChanged: (_) => setState(() {}),
          maxLength: 400,
          maxLines: 2,
          enabled: _chatBusyReport == null,
          decoration: const InputDecoration(
            labelText: 'Escribe tu pregunta',
            helperText: 'No ingreses datos personales.',
            helperMaxLines: 2,
            hintText: '¿Qué es la glicemia?',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            onPressed: canAsk ? () => _askChat(id) : null,
            icon: const Icon(Icons.chat_bubble_outline),
            label: Text(working ? 'Consultando…' : 'Consultar'),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Orientación educativa. No reemplaza una consulta médica.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          shape: const Border(),
          collapsedShape: const Border(),
          title: Text('Sobre esta orientación',
              style: Theme.of(context).textTheme.bodySmall),
          children: [
            Text(
              'Cada pregunta se responde por separado. El historial solo se muestra durante tu sesión.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ],
    );
  }

  String _date(Object? source) {
    final date = DateTime.tryParse('$source')?.toLocal();
    if (date == null) return '—';
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(date.day)}/${two(date.month)}/${date.year}';
  }

  List<String> _examNames(Map<String, dynamic> report) =>
      (report['examNames'] as List?)?.whereType<String>().toList() ?? [];

  void _openRecovery() {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ClaveRecuperacionSilDialog(
          api: widget.api, onExpired: widget.onExpired),
    );
  }

  void _changeHistoryFilter() {
    if (!_mainSil) {
      setState(() {});
      return;
    }
    _historyDebounce?.cancel();
    _historyGeneration++;
    setState(() {
      _historyLoading = true;
      _historyError = null;
    });
    _historyDebounce = Timer(
      const Duration(milliseconds: 300),
      () => _loadHistory(0),
    );
  }

  Future<void> _loadHistory(int offset, {bool moveToHistory = false}) async {
    _historyDebounce?.cancel();
    final generation = ++_historyGeneration;
    final search = _filter.text.trim();
    final params = Uri(queryParameters: {
      'offset': '$offset',
      'limit': '$_historyPageSize',
      if (search.isNotEmpty) 'search': search,
      if (_laboratoryFilter != null) 'laboratory': _laboratoryFilter!,
      if (_examFilter != null) 'exam': _examFilter!,
      if (_periodFilter != null) 'period': _periodFilter!,
      if (_siteFilter != null) 'site': _siteFilter!,
    }).query;
    setState(() {
      _historyLoading = true;
      _historyError = null;
      _requestedOffset = offset;
    });
    try {
      final data = await widget.api.silMainRequest('/patient/reports?$params');
      if (!mounted || generation != _historyGeneration) return;
      setState(() {
        _historyPage = (data['reports'] as List).cast<Map<String, dynamic>>();
        _historyOffset = offset;
        _historyTotal = data['total'] as int;
      });
      if (moveToHistory) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || generation != _historyGeneration) return;
          final anchor = _historyHeading.currentContext;
          if (anchor != null) {
            _historyFocus.requestFocus();
            Scrollable.ensureVisible(anchor);
          }
        });
      }
    } on AuthFailure catch (error) {
      if (!mounted || generation != _historyGeneration) return;
      if (error.status == 401) {
        widget.onExpired();
      } else {
        setState(() => _historyError = error.message);
      }
    } catch (_) {
      if (mounted && generation == _historyGeneration) {
        setState(() => _historyError = 'No se pudo consultar el historial.');
      }
    } finally {
      if (mounted && generation == _historyGeneration) {
        setState(() => _historyLoading = false);
      }
    }
  }

  Future<void> _openOverview([String? reportId]) async {
    final reports = <String, Map<String, dynamic>>{
      for (final report in _reports) report['id'] as String: report,
      for (final report in _historyPage ?? const <Map<String, dynamic>>[])
        report['id'] as String: report,
    };
    final selected = await Navigator.of(context).push<String>(MaterialPageRoute(
      builder: (_) => ResumenInformesSilPage(
        api: widget.api,
        reports: reports.values.toList(),
        onExpired: widget.onExpired,
        initialReportId: reportId,
        allowEducation: true,
      ),
    ));
    if (!mounted) return;
    if (reports[selected] case final Map<String, dynamic> report) {
      await _openEducation(report);
    }
  }

  Widget _reportRow(Map<String, dynamic> report, {bool featured = false}) {
    final theme = Theme.of(context);
    final exams = _examNames(report);
    final id = report['id'] as String;
    final detailsOpen = _expandedReportId == id;
    final chatOpen = _activeChatReport == id;
    final details = [
      if (report['siteName'] != null)
        [report['siteName'], report['siteCommune'], report['siteAddress']]
            .whereType<String>().join(' · '),
      if (report['prescriberName'] != null)
        'Solicitó: ${report['prescriberName']}',
      if (report['requestDate'] != null)
        'Fecha de solicitud: ${_date(report['requestDate'])}',
      if (report['documentReference'] != null)
        'Referencia de solicitud: ${report['documentReference']}',
    ];
    final meta = theme.textTheme.bodySmall?.copyWith(
      color: ColoresVitalia.textoSecundario,
    );
    return Padding(
      key: ValueKey(id),
      padding: EdgeInsets.symmetric(
        horizontal: MediaQuery.sizeOf(context).width < 600 ? 12 : 20,
        vertical: featured ? 16 : 12,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (featured) ...[
            Semantics(header: true, child: Text('Último informe',
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.primary, fontWeight: FontWeight.w700))),
            const SizedBox(height: 12),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 3),
                child: Icon(
                  Icons.description_outlined,
                  color: ColoresVitalia.azul,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      exams.isEmpty ? report['fileName'] as String : exams.join(' · '),
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: ColoresVitalia.texto,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${report['issuingLaboratory']}',
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(_date(report['publishedAt']), style: meta),
                        Text('Orden ${report['orderNumber']}', style: meta),
                        if (report['siteName'] case final String site)
                          Text(site, style: meta),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          LayoutBuilder(builder: (context, constraints) {
            final compact = constraints.maxWidth < 600;
            final twoColumns = constraints.maxWidth >= 310 &&
                MediaQuery.textScalerOf(context).scale(14) <= 16;
            final buttonWidth = compact
                ? (twoColumns ? (constraints.maxWidth - 8) / 2 : constraints.maxWidth)
                : null;
            final style = ButtonStyle(
              minimumSize: const WidgetStatePropertyAll(Size(0, 46)),
              padding: WidgetStatePropertyAll(EdgeInsets.symmetric(
                horizontal: compact ? 8 : 20, vertical: 10)),
            );
            return Wrap(
              spacing: 8, runSpacing: 8,
              children: [
                SizedBox(width: buttonWidth, child: FilledButton.icon(
                  style: style,
                  onPressed: () => _openOverview(id),
                  icon: const Icon(Icons.analytics_outlined, size: 18),
                  label: const Text('Ver resultados', textAlign: TextAlign.center),
                )),
                SizedBox(width: buttonWidth, child: OutlinedButton.icon(
                  style: style,
                  onPressed: _downloading == null ? () => _download(report) : null,
                  icon: const Icon(Icons.download_outlined, size: 18),
                  label: Text(_downloading == id
                    ? 'Preparando descarga…' : 'Descargar PDF', textAlign: TextAlign.center),
                )),
              ],
            );
          }),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              Semantics(
                expanded: chatOpen,
                child: TextButton.icon(
                  onPressed: _chatBusyReport == null ? () => _toggleChat(id) : null,
                  icon: const Icon(Icons.chat_bubble_outline, size: 18),
                  label: Text(chatOpen ? 'Cerrar orientación' : 'Entender mis resultados'),
                ),
              ),
              Semantics(
                expanded: detailsOpen,
                child: TextButton.icon(
                  onPressed: _chatBusyReport != null
                      ? null
                      : () => setState(() {
                          _expandedReportId = detailsOpen ? null : id;
                        }),
                  icon: Icon(
                    detailsOpen ? Icons.expand_less : Icons.expand_more,
                  ),
                  label: Text(
                    detailsOpen ? 'Ocultar detalles' : 'Ver detalles',
                  ),
                ),
              ),
            ],
          ),
          if (detailsOpen) ...[
            const Divider(height: 22),
            if (details.isNotEmpty) ...[
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  for (final detail in details) Text(detail, style: meta),
                ],
              ),
              const SizedBox(height: 10),
            ],
          ],
          if (chatOpen) _chatPanel(report),
        ],
      ),
    );
  }

  Future<void> _openLaboratoryContact() async {
    if (!_mainSil) {
      await PortalAyudaSil.contacto(context, _reports);
      return;
    }
    final directory = widget.api.silMainRequest('/patient/sites');
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Contacto del laboratorio'),
        scrollable: true,
        content: SizedBox(
          width: 480,
          child: FutureBuilder<Map<String, dynamic>>(
            future: directory,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const LinearProgressIndicator(semanticsLabel: 'Cargando sedes');
              }
              if (snapshot.hasError) {
                return const Text('No pudimos consultar las sedes. Intenta nuevamente.');
              }
              final sites = (snapshot.data?['sites'] as List? ?? []).cast<Map>();
              if (sites.isEmpty) {
                return const Text(
                  'Tus laboratorios aún no publican un directorio de sedes en Vitalia. '
                  'Consulta el contacto que aparece en el PDF original.',
                );
              }
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final site in sites)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text('${site['laboratoryName']} · ${site['name']}'),
                      subtitle: SelectableText([
                        '${site['address']}, ${site['commune']}',
                        if (site['phone'] case final String phone) phone,
                        if (site['email'] case final String email) email,
                      ].join('\n')),
                    ),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  Widget _portalTools() => SilWorkspaceColumns(
    primary: _portalAction(
      title: 'Historial de resultados',
      description: 'Revisa tus informes publicados y compara resultados de distintas fechas.',
      icon: Icons.timeline_outlined,
      action: _reports.length >= 2 ? 'Comparar informes' : 'Cómo leer mis resultados',
      onPressed: _reports.length >= 2
          ? () => _openOverview()
          : () => PortalAyudaSil.preguntasFrecuentes(context),
    ),
    secondary: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_reports.firstOrNull case final Map<String, dynamic> report) ...[
          _portalAction(
            title: 'Orientación educativa',
            description: 'Consulta qué miden los exámenes de tu último informe.',
            icon: Icons.chat_bubble_outline,
            action: 'Preguntar sobre mi último informe',
            onPressed: () => _openEducation(report),
          ),
          const SizedBox(height: 12),
        ],
        _portalAction(
          title: 'Ayuda con tus informes',
          description: 'Encuentra cómo comunicarte con el laboratorio que emitió el informe.',
          icon: Icons.support_agent_outlined,
          action: 'Contacto del laboratorio',
          onPressed: _openLaboratoryContact,
        ),
      ],
    ),
  );

  Widget _portalAction({
    required String title,
    required String description,
    required IconData icon,
    required String action,
    required VoidCallback onPressed,
  }) => SilWorkspaceSurface(
    padding: const EdgeInsets.all(22),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: ColoresVitalia.verde, size: 27),
        const SizedBox(height: 12),
        SilWorkspaceHeading(section: true, title: title, description: description),
        const SizedBox(height: 14),
        OutlinedButton(onPressed: onPressed, child: Text(action)),
      ],
    ),
  );

  Widget _reportFilter({
    required String label,
    required String all,
    required String? value,
    required Map<String, String> options,
    required ValueChanged<String?> onChanged,
  }) => DropdownButtonFormField<String>(
    key: ValueKey((label, value)),
    initialValue: options.containsKey(value) ? value : '',
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    itemHeight: null,
    selectedItemBuilder: (context) => [
      for (final name in [all, ...options.values])
        Align(alignment: AlignmentDirectional.centerStart,
          child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis)),
    ],
    items: [
      DropdownMenuItem(value: '', child: Text(all)),
      for (final entry in options.entries)
        DropdownMenuItem(value: entry.key, child: Text(entry.value, softWrap: true)),
    ],
    onChanged: (next) {
      onChanged(next == '' ? null : next);
      _changeHistoryFilter();
    },
  );

  Widget _reportList(
    ThemeData theme, String query, List<Map<String, dynamic>> visibleReports,
  ) {
    final count = _mainSil
        ? (_historyPage == null ? (_reportTotal ?? 0) : _historyTotal)
        : visibleReports.length;
    final ready = !_loading && !_historyLoading && _historyError == null;
    final showRecent = ready && !_hasHistoryFilters && _historyOffset == 0 &&
        visibleReports.isNotEmpty;
    final history = showRecent ? visibleReports.skip(3).toList() : visibleReports;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SilWorkspaceHeading(
          section: true,
          title: 'Informes publicados',
          actions: [
            if ((_reportTotal ?? _reports.length) >= 2)
              OutlinedButton.icon(
                onPressed: _openOverview,
                icon: const Icon(Icons.compare_arrows),
                label: const Text('Comparar informes'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (showRecent) ...[
          SilWorkspaceSurface(
            child: ColoredBox(
              color: theme.colorScheme.primaryContainer,
              child: _reportRow(visibleReports.first, featured: true),
            ),
          ),
          const SizedBox(height: 24),
        ],
        Focus(
          focusNode: _historyFocus,
          child: Semantics(
            key: _historyHeading,
            header: true,
            child: Text('Historial de informes', style: theme.textTheme.titleLarge),
          ),
        ),
        const SizedBox(height: 12),
        if ((_reportTotal ?? _reports.length) > 0) ...[
          TextField(
            controller: _filter,
            onChanged: (_) => _changeHistoryFilter(),
            maxLength: 150,
            decoration: InputDecoration(
              labelText: 'Buscar por orden, examen o laboratorio',
              counterText: '',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: query.isEmpty ? null : IconButton(
                tooltip: 'Limpiar búsqueda',
                onPressed: () {
                  _filter.clear();
                  _changeHistoryFilter();
                },
                icon: const Icon(Icons.close),
              ),
            ),
          ),
          const SizedBox(height: 8),
          if (MediaQuery.sizeOf(context).width < 600 &&
              (_mainSil || _laboratories.isNotEmpty))
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                onPressed: () => setState(() {
                  _showHistoryFilters = !_showHistoryFilters;
                }),
                icon: Icon(_showHistoryFilters ? Icons.expand_less : Icons.tune),
                label: Text(_showHistoryFilters ? 'Ocultar filtros' : 'Filtros'),
              ),
            ),
          if (MediaQuery.sizeOf(context).width >= 600 || _showHistoryFilters)
          LayoutBuilder(builder: (context, constraints) {
            const gap = 12.0;
            final columns = constraints.maxWidth >= 1000 ? 4
                : constraints.maxWidth >= 620 ? 2 : 1;
            final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
            return Wrap(spacing: gap, runSpacing: gap, children: [
              if (_mainSil)
                SizedBox(width: width, child: _reportFilter(
                  label: 'Período', all: 'Todos los períodos', value: _periodFilter,
                  options: const {
                    '30d': 'Últimos 30 días',
                    '90d': 'Últimos 90 días',
                    '12m': 'Últimos 12 meses',
                  },
                  onChanged: (value) => _periodFilter = value,
                )),
              if (_mainSil && _exams.isNotEmpty)
                SizedBox(width: width, child: _reportFilter(
                  label: 'Examen', all: 'Todos los exámenes', value: _examFilter,
                  options: {for (final exam in _exams) exam['code'] as String: exam['name'] as String},
                  onChanged: (value) => _examFilter = value,
                )),
              if (_laboratories.isNotEmpty)
                SizedBox(width: width, child: _reportFilter(
                  label: 'Laboratorio', all: 'Todos los laboratorios', value: _laboratoryFilter,
                  options: {for (final name in _laboratories) name: name},
                  onChanged: (value) => _laboratoryFilter = value,
                )),
              if (_mainSil && _reportSites.isNotEmpty)
                SizedBox(width: width, child: _reportFilter(
                  label: 'Sede del informe', all: 'Todas las sedes', value: _siteFilter,
                  options: {for (final name in _reportSites) name: name},
                  onChanged: (value) => _siteFilter = value,
                )),
            ]);
          }),
          if (_hasHistoryFilters)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () {
                  _filter.clear();
                  _periodFilter = null;
                  _siteFilter = null;
                  _examFilter = null;
                  _laboratoryFilter = null;
                  _changeHistoryFilter();
                },
                icon: const Icon(Icons.filter_alt_off_outlined),
                label: const Text('Limpiar filtros'),
              ),
            ),
          const SizedBox(height: 12),
        ],
        if (_loading || _historyLoading)
          const LinearProgressIndicator(semanticsLabel: 'Cargando informes'),
        if (_error != null || _historyError != null) ...[
          Semantics(
            liveRegion: true,
            child: Text(_historyError ?? _error!,
                style: TextStyle(color: theme.colorScheme.error)),
          ),
          if (_historyError != null || _reports.isEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _loading || _historyLoading ? null : () {
                  if (_historyError != null) {
                    _loadHistory(_requestedOffset);
                  } else {
                    _refresh();
                  }
                },
                child: const Text('Reintentar'),
              ),
            ),
        ],
        if (ready && _error == null) ...[
          Semantics(
            liveRegion: true,
            child: Text([
              count == 1 ? '1 informe' : '$count informes',
              if (_mainSil && count > _historyPageSize)
                'Página ${_historyOffset ~/ _historyPageSize + 1}',
              if (_expandedReportId != null &&
                  !visibleReports.any((report) => report['id'] == _expandedReportId))
                'El informe abierto está fuera de esta página.',
            ].join(' · '), style: theme.textTheme.labelLarge),
          ),
          const SizedBox(height: 8),
          if (visibleReports.isEmpty)
            SilWorkspaceSurface(
              padding: const EdgeInsets.all(16),
              child: Text(_hasHistoryFilters
                  ? 'No encontramos informes que coincidan con tu búsqueda.'
                  : 'Aún no tienes informes publicados. Aparecerán aquí cuando el laboratorio los publique.'),
            )
          else ...[
            if (showRecent && visibleReports.length > 1) ...[
              Semantics(header: true, child: Text('Recientes', style: theme.textTheme.titleMedium)),
              const SizedBox(height: 8),
              _reportRows(visibleReports.skip(1).take(2)),
              if (history.isNotEmpty) const SizedBox(height: 16),
            ],
            if (history.isNotEmpty) _reportRows(history),
          ],
        ],
        if (_mainSil && (_historyOffset > 0 || count > _historyOffset + _historyPageSize))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Wrap(spacing: 12, runSpacing: 8, children: [
              OutlinedButton(
                onPressed: !ready || _historyOffset == 0 ? null
                    : () => _loadHistory(_historyOffset - _historyPageSize, moveToHistory: true),
                child: const Text('Página anterior'),
              ),
              OutlinedButton(
                onPressed: !ready || count <= _historyOffset + _historyPageSize ? null
                    : () => _loadHistory(_historyOffset + _historyPageSize, moveToHistory: true),
                child: const Text('Página siguiente'),
              ),
            ]),
          ),
      ],
    );
  }

  Widget _reportRows(Iterable<Map<String, dynamic>> reports) => SilWorkspaceSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, report) in reports.indexed) ...[
          if (index > 0) const Divider(height: 1),
          _reportRow(report),
        ],
      ],
    ),
  );

  Future<void> _openPatientLink() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Vincular mi cuenta'),
        content: const Text(
          'Si el laboratorio está verificando tu identidad, genera un código '
          'de un solo uso y entrégalo al operador. Vence en 15 minutos.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Generar código'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _issuingLinkCode) return;
    _issuingLinkCode = true;
    try {
      final response = await widget.api.silMainRequest('/patient/link-code', body: {});
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Código de vinculación'),
          scrollable: true,
          content: Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Entrega este código únicamente al operador del laboratorio que está verificando tu identidad. Vence en 15 minutos y solo sirve una vez.'),
              const SizedBox(height: 12),
              SelectableText(response['code'] as String),
            ]),
          actions: [
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: response['code'] as String));
                if (dialogContext.mounted) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    const SnackBar(content: Text('Código copiado.')));
                }
              },
              icon: const Icon(Icons.copy_outlined),
              label: const Text('Copiar código'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cerrar'),
            ),
          ],
        ),
      );
    } on AuthFailure catch (error) {
      if (!mounted) return;
      if (error.status == 401) {
        widget.onExpired();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.status == 409
              ? 'Ya generaste tres códigos en esta hora. Usa el último o inténtalo más tarde.'
              : error.message)),
        );
      }
    } finally {
      _issuingLinkCode = false;
    }
  }

  Widget _accountMenu() => PopupMenuButton<String>(
    tooltip: 'Mi cuenta',
    icon: FutureBuilder<Map<String, dynamic>>(
      future: _profileRequest,
      builder: (context, snapshot) {
        final profile = snapshot.data?['profile'] as Map?;
        final names = profile?['hasProfile'] == true
            ? (profile?['givenNames'] as String? ?? '').trim()
            : '';
        return CircleAvatar(
          radius: 18,
          backgroundColor: ColoresVitalia.azulSuave,
          child: Text(
            names.isEmpty ? 'P' : names.characters.first.toUpperCase(),
            style: const TextStyle(
              color: ColoresVitalia.azulActivo,
              fontWeight: FontWeight.w800,
            ),
          ),
        );
      },
    ),
    onSelected: (action) {
      if (action == 'link') {
        _openPatientLink();
      } else if (action == 'profile') {
        _openProfile();
      } else {
        _openRecovery();
      }
    },
    itemBuilder: (context) => const [
      if (_mainSil)
        PopupMenuItem(
          value: 'link',
          child: ListTile(
            dense: true,
            leading: Icon(Icons.link),
            title: Text('Vincular mi cuenta'),
          ),
        ),
      PopupMenuItem(
        value: 'profile',
        child: ListTile(
          dense: true,
          leading: Icon(Icons.person_outline),
          title: Text('Mi perfil'),
        ),
      ),
      PopupMenuItem(
        value: 'recovery',
        child: ListTile(
          dense: true,
          leading: Icon(Icons.key_outlined),
          title: Text('Configurar recuperación'),
        ),
      ),
    ],
  );

  Widget _accountSetupNotice() => FutureBuilder<Map<String, dynamic>>(
    future: _profileRequest,
    builder: (context, snapshot) {
      final profile = snapshot.data?['profile'] as Map?;
      final associations = profile?['associations'];
      if (associations is! List || associations.isNotEmpty) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: _portalAction(
          title: 'Vincula tu cuenta con el laboratorio',
          description: 'Tu cuenta ya está creada. Para recibir informes, genera un código y entrégalo al operador que verifica tu identidad. No compartas tu contraseña.',
          icon: Icons.link,
          action: 'Vincular mi cuenta',
          onPressed: _openPatientLink,
        ),
      );
    },
  );

  Widget _patientGreeting() => FutureBuilder<Map<String, dynamic>>(
    future: _profileRequest,
    builder: (context, snapshot) {
      final profile = snapshot.data?['profile'] as Map?;
      final rawName = profile?['hasProfile'] == true
          ? (profile?['givenNames'] as String? ?? '').trim()
          : '';
      final firstName = rawName.isEmpty
          ? ''
          : rawName.split(RegExp(r'\s+')).first;
      final latest = _reports.firstOrNull;
      final publishedAt = latest?['publishedAt'];
      final exams = latest == null ? const <String>[] : _examNames(latest);
      return SilWorkspaceBanner(
        title: firstName.isEmpty
            ? 'Hola, bienvenido a Vitalia'
            : 'Hola, $firstName',
        detail: _loading && _reportTotal == null
            ? 'Cargando tus informes…'
            : _error != null && _reportTotal == null
            ? 'Usa Actualizar informes para volver a intentar.'
            : latest == null
            ? 'Aún no tienes informes publicados.'
            : '${_reportTotal ?? _reports.length} informes disponibles · '
                'Último informe: ${exams.isEmpty ? latest['orderNumber'] : exams.join(', ')}'
                '${publishedAt == null ? '' : ' · ${_date(publishedAt)}'}',
        action: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            backgroundColor: const Color(0xFFD8EDCA),
            foregroundColor: const Color(0xFF18382C),
            side: BorderSide.none,
          ),
          onPressed: _scrollToReports,
          icon: const Icon(Icons.description_outlined),
          label: const Text('Consultar mis informes'),
        ),
      );
    },
  );

  void _scrollToTop() => setState(() => _reportsTabSelected = false);

  void _scrollToReports() => setState(() => _reportsTabSelected = true);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final narrow = width < 600;
    final query = _filter.text.trim().toLowerCase();
    final visibleReports = _mainSil ?
        (_historyPage ?? _reports.take(_historyPageSize).toList()) : _reports
        .where((report) =>
            (_laboratoryFilter == null || report['issuingLaboratory'] == _laboratoryFilter) &&
            (query.isEmpty ||
            [
              report['orderNumber'],
              report['fileName'],
              report['issuingLaboratory'],
              ..._examNames(report),
            ].join(' ').toLowerCase().contains(query)))
        .toList();

    const navigationLabel = 'Navegación del paciente';
    final tabs = <SilWorkspaceTab>[
                SilWorkspaceTab(
                  label: 'Inicio', icon: Icons.home_outlined,
                  selected: !_reportsTabSelected,
                  onPressed: _scrollToTop,
                ),
                SilWorkspaceTab(
                  label: 'Mis informes', icon: Icons.description_outlined,
                  selected: _reportsTabSelected,
                  onPressed: _scrollToReports,
                ),
                SilWorkspaceTab(
                  label: 'Ayuda', icon: Icons.help_outline,
                  selected: false,
                  onPressed: () => PortalAyudaSil.preguntasFrecuentes(context),
                ),
              ];

    return Scaffold(
      bottomNavigationBar: narrow
          ? SilWorkspaceBottomNavigation(label: navigationLabel, tabs: tabs)
          : null,
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        toolbarHeight: 58,
        elevation: 0,
        title: const SilWorkspaceBrand(),
        actions: [
          IconButton(
            tooltip: 'Actualizar informes',
            onPressed: _loading || _historyLoading ? null : () async {
              if (_mainSil) {
                setState(() => _profileRequest = widget.api.silRequest('/patient/profile'));
              }
              await _refresh();
              if (mounted && _mainSil && _historyPage != null) {
                await _loadHistory(_historyOffset);
              }
            },
            icon: const Icon(Icons.refresh_outlined),
          ),
          _accountMenu(),
          IconButton(
            tooltip: 'Cerrar sesión',
            onPressed: widget.onLogout,
            icon: const Icon(Icons.logout_outlined),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (!narrow)
              SilWorkspaceTopNavigation(label: navigationLabel, tabs: tabs),
            Expanded(
              child: SingleChildScrollView(
                key: ValueKey(_reportsTabSelected),
          padding: EdgeInsets.symmetric(
            horizontal: narrow ? 14 : 25,
            vertical: narrow ? 14 : 30,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1160),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_mainSil) _accountSetupNotice(),
                  if (_reportsTabSelected) ...[
                    _reportList(theme, query, visibleReports),
                  ] else ...[
                    _patientGreeting(),
                    const SizedBox(height: 24),
                    _portalTools(),
                  ],
                  const SizedBox(height: 14),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    children: [
                      TextButton(
                        onPressed: () => PortalAyudaSil.sobreVitalia(context),
                        child: const Text('Sobre Vitalia'),
                      ),
                      TextButton(
                        onPressed: () => PortalAyudaSil.privacidad(context),
                        child: const Text('Privacidad y uso responsable'),
                      ),
                    ],
                  ),
                  Text(
                    'Vitalia Health · Tus informes protegidos.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
              ),
            ),
            ),
          ],
        ),
      ),
    );
  }
}


class _PatientEmailVerificationDialog extends StatefulWidget {
  const _PatientEmailVerificationDialog({required this.api,required this.email});
  final AuthApi api;
  final String email;
  @override
  State<_PatientEmailVerificationDialog> createState()=>_PatientEmailVerificationDialogState();
}
class _PatientEmailVerificationDialogState extends State<_PatientEmailVerificationDialog> {
  final _code=TextEditingController();
  bool _busy=false,_issued=false;
  String? _message;
  @override
  void dispose(){_code.dispose();super.dispose();}
  Future<void> _submit(bool confirm) async {
    if(_busy)return;
    if(confirm&&!RegExp(r'^\d{8}$').hasMatch(_code.text.trim())){
      setState(()=>_message='Ingresa los ocho dígitos del código.');return;
    }
    setState((){_busy=true;_message=null;});
    try {
      await widget.api.silMainRequest('/patient/email-verification',
        body: {if(confirm)'code':_code.text.trim()});
      if(!mounted)return;
      if(confirm){Navigator.pop(context,true);return;}
      _code.clear();
      setState((){_issued=true;_message='Código enviado. Revisa tu bandeja de entrada. Vence en diez minutos.';});
    } on AuthFailure catch(error) {
      if(!mounted)return;
      if(error.status==401){Navigator.pop(context);return;}
      setState(()=>_message=error.message);
    } finally {if(mounted)setState(()=>_busy=false);}
  }
  @override
  Widget build(BuildContext context)=>PopScope(canPop:!_busy,child:AlertDialog(
    scrollable:true,title:const Text('Verificar mi correo'),
    content:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Text(widget.email),
      const SizedBox(height:10),
      const Text('Verifica el correo de acceso para recibir avisos de nuevos informes. No se enviarán resultados clínicos.'),
      if(_issued)TextField(controller:_code,enabled:!_busy,keyboardType:TextInputType.number,
        maxLength:8,decoration:const InputDecoration(labelText:'Código de ocho dígitos')),
      if(_message!=null)Semantics(liveRegion:true,child:Text(_message!)),
      if(_busy)const LinearProgressIndicator(),
      if(_issued)TextButton(onPressed:_busy?null:()=>_submit(false),child:const Text('Solicitar otro código')),
    ]),
    actions:[
      TextButton(onPressed:_busy?null:()=>Navigator.pop(context),child:const Text('Cerrar')),
      FilledButton(onPressed:_busy?null:()=>_submit(_issued),
        child:Text(_issued?'Confirmar código':'Enviar código')),
    ],
  ));
}
