# Vitalia Health · Cierre técnico del SIL 047

La versión de evaluación con inventario compacto v2 se revisa en el
[PR #63](https://github.com/JoseArgz8658/vitalia-health-capstone/pull/63).
La [guía de presentación](PRESENTACION_WINDOWS_047.md) cubre instalación Docker,
credenciales, PDF sintéticos, reanudación y guion. La
[guía nativa](EVALUACION_047_NATIVA.md) conserva la alternativa que usa PostgreSQL
16 y Node instalados en Windows. Ambas ejecutan el mismo SIL.

| Área | Cobertura del recorrido automático |
| --- | --- |
| Administración | Inicio de sesión, personal, permisos y sedes, creación de laboratorios, invitación, revocación y auditoría |
| Operación | Búsqueda y paginación, solicitudes, identidad, orden, PDF autorizado, revisión, publicación y trazabilidad |
| Portal paciente | Registro, activación, vinculación verificada, acceso al informe propio, historial, comparación, descarga y orientación desde el catálogo |
| Persistencia y aislamiento | Dos cargas con el mismo inventario, esquema y huellas de las migraciones, descarga idéntica y auditoría tras reiniciar, volumen 046 simulado intacto |
| Accesibilidad | Pruebas Flutter de teclado, contraste y disposición responsiva, incluido texto ampliado en pantalla estrecha |

El inventario reproducible de la evaluación 047 usa **2 laboratorios,
4 sedes, 7 operadores, 20 pacientes, 100 órdenes, 12 solicitudes pendientes
y 66 informes publicados**; el paciente longitudinal tiene 54 informes
históricos. La carga v1 no se reemplaza automáticamente durante Preparar;
requiere la acción explícita de reconstrucción.

El recorrido combina pantallas reales de Edge y comprobaciones de API.
Los resultados por commit están en
[Checks del PR](https://github.com/JoseArgz8658/vitalia-health-capstone/pull/63/checks).
Los workflows separan backend y Flutter, compilación Android e instalación
nativa Windows. El ensayo HTTPS comprueba flujos de acceso detrás del proxy.
El guion local de presentación funciona en HTTP de loopback.


## Sustitución autorizada del escenario 047

La acción `ReemplazarEscenario` de los instaladores Docker y nativo exige la
frase `REEMPLAZAR SOLO 047` y comprueba identidad de instancia, esquema 047,
migraciones y origen del seed v1/v2. Con la aplicación detenida, elimina los
registros **solo de la base dedicada 047** dentro de una transacción y vuelve
a ejecutar las 42 migraciones y la carga v2. Ante error se revierte toda la
operación. Elimina el escenario anterior de 132 pacientes y 660 órdenes y
deja 2 laboratorios, 4 sedes, 7 operadores, 20 pacientes, 100 órdenes,
12 solicitudes pendientes y 66 informes publicados.

El volumen de la base principal 046 no se monta ni se borra. No se crean copias
de respaldo. La clave DPAPI de 047 no cambia; el instalador Docker restablece
los tres accesos personalizados cifrados si existen. Los registros históricos,
auditorías y sesiones anteriores de **047** no sobreviven al reemplazo, pues
el objetivo expresamente solicitado es mantener solo la carga nueva.

La base 047 que no tenga marcas de procedencia verificables, que incorpore
esquemas adicionales o que esté siendo utilizada por otra sesión no se puede
reemplazar con esta acción. La validación se ejecuta en CI sobre una base
temporal con una cuenta adicional, y confirma que esa cuenta se retira sin
modificar el volumen/bases de prueba anteriores. La ejecución real en un PC
requiere iniciar manualmente la acción; el merge no modifica bases locales.

## Validación en el equipo de presentación

- Ejecutar el preflight y verificar la cuenta Windows que controla la clave
  DPAPI y el puerto 5173.
- Preparar y reanudar Docker Desktop, abrir Edge y ejecutar el guion con una
  serie de PDF distinta de la usada en el ensayo anterior.
- Confirmar foco, teclado y zoom en escritorio y el portal paciente en los
  teléfonos disponibles. Las pruebas automatizadas no equivalen a sesiones
  de usabilidad con participantes ni a certificación de accesibilidad.
- Usar PDF con texto para mostrar sugerencias. Ante un escaneo sin texto,
  cotejar los datos y registrarlos manualmente. La evaluación usa orientación
  determinista. Los ensayos del modelo local, de entrega real de correos y
  de instalación física del APK quedan fuera del guion.

## Dependencias de Node

Se actualizaron las dependencias directas y transitivas que reportó npm audit
para el backend. `npm audit --omit=dev` quedó sin alertas al verificar este
lockfile. El árbol completo conserva 18 alertas moderadas en herramientas de
desarrollo y pruebas, que conviene revisar en el siguiente mantenimiento.


## Mejoras de presentación #64 y #65

- En **Revisión interna**, usa **Continuar revisión** en el informe elegido.
  El foco pasa a la descarga y el panel explica el cotejo de autorización
  externa antes de publicar. **Mi perfil y permisos** muestra el alcance
  actual de la cuenta en el laboratorio elegido.
- En **Mis informes**, el último PDF queda destacado. El historial tiene
  búsqueda por folio, examen o laboratorio, filtros de período, examen y
  laboratorio, y páginas de diez. Los filtros se aplican en PostgreSQL
  a todos los informes que puede consultar la cuenta.
- Los ensayos de Edge y PostgreSQL comprueban descarga directa, comparación,
  filtros combinados, publicaciones de Bahía Arrayán y acceso denegado a
  informes ajenos. Las capturas de Edge se adjuntan al workflow de integración.


## Ensayo de defensa

- En **Recibir solicitud → Ver guía**, cada etapa abre instrucciones y
  respuestas ante discrepancias, archivos ilegibles, falta de permiso o cortes
  de conexión. El paso inicial corresponde al avance del formulario.
- El perfil del paciente distingue vínculos activos con laboratorios, fecha del
  vínculo y publicaciones. **Mis informes** incluye sede de origen cuando existe,
  filtro por sede y acceso directo a **Entender mis resultados**. El historial
  conserva filtros y descargas auditadas.
- En Android, **Descargar PDF** solicita guardar en el selector del sistema
  después de recibir el informe autorizado. Cancelar permite volver al informe y
  reintentar. La prueba de Flutter verifica la comunicación con el canal nativo,
  incluidos éxito y cancelación. La instalación física requiere un Android con
  acceso al servidor HTTPS configurado en el APK.
- En **Muestras y resultados**, una orden con informe adjunto sin recepción
  registrada se explica como consulta histórica. La interfaz reserva la
  indicación «Pendiente de recepción» para órdenes abiertas.
