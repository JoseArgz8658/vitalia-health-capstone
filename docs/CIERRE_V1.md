# Vitalia Health v1.0.0 · Candidato de cierre

Fecha de revisión: 2 de diciembre de 2026. Base de trabajo: `develop` en
`bc7aef5`. La [matriz de evidencias](evidencias/matriz_evidencias.csv) conserva
las ejecuciones históricas. Las columnas de v1 describen el alcance actual y la
evidencia aún necesaria.

## Actualización en Windows

Desde un checkout del commit aprobado, con Docker Desktop iniciado:

```powershell
.\deploy\evaluacion-047.ps1 -Accion Preflight
.\deploy\evaluacion-047.ps1 -Accion ActualizarAplicacion
.\deploy\evaluacion-047.ps1 -Accion Verificar
Start-Process msedge 'http://127.0.0.1:5173'
```

**ActualizarAplicacion** actualiza frontend y API sobre la instancia dedicada
existente. Estos cambios no incorporan migraciones. Mantén el mismo usuario de
Windows, la clave DPAPI y el volumen PostgreSQL 047.
[Instalación y recuperación del entorno anterior](PRESENTACION_WINDOWS_047.md).

## Estado de la actualización 048

El commit `5b43c93` aprobó [la integración SIL](https://github.com/JoseArgz8658/vitalia-health-capstone/actions/runs/46836586873), Windows y Android. Los registros de CI verifican 1.053 pruebas Jest en 84 suites, la actualización de un PostgreSQL sintético 047 a 048, cuatro accesos (tres roles), PDF, permisos de conexiones reales y persistencia tras reinicio. La prueba no constituye aceptación de una instalación del equipo.

El commit `4922eff` aprobó [integración SIL](https://github.com/JoseArgz8658/vitalia-health-capstone/actions/runs/46840470540), [Windows](https://github.com/JoseArgz8658/vitalia-health-capstone/actions/runs/46840470356) y [Android](https://github.com/JoseArgz8658/vitalia-health-capstone/actions/runs/46840470387). Los registros muestran 1.054 pruebas Jest en 84 suites, auditoría de autoservicio sin valores ni duplicados, conexiones en contenedores separados, continuidad del portal sin worker y persistencia tras reinicio. Estas evidencias corresponden al candidato ensayado, no a la instalación local.

El commit `47096f4` también aprobó [SIL](https://github.com/JoseArgz8658/vitalia-health-capstone/actions/runs/46842680278), [Windows](https://github.com/JoseArgz8658/vitalia-health-capstone/actions/runs/46842680436) y [Android](https://github.com/JoseArgz8658/vitalia-health-capstone/actions/runs/46842680261): 1.054/1.054 pruebas Jest, 84/84 suites y continuidad de accesos al migrar de 047 a 048, con consultas bloqueadas antes de verificar el historial.

La 048 conserva el volumen dedicado y añade preadmisiones, evidencia de correo
verificado, auditoría de admisión y autoservicio, y cola persistente de avisos.
En el candidato posterior a `8b441e3`, el procesador SMTP se ejecuta en un
contenedor `publication-worker` separado, con rol propio, sin credenciales de
API o propietario ni puertos publicados. La API mantiene las funciones de correo
necesarias para OTP. El portal puede operar con el procesador detenido. El estado
saludable del worker confirma su inicio, no la entrega efectiva de Gmail.
La auditoría de autoservicio guarda la cuenta, fecha, acción y nombres de los
campos que cambiaron, sin valores; la API solo puede insertar eventos. No se
expone una interfaz de consulta ni se generan eventos retroactivos.
Estos cambios modifican la huella del candidato 048 aún no liberado; una 048
instalada desde un candidato anterior se bloqueará y requerirá un procedimiento
aditivo explícito, no una modificación manual de su historial. La superposición `compose.evaluacion-048.yaml` no migra
ni crea datos. El instalador incorpora acciones explícitas:

```powershell
.\deploy\evaluacion-047.ps1 -Accion Estado048
.\deploy\evaluacion-047.ps1 -Accion Iniciar048
.\deploy\evaluacion-047.ps1 -Accion Verificar048
```

La primera requiere PostgreSQL iniciado y la imagen candidata ya construida.
La segunda requiere una 048 previamente aplicada y verificada, además de la
compilación web existente. No ejecutar Iniciar048 como sustituto de una
migración. `Verificar048` comprueba los cuatro accesos, los roles de los servicios
activos y el estado saludable del worker; la entrega Gmail requiere comprobación
independiente. `Credenciales048` permite consultar los accesos de evaluación
solo después de verificar el historial exacto, conservando la personalización
DPAPI existente. No compartir esa salida ni registrarla en evidencias.
`Documentos048 -NuevaSerie` genera los PDF académicos sintéticos para el mismo paciente de evaluación, sin modificar la base. `PrepararIA048` descarga el modelo en su volumen Ollama y habilita la IA con los roles restringidos 048, sin ejecutar migraciones. Ambos requieren una 048 ya verificada y PostgreSQL iniciado; estas dos acciones nuevas requieren confirmar su CI posterior a `47096f4`.
Estas acciones no aplican migraciones ni reconstruyen datos. Las acciones de
preparación y reconstrucción 047 no son procedimientos
de actualización a 048.

El actualizador de mantenimiento conserva la autorización explícita, la
identidad de instancia, el historial exacto y la comprobación de conexiones
activas. Para aplicar exige también un archivo existente en
`/run/vitalia/backup-047.dump`, montado en solo lectura, con cabecera de archivo
custom de PostgreSQL y SHA-256 coincidente con
`VITALIA_MAIN_BACKUP_SHA256`. La huella por sí sola ya no es suficiente.
Esta verificación de integridad no demuestra restaurabilidad ni procedencia;
la evidencia de recuperación debe comprobarse por separado. No se genera un
respaldo ni se ejecuta la migración desde el instalador. Los respaldos de CI
contienen exclusivamente datos sintéticos y se retiran al finalizar.

Mientras la actualización local no esté autorizada y verificada, conserva la
instalación 047. No uses procedimientos de reconstrucción o eliminación de
volúmenes. El ensayo Gmail con una bandeja autorizada, la aceptación local y
el resultado CI de los cambios posteriores a `47096f4` siguen pendientes.

## Preparación de la presentación

Elige el procedimiento que corresponda al esquema real de la instalación existente. No cambies de esquema en el ensayo sin autorización y evidencia de recuperación. Los siguientes comandos solo corresponden a instalaciones dedicadas 047/048 identificadas con su clave DPAPI; no se aplican a una base 046 ni al proyecto Docker principal anterior.

| Tarea | Instalación 047 | Instalación 048 ya migrada |
|---|---|---|
| Iniciar | `Iniciar` | `Iniciar048` |
| Comprobar | `Verificar` | `Verificar048` |
| Consultar accesos localmente | `Credenciales` | `Credenciales048` |
| Generar PDF de ensayo | `Documentos -NuevaSerie` | `Documentos048 -NuevaSerie` |
| Preparar modelo (opcional) | `PrepararIA` | `PrepararIA048` |

Usa cada acción con `.\deploy\evaluacion-047.ps1 -Accion <acción>` desde la raíz del repositorio. El resultado de `Credenciales` o `Credenciales048` es privado; no incluirlo en capturas, logs o diapositivas. La aplicación se abre en `http://127.0.0.1:5173`.

## Ensayo por rol

1. **Administración.** Abre `/#/administracion`. Revisa el laboratorio, sus sedes
   y el alcance de un operador. Cambia un permiso en la evaluación y revisa la
   auditoría administrativa.
2. **Paciente.** En **Mi cuenta → Mi perfil → Completar o editar ficha**, guarda
   nombres, apellidos, fecha de nacimiento y contacto aun sin orden. El RUT
   declarado no acredita identidad. El editor bloquea cambios de identidad si
   el RUT ya está verificado. El correo de acceso se conserva separado.
3. **Operador.** Abre `/#/laboratorio`. Usa un código de vinculación o una
   invitación tras el cotejo. Recibe la solicitud, revisa las propuestas del
   extractor y selecciona el paciente. Registra la orden, adjunta un informe
   autorizado, revisa el original y publica. El directorio busca por nombres
   completos, correo y RUT exacto verificado en el laboratorio activo.
4. **Paciente.** Abre **Mis informes**. Filtra, descarga y compara. Abre
   **Entender mis resultados** y distingue la fuente de la respuesta. Reinicia
   la evaluación y verifica que el informe y su evento de auditoría persistan.

## Correo, IA y documentos

- Gmail es el proveedor predeterminado de Compose 047. Conserva las variables
  de Gmail SMTP ya configuradas en el equipo. El aviso de publicación usa el
  correo de la cuenta activa vinculada y, en 047, solo los destinatarios
  incluidos explícitamente en `VITALIA_047_REGISTRATION_EMAIL_ALLOWLIST`. El
  aviso se intenta después de confirmar la publicación y carece de datos
  clínicos, adjuntos o enlaces. «Aceptado» indica que SMTP aceptó el mensaje.
  El fallo SMTP se informa al operador sin revertir la publicación. El
  intento es único por publicación y carece de cola duradera y reintento.
  [Registro verificado](SIL_REGISTRO_VERIFICADO.md).
- Con Vitalia ya iniciada, ejecuta **PrepararIA** en 047 o **PrepararIA048** en 048 (tras confirmar el CI de esta última acción).
  Descarga `qwen3:4b-instruct` en un volumen propio de Ollama y reinicia los
  servicios web/API para habilitarlo. La API de Ollama queda en la red de
  Compose. Usa «Explícame qué se mide aquí como si fuera mi primer examen»
  en un informe con glicemia y HbA1c y registra la fuente mostrada. Las
  respuestas de catálogo se mantienen y el modelo carece de acceso al PDF y
  a las cifras. El procedimiento web local funciona en el puerto 5173.
  En la prueba aislada, Ollama 0.40.0 y `qwen3:4b-instruct` respondieron desde
  el servicio del portal con `modelo_local` en 13,9 s al cargar el modelo y
  4,5 s con el modelo ya cargado. Se usaron prestaciones sintéticas, una
  consulta de base simulada y CPU, con el límite original de 18 s. El contexto
  pasó de 2.521 a 311 tokens para esta consulta. Los tiempos varían por equipo.
- La prelectura usa OCR local ante un PDF sin capa de texto y conserva los
  límites de tamaño, páginas y tiempo. Una sugerencia OCR debe cotejarse
  con el original. Si se agota el tiempo o no se obtiene texto utilizable,
  permanece el ingreso manual con cotejo obligatorio. El OCR nuevo cubre
  solicitudes, derivaciones pendientes y vista previa de resultados. En resultados
  se exige coincidencia exacta de códigos de muestra, analitos y unidades; un
  escaneo de baja confianza o sin texto no genera sugerencias. No se persisten
  cifras durante la prelectura y el operador debe cotejar el PDF antes de aplicar
  las sugerencias. La revisión posterior sigue siendo obligatoria.

## Brechas y exclusiones

La ficha se guarda en el esquema 047 con control de versión. En Pacientes → Acciones →
Revisar ficha e identidad, un operador del laboratorio vinculado puede completar,
cotejar y rectificar una ficha sin orden médica, después de que la cuenta esté
activada o vinculada. El cotejo presencial exige confirmación y motivo; un RUT
válido se marca verificado solamente después de ese cotejo humano. Los datos
compartidos de identidad no deben reasignarse a otra persona. Las rectificaciones
de identidad ya verificada exigen el motivo explícito correspondiente; el RUT
verificado no se puede sustituir mediante este editor, ya que los informes
históricos pertenecen a la cuenta. Cada cotejo
actualiza la evidencia del vínculo y registra en auditoría 047 el subtipo
profile_identity_reviewed con responsable, fecha, referencia, motivo y nombres
de campos cambiados (no sus valores). La consulta de los últimos diez eventos
se limita al laboratorio. En 047 no se crea una ficha antes de activar la cuenta. El candidato 048 permite
preadmisión con invitación, rectificación, cancelación, vencimiento y auditoría
asociada; su uso local requiere la actualización autorizada. La auditoría de
cambios autónomos del paciente está incorporada en el nuevo candidato 048,
ensayada en CI `4922eff`; no se ha comprobado en el equipo local.
Confirmar la asociación al laboratorio y verificar un RUT son acciones distintas.

En 047 la API Docker todavía usa el propietario. En 048 la configuración candidata
usa roles restringidos separados, ensayados con conexiones reales en CI; el
candidato `4922eff` separa el proceso SMTP en un contenedor y supera la prueba de continuidad del portal sin worker. El aviso por correo aún requiere un ensayo Gmail de extremo a
extremo con una bandeja autorizada. Quedan por comprobar la inferencia en
Docker Desktop, el rendimiento bajo carga y el uso con dispositivos físicos.

## Criterios de aceptación antes de presentar

- Registrar el commit realmente ejecutado y el esquema existente. No confundir CI con aceptación local.
- Mantener la base actual si la migración 048 no está autorizada o no cuenta con evidencia de recuperación. No sustituir el volumen ni ejecutar reconstrucción.
- Comprobar los accesos de los tres roles, órdenes, publicación, descarga, historial y auditoría con datos sintéticos en la instalación existente.
- Verificar el envío Gmail exclusivamente a una bandeja autorizada; no afirmar entrega a partir de una respuesta SMTP o de la salud del worker.
- Registrar fuente y tiempo de respuesta del asistente; si Ollama no está disponible, demostrar la orientación de catálogo y declarar el límite.
- Registrar las limitaciones de F20–F22 por separado; la firma electrónica, una prueba remota Tailscale y una evaluación integral de carga/accesibilidad/seguridad no quedan acreditadas por los resultados funcionales.

La autorización de un informe se coteja externamente. Firma criptográfica,
Google Maps, Tailscale como requisito de presentación, campañas, rol Validador
y conexión directa con analizadores permanecen fuera del alcance del candidato.
