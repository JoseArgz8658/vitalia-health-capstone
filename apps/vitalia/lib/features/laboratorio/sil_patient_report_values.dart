import 'package:flutter/material.dart';

/// Presenta los valores autorizados devueltos por el backend.
/// No clasifica resultados ni infiere valores faltantes.
class SilPatientReportValues extends StatelessWidget {
  const SilPatientReportValues({super.key, required this.overview});

  final Future<Map<String, dynamic>> overview;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return FutureBuilder<Map<String, dynamic>>(
      future: overview,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return Semantics(
            liveRegion: true,
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Row(
                children: [
                  SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                  SizedBox(width: 12),
                  Flexible(child: Text('Cargando resultados…')),
                ],
              ),
            ),
          );
        }

        final reports = snapshot.data?['reports'];
        final report = reports is List && reports.length == 1 && reports.single is Map
            ? reports.single as Map
            : null;
        final raw = report?['measurements'];
        final measurements = raw is List
            ? raw.whereType<Map>().where((item) =>
                item['analyte'] is String &&
                (item['analyte'] as String).trim().isNotEmpty &&
                item['unit'] is String &&
                (item['unit'] as String).trim().isNotEmpty &&
                item['value'] is num &&
                (item['value'] as num).isFinite).toList()
            : <Map>[];

        final qualitative = (report?['qualitativeMeasurements'] as List? ?? []).whereType<Map>();

        return Container(
          width: double.infinity,
          padding: EdgeInsets.all(MediaQuery.sizeOf(context).width < 600 ? 12 : 16),
          decoration: BoxDecoration(
            color: colors.primaryContainer.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: colors.primary.withValues(alpha: 0.25)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.biotech_outlined, color: colors.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('Tus resultados',
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (snapshot.hasError || report == null)
                const Text('No fue posible consultar los datos de este informe. Puedes revisar el PDF publicado.')
              else if (measurements.isEmpty && qualitative.isEmpty)
                const Text('No se pudieron identificar cifras y unidades con suficiente certeza en el PDF. Revisa el documento original.')
              else
                LayoutBuilder(
                  builder: (context, constraints) {
                    final twoColumns = constraints.maxWidth >= 280 &&
                        MediaQuery.textScalerOf(context).scale(14) <= 16;
                    final width = twoColumns ? (constraints.maxWidth - 12) / 2
                        : constraints.maxWidth;
                    return Wrap(
                      spacing: 12,
                      runSpacing: 10,
                      children: [
                        for (final item in measurements)
                          SizedBox(
                            width: width,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: colors.surface,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: colors.outlineVariant),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(item['analyte'] as String,
                                        style: theme.textTheme.bodyMedium),
                                    const SizedBox(height: 2),
                                    Text(
                                      (item['documentValue'] as String? ??
                                          (item['value'] as num).toString().replaceAll('.', ',')) +
                                          ' ' + (item['unit'] as String),
                                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                                    ),
                                    if (item['referenceInterval'] case final String reference)
                                      Text('Referencia del documento: $reference'),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              for (final item in qualitative)
                ListTile(
                  dense: true,
                  title: Text(item['analyte'].toString()),
                  subtitle: Text(item['value'].toString()),
                ),
              const SizedBox(height: 10),
              Text(
                switch (report?['measurementSource']) {
                  'approved_results' => 'Resultados aprobados de Vitalia, verificados con el PDF publicado.',
                  'ocr' => 'Sugerencias de OCR: coteja cada cifra con el PDF original. No se incluyen en comparaciones automáticas.',
                  _ => 'Datos extraídos del PDF. Confírmalos en el original. Esta vista no entrega diagnósticos ni clasifica resultados.',
                },
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        );
      },
    );
  }
}
