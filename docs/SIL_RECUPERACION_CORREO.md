# Recuperación de acceso por correo (SIL principal)

## Alcance

La solicitud pública de recuperación permite ingresar el correo registrado y recibir un código temporal. No revela si existe una cuenta. La clave de respaldo anterior continúa disponible. No requiere una migración ni reconstruir el esquema 047.

El código tiene una firma HMAC-SHA256, una parte aleatoria y vigencia de 15 minutos. Está vinculado al identificador, correo y hash de contraseña de la cuenta. Cambiar la contraseña invalida el código, los demás códigos emitidos para esa credencial y la clave de respaldo; la transacción elimina las sesiones de paciente. Se conserva la auditoría de recuperación. Los códigos no se devuelven en la API ni se registran en logs de la aplicación. El envío omite dominios reservados y exige una cuenta activa vinculada a un laboratorio.

## Configuración (deshabilitada por defecto)

El adaptador usa la API HTTPS de Resend sin una nueva dependencia de npm. Se requiere un remitente de un dominio verificado y una clave de API de envío. Antes de habilitarlo, aprobar proveedor y tratamiento de direcciones de correo. No enviar datos clínicos ni usar destinatarios de terceros para las pruebas.

Variables de entorno del servidor (no incorporar valores al repositorio):
- VITALIA_RECOVERY_SIGNING_KEY: secreto aleatorio estable de 32 bytes, codificado en 64 caracteres hexadecimales. Generarlo localmente con `node -e "process.stdout.write(require('node:crypto').randomBytes(32).toString('hex'))"`.
- VITALIA_RECOVERY_RESEND_API_KEY: clave de envío del proveedor.
- VITALIA_RECOVERY_FROM: dirección remitente verificada.

Compose 047 admite las tres variables desde el entorno de ejecución. Deben configurarse de forma segura y estar disponibles en cada inicio/actualización de la API. No imprimirlas en consola ni compartirlas por GitHub. La rotación del secreto invalida códigos pendientes. La falta de configuración devuelve una indisponibilidad explícita; no se simula el envío. La respuesta 202 informa que se procesó la solicitud, no confirma entrega al buzón.

## Prueba de aceptación antes de habilitar

1. Configurar el remitente y las credenciales en el equipo de evaluación.
2. Crear y activar una cuenta de prueba controlada por el equipo con una dirección que pueda recibir mensajes, mediante la invitación del operador del SIL principal. No cambiar silenciosamente las cuentas existentes ni quitar las restricciones de datos sintéticos de evaluación.
3. Cerrar sesión y solicitar un código a la dirección registrada.
4. Confirmar recepción en el buzón, pegar el código, cambiar la contraseña e iniciar sesión.
5. Verificar rechazo de la clave anterior, del código reutilizado, vencido o alterado; confirmar cierre de sesiones antiguas, ausencia de datos clínicos en el mensaje y respuesta genérica para cuenta inexistente.
6. Confirmar que el flujo de respaldo anterior sigue funcionando. Si falla el proveedor, no declarar aprobada la entrega.

El límite de solicitud es de tres por cuenta y treinta por conexión cada 15 minutos, en memoria por proceso. Para una operación distribuida se requiere un limitador compartido. Los fallos de entrega se registran sin correo ni código; la aceptación del proveedor no acredita llegada al buzón. Los registros históricos con dominios reservados siguen sin recibir correo real y requieren actualización de identidad verificada, no renombrado automático.
