# Preparar una sesión de usabilidad del SIL

Registra el commit con `git rev-parse --short HEAD`. Ejecuta el piloto y las
sesiones en el ambiente aislado. Usa la matriz y el plan vigentes como pauta
de observación.

## Arranque local

Usa una instalación de evaluación de Vitalia principal con Docker y Flutter.
La sección **Datos ficticios en Vitalia principal** del README describe la
preparación de la base y el acceso en el puerto 5173. La carga requiere un
administrador activo y entrega las credenciales de las cuentas ficticias.

Para evaluar el diseño móvil desde el computador, usa la vista adaptable
del navegador. Para usar un teléfono físico, conecta el dispositivo a la
red privada de evaluación y abre la URL HTTPS compartida. Usa sesiones
separadas por rol y registra el identificador del participante por separado.

## Preparar las tareas

- **ADM-01 a ADM-06.** Preparar los dos laboratorios y sus sedes, una cuenta
  vinculada y otra por incorporar. Observar cambio de contexto, incorporación,
  vinculación, cambio de permiso, auditoría y lectura de indicadores.
- **OPE-01 a OPE-06.** Preparar un PDF sintético de solicitud y uno de informe
  autorizado para la orden elegida. Observar recepción, revisión de campos
  sugeridos, asociación, búsqueda de pacientes, publicación y recuperación
  de órdenes. Usar una orden sin informe para la carga y una autorización
  ficticia explícita.
- **PAC-01 a PAC-06.** Preparar una invitación nueva y un código con el operador.
  Usar la cuenta con historial para buscar, consultar, descargar, comparar,
  revisar la orientación y localizar recuperación de acceso.

El moderador describe el objetivo de la tarea y observa sin señalar controles.
Registra si se completó, intentos, ayuda, errores, observaciones y resolución
de pantalla. Las verificaciones automatizadas no representan resultados de
participantes.

## Comprobación manual de accesibilidad web

Realiza un recorrido con Edge y NVDA usando las cuentas de evaluación.
Registra el commit, ancho, zoom, resultado y control donde aparece cada incidencia.

- **Acceso.** Con Tab y Mayús+Tab, visita los campos y la ayuda. Comprueba el
  nombre de cada campo, el foco visible y el anuncio de un error de acceso.
- **Administración.** Cambia de laboratorio y abre una confirmación de permiso.
  Verifica que se anuncie el diálogo y que Escape devuelva el foco al control.
- **Operación.** Busca por folio con Enter, selecciona una orden desde el
  selector y comprueba que se anuncien los resultados y el cambio de página.
- **Portal paciente.** Recorre Inicio, Mis informes y Ayuda. Comprueba el anuncio
  de una búsqueda sin coincidencias y el acceso al botón de descarga.

Repite las tareas críticas con zoom al 200 % y en una ventana estrecha.
Registra por separado la accesibilidad del PDF descargado, ya que depende
del documento que entrega el laboratorio.
