import 'package:flutter/material.dart';

String _two(int value) => value.toString().padLeft(2, '0');

String silCivilLabel(DateTime date) =>
    '${_two(date.day)}/${_two(date.month)}/${date.year}';

String silCivilIso(DateTime date) =>
    '${date.year}-${_two(date.month)}-${_two(date.day)}';

/// A calendar day, stored at UTC midnight on the wire instead of converting
/// the operator's local midnight (which may shift the date).
DateTime? silPastCivilDate(String raw, {DateTime? now}) {
  final value = raw.trim();
  final local = RegExp(r'^(\d{2})/(\d{2})/(\d{4})$').firstMatch(value);
  final iso = local == null
      ? value
      : '${local[3]}-${local[2]}-${local[1]}';
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(iso)) return null;
  final date = DateTime.tryParse('${iso}T00:00:00Z');
  final today = now ?? DateTime.now();
  if (date == null || silCivilIso(date) != iso || date.year < 1900 ||
      date.isAfter(DateTime.utc(today.year, today.month, today.day))) {
    return null;
  }
  return date;
}

String silSuggestedCivilLabel(String? text) {
  if (text == null || text.isEmpty) return '';
  final date = silPastCivilDate(text);
  return date == null ? '' : silCivilLabel(date);
}

Future<void> silPickCivilDate(
  BuildContext context,
  TextEditingController controller, {
  VoidCallback? onChanged,
}) async {
  final today = DateUtils.dateOnly(DateTime.now());
  final current = silPastCivilDate(controller.text);
  final picked = await showDatePicker(
    context: context,
    initialDate: current == null
        ? today
        : DateTime(current.year, current.month, current.day),
    firstDate: DateTime(1900),
    lastDate: today,
    confirmText: 'Usar fecha',
    cancelText: 'Cancelar',
  );
  if (picked == null || !context.mounted) return;
  controller.text = silCivilLabel(picked);
  onChanged?.call();
}
