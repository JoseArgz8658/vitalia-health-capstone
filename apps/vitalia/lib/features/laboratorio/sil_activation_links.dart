/// Enlaces públicos para activar invitaciones.
/// Nunca incluye códigos ni credenciales en la URL.
String silActivationLink({
  required Uri page,
  required bool patient,
}) {
  final route = patient ? '/#/activar-portal' : '/#/activar-operador';
  if (page.scheme != 'https' && page.scheme != 'http') return route;
  return '${page.origin}$route';
}
