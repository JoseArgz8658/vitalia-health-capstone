/**
 * Ayuda contextual del portal del paciente. Solo describe controles existentes;
 * nunca interpreta datos clínicos ni consulta informes de terceros.
 *
 * Se invoca después de confirmar propiedad y publicación del informe, y después
 * del filtro de identificadores personales del servicio educativo.
 */
export function patientPortalGuidance(question: string): string | null {
  const q = question.trim().replace(/^[¿¡\s]+/, '');
  if (!q || /\b(?:otro paciente|otra persona|otros pacientes|informe ajeno|de mi familiar|de otra persona)\b/.test(q)) {
    return null;
  }
  if (/\b(?:descarg\w*|guardar|abrir)\b.{0,75}\b(?:pdf|informe)\b|\b(?:pdf|informe)\b.{0,75}\b(?:descarg\w*|guardar)\b/.test(q)) {
    return 'En «Mis informes», ubica el documento y pulsa «Descargar PDF». En Android, el sistema te pedirá dónde guardar el archivo. Si la descarga falla, vuelve a intentarlo; si persiste, solicita ayuda al laboratorio. Comprueba que el archivo corresponda al informe que seleccionaste.';
  }
  if (/\b(?:busc\w*|encontr\w*|filtr\w*|orden\w*)\b.{0,85}\b(?:informe|historial|fecha|periodo|examen|laboratorio|sede)\b|\b(?:informe antiguo|informes anteriores|historial)\b.{0,55}\b(?:donde|como|busc\w*|encontr\w*)\b/.test(q)) {
    return 'Abre «Mis informes». Utiliza la búsqueda o los filtros por período, examen, laboratorio y sede; los resultados incluyen todo tu historial autorizado. Usa «Limpiar filtros» para volver a mostrarlo completo.';
  }
  if (/\b(?:correg\w*|corrij\w*|cambi\w*|actualiz\w*|modific\w*)\b.{0,65}\b(?:nombre|apellido|fecha de nacimiento|correo|datos personales|mis datos)\b/.test(q)) {
    return 'Puedes consultar tu información en «Mi perfil». Para corregir datos personales administrados por el laboratorio, utiliza «Ayuda con mis datos» y solicita la revisión por su canal oficial. Este asistente no modifica tu identidad ni tus informes.';
  }
  if (/\b(?:que (?:significa|quiere decir)|cuando|por que)\b.{0,70}\b(?:informe publicado|publicado|publicacion)\b/.test(q)) {
    return 'Un informe publicado ya está disponible para consultarlo en «Mis informes» y descargar su PDF autorizado. Publicado no significa que el asistente haya interpretado o aprobado clínicamente sus resultados.';
  }
  if (/\b(?:donde|como|quiero|necesito)\b.{0,80}\b(?:orientacion educativa|asistente educativo|entender mis resultados|preguntar sobre este examen|ayuda con (?:mi )?examen)\b/.test(q)) {
    return 'Puedes abrir «Orientación educativa» desde Inicio, «Mis informes», la vista de resultados o la comparación histórica. Allí puedes preguntar qué miden los exámenes; el sistema no entrega diagnósticos ni tratamientos.';
  }
  return null;
}
