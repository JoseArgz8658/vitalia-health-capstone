import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import '../../core/tema_vitalia.dart';

import '../../core/auth_api.dart';
import 'sil_record_picker.dart';
import 'sil_civil_date.dart';

class SilMainClinicalPanel extends StatefulWidget {
  const SilMainClinicalPanel({
    super.key,
    required this.api,
    required this.labId,
    required this.orders,
    required this.canReview,
    required this.onExpired,
    required this.onOrderChanged,
    this.initialOrderId,
    this.onReportGenerated,
  });

  final AuthApi api;
  final String labId;
  final List<Map<String, dynamic>> orders;
  final bool canReview;
  final VoidCallback onExpired;
  final ValueChanged<String> onOrderChanged;
  final String? initialOrderId;
  final ValueChanged<String>? onReportGenerated;

  @override
  State<SilMainClinicalPanel> createState() => _SilMainClinicalPanelState();
}

class _SilMainClinicalPanelState extends State<SilMainClinicalPanel> {
  String? _orderId;
  Map<String, dynamic>? _details;
  final _values = <String, String>{};
  final _reason = TextEditingController();
  final _resultStep = GlobalKey();
  final _reviewStep = GlobalKey();
  final _generateStep = GlobalKey();
  String? _error;
  String? _previewMessage;
  final _suggestions = <String, num>{};
  final _documentRows = <String, String>{};
  Map? _documentMetadata;
  String? _previewEvidenceToken;
  String? _confirmedEvidenceToken;
  bool _busy = false;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _orderId = widget.initialOrderId;
    if (_orderId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _run(_load);
      });
    }
  }

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  String _key(Map row) => '${row['examCode']}|${row['analyte']}';
  String get _path => '/labs/${widget.labId}/orders/$_orderId/clinical';

  Future<void> _load() async {
    final details = await widget.api.silMainRequest(_path);
    if (!mounted) return;
    final result = details['results'] as Map?;
    setState(() {
      _details = details;
      _values.clear();
      _previewMessage = null;
      _suggestions.clear();
      _documentRows.clear();
      _documentMetadata = null;
      _previewEvidenceToken = null;
      _confirmedEvidenceToken = null;
      for (final row in (result?['values'] as List? ?? []).cast<Map>()) {
        _values[_key(row)] = row['numericValue'].toString();
      }
      _reason.clear();
      _revision++;
    });
  }

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await work();
    } on AuthFailure catch (failure) {
      if (!mounted) return;
      if (failure.status == 401) {
        widget.onExpired();
      } else {
        setState(() => _error = failure.message);
      }
    } catch (_) {
      if (mounted)
        setState(() => _error = 'No se pudo completar la operación.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _write(String action, Map<String, dynamic> body) async {
    if (action == 'review' && body['decision'] == 'returned') {
      final reason = (body['reason'] as String?)?.trim() ?? '';
      if (reason.length < 5 || reason.length > 300) {
        throw const AuthFailure('Indica el motivo de devolución (5 a 300 caracteres).');
      }
    }
    final response = await widget.api.silMainRequest('$_path/$action', body: body);
    await _load();
    if (!mounted) return;
    final containers = (_details?['containers'] as List? ?? []).whereType<Map>();
    final remaining = containers.where((row) => row['barcode'] == null).length;
    final next = switch (action) {
      'samples' when remaining == 0 => _resultStep,
      'results' when widget.canReview => _reviewStep,
      'review' when body['decision'] == 'approved' => _generateStep,
      'review' => _resultStep,
      _ => null,
    };
    if (next != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = next.currentContext;
        if (mounted && target != null) {
          Scrollable.ensureVisible(target, duration: const Duration(milliseconds: 220),
            alignment: 0.15);
        }
      });
    }
    final message = switch (action) {
      'samples' => remaining > 0
        ? 'Muestra recibida. Quedan $remaining contenedores por registrar.'
        : 'Muestras recibidas. Ahora ingresa los resultados o lee el PDF de resultados.',
      'results' when response['authorizationEvidenceStored'] == false =>
        'Resultados guardados. La autorización del PDF no se conservó: coteja los datos al generar el informe.',
      'results' => widget.canReview
        ? 'Resultados guardados. Continúa con la revisión.'
        : 'Resultados guardados. Quedaron pendientes de revisión por personal habilitado.',
      'review' => body['decision'] == 'approved'
        ? 'Resultados aprobados. Ya puedes generar el informe PDF.'
        : 'Resultados devueltos. Corrige los valores y vuelve a guardarlos.',
      _ => null,
    };
    if (message != null) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _generateReport() async {
    final orderId = _orderId!;
    final order = widget.orders.where((row) => row['id'] == orderId).firstOrNull;
    final approved = _details?['results'] as Map?;
    final patient = _details?['reportPatient'] as Map?;
    if (patient?['complete'] == false) {
      throw const AuthFailure('Completa el nombre, apellido y fecha de nacimiento en la ficha del paciente.');
    }
    final input = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _GenerateReportDialog(
        issuer: Map<String, dynamic>.from(_details?['reportIssuer'] as Map? ?? {}),
        orderNumber: order?['orderNumber'],
        patientName: (patient?['name'] ?? order?['patientName']) as String?,
        resultCount: (approved?['values'] as List? ?? []).length,
        authorization: _details?['reportAuthorization'] as Map?,
      ),
    );
    if (!mounted || input == null) return;
    await widget.api.silMainRequest('$_path/report', body: input);
    if (!mounted) return;
    final next = widget.onReportGenerated;
    if (next != null) {
      next(orderId);
    } else {
      await _load();
    }
  }

  Future<void> _previewPdf() async {
    final orderId = _orderId!;
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'Resultados PDF',
          extensions: ['pdf'],
          mimeTypes: ['application/pdf'],
        ),
      ],
    );
    if (!mounted || file == null) return;
    setState(() {
      _previewMessage = null;
      _suggestions.clear();
      _documentRows.clear();
      _documentMetadata = null;
      _previewEvidenceToken = null;
      _confirmedEvidenceToken = null;
    });
    if (await file.length() > 2 * 1024 * 1024) {
      throw const AuthFailure('El PDF supera los 2 MiB.');
    }
    final preview = await widget.api.silMainPreviewResults(
      labId: widget.labId,
      orderId: orderId,
      fileName: file.name,
      bytes: await file.readAsBytes(),
    );
    if (!mounted) return;
    setState(() {
      for (final row in (preview['items'] as List).cast<Map>()) {
        final value = row['suggestedValue'];
        if (value is num) _suggestions[_key(row)] = value;
        final sourceValue = row['documentValue'] ?? row['qualitativeValue'];
        if (sourceValue is String) {
          _documentRows[_key(row)] = [
            'Sugerencia del PDF: $sourceValue',
            if (row['referenceInterval'] is String) "Referencia: ${row['referenceInterval']}",
          ].join(' · ');
        }
      }
      _documentMetadata = preview['metadata'] as Map?;
      _previewEvidenceToken = preview['evidenceToken'] as String?;
      final issues = (preview['issues'] as List? ?? []).whereType<Map>().toList();
      _previewMessage = issues.isNotEmpty
          ? [
              for (final issue in issues) switch (issue['code']) {
                'DOCUMENT_PATIENT_MISMATCH' => issue['severity'] == 'blocking'
                  ? 'El RUT no corresponde al paciente. Selecciona el PDF correcto.'
                  : 'El RUT leído requiere cotejo.',
                'DOCUMENT_NAME_MISMATCH' => 'El nombre del PDF difiere de la ficha.',
                'DOCUMENT_BIRTH_DATE_MISMATCH' => 'La fecha de nacimiento difiere de la ficha.',
                _ => 'La identidad del PDF es ambigua.',
              },
              'No se reutilizará la autorización de este documento.',
            ].join(' ')
          : switch (preview['state']) {
        'sample_mismatch' =>
          'Los códigos de muestra del PDF no coinciden con los de la orden.',
        'needs_ocr' =>
          'El PDF no tiene texto utilizable. Puedes transcribir los valores.',
        'unreadable' =>
          'No se pudo leer el PDF. Puedes transcribir los valores.',
        'ocr_low_confidence' =>
          'El escaneo no tiene calidad suficiente para proponer cifras. Coteja el original e ingresa los valores manualmente.',
        _ when _suggestions.isEmpty =>
          'No se encontraron valores con una unidad inequívoca. Completa los campos manualmente.',
        _ => preview['method'] == 'ocr'
          ? 'Lectura OCR: comprueba cuidadosamente cada cifra y unidad contra el original. No se ha guardado ningún resultado.'
          : 'Coteja cada sugerencia con el PDF original. Completa los campos sin sugerencia manualmente.',
      };
    });
  }

  void _applySuggestions() {
    setState(() {
      for (final entry in _suggestions.entries) {
        if ((_values[entry.key] ?? '').trim().isEmpty) {
          _values[entry.key] = entry.value.toString();
        }
      }
      _confirmedEvidenceToken = _previewEvidenceToken;
      _previewEvidenceToken = null;
      _suggestions.clear();
      _documentRows.clear();
      _previewMessage = _confirmedEvidenceToken != null
          ? 'Revisa los valores. Si coinciden con el PDF, sus datos de autorización quedarán disponibles al generar el informe.'
          : 'Revisa los campos antes de guardar los resultados.';
      _revision++;
    });
  }

  String _folio(Map order) =>
      'VH-${order['orderNumber'].toString().padLeft(6, '0')}';

  Future<void> _downloadMedicalRequest() async {
    final order = widget.orders.firstWhere((order) => order['id'] == _orderId);
    final name = 'solicitud-${_folio(order)}.pdf';
    final target = kIsWeb ? null : await getSaveLocation(suggestedName: name);
    if (!mounted || (!kIsWeb && target == null)) return;
    final bytes = await widget.api.silMainDownloadMedicalRequest(
      labId: widget.labId,
      orderId: order['id'] as String,
    );
    if (!mounted || !widget.api.hasSession) return;
    final pdf = XFile.fromData(bytes, name: name, mimeType: 'application/pdf');
    await pdf.saveTo(target?.path ?? name);
  }

  Future<void> _showActivity() async {
    final activity = await widget.api.silMainRequest('$_path/audit');
    if (!mounted) return;
    final events = (activity['events'] as List).cast<Map>();
    await showDialog<void>(
      context: context,
      builder: (context) {
        final locale = MaterialLocalizations.of(context);
        return AlertDialog(
          title: const Text('Historial de actividad'),
          scrollable: true,
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (events.isEmpty)
                  const Text(
                    'Aún no hay actividad registrada para esta orden.',
                  ),
                for (final event in events)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _activityLabel(event['action'] as String),
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        Text(_activityDetail(event, locale)),
                      ],
                    ),
                  ),
                if (activity['hasOlder'] == true)
                  const Text('Se muestran los 30 eventos más recientes.'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cerrar historial'),
            ),
          ],
        );
      },
    );
  }

  String _activityDetail(Map event, MaterialLocalizations locale) {
    final time = DateTime.parse(event['createdAt'] as String).toLocal();
    final actor = event['staffEmail'] ?? 'Paciente';
    return '${locale.formatShortDate(time)} · '
        '${locale.formatTimeOfDay(TimeOfDay.fromDateTime(time))}\n$actor';
  }

  String _activityLabel(String action) => switch (action) {
    'order_created' => 'Orden registrada',
    'medical_request_received' => 'Solicitud recibida',
    'medical_request_downloaded' => 'Solicitud descargada',
    'sample_received' => 'Muestra recibida',
    'results_recorded' => 'Resultados registrados',
    'results_returned' => 'Resultados devueltos para corrección',
    'results_approved' => 'Resultados aprobados',
    'report_attached' => 'Informe adjuntado',
    'report_review_accessed' => 'Informe descargado para revisión',
    'report_published' => 'Informe publicado',
    'report_downloaded' => 'Informe descargado por el paciente',
    _ => 'Actividad registrada',
  };

  Future<void> _save(List<Map> analytes) async {
    final results = <Map<String, dynamic>>[];
    for (final row in analytes) {
      final number = double.tryParse(
        (_values[_key(row)] ?? '').trim().replaceAll(',', '.'),
      );
      if (number == null || !number.isFinite || number.abs() > 1e9) {
        throw AuthFailure('Revisa el valor de ${row['analyte']} (${row['unit']}). Ingresa un número válido, sin separadores de miles.');
      }
      results.add({
        'examCode': row['examCode'],
        'analyte': row['analyte'],
        'numericValue': number,
      });
    }
    await _write('results', {
      'values': results,
      if (_confirmedEvidenceToken != null) 'evidenceToken': _confirmedEvidenceToken,
    });
  }

  @override
  Widget build(BuildContext context) {
    final hasMedicalRequest = _details?['hasMedicalRequest'] == true;
    final canSaveFile =
        kIsWeb ||
        switch (defaultTargetPlatform) {
          TargetPlatform.linux ||
          TargetPlatform.macOS ||
          TargetPlatform.windows => true,
          _ => false,
        };
    final containers = (_details?['containers'] as List? ?? []).cast<Map>();
    final analytes = (_details?['analytes'] as List? ?? []).cast<Map>();
    final result = _details?['results'] as Map?;
    final status = result?['status'];
    final open = _details?['status'] == 'registered';
    final hasLocalSamples = containers.any((row) => row['barcode'] != null);
    final readOnlyWithoutRecords = !open && !hasLocalSamples && result == null;
    final sampled =
        containers.isNotEmpty &&
        containers.every((row) => row['barcode'] != null);
    final editable =
        open && sampled && (status == null || status == 'returned');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          identifier: 'sil-clinical-order',
          child: SilRecordPicker(
            label: 'Buscar orden para muestras y resultados',
            searchLabel: 'Buscar por folio, paciente o sede',
            sitesById: {
              for (final order in widget.orders)
                if (order['siteName'] case final String site) order['id'] as String: site,
            },
            selectedId: _orderId,
            options: [
              for (final order in widget.orders)
                (
                  id: order['id'] as String,
                  title: _folio(order),
                  detail: [order['siteName'], order['patientName']]
                      .whereType<String>().join(' · '),
                ),
            ],
            onSelected: _busy ? null : (orderId) {
              widget.onOrderChanged(orderId);
              setState(() {
                _orderId = orderId;
                _details = null;
                _previewMessage = null;
                _suggestions.clear();
                _documentRows.clear();
                _documentMetadata = null;
                _previewEvidenceToken = null;
                _confirmedEvidenceToken = null;
              });
              _run(_load);
            },
          ),
        ),
        if (_busy)
          const LinearProgressIndicator(
            semanticsLabel: 'Cargando información de la orden'),
        if (_error != null)
          Semantics(liveRegion: true, child: Text(_error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error))),
        if (_details != null) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: readOnlyWithoutRecords
                ? ColoresVitalia.pendienteSuave : ColoresVitalia.verdeSuave,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: ColoresVitalia.borde),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(readOnlyWithoutRecords
                  ? Icons.history_edu_outlined : Icons.task_alt_outlined,
                  color: ColoresVitalia.azul, size: 25),
                const SizedBox(width: 12),
                Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      readOnlyWithoutRecords ? 'Consulta histórica de la orden'
                        : open && status == 'approved' ? 'Resultados aprobados · Informe por generar'
                        : open && status == 'pending' ? 'Resultados pendientes de revisión'
                        : open && status == 'returned' ? 'Resultados devueltos · Corrección pendiente'
                        : open && sampled ? 'Muestras recibidas · Resultados por ingresar'
                        : open ? 'Orden activa · Muestras por registrar'
                        : _details?['status'] == 'report_attached' ? 'Informe pendiente de revisión'
                        : _details?['status'] == 'report_published' ? 'Informe publicado'
                        : 'Seguimiento de la orden',
                      style: const TextStyle(
                        color: ColoresVitalia.azulActivo,
                        fontWeight: FontWeight.w800, fontSize: 16)),
                    const SizedBox(height: 5),
                    Text(readOnlyWithoutRecords
                      ? 'Esta orden ya tiene un informe adjunto y no registra '
                        'recepción de muestras ni resultados por analito en '
                        'Vitalia. Puedes consultar el PDF y el historial.'
                      : open && status == 'approved'
                        ? 'Genera el informe a partir de los resultados aprobados o adjunta un PDF autorizado externo desde el módulo de informes.'
                      : open && status == 'pending'
                        ? widget.canReview
                          ? 'Coteja los valores y aprueba los resultados o devuélvelos para corregir.'
                          : 'Un operador con permiso de revisión debe aprobar o devolver los resultados.'
                      : open && status == 'returned'
                        ? 'Corrige los valores y selecciona Guardar resultados para revisión.'
                      : open && sampled
                        ? 'Ingresa los valores por analito o lee el PDF de resultados. Luego guárdalos para revisión.'
                      : open
                        ? 'Revisa los contenedores requeridos, registra su '
                          'recepción y continúa con los resultados.'
                        : _details?['status'] == 'report_attached'
                          ? 'El PDF está pendiente de revisión documental. Continúa desde Revisión y publicación si tienes permiso.'
                          : _details?['status'] == 'report_published'
                            ? 'El informe ya está disponible en el portal del paciente. Consulta el historial para conocer el estado del aviso.'
                            : 'Consulta los registros disponibles y las acciones habilitadas para su estado.'),
                  ],
                )),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (hasMedicalRequest && canSaveFile)
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _run(_downloadMedicalRequest),
                  icon: const Icon(Icons.download_outlined),
                  label: const Text('Descargar solicitud original'),
                ),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _run(_showActivity),
                icon: const Icon(Icons.history),
                label: const Text('Ver historial de la orden'),
              ),
            ],
          ),
          if (_details?['publicationNotice'] case final Map notice)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.mail_outline),
              title: Text(switch (notice['status']) {
                'pending' => 'Aviso de publicación pendiente',
                'sending' => 'Aviso en proceso de envío',
                'accepted' => 'Aviso aceptado por SMTP',
                'retry' => 'Aviso pendiente de reintento',
                'failed' => 'No se pudo enviar el aviso',
                'skipped' => 'Aviso omitido: correo no acreditado',
                'uncertain' => 'Envío incierto: requiere revisión',
                _ => 'Estado de aviso no disponible',
              }),
              subtitle: Text("Intentos: ${notice['attempts']} · La publicación clínica es independiente del correo."),
              trailing: IconButton(
                tooltip: 'Actualizar estado del aviso',
                onPressed: _busy ? null : () => _run(_load),
                icon: const Icon(Icons.refresh),
              ),
            ),
          if (hasMedicalRequest && !canSaveFile)
            const Text(
              'Puedes descargar la solicitud desde Vitalia en el navegador.',
            ),
          const SizedBox(height: 12),

          if (open || hasLocalSamples) const Text('Contenedores requeridos'),
          for (final row in containers.where((row) => open || row['barcode'] != null))
            ListTile(
              title: Text(row['label'] as String),
              subtitle: Text(
                row['barcode'] as String? ?? 'Pendiente de recepción',
              ),
              trailing: row['barcode'] == null && open
                  ? TextButton(
                      onPressed: _busy
                          ? null
                          : () => _run(
                              () => _write('samples', {
                                'containerCode': row['code'],
                              }),
                            ),
                      child: const Text('Recibir'),
                    )
                  : null,
            ),
          if (sampled || result != null) ...[
            const SizedBox(height: 12),
            Text(switch (status) {
              'pending' => 'Resultados pendientes de revisión',
              'approved' => 'Resultados aprobados',
              'returned' => 'Resultados devueltos para corrección',
              _ => 'Ingresar resultados por analito',
            }, key: _resultStep, style: Theme.of(context).textTheme.titleMedium),
            if (editable && analytes.isNotEmpty) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _run(_previewPdf),
                icon: const Icon(Icons.picture_as_pdf_outlined),
                label: const Text('Leer PDF de resultados'),
              ),
              if (_previewMessage != null)
                Semantics(liveRegion: true, child: Text(_previewMessage!)),
            ],
            if (_documentMetadata case final Map metadata)
              for (final (key, label) in const [
                ('reportFolio', 'Folio en PDF'), ('examDate', 'Fecha del examen'),
                ('issuingLaboratory', 'Laboratorio emisor'), ('authorizedBy', 'Profesional autorizante'),
                ('method', 'Método'),
              ])
                if (metadata[key] case final String value) Text('$label · $value'),
            if (editable)
              for (final row in analytes)
                Padding(
                  padding: const EdgeInsets.only(top: 10, bottom: 4),
                  child: TextFormField(
                    key: ValueKey('$_revision-${_key(row)}'),
                    initialValue: _values[_key(row)],
                    enabled: editable && !_busy,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: InputDecoration(
                      labelText: '${row['analyte']} (${row['unit']})',
                      helperText: _documentRows[_key(row)],
                      helperMaxLines: 3,
                    ),
                    onChanged: (value) => _values[_key(row)] = value,
                  ),
                )
            else
              for (final row in analytes)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(row['analyte'].toString()),
                  subtitle: Text(status == 'approved' ? 'Aprobado' : 'Registrado'),
                  trailing: Text('${(_values[_key(row)] ?? 'Sin valor').replaceAll('.', ',')} ${row['unit']}',
                    style: Theme.of(context).textTheme.titleSmall),
                ),
            if (_suggestions.isNotEmpty)
              TextButton(
                onPressed: _busy ? null : _applySuggestions,
                child: const Text('Cotejé el PDF. Completar campos vacíos'),
              ),
            if (editable)
              FilledButton(
                onPressed: _busy || analytes.isEmpty
                    ? null
                    : () => _run(() => _save(analytes)),
                child: const Text('Guardar resultados para revisión'),
              ),
            if (open && status == 'approved') ...[
              const SizedBox(height: 12),
              if (widget.canReview)
                FilledButton.icon(
                  key: _generateStep,
                  onPressed: _busy ? null : () => _run(_generateReport),
                  icon: const Icon(Icons.picture_as_pdf_outlined),
                  label: const Text('Generar informe PDF'),
                )
              else
                const Text('La generación requiere permiso de revisión.'),
              const Text('Se requieren ficha del paciente y autorización profesional de los resultados. El PDF quedará pendiente de revisión, no publicado.'),
            ],
            if (open && status == 'pending' && widget.canReview) ...[
              TextField(
                key: _reviewStep,
                controller: _reason,
                enabled: !_busy,
                maxLength: 300,
                decoration: const InputDecoration(
                  labelText: 'Motivo de devolución',
                  counterText: '',
                ),
              ),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton(
                    onPressed: _busy
                        ? null
                        : () => _run(
                            () => _write('review', {'decision': 'approved'}),
                          ),
                    child: const Text('Aprobar resultados'),
                  ),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _run(
                            () => _write('review', {
                              'decision': 'returned',
                              'reason': _reason.text.trim(),
                            }),
                          ),
                    child: const Text('Devolver para corregir'),
                  ),
                ],
              ),
            ],
          ],
        ],
      ],
    );
  }
}

class _GenerateReportDialog extends StatefulWidget {
  const _GenerateReportDialog({
    required this.issuer, required this.orderNumber, required this.patientName,
    required this.resultCount, this.authorization,
  });
  final Map<String, dynamic> issuer;
  final Object? orderNumber;
  final String? patientName;
  final int resultCount;
  final Map? authorization;

  @override
  State<_GenerateReportDialog> createState() => _GenerateReportDialogState();
}

class _GenerateReportDialogState extends State<_GenerateReportDialog> {
  final _form = GlobalKey<FormState>();
  final _issuerFirstName = TextEditingController();
  final _issuerSurname = TextEditingController();
  bool _issuerConfirmed = false;
  bool _correctIssuer = false;
  String? get _storedIssuer => widget.issuer['name'] as String?;
  bool get _editIssuer => _storedIssuer == null || _correctIssuer;
  String get _issuerName => !_editIssuer ? _storedIssuer! :
      '${_issuerFirstName.text.trim()} ${_issuerSurname.text.trim()}'.trim();
  final _professional = TextEditingController();
  final _reference = TextEditingController();
  final _date = TextEditingController();
  bool _authorized = false;
  bool _matched = false;

  @override
  void initState() {
    super.initState();
    final evidence = widget.authorization;
    if (evidence?['source'] == 'pdf') {
      _professional.text = evidence?['authorizedBy'] as String? ?? '';
      _reference.text = evidence?['authorizationReference'] as String? ?? '';
      _date.text = silSuggestedCivilLabel(evidence?['authorizationDate'] as String? ?? '');
    }
  }

  @override
  void dispose() {
    _issuerFirstName.dispose();
    _issuerSurname.dispose();
    _professional.dispose();
    _reference.dispose();
    _date.dispose();
    super.dispose();
  }

  String? _validateDate(String? value) =>
      silPastCivilDate(value ?? '') == null ? 'Indica una fecha válida.' : null;

  void _clearAuthorization() {
    if (_authorized) setState(() => _authorized = false);
  }

  void _submit() {
    if (!_authorized || !_matched ||
        (_editIssuer && !_issuerConfirmed) ||
        !_form.currentState!.validate()) return;
    Navigator.of(context).pop(<String, dynamic>{
      'authorizedProfessionalName': _professional.text.trim(),
      'authorizationReference': _reference.text.trim(),
      'externallyAuthorizedAt': silPastCivilDate(_date.text)!.toIso8601String(),
      'patientMatchConfirmed': true,
      'resultsAuthorized': true,
      if (_editIssuer) 'issuerIdentity': {
        'firstName': _issuerFirstName.text.trim(),
        'firstSurname': _issuerSurname.text.trim(),
        'confirmed': true,
        if (_correctIssuer) 'previousName': _storedIssuer,
      },
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Generar informe de resultados'),
    content: SizedBox(
      width: 500,
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.patientName case final String name) Text('Paciente: $name'),
              Text('Resultados aprobados: ${widget.resultCount}'),
              if (widget.orderNumber != null)
                Text('Folio automático: INF-VH-${widget.orderNumber.toString().padLeft(6, '0')}'),
              if (_storedIssuer != null) ...[
                Text('Operador responsable de emisión: ${_storedIssuer!}'),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => setState(() {
                      _correctIssuer = !_correctIssuer;
                      _issuerConfirmed = false;
                      _authorized = false;
                      _issuerFirstName.clear();
                      _issuerSurname.clear();
                    }),
                    child: Text(_correctIssuer ? 'Conservar nombre actual' : 'Corregir mi nombre de emisión'),
                  ),
                ),
              ],
              if (_editIssuer) ...[
                Text(_correctIssuer
                    ? 'Ingresa tus nombres y apellidos completos.'
                    : 'Registra tu nombre por única vez.'),
                TextFormField(
                  controller: _issuerFirstName,
                  maxLength: 75,
                  decoration: const InputDecoration(labelText: 'Tus nombres', counterText: ''),
                  onChanged: (_) => setState(() { _issuerConfirmed = false; _authorized = false; }),
                  validator: (v) => (v?.trim().isEmpty ?? true) ? 'Indica tus nombres.' : null,
                ),
                TextFormField(
                  controller: _issuerSurname,
                  maxLength: 75,
                  decoration: const InputDecoration(labelText: 'Tus apellidos', counterText: ''),
                  onChanged: (_) => setState(() { _issuerConfirmed = false; _authorized = false; }),
                  validator: (v) => (v?.trim().isEmpty ?? true) ? 'Indica tus apellidos.' : null,
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Confirmo que este es mi nombre. Se guardará en mi cuenta.'),
                  value: _issuerConfirmed,
                  onChanged: (v) => setState(() => _issuerConfirmed = v ?? false),
                ),
              ],
              const SizedBox(height: 8),
              if (_issuerName.isNotEmpty)
                TextButton(
                  onPressed: () => setState(() {
                    _professional.text = _issuerName;
                    _authorized = false;
                  }),
                  child: const Text('Usar mi nombre si yo autoricé los resultados'),
                ),
              const SizedBox(height: 12),
              if (widget.authorization?['source'] == 'pdf') ...[
                const Text('Datos recuperados del PDF cotejado. Confirma la autorización.'),
                const SizedBox(height: 8),
              ],
              TextFormField(
                controller: _professional,
                maxLength: 150,
                decoration: const InputDecoration(labelText: 'Profesional que autorizó los resultados', hintText: 'Nombre que consta en la autorización', counterText: ''),
                onChanged: (_) => _clearAuthorization(),
                validator: (v) => (v?.trim().length ?? 0) < 3 ? 'Indica el nombre del profesional.' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _reference,
                maxLength: 150,
                decoration: const InputDecoration(labelText: 'Referencia de autorización profesional', hintText: 'Folio del registro que acredita la autorización', counterText: '', errorMaxLines: 2),
                onChanged: (_) => _clearAuthorization(),
                validator: (v) => (v?.trim().length ?? 0) < 6 ? 'Ingresa una referencia de al menos 6 caracteres.' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _date,
                decoration: InputDecoration(
                  labelText: 'Fecha de autorización (DD/MM/AAAA)',
                  suffixIcon: IconButton(
                    tooltip: 'Elegir fecha de autorización',
                    onPressed: () => silPickCivilDate(
                      context, _date, onChanged: _clearAuthorization,
                    ),
                    icon: const Icon(Icons.calendar_today_outlined),
                  ),
                ),
                onChanged: (_) => _clearAuthorization(),
                validator: _validateDate,
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Confirmo la autorización profesional.'),
                value: _authorized,
                onChanged: (v) => setState(() => _authorized = v ?? false),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Confirmo identidad y resultados.'),
                value: _matched,
                onChanged: (v) => setState(() => _matched = v ?? false),
              ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancelar')),
      FilledButton(
        onPressed: _authorized && _matched &&
            (!_editIssuer || _issuerConfirmed) ? _submit : null,
        child: const Text('Generar y enviar a revisión'),
      ),
    ],
  );
}
