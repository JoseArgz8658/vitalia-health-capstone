# Evaluación 047 de Vitalia en Windows nativo

Esta modalidad instala la aplicación y el SIL principal en la cuenta Windows que ejecuta PowerShell. Node sirve Flutter Web y la API en **http://127.0.0.1:5173**. PostgreSQL 16 corre como servicio nativo y conserva su configuración. Los datos clínicos y las cuentas de esta evaluación son ficticios.

## Requisitos

- Windows con Microsoft Edge, Node.js 22 o 24 LTS, npm y Flutter en el PATH. CI fija Flutter 3.47.9.
- PostgreSQL 16 en ejecución con TCP en `127.0.0.1`, usualmente en el puerto 5432. Preflight y Preparar piden un superusuario local autorizado de PostgreSQL. Su credencial permite verificar el destino y crear la base y dos roles durante la primera preparación. El proceso de Vitalia no usa ese superusuario.
- Cliente `psql.exe` de PostgreSQL 16 en el PATH o en la ubicación estándar. Si está en otra carpeta, usa `-PsqlCommand`.
- Internet para descargar dependencias en la primera compilación.

El instalador lee el código del checkout y compila en una carpeta privada de evaluación. El `dist`, la configuración y las dependencias del checkout de desarrollo quedan fuera de la instalación.

## Preparar y abrir

Desde la raíz del checkout actualizado, en PowerShell:

```powershell
.\deploy\evaluacion-047-nativa.ps1 -Accion Preflight
.\deploy\evaluacion-047-nativa.ps1 -Accion Preparar
.\deploy\evaluacion-047-nativa.ps1 -Accion Iniciar
.\deploy\evaluacion-047-nativa.ps1 -Accion Verificar
.\deploy\evaluacion-047-nativa.ps1 -Accion Credenciales
.\deploy\evaluacion-047-nativa.ps1 -Accion Documentos
```

**Preflight** solo lee dependencias, catálogo, permisos, puertos y, cuando el backend ya está compilado, el historial de la instancia. **Preparar** compila Node y Flutter con el SIL principal habilitado. Luego prepara el destino y aplica en una transacción las migraciones 001–032 y 038–047 y la carga inicial. Al repetirlo comprueba las 42 huellas y el inventario existente. Usa la misma cuenta de Windows para todas las acciones.

Si PostgreSQL escucha en otro puerto, o Flutter de desarrollo ya ocupa el 5173, indica los puertos elegidos en **Preflight** y **Preparar**. Después se recuperan desde la configuración privada:

```powershell
.\deploy\evaluacion-047-nativa.ps1 -Accion Preflight -PuertoPostgres 5433 -PuertoWeb 5180
.\deploy\evaluacion-047-nativa.ps1 -Accion Preparar -PuertoPostgres 5433 -PuertoWeb 5180
.\deploy\evaluacion-047-nativa.ps1 -Accion Iniciar
```

Puedes utilizar `-FlutterCommand 'C:\flutter\bin\flutter.bat'` y `-PsqlCommand 'C:\Program Files\PostgreSQL\16\bin\psql.exe'` al preparar. `-NoAbrir` inicia la aplicación sin abrir una ventana de Edge.


## Reemplazar la carga anterior de 132 pacientes

Esta opción se usa únicamente si ya existe la evaluación **nativa** 047 creada
por el mismo instalador y se quiere conservar la aplicación, pero **no** los
datos antiguos. Desde el checkout actualizado de `develop`, con la aplicación
047 detenida y PostgreSQL 16 activo:

```powershell
.\deploy\evaluacion-047-nativa.ps1 -Accion Detener
.\deploy\evaluacion-047-nativa.ps1 -Accion ReemplazarEscenario -Confirmacion 'REEMPLAZAR SOLO 047'
.\deploy\evaluacion-047-nativa.ps1 -Accion Iniciar
.\deploy\evaluacion-047-nativa.ps1 -Accion Verificar
```

La acción reconstruye **únicamente la base nativa `vitalia_evaluacion_047`**
en una transacción. Comprueba que la base y sus roles pertenecen a la
instancia identificada, que tiene migraciones íntegras y una carga sintética
reconocida; aborta si hay sesiones concurrentes o esquemas ajenos.
Elimina los antiguos pacientes, órdenes, informes y auditorías 047, y genera
2 laboratorios, 4 sedes, 7 operadores, 20 pacientes, 100 órdenes,
12 solicitudes pendientes y 66 informes publicados. Conserva el
configurado Windows/DPAPI y las contraseñas derivadas de la clave local.
**No modifica otras bases**, incluida PostgreSQL 046, y no crea respaldos.
La reconstrucción no es una migración de datos clínicos reales; las cuentas
y sesiones nuevas sustituyen las anteriores. Si el esquema no se reconoce,
no se elimina ningún dato.


## Accesos y pruebas

**Credenciales** entrega las cuentas ficticias para administración, operación y paciente. Usa direcciones nuevas terminadas en `@example.invalid` para el registro público. **Documentos** genera la solicitud y el informe de ensayo en `%LOCALAPPDATA%\Vitalia\Evaluacion047Nativa\documentos`.

1. Entra como administrador y comprueba laboratorios, sedes, operadores y auditoría.
2. Entra como operador autorizado, toma una solicitud ficticia y sigue el flujo de orden, revisión y publicación.
3. Entra como paciente, consulta su historial y descarga un informe. Registra otro paciente ficticio y comprueba la vinculación con código desde el laboratorio.
4. Para detener Vitalia, ejecuta `.\deploy\evaluacion-047-nativa.ps1 -Accion Detener`. PostgreSQL y los datos de la evaluación quedan disponibles para el próximo inicio.

La carga inicial incluye 132 pacientes, 10 operadores, 6 sedes, 660 órdenes, 72 solicitudes pendientes y 416 informes publicados. El ensayo en Windows usa un clúster PostgreSQL separado, verifica la repetición de la instalación y abre los tres paneles reales en Edge.

## Protección de datos y solución de problemas

- El destino reservado es `vitalia_evaluacion_047`. El propietario `vitalia_native047_owner` prepara el esquema y la cuenta `vitalia_native047_app` ejecuta el backend con permisos limitados. El instalador verifica la identidad antes de escribir. Las credenciales nuevas se derivan de una clave protegida por DPAPI en `%LOCALAPPDATA%\Vitalia\Evaluacion047Nativa\instancia.json`.
- Si una base o un rol reservado existe con otra identidad, se detiene la instalación. Si se interrumpe justo al crear la base, PostgreSQL puede dejar el destino nuevo cerrado y sin marca. Revisa ese destino antes de reintentar. El script no lo adopta ni lo elimina.
- La modalidad nativa usa el SIL principal y sus PDF en PostgreSQL. Se limita a la interfaz local en Edge. Para abrir la evaluación desde otro computador o teléfono será necesario un mecanismo de acceso distinto, con su propia revisión.
- Para diagnosticar un arranque fallido revisa `%LOCALAPPDATA%\Vitalia\Evaluacion047Nativa\backend.log`. Los accesos denegados por rol y las rutas inexistentes conservan sus códigos 403 y 404.
