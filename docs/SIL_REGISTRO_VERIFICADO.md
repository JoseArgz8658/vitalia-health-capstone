# Verificación de correo en el registro SIL principal

## Flujo
El registro público del SIL principal exige verificar el buzón antes de insertar una nueva cuenta de rol paciente. El proveedor es el mismo que se utiliza para recuperación de contraseña (Gmail SMTP o Resend). No requiere dominio propio cuando se configura Gmail.

1. El paciente ingresa un correo válido y establece una contraseña de al menos 12 caracteres.
2. POST /api/auth/register con email y password devuelve 202 y verificationRequired:true si el proveedor acepta la solicitud de envío. No crea cuenta, no devuelve el código y no confirma existencia de cuenta.
3. El usuario ingresa el código de ocho dígitos que recibió por correo. POST /api/auth/register con email, password y verificationCode valida el código antes de insertar la cuenta. No inicia sesión automáticamente.
4. El usuario inicia sesión. El laboratorio debe verificar identidad y vincular su cuenta antes de habilitar el acceso a informes.

Un correo duplicado conserva el identificador, contraseña, permisos, sesiones e historial originales. Las respuestas de registro son iguales para cuentas existentes y nuevas. La invitación del operador sigue siendo un camino distinto que exige verificación de identidad.

## Configuración
Usar las mismas variables cifradas de Gmail o Resend que se emplean en recuperación de contraseña. El SIL principal ya no utiliza VITALIA_047_REGISTRATION_EMAIL_ALLOWLIST para permitir registros reales sin verificar. Sin proveedor, los registros reales se rechazan. Los dominios reservados no reciben correo. Únicamente en 047 sin proveedor se conserva el registro sintético reservado para compatibilidad offline de las pruebas existentes; no se habilita ningún correo real por esa vía.

## Seguridad y límites
Código aleatorio de 8 dígitos, válido 10 minutos, HMAC ligado al correo y a la contraseña elegida, máximo 5 intentos por código, 3 envíos por correo cada 15 minutos y 15 globales por instancia cada 15 minutos, además del limitador HTTP. Reenviar invalida el código previo. Una verificación exitosa consume el código antes de escribir en PostgreSQL. No se almacenan contraseñas ni códigos en claro en el servidor; solo el HMAC temporal y el correo. Los desafíos están en memoria, desaparecen al reiniciar y no son adecuados para múltiples réplicas sin almacén y límites compartidos. No se modifica el esquema 047 ni se envía información clínica. La confirmación del proveedor no garantiza entrega al buzón.

## Aceptación
Con el proveedor configurado, actualizar web y API sin reconstruir PostgreSQL. Registrar una dirección controlada distinta de una cuenta existente, confirmar que no es posible iniciar sesión antes de validar el correo, introducir el código recibido y comprobar el acceso de paciente. Repetir con código incorrecto, vencido, reenvío y correo ya registrado; verificar que no se cambia la cuenta existente. El equipo debe realizar una entrega real desde la aplicación. No compartir códigos ni contraseñas con el repositorio o chat.
