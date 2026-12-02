# Diseño de cierre: admisión previa y notificaciones persistentes

**Estado: propuesta técnica, no implementada ni aplicada en PostgreSQL.**
Base: esquema 047 y PR #84. No modificar migraciones históricas. La incorporación
requiere una migración aditiva, permisos mínimos, pruebas de actualización y
autorización expresa antes de aplicarla a una instalación existente.

## A. Ficha antes de la activación

Actualmente una ficha `vitalia_people` exige `account_id` no nulo; una invitación
no crea una cuenta. No crear cuentas con contraseñas inventadas ni insertar datos
personales en el JSON de auditoría. Proponer una entidad separada de preadmisión
que solo contenga los datos mínimos necesarios.

| Entidad propuesta | Campos y restricciones |
|---|---|
| sil_pending_admissions | id UUID, lab_id FK, invitation_id FK, created_by FK, nombre/apellidos, fecha nacimiento, RUT normalizado opcional, contacto opcional, revisión, estado pending/consumed/expired/cancelled, timestamps, expires_at. Vinculación compuesta invitación/laboratorio, un único registro activo por invitación. |
| sil_admission_audit | id, lab_id, admission_id, actor_id, acción enumerada, motivo enumerado, nombres de campos modificados, instante. Sin valores personales, RUT ni códigos. Inmutable. |
| email_verification_evidence | account_id FK, dirección exacta normalizada o hash con clave de servidor, método, verified_at, revoked_at. No almacenar OTP ni contraseña. |

Flujo:
1. Operador activo crea preadmisión sin orden y coteja documento original. Se
   validan formato, fecha y RUT; esto no acredita por sí solo la titularidad.
   La UI distingue "Ficha pendiente de activación", "Cotejo presencial" y
   "Correo verificado". Solo el laboratorio autorizado puede consultar/editar.
2. Emitir invitación y guardar ficha en una sola transacción. No asignar permisos
   ni hacer visible un informe hasta activación. Confirmar por pantalla el estado
   de envío; no prometer entrega. Evitar múltiples invitaciones vivas del mismo
   laboratorio/correo con bloqueo de transacción.
3. Activación: exigir token vigente, un solo uso y prueba de control del buzón
   separada si el token fue entregado presencialmente. Bloquear la fila y
   volver a comprobar membresía, laboratorio, revisión y coincidencias.
   Insertar cuenta/persona/identificador/vínculo, consumir invitación y
   preadmisión, y auditar en una transacción. La unicidad de correo y RUT
   debe impedir que una carrera cree duplicados. Si ya existe cuenta, no
   fusionar ni trasladar informes automáticamente: pedir autenticación y
   vinculación, luego cotejar los datos con resolución humana.
4. Tras consumir/cancelar/vencer, aplicar una política explícita de retención:
   purgar el borrador personal cuando corresponda y mantener solo evidencia
   mínima no clínica. No duplicar datos indefinidamente. Reemitir preservando
   el borrador únicamente con revisión y autorización. No permitir descarga
   global de preadmisiones.

Rectificaciones: no cambiar un RUT ya acreditado a otro titular en el editor.
Resolver discrepancias mediante un procedimiento independiente con revisión
autorizada, documentación del motivo y comprobación de titularidad. El historial
de informes sigue vinculado a su cuenta original. No guardar copias de cédulas.

## B. Aviso de publicación duradero (patrón transactional outbox)

En 047 actual, el informe y el evento report_published se confirman antes de
intentar SMTP. Si el proceso se detiene entre ambas acciones, no hay registro
del intento. El estado de la respuesta HTTP no sobrevive al reinicio. Tampoco se
conserva prueba de verificación del buzón para registros antiguos; por ello
mantener la allowlist de evaluación hasta disponer de evidencia persistente.

Proponer una tabla sil_publication_notices con report_id PK/FK, status
(pending, sending, accepted, retry, failed, skipped, uncertain), attempts,
next_attempt_at, lease_until, attempt_id, created_at, updated_at y error_code
enumerado no sensible. No guardar cuerpo, resultados, PDF, contraseñas ni
direcciones adicionales. Obtener la dirección actual desde el informe y su
cuenta autorizada justo antes del intento. No notificar cuentas semilla sin
verificación; no confundir vinculación clínica con control de correo.

- Crear el aviso en la misma transacción que publica el informe, con unicidad
  por report_id; si falla la escritura del aviso, la publicación aún no ha
  sido confirmada. SMTP nunca forma parte de esa transacción.
- Worker con permisos acotados toma pendientes por lotes con FOR UPDATE SKIP
  LOCKED, lease y attempt_id. No mantener una transacción durante la conexión
  SMTP. Antes de enviar, revalidar informe publicado, cuenta, rol, membresía,
  laboratorio activo, evidencia del buzón y política de entorno.
- Accepted significa aceptación por SMTP, no entrega al buzón. Reintentar solo
  fallos inequívocamente anteriores a la aceptación, con backoff y límite de
  intentos. Un timeout o caída después de intentar SMTP deja estado uncertain;
  no se reenvía automáticamente sin reconciliación. SMTP no ofrece garantía
  exactamente una vez. Usar Message-ID estable como ayuda, no como garantía.
- UI muestra estado persistente y, para errores definitivos, opción de
  revisión/reintento autorizado; no permite que el aviso cambie el estado
  clínico ni se consulte desde otro laboratorio.
- Separar usuario propietario/migrador del usuario API y permisos del worker;
  ensayar arranque y actualización sin cambiar la base local 047.

## C. Criterios de aceptación

Pruebas sintéticas: preadmisión sin orden; aislamiento de laboratorio; operador
desactivado; invitación expirada/reutilizada; duplicidad de correo/RUT; revisión
desactualizada; activación atómica y recuperación tras fallo; ausencia de datos
personales en logs. Para avisos: reinicio antes/después del intento, dos workers,
publicación duplicada, SMTP rechazado, timeout ambiguo, cambio de correo o
desvinculación, cuenta sintética, límites de reintento, estado consultable.
Ensayar contra PostgreSQL aislado y preservar registros históricos.

**Decisión pendiente:** alcance y retención de preadmisiones, método de
rectificación de identidad acreditada y autorización de migración aditiva.
No aplicar SQL ni alterar esquema 047 del usuario en esta etapa.
