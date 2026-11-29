# Presentación en Windows · Vitalia Health con PostgreSQL 047

Este procedimiento compila la aplicación Flutter de este repositorio y ejecuta
el backend Node habitual detrás de Nginx. Usa el proyecto Compose
`vitalia-evaluacion-047`, la base `vitalia_evaluacion_047` y el volumen
`vitalia-evaluacion-047-postgres-data`. Web y API comparten
`http://127.0.0.1:5173`. PostgreSQL y Node son accesibles por la red privada
del proyecto Compose.

## 1. Preparar la instalación autorizada

Usa Windows, Docker Desktop con contenedores Linux, Docker Compose v2,
Flutter disponible en PowerShell y Microsoft Edge. Prepara con conexión para
descargar imágenes y paquetes de compilación. Usa un checkout del commit
aprobado en una carpeta de trabajo separada de la instalación vigente.
La web compilada y la clave del escenario se guardan en
`%LOCALAPPDATA%\Vitalia\Evaluacion047`; el `.env` original queda fuera de la
configuración de evaluación.

Abre PowerShell en el checkout y ejecuta el preflight. Este paso inspecciona
Docker, el contexto, los contenedores, las etiquetas del volumen y el puerto.

```powershell
.\deploy\evaluacion-047.ps1 -Accion Preflight
```

Si 5173 está ocupado por el Vitalia anterior, confirma primero su nombre de
proyecto, carpeta y archivos Compose habituales. Cuando autorices el cambio,
detén **solo su servicio web** usando ese mismo proyecto y configuración. En
una instalación estándar, desde su carpeta original:

```powershell
docker compose --profile web ps
docker compose --profile web stop web
```

Si la instalación anterior se inició con otros parámetros o archivos Compose,
usa sus parámetros originales. Identifica y revisa cualquier otro proceso
que ocupe 5173 antes de detenerlo. Repite el preflight y, si aprueba, ejecuta:

```powershell
.\deploy\evaluacion-047.ps1 -Accion Preflight
.\deploy\evaluacion-047.ps1 -Accion Preparar
.\deploy\evaluacion-047.ps1 -Accion Verificar
.\deploy\evaluacion-047.ps1 -Accion Documentos
```

Si Flutter está fuera del PATH añade, por ejemplo,
`-FlutterCommand 'C:\flutter\bin\flutter.bat'` a **Preflight** y **Preparar**.
La primera preparación valida que la base dedicada esté vacía y ejecuta en una
transacción las migraciones 001–032 y 038–047 con la carga sintética. Usa el
historial de una instalación desde cero, sin el asiento legado 012 de una base
histórica. En ejecuciones siguientes verifica el marcador, los checksums y el
inventario, y conserva el escenario y las credenciales.

La verificación comprueba salud, web, acceso autenticado, filtros, paginación,
descarga de PDF y comparación descriptiva. Si falla, conserva el volumen y el
archivo DPAPI para diagnosticar el estado. Las acciones comparten la misma
cuenta de Windows y deben ejecutarse de una en una.

## 2. Accesos de evaluación

```powershell
.\deploy\evaluacion-047.ps1 -Accion Credenciales
Start-Process msedge 'http://127.0.0.1:5173'
```

La primera ejecución genera la clave con el generador criptográfico del
sistema. DPAPI cifra el archivo local para la cuenta Windows que preparó el
entorno. El comando de credenciales muestra las contraseñas ficticias en la
consola. Consúltalas en privado y evita copiarlas a GitHub, capturas o
transcripciones de PowerShell. La clave DPAPI debe conservarse para reanudar
la misma instalación. Si falta y el volumen existe, el script bloquea el
arranque. El operador de Alto Canelo y el de Bahía Arrayán son cuentas de
evaluación con acceso a ámbitos distintos.

El operador principal y el paciente longitudinal se precargan junto con los
demás registros. El escenario inicial contiene 2 laboratorios, 6 sedes,
10 operadores, 132 pacientes, 660 órdenes, 72 solicitudes pendientes y
416 informes publicados. Francisca Valenzuela cuenta con 54 informes históricos.
La auditoría e indicadores se consultan desde PostgreSQL.

## 3. Guion en Edge

1. **Administración.** Abre `http://127.0.0.1:5173/#/administracion`. Revisa
   laboratorios y sedes, luego operadores, permisos y actividad. Compara los
   totales de órdenes y publicaciones por sede.
2. **Operador.** Abre `http://127.0.0.1:5173/#/laboratorio` con el operador
   principal. En **Pacientes**, busca a Francisca Valenzuela y cambia de
   página. En **Recibir solicitud**, muestra las pendientes, carga
   `solicitud-evaluacion.pdf` desde la carpeta que informó **Documentos**,
   coteja la ficha ficticia y registra la orden en Casa matriz.
3. **Publicación.** Abre la orden recién creada, adjunta
   `informe-evaluacion.pdf`, confirma la autorización externa ficticia
   `AUT-EVAL-047`, revisa el informe y publica con el operador autorizado.
   Como alternativa para repetir la presentación, abre un informe pendiente
   sembrado o crea una orden nueva con el procedimiento de recepción.
4. **Paciente.** En la raíz, inicia sesión con la cuenta longitudinal. En
   **Mis informes**, busca la orden recién publicada, abre y descarga el PDF.
   Para seguimiento elige dos informes históricos que incluyan Glicemia y
   abre la comparación descriptiva.
5. **Registro público.** Crea un paciente con un correo nuevo bajo
   `example.invalid`. Inicia sesión y pide un código de vinculación desde
   la cuenta. El operador coteja la identidad ficticia y registra ese código
   en el laboratorio mediante **Vincular paciente**. El acceso recién creado
   comienza sin informes.
6. **Invitación y auditoría.** Desde administración, agrega un operador nuevo de
   `example.invalid` y asigna una sede. Copia el enlace y código desde el
   diálogo. En otra sesión de Edge abre el enlace, activa el acceso e inicia
   sesión como operador. Regresa a actividad administrativa y localiza el
   evento. Busca también los eventos de revisión y publicación en la orden.

Usa sesiones distintas de Edge o cierra sesión al cambiar de rol. Los filtros
de búsqueda aceptan correo, nombre o folio según la sección. La comparación
descriptiva del PDF es local. Este escenario no incluye servicios de IA,
validación cartográfica ni almacenamiento remoto para flujos legados.

## 4. Retomar la instalación anterior y retirar el escenario

```powershell
.\deploy\evaluacion-047.ps1 -Accion Detener
```

Desde la carpeta de la instalación anterior, reanuda su servicio web con su
mismo proyecto y configuración. Para la instalación estándar:

```powershell
docker compose --profile web start web
```

Si detuviste otros servicios de esa instalación, reanuda únicamente los que
detuviste. Comprueba `http://127.0.0.1:5173/api/health` y su acceso habitual.
**Detener** conserva los contenedores y el volumen de evaluación.

Antes de un eventual retiro completo, verifica la identidad y el inventario
con **Verificar**, confirma que el proyecto y volumen pertenezcan solo a la
evaluación y revisa las dependencias incorporadas durante la presentación.
El retiro del volumen dedicado requiere autorización expresa. El procedimiento
de instalación y retorno no incluye borrados ni desactiva la auditoría.

## 5. Alcance de la evidencia

La integración usa PostgreSQL 16, Compose, la compilación Flutter y Edge en
un runner descartable. El ensayo Windows comprueba la sintaxis del script y
los bloqueos de volúmenes, identidades y montajes. La ejecución integral de
Docker Desktop con DPAPI, las pruebas en el equipo de la presentación y la
validación manual de los teléfonos se realizan en la preparación autorizada.
