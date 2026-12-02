import 'package:flutter_test/flutter_test.dart';
import 'package:vitalia_health/features/laboratorio/sil_activation_links.dart';

void main() {
  test('operador obtiene enlace HTTPS absoluto sin incluir código', () {
    final link = silActivationLink(
      page: Uri.parse('https://vitalia-lab.tail.example.ts.net/#/administracion'),
      patient: false,
    );
    expect(link, 'https://vitalia-lab.tail.example.ts.net/#/activar-operador');
    expect(link, isNot(contains('?code=')));
  });

  test('paciente obtiene ruta de activación en el origen abierto', () {
    expect(
      silActivationLink(
        page: Uri.parse('http://127.0.0.1:5173/'),
        patient: true,
      ),
      'http://127.0.0.1:5173/#/activar-portal',
    );
  });

  test('sin origen web solo entrega ruta relativa', () {
    expect(
      silActivationLink(page: Uri.parse('file:///app/main.dart'), patient: true),
      '/#/activar-portal',
    );
  });
}
