# Diseño de cierre: admisión previa y notificaciones persistentes

**Estado: diseño y SQL candidato versionados; no incorporados al migrador
de instalación ni aplicados a PostgreSQL del usuario.**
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


## D. Candidato SQL y ensayo controlado

El archivo [048_sil_admissions_notices.sql](../backend/database/candidates/048_sil_admissions_notices.sql)
se conserva fuera de `database/migrations` intencionalmente. El instalador y el
verificador 047 continúan exigiendo su historial original. No ejecutar este
archivo a mano en una instalación existente.

El ensayo `backend/test/rehearse-048.cjs` se ejecuta después del recorrido SIL
sobre el PostgreSQL descartable del job database-safety. Exige explícitamente
GitHub Actions, identidad de base/usuario y conexión loopback. Aplica el SQL
dentro de una transacción, compara las huellas de las filas históricas, prueba
restricciones de aislamiento, borrado lógico de datos personales, unicidad de
avisos y transiciones de intentos, y revierte la transacción incluso al fallar.
Comprueba también que las tablas candidatas no existan al finalizar.

La función de encolado se deberá llamar dentro de la transacción real de
publicación. Las funciones de claim y settle son primitivas de persistencia,
no un worker SMTP activo. Antes de activar el worker, retirar el envío
inmediato del router para no duplicar notificaciones. Nunca generar avisos
retroactivos para informes históricos. Los intentos con resultado incierto se
detienen: no se reintentan automáticamente. El ensayo SQL no demuestra todavía
la concurrencia real entre procesos, recepción SMTP ni recuperación por
reinicio de un worker. La integración de backend, Flutter, permisos de
ejecución, migrador controlado y prueba de actualización en una instalación
dedicada quedan pendientes.

## E. Integración candidata de preadmisión

El servicio Express y el formulario Flutter están conectados mediante la opción
`VITALIA_SIL_PREADMISSION=YES`, apagada por defecto y no incorporada al instalador.
La API comprueba la presencia de las tablas nuevas antes de operar. En 047 la
lista de pacientes no anuncia esta capacidad. Crear ficha e invitación es atómico;
no se devuelve el código al operador, solo se envía por Gmail al destinatario
permitido. La activación existente consolida la cuenta, persona, ficha, evidencia
 del buzón y auditoría en una transacción; la invitación tradicional no puede
reemplazar una preadmisión activa. Se permite listar y cancelar pendientes;
la expiración se limpia al operar sobre ese laboratorio. No hay todavía edición
de borradores ni barrido autónomo de expiraciones. En caso de fallo de envío,
se conserva la ficha pendiente para cancelación y nueva emisión controlada.
El ensayo de servicio usa savepoints dentro de la transacción de PostgreSQL
candidato; no transmite mensajes reales ni demuestra entrega Gmail o dos procesos
concurrentes. El interruptor debe permanecer apagado hasta autorizar el migrador.

## F. Procesador candidato de avisos

`VITALIA_SIL_PUBLICATION_OUTBOX=YES` (apagado por defecto) requiere el historial 048
aprobado y las funciones SQL. El arranque verifica estas condiciones; no aplica
DDL. El backend encola al publicar, y el router evita el SMTP inmediato 047.
El procesador reclama de uno en uno cada cinco segundos, revalida rol, vínculo,
informe y evidencia de correo, y guarda resultado por attempt_id. No reclama
cuando falta configuración Gmail. Los errores ambiguos se detienen; solo un
rechazo SMTP explícito o un fallo inequívoco previo a DATA admite reintento.
El mensaje es genérico y utiliza Message-ID estable sin valores clínicos.
El portal operador muestra el estado persistente en el detalle de la orden.
La prueba de OTP de registro nuevo guarda evidencia atómicamente con la cuenta;
la preadmisión la guarda durante activación. Las cuentas antiguas y sintéticas
sin evidencia no reciben avisos del worker. La invitación tradicional sigue
sin acreditar el buzón: queda pendiente un OTP para cuentas existentes.
El worker usa por ahora el pool de la API; separación de usuarios, permisos,
ensayo de concurrencia y entrega real Gmail siguen pendientes. El candidato no
se activa en Docker 047 ni se instala automáticamente.

## G. Rectificación pendiente y vencimiento automático

El operador puede abrir y rectificar una ficha pendiente con revisión optimista
(revision), nuevo cotejo presencial y auditoría por nombres de campos. El correo
no se cambia: cancelar y emitir una nueva invitación. La activación, edición y
cancelación coordinan el bloqueo de la invitación antes de actualizar la ficha.
El mantenimiento automático, solo en una instancia con 048 aprobada y la opción
habilitada, reclama hasta 50 fichas vencidas por pasada cada 60 s con SKIP LOCKED.
Invalida la invitación, retira los datos personales y audita el vencimiento con
actor nulo reservado al sistema. No depende de SMTP ni de una sesión humana.
La retención mínima y las pruebas nuevas aún requieren verificación CI.

## H. Acreditación de correo de cuentas existentes

Mi perfil ofrece Verificar mi correo solo si está habilitado el outbox 048.
El desafío de ocho dígitos usa el mecanismo HMAC en memoria existente, pero
con instancia independiente, destinatario tomado de la cuenta autenticada y
vinculación a cuenta, credencial vigente y sesión. La confirmación consume el
código bajo bloqueo de cuenta y registra evidencia authenticated_otp en la
misma transacción; no acredita cuentas antiguas por su mera existencia. No
se puede cambiar el correo ni consultar credenciales desde la API. El OTP
vence a los diez minutos, con límites de solicitud e intentos. Las pruebas
usan correo sintético y callback controlado, no SMTP real.

## I. Separación de privilegios candidata

El módulo evaluation-048-access define el conjunto de permisos de dos roles
no propietarios: vitalia_eval048_api y vitalia_eval048_worker. La API reutiliza
los permisos limitados de la instalación nativa y agrega acceso a las tablas
048; no puede modificar el historial de migraciones ni borrar auditorías.
El worker no puede leer PDF, hash de contraseñas ni fichas pendientes: solo
columnas de elegibilidad y los estados de su cola. La API no reclama avisos.
Al activar las extensiones 048, el arranque Docker exige la cuenta API restringida
 y una credencial diferente para el pool del worker. El esquema 047 conserva
su configuración. Los GRANT se ensayan bajo SET LOCAL ROLE y se revierten con
el candidato. Todavía no hay aprovisionamiento de roles en Docker ni cambio
del script de actualización del usuario. Se exige probar los recorridos completos
con conexiones reales de cada rol antes de aprobar la migración.

## J. Procedimiento candidato de actualización Docker

El módulo evaluation-048-upgrade proporciona un preflight de solo lectura y
un núcleo transaccional de instalación. El CLI candidato no se conecta a
ningún host distinto de postgres ni a bases sin la identidad y credencial
047 dedicadas. Exige PostgreSQL 16, propietario esperado, checksum íntegro
del historial 047, ausencia de otras conexiones, aprobación explícita,
confirmación de la instancia y la protección histórica de respaldo verificable.
No genera copias ni cierra conexiones. El candidato crea las tablas, roles
restringidos con credenciales SCRAM derivadas por propósito, permisos y entrada
048 del historial en una sola transacción. No reconstruye ni cambia filas
históricas; una falla revierte el bloque completo. Una segunda invocación
verifica la huella 048 sin reaprovisionar roles. El ensayo en CI invoca el núcleo
con credenciales sintéticas y verifica el rollback de filas, ledger y roles.

**No ejecutar todavía en el computador del usuario.** El actualizador de
PowerShell, el Compose y las verificaciones del instalador 047 siguen siendo
estrictamente 047; hay que integrarlos para pasar las credenciales derivadas a
API/worker sin imprimirlas, verificar privilegios mediante conexiones reales,
arrancar y recorrer los tres roles antes de promover esta versión. La opción
histórica de respaldo no se elimina ni se inventa una huella. Sin cumplir esa
protección no hay aplicación autorizada. Mantener 047 operativo hasta entonces.
