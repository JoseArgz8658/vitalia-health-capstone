# Extracción documental de Vitalia 048

## Causas y recorrido

La recepción anterior podía sugerir prestaciones por palabras del motivo clínico
y volver a procesar el PDF al guardar una derivación pendiente. La lectura de
resultados usaba reglas distintas en el operador y el portal. Una publicación
generada por Vitalia se volvía a leer como si proviniera de un tercero.

1. El lector aislado extrae texto con límites de tamaño, páginas y tiempo. La
   derivación puede usar OCR para una imagen o una capa corta sin datos útiles.
   Los resultados usan OCR acotado y umbrales de confianza por página.
2. La normalización reconoce rótulos, columnas y variantes explícitas. Los
   números provienen de la fila del PDF. Se conserva el valor literal y se
   comprueba la unidad. Se omiten miles/decimales ambiguos y filas contradictorias.
3. La API busca coincidencias exactas por RUT verificado o correo de una cuenta
   activa vinculada al mismo laboratorio. Informa si el correo está verificado.
   Si encuentra identificadores contradictorios pide búsqueda y cotejo manual.
   Un nombre sirve para comprobar coherencia. La selección y las confirmaciones
   del operador siguen siendo explícitas.
4. Las sugerencias de resultados de la orden requieren sus códigos de muestra.
   La lectura de un informe externo también permite revisar datos rotulados del
   encabezado. El folio documental se muestra separado de la referencia de
   autorización y no la sustituye. Los resultados cualitativos se muestran como
   texto del original en la vista previa y el portal, sin ingresarlos al campo
   numérico ni incorporarlos a estadísticas.
5. Los informes internos nuevos registran en la auditoría inmutable la huella
   del PDF y la huella canónica del conjunto aprobado. El portal comprueba la
   pertenencia, la publicación y ambas huellas antes de usar las cifras
   estructuradas. Un informe interno anterior a este cambio se lee desde el PDF.
6. La comparación separa laboratorio de publicación, emisor declarado en el
   PDF, examen, analito, unidad, método y procedencia. Si ningún documento indica método, la interfaz explicita esa
   limitación. Las cifras de OCR quedan fuera de la comparación automática.
7. Las derivaciones reutilizan por dos minutos las sugerencias de la misma
   huella dentro del laboratorio, con un máximo de 32 entradas. Se vuelve a
   comprobar el permiso y buscar coincidencias en cada consulta. Se conservan
   la caché por paciente e informe y las validaciones previas del portal.

Ollama se mantiene en el asistente educativo existente. No interviene en el
reconocimiento de cifras, identidad, autorizaciones ni encabezados. El texto
del PDF se trata como evidencia y no se ejecuta como una instrucción.

## Verificación

`backend/test/sil-document-extraction.test.cjs` cubre campos rotulados,
tablas, contradicciones, unidades, cifras, cualitativos y comparación.
`backend/test/sil-request-ocr.test.cjs` ejecuta OCR sobre una derivación escaneada sintética. El conjunto incluye
también un informe rasterizado con glucosa y HbA1c, procesado con OCR real.
`backend/test/sil-main-results-ocr.test.cjs` simula resultados OCR para
comprobar rechazo de baja confianza, unidad y muestra.
`backend/test/sil-main-journey.cjs` verifica con PostgreSQL el recorrido desde
recepción hasta publicación, así como el acceso a cifras aprobadas enlazadas al
PDF interno. Las muestras representan casos seleccionados, por lo que no
constituyen una estimación de precisión para otros laboratorios.

En la matriz local se recuperaron 12/12 campos previstos de la derivación
completa. El informe rasterizado recuperó 2/2 cifras, pendientes de cotejo.
El analizador de texto omitió los seis casos de cifra ambigua o inválida. En
el ensayo local, el OCR del informe tardó 1,56 s. La derivación escaneada tardó
1,57 s en su primera consulta y 0,13 ms en una repetición con caché y consultas
de base simuladas. Se trata de mediciones de una sola ejecución, no de un SLA.

## Actualizar un entorno Docker 048 existente

Con Docker Desktop abierto, PostgreSQL 048 en ejecución y desde el commit
aprobado del repositorio:

```powershell
.\deploy\evaluacion-047.ps1 -Accion Estado048
.\deploy\evaluacion-047.ps1 -Accion ActualizarAplicacion048
.\deploy\evaluacion-047.ps1 -Accion Verificar048
```

La actualización comprueba la identidad y la huella del esquema 048, compila
Flutter, construye la imagen de API y actualiza API, worker y recursos de
Nginx. PostgreSQL y los volúmenes existentes se conservan. La configuración y
los servicios se verifican con las mismas credenciales DPAPI. Gmail conserva su
configuración y sus avisos persistentes. El flujo nativo de Windows queda como
ejecución manual de GitHub Actions.

## Límites de cobertura

Los formatos sin rótulos, las tablas con celdas partidas entre páginas y los
escaneos deficientes pueden requerir transcripción. Hay cobertura de un
subconjunto de sinónimos y de referencias rotuladas junto al valor. El motivo y
las observaciones de la derivación se muestran para cotejo, y su evidencia
permanece en el PDF. Comparar métodos ausentes requiere verificar el documento.


## Cierre de autorización documental

Cuando un PDF digital de resultados contiene todas las muestras, cifras y
unidades de la orden y los tres campos rotulados de autorización, la vista
previa puede emitir un token aleatorio, ligado al laboratorio, orden y operador.
No se emite si la identidad presenta discrepancias o la ficha está incompleta.
El operador debe cotejar el PDF y aplicar las sugerencias. El servidor solo
conserva la autorización sugerida en la auditoría del registro de resultados
si el token está vigente y el conjunto de cifras coincide exactamente con su
huella. El token se utiliza una vez, expira en 15 minutos y se invalida al
procesar otro documento de la misma orden. La caché tiene 32 entradas.

Al generar el informe se consulta la última escritura de resultados y se
comprueba nuevamente la huella del conjunto aprobado. La interfaz precarga
profesional, referencia y fecha del documento cotejado, sin omitir las
confirmaciones de identidad y autorización. Si se editan los resultados,
vence el token o no existe evidencia válida, se solicita el cotejo manual.
No se reutilizan automáticamente autorizaciones provenientes de OCR ni de
derivaciones médicas. Se conserva la huella y los metadatos mínimos, no una
copia adicional del PDF de vista previa; la huella no equivale a firma clínica.

El operador puede rectificar explícitamente su nombre de emisión al generar
el informe. La operación se limita a su propia cuenta, exige coincidencia
con el nombre anterior, y no modifica identidades verificadas ni cuentas con
otros roles activos. Se registra la rectificación en el evento de emisión
y la operación se confirma en la misma transacción que el informe. Los PDF
anteriores no se reescriben. No hay migración adicional.
