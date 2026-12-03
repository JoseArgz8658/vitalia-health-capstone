import 'package:flutter/material.dart';
import 'comparacion_historica_sil.dart';

import '../../core/auth_api.dart';
import '../../core/tema_vitalia.dart';
import 'portal_ayuda_sil.dart';
import 'sil_workspace.dart';

class ResumenInformesSilPage extends StatefulWidget {
  const ResumenInformesSilPage({
    super.key,
    required this.api,
    required this.reports,
    required this.onExpired,
    this.initialReportId,
    this.allowEducation = false,
  });

  final AuthApi api;
  final List<Map<String, dynamic>> reports;
  final VoidCallback onExpired;
  final String? initialReportId;
  final bool allowEducation;

  @override
  State<ResumenInformesSilPage> createState() => _ResumenInformesSilPageState();
}

enum _Section { results, comparison, referral }

class _ResumenInformesSilPageState extends State<ResumenInformesSilPage> {
  static const _mainSil =
      bool.fromEnvironment('VITALIA_SIL_MAIN_MODE', defaultValue: false);
  late final Set<String> _selected = _recommendInitialReports();
  final TextEditingController _reportSearchController = TextEditingController();
  bool _showAllReports = false;
  late bool _changingReports = _selected.isEmpty && widget.reports.length <= 4;
  Map<String, dynamic>? _overview;

  List<Map<String, dynamic>> _recentReports() {
    final ordered = [...widget.reports];
    String dateOf(Map<String, dynamic> item) =>
        '${item['publishedAt'] ?? item['externallyAuthorizedAt'] ?? ''}';
    ordered.sort((a, b) => dateOf(b).compareTo(dateOf(a)));
    return ordered;
  }

  Set<String> _recommendInitialReports() {
    final initial = widget.initialReportId;
    if (initial != null) return {initial};
    final reports = _recentReports();
    if (reports.isEmpty) return {};
    final mostRecent = reports.first;
    final firstId = mostRecent['id'] as String?;
    if (firstId == null) return {};
    final selected = <String>{firstId};
    // No proponer una comparación entre laboratorios o pruebas sin relación.
    final firstExams = (mostRecent['examNames'] as List?)
            ?.whereType<String>().toSet() ?? <String>{};
    for (final other in reports.skip(1)) {
      if (other['issuingLaboratory'] != mostRecent['issuingLaboratory']) continue;
      final exams = (other['examNames'] as List?)
              ?.whereType<String>().toSet() ?? <String>{};
      if (firstExams.intersection(exams).isEmpty) continue;
      if (other['id'] case final String id) {
        selected.add(id);
        break;
      }
    }
    return selected;
  }

  @override
  void initState() {
    super.initState();
    if (_selected.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _analyze();
      });
    }
  }

  @override
  void dispose() {
    _reportSearchController.dispose();
    super.dispose();
  }

  late _Section _section = widget.initialReportId == null && _selected.length > 1
      ? _Section.comparison : _Section.results;
  bool _loading = false;
  String? _error;
  final _detailsKey = GlobalKey();

  Future<void> _analyze() async {
    if (_loading || _selected.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final response = await widget.api.silRequest(
        '/patient/reports/overview',
        body: {'reportIds': _selected.toList()},
      );
      if (mounted) {
        setState(() => _overview = response);
        // En móvil, el resultado suele quedar bajo el selector. Lleva la
        // lectura a la vista sin mover el contenido en escritorio.
        if (MediaQuery.sizeOf(context).width < 900) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            final destination = _detailsKey.currentContext;
            if (mounted && destination != null) {
              Scrollable.ensureVisible(
                destination,
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
              );
            }
          });
        }
      }
    } on AuthFailure catch (error) {
      if (!mounted) return;
      if (error.status == 401) {
        Navigator.pop(context);
        widget.onExpired();
      } else {
        setState(() => _error = error.status == 429
            ? 'La lectura está ocupada. Espera un momento antes de reintentar.'
            : error.message);
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'No se pudo completar la lectura. Reintenta o abre el PDF original.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _number(num value) => value
      .toStringAsFixed(4)
      .replaceFirst(RegExp(r'\.?0+$'), '')
      .replaceAll('.', ',');

  String _date(Object? raw) {
    final date = DateTime.tryParse('$raw')?.toLocal();
    return date == null
        ? 'Fecha sin registrar'
        : '${date.day}/${date.month}/${date.year}';
  }

  List<Map> _items(Map source, String key) =>
      (source[key] as List?)?.whereType<Map>().toList() ?? [];

  Widget _panel(String title, List<Widget> children) => Card(
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.all(19),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: ColoresVitalia.azulSuave,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: const Icon(
                      Icons.fact_check_outlined,
                      color: ColoresVitalia.azul,
                      size: 19,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: ColoresVitalia.texto,
                          ),
                    ),
                  ),
                ],
              ),
              const Divider(height: 24),
              ...children,
            ],
          ),
        ),
      );

  List<Widget> _content(Map<String, dynamic> overview) {
    final reports = _items(overview, 'reports');
    if (_section == _Section.comparison) {
      final groups = _items(overview, 'statistics');
      return [
        const Text(
            'Comparación descriptiva por examen, unidad, laboratorio, método informado y procedencia. Si falta el método, confírmalo en los PDF.'),
        if (widget.allowEducation)
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final report in reports)
              if (report['id'] case final String id)
                TextButton(
                  onPressed: () => Navigator.pop(context, id),
                  child: Text('Consultar orden ${report['orderNumber']}'),
                ),
          ]),
        const SizedBox(height: 10),
        if (groups.isEmpty)
          _panel('Aún no hay mediciones para comparar', [
            const Text(
                'Se requieren dos mediciones equivalentes de resultados aprobados o de PDF con texto. Excluye las sugerencias de OCR.'),
            for (final report in reports)
              Text('${report['orderNumber']}: ${_items(report, 'measurements').length} cifras ${report['measurementSource'] == 'ocr' ? 'sugeridas por OCR' : 'detectadas'}.'),
          ]),
        for (final group in groups) ...[
          _panel('${group['analyte']} · ${group['unit']}', [
            Text('${group['laboratory']} · ${group['count']} mediciones'),
            if (group['issuingLaboratory'] case final String issuer)
              Text('Emisor según PDF: $issuer'),
            Text(group['method'] is String ? "Método: ${group['method']}" : 'Método sin informar'),
            if (group['source'] == 'approved_results') const Text('Resultados aprobados de Vitalia'),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 6, children: [
              for (final (key, label) in [
                ('minimum', 'Menor'),
                ('mean', 'Promedio'),
                ('maximum', 'Mayor'),
              ])
                Chip(label: Text('$label ${_number(group[key] as num)}')),
            ]),
            const SizedBox(height: 8),
            ComparacionHistoricaSil(
              analyte: '${group['analyte']}',
              unit: '${group['unit']}',
              measurements: _items(group, 'measurements'),
            ),
            for (final measurement in _items(group, 'measurements'))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                    '${_date(measurement['authorizedAt'])} · ${measurement['orderNumber']} · ${_number(measurement['value'] as num)} ${group['unit']}'),
              ),
          ]),
          const SizedBox(height: 10),
        ],
      ];
    }
    return [
      for (final report in reports) ...[
        _panel('Orden ${report['orderNumber']}', [
          Text(
              '${report['laboratory']} · Autorizado el ${_date(report['authorizedAt'])}'),
          if (widget.allowEducation)
            if (report['id'] case final String id)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: () => Navigator.pop(context, id),
                icon: const Icon(Icons.chat_bubble_outline),
                label: const Text('Preguntar sobre este informe'),
              ),
            ),
          const SizedBox(height: 10),
          if (_section == _Section.referral) ...[
            if (report['observation'] case final String observation) ...[
              Text(
                  'Texto detectado en la solicitud ${report['reference'] ?? ''}'
                      .trim()),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: ColoresVitalia.fondoAzul,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: ColoresVitalia.borde),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.format_quote_outlined,
                      color: ColoresVitalia.azul,
                      size: 19,
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: SelectableText('«$observation»')),
                  ],
                ),
              ),
              if (report['observationExplanation']
                  case final String explanation) ...[
                const SizedBox(height: 8),
                Text(explanation),
              ],
              const SizedBox(height: 8),
              const Text(
                  'Confirma la transcripción y su significado con el laboratorio.'),
            ] else
              const Text(
                  'No se detectó una observación claramente rotulada en la solicitud.'),
          ] else ...[
            if (report['measurementSource'] == 'ocr')
              const Text('Sugerencias de OCR. Coteja cada cifra con el PDF original; no se incluyen en comparaciones automáticas.'),
            if (_items(report, 'measurements').isEmpty)
              const Text(
                  'No se reconocieron cifras con su unidad. Consulta el PDF original.'),
            for (final item in _items(report, 'measurements'))
              Padding(
                padding: const EdgeInsets.only(bottom: 11),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: ColoresVitalia.fondoAzul,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: ColoresVitalia.bordeTenue),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: ColoresVitalia.verdeSuave,
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: const Icon(
                          Icons.biotech_outlined,
                          color: ColoresVitalia.verde,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${item['analyte']} · ${_number(item['value'] as num)} ${item['unit']}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                color: ColoresVitalia.texto,
                                fontSize: 15,
                              ),
                            ),
                            if (item['explanation']
                                case final String explanation) ...[
                              const SizedBox(height: 5),
                              Text(
                                explanation,
                                style: const TextStyle(
                                  color: ColoresVitalia.textoSecundario,
                                  height: 1.45,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ]),
        const SizedBox(height: 10),
      ],
    ];
  }

  Widget _selector() {
    final theme = Theme.of(context);
    final recent = _recentReports();
    final query = _reportSearchController.text.trim().toLowerCase();
    final filtered = query.isEmpty ? recent : recent.where((report) {
      final data = [
        report['orderNumber'], report['issuingLaboratory'],
        report['externallyAuthorizedAt'], report['publishedAt'],
        ...(report['examNames'] as List? ?? const []),
      ].join(' ').toLowerCase();
      return data.contains(query);
    }).toList();
    final visible = _showAllReports ? filtered : filtered.take(8).toList();
    final selectedReports = recent.where((r) => _selected.contains(r['id'])).toList();

    return Card(
      color: ColoresVitalia.superficie,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              const Icon(Icons.auto_awesome_outlined,
                color: ColoresVitalia.verde, size: 24),
              const SizedBox(width: 10),
              Expanded(child: Text('Elige hasta cuatro informes',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800))),
            ]),
            const SizedBox(height: 8),
            const Text(
              'Partimos por los informes recientes del mismo laboratorio '
              'y examen. Puedes cambiarlos cuando quieras.',
              style: TextStyle(color: ColoresVitalia.textoSecundario)),
            const SizedBox(height: 16),
            Semantics(
              liveRegion: true,
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: ColoresVitalia.azulSuave,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: ColoresVitalia.borde),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_selected.isEmpty
                      ? 'Selecciona un informe para comenzar'
                      : '${_selected.length} ${_selected.length == 1 ? 'informe listo' : 'informes listos'}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        color: ColoresVitalia.azulActivo,
                      )),
                    if (selectedReports.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      for (final report in selectedReports)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: Row(children: [
                            const Icon(Icons.check_circle,
                              size: 16, color: ColoresVitalia.verde),
                            const SizedBox(width: 7),
                            Expanded(child: Text(
                              '${report['orderNumber'] ?? 'Informe'}'
                              ' · ${_date(report['publishedAt'] ?? report['externallyAuthorizedAt'])}',
                              style: theme.textTheme.bodySmall)),
                          ]),
                        ),
                    ],
                    if (_overview != null) ...[
                      const SizedBox(height: 6),
                      Text(MediaQuery.sizeOf(context).width < 900
                          ? 'Análisis actualizado debajo del selector.'
                          : 'Análisis actualizado a la derecha.',
                        style: const TextStyle(color: ColoresVitalia.verde,
                          fontWeight: FontWeight.w600)),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _loading || _selected.isEmpty ? null : _analyze,
              icon: _loading
                  ? const SizedBox(width: 18, height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.analytics_outlined),
              label: Text(_loading ? 'Leyendo los informes…' : 'Leer informes'),
            ),
            if (_loading) ...[
              const SizedBox(height: 8),
              const LinearProgressIndicator(
                semanticsLabel: 'Cargando resultados de los informes'),
            ],
            const SizedBox(height: 14),
            Material(
              color: ColoresVitalia.blanco,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: const BorderSide(color: ColoresVitalia.borde),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ListTile(
                    key: const Key('patient-report-change-selection'),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                    leading: const Icon(Icons.tune, color: ColoresVitalia.azul, size: 21),
                    title: const Text('Cambiar informes',
                      style: TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: const Text('Busca por folio, examen o laboratorio'),
                    trailing: Icon(_changingReports ? Icons.expand_less : Icons.expand_more,
                      size: 20),
                    onTap: () => setState(() => _changingReports = !_changingReports),
                  ),
                  if (_changingReports)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            key: const Key('patient-report-search'),
                            controller: _reportSearchController,
                            maxLines: 1,
                            minLines: 1,
                            expands: false,
                            textInputAction: TextInputAction.search,
                            onChanged: (_) => setState(() => _showAllReports = false),
                            decoration: InputDecoration(
                              hintText: 'Buscar informe',
                              semanticCounterText: '',
                              isDense: true,
                              constraints: const BoxConstraints(minHeight: 48, maxHeight: 64),
                              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                              prefixIcon: const Icon(Icons.search, size: 20),
                              prefixIconConstraints: const BoxConstraints.tightFor(width: 40, height: 44),
                              suffixIcon: query.isEmpty ? null : IconButton(
                                tooltip: 'Limpiar búsqueda',
                                icon: const Icon(Icons.close, size: 18),
                                onPressed: () => setState(() {
                                  _reportSearchController.clear();
                                  _showAllReports = false;
                                }),
                              ),
                              suffixIconConstraints: const BoxConstraints.tightFor(width: 44, height: 44),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text('${_selected.length} de 4 seleccionados · ${filtered.length} disponibles',
                            style: theme.textTheme.bodySmall),
                          if (filtered.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              child: Text(widget.reports.isEmpty
                                ? 'Todavía no hay informes publicados.'
                                : 'No encontramos informes para esa búsqueda.'),
                            ),
                          for (final report in visible) ...[
                            const Divider(height: 12),
                            CheckboxListTile(
                              key: ValueKey('select-report-${report['id']}'),
                              controlAffinity: ListTileControlAffinity.leading,
                              dense: true,
                              visualDensity: VisualDensity.compact,
                              contentPadding: EdgeInsets.zero,
                              title: Text('${report['orderNumber'] ?? 'Informe'}',
                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                              subtitle: Text(
                                '${(report['examNames'] as List? ?? const []).join(', ')}'
                                '\n${report['issuingLaboratory'] ?? 'Laboratorio no indicado'}'
                                ' · ${_date(report['publishedAt'] ?? report['externallyAuthorizedAt'])}',
                                style: const TextStyle(fontSize: 12)),
                              isThreeLine: true,
                              value: _selected.contains(report['id']),
                              onChanged: _loading || (_selected.length == 4 &&
                                  !_selected.contains(report['id']))
                                  ? null
                                  : (checked) => setState(() {
                                      final id = report['id'] as String;
                                      if (checked == true) {
                                        _selected.add(id);
                                      } else {
                                        _selected.remove(id);
                                      }
                                      _overview = null;
                                      _error = null;
                                    }),
                            ),
                          ],
                          if (filtered.length > 8 && !_showAllReports)
                            TextButton.icon(
                              onPressed: () => setState(() => _showAllReports = true),
                              icon: const Icon(Icons.expand_more),
                              label: Text('Mostrar los ${filtered.length} informes'),
                            ),
                          const SizedBox(height: 8),
                          Text('Para comparar, elige pruebas equivalentes del mismo laboratorio.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: ColoresVitalia.textoSecundario)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _contentArea() {
    final overview = _overview;
    if (overview == null) {
      return SilWorkspaceSurface(
        padding: const EdgeInsets.all(25),
        child: Semantics(
          liveRegion: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                _loading ? Icons.hourglass_top_outlined
                    : _error != null ? Icons.error_outline
                    : Icons.insights_outlined,
                color: _error != null
                    ? Theme.of(context).colorScheme.error
                    : ColoresVitalia.acento,
                size: 32,
              ),
              const SizedBox(height: 12),
              Text(
                _loading ? 'Preparando tus resultados…'
                    : _error != null ? 'No pudimos abrir los resultados'
                    : _selected.length > 1
                        ? 'Tus informes están preparados para comparar'
                        : 'Tu informe está preparado para consultar',
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  color: ColoresVitalia.azulActivo,
                  fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              Text(_loading
                  ? 'Estamos leyendo exclusivamente los documentos seleccionados.'
                  : _error ??
                      'Pulsa «Leer informes» en la tarjeta de la izquierda. '
                      'Los resultados aparecerán aquí y podrás alternar '
                      'entre mediciones, comparación y datos de la solicitud.'),
              if (_loading) ...[
                const SizedBox(height: 14),
                const LinearProgressIndicator(),
              ],
              if (_error != null && _selected.isNotEmpty) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _loading ? null : _analyze,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Reintentar lectura'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SilWorkspaceHeading(section: true, title: 'Resultados'),
        const SizedBox(height: 18),
        Wrap(
          spacing: 8,
          runSpacing: 7,
          children: [
            for (final (section, label, icon) in [
              (
                _Section.results,
                '¿Cuáles son mis resultados?',
                Icons.biotech_outlined,
              ),
              (
                _Section.comparison,
                '¿Cómo se comparan?',
                Icons.insights_outlined,
              ),
              (
                _Section.referral,
                '¿Qué dice la derivación?',
                Icons.notes_outlined,
              ),
            ])
              ChoiceChip(
                avatar: Icon(icon, size: 17),
                label: Text(label),
                selected: _section == section,
                onSelected: (_) => setState(() => _section = section),
              ),
          ],
        ),
        const SizedBox(height: 14),
        ..._content(overview),
        const SizedBox(height: 7),
        Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: ColoresVitalia.azulSuave,
          ),
          child: const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, size: 20, color: ColoresVitalia.azul),
              SizedBox(width: 9),
              Expanded(
                child: Text(
                  'Lectura de apoyo. Verifica cifras, unidades y '
                  'observaciones en los PDF originales. '
                  'Estos datos no sustituyen una evaluación profesional.',
                  style: TextStyle(
                    fontSize: 12,
                    color: ColoresVitalia.texto,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 65,
        title: const Text('Resumen de informes'),
        actions: [
          IconButton(
            tooltip: 'Ayuda y preguntas frecuentes',
            onPressed: () => PortalAyudaSil.preguntasFrecuentes(context),
            icon: const Icon(Icons.help_outline),
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: narrow ? 14 : 24,
            vertical: narrow ? 17 : 25,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1190),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SilWorkspaceHeading(
                    title: 'Comprende mejor tus exámenes',
                  ),
                  const SizedBox(height: 24),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final selector = _selector();
                      final details = KeyedSubtree(
                        key: _detailsKey,
                        child: _contentArea(),
                      );
                      if (constraints.maxWidth >= 900) {
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(width: 400, child: selector),
                            const SizedBox(width: 24),
                            Expanded(child: details),
                          ],
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          selector,
                          const SizedBox(height: 16),
                          details,
                        ],
                      );
                    },
                  ),
                  if (_loading) ...[
                    const SizedBox(height: 14),
                    const LinearProgressIndicator(
                      semanticsLabel: 'Leyendo informes seleccionados',
                    ),
                  ],
                  if (_error case final String error) ...[
                    const SizedBox(height: 12),
                    Semantics(
                      liveRegion: true,
                      child: Text(error,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          )),
                    ),
                  ],
                  const SizedBox(height: 28),
                  Text(
                    _mainSil
                        ? 'Vitalia Health · Lectura educativa. '
                            'Conserva siempre el PDF autorizado original.'
                        : 'Vitalia Health · Lectura educativa sobre documentos '
                            'ficticios. Conserva siempre el informe original.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 12,
                      color: ColoresVitalia.textoSecundario,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
