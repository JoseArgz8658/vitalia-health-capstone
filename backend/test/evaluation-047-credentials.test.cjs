const { validateEvaluationAccess } = require('../dist/database/evaluation-047');

describe('credenciales de evaluación 047 (sin acceso a bases de datos)', () => {
  const access = () => ({
    administrador:{email:'admin@example.invalid',password:'evaluacion-admin-segura'},
    operador:{email:'operador@example.invalid',password:'evaluacion-operador-segura'},
    paciente:{email:'paciente@example.invalid',password:'evaluacion-paciente-segura'},
  });

  test('acepta tres accesos independientes sin alterar las contraseñas', () => {
    const input=access();
    input.paciente.email='javiermicorreo@gamil.com';
    const result=validateEvaluationAccess(input);
    expect(result.paciente.email).toBe('javiermicorreo@gamil.com');
    expect(result.operador.password).toBe(input.operador.password);
  });

  test('no permite compartir una dirección entre roles', () => {
    const input=access();
    input.paciente.email=input.operador.email;
    expect(()=>validateEvaluationAccess(input)).toThrow();
  });

  test('no permite contraseñas cortas, correos inválidos ni roles inesperados', () => {
    const short=access();
    short.operador.password='12345';
    expect(()=>validateEvaluationAccess(short)).toThrow();
    const invalid=access();
    invalid.paciente.email='no es correo';
    expect(()=>validateEvaluationAccess(invalid)).toThrow();
    const extra=access();
    extra.validador={email:'validador@example.invalid',password:'clave-segura-larga'};
    expect(()=>validateEvaluationAccess(extra)).toThrow();
  });
});
