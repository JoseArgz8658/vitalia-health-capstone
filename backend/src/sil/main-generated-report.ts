// PDF textual generado exclusivamente desde un conjunto de resultados aprobado.
export type ReportValue={examCode:string;examName:string;analyte:string;unit:string;numericValue:number};
import {createHash} from 'node:crypto';

export function approvedResultDigest(values:Pick<ReportValue,'examCode'|'analyte'|'unit'|'numericValue'>[]){
  const entries=values.map(value=>JSON.stringify([value.examCode,value.analyte,value.unit,value.numericValue])).sort();
  return createHash('sha256').update(JSON.stringify(entries)).digest('hex');
}

export type GeneratedReport={
  laboratory:string;site:string|null;address:string|null;folio:string;reportId:string;
  patientName:string;birthDate:string;rut:string|null;
  reportFolio:string;generatedBy:string;
  authorizedProfessionalName:string;authorizationReference:string;authorizedAt:Date;
  approvedBy:string;approvedAt:Date;generatedAt:Date;values:ReportValue[];
};

// Helvetica usa WinAnsi. Rechazar caracteres no representables en vez de
// alterar silenciosamente el nombre del paciente o un dato clínico.
function hexText(value:string):string {
  const bytes:number[]=[];
  for(const ch of value.normalize('NFC')){
    const cp=ch.codePointAt(0)!;
    if(cp>=32&&cp<=126 || cp>=160&&cp<=255)bytes.push(cp);
    else if(ch==='’')bytes.push(146);
    else if(ch==='–')bytes.push(150);
    else if(ch==='—')bytes.push(151);
    else if(ch==='œ')bytes.push(156);
    else if(ch==='Œ')bytes.push(140);
    else throw new Error('Unsupported report character');
  }
  return Buffer.from(bytes).toString('hex');
}
function wrap(value:string,limit=78):string[]{
  const normalized=value.trim().replace(/\s+/g,' ');
  const lines:string[]=[];
  let remaining=normalized;
  while(remaining.length>limit){
    let end=remaining.lastIndexOf(' ',limit);
    if(end<1)end=limit;
    lines.push(remaining.slice(0,end));remaining=remaining.slice(end).trimStart();
  }
  lines.push(remaining);
  return lines;
}
function date(value:Date){return value.toISOString().replace('T',' ').slice(0,16)+' UTC';}
function numeric(value:number):string{
  if(!Number.isFinite(value))throw new Error('Invalid report result');
  return String(value);
}
export function renderGeneratedReport(input:GeneratedReport):Buffer{
  if(!input.values.length||input.values.length>100)throw new Error('Invalid report size');
  const lines:{text:string;bold?:boolean}[]=[];
  const add=(value:string,bold=false)=>wrap(value).forEach(text=>lines.push({text,bold}));
  add('Laboratorio: '+input.laboratory,true);
  if(input.site)add('Sede: '+input.site);
  if(input.address)add('Dirección: '+input.address);
  add('Folio de orden: '+input.folio,true);
  add('Folio de informe: '+input.reportFolio,true);
  add('Identificador de informe: '+input.reportId);
  add('Paciente: '+input.patientName,true);
  add('Fecha de nacimiento: '+input.birthDate);
  add('RUT: '+(input.rut??'No acreditado en la ficha'));
  add(' ');
  add('RESULTADOS REGISTRADOS Y APROBADOS',true);
  let last='';
  for(const row of input.values){
    if(last!==row.examCode){add(row.examName,true);last=row.examCode;}
    // Una línea por analito, valor y unidad: compatible con el lector del portal.
    const value=row.analyte+' '+numeric(row.numericValue)+' '+row.unit;
    if(value.length>85)throw new Error('Report row too long');
    lines.push({text:value});
  }
  add(' ');
  add('Intervalos de referencia: no acreditados para este informe.');
  add('No se incluyen rangos genéricos ni interpretaciones diagnósticas.');
  add('Revisión de resultados en Vitalia: '+input.approvedBy);
  add('Fecha de revisión: '+date(input.approvedAt));
  add('Profesional que autorizó los resultados: '+input.authorizedProfessionalName);
  add('Referencia de autorización: '+input.authorizationReference);
  add('Fecha de autorización declarada: '+date(input.authorizedAt));
  add('Operador responsable de emisión: '+input.generatedBy);
  add('Generado: '+date(input.generatedAt));
  add('Documento generado desde registros del laboratorio. No es una firma electrónica.');
  const chunks=Array.from({length:Math.ceil(lines.length/34)},(_,i)=>lines.slice(i*34,(i+1)*34));
  if(chunks.length>10)throw new Error('Report exceeds page limit');
  const objects=['<< /Type /Catalog /Pages 2 0 R >>','',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>'];
  const kids:number[]=[];
  const text=(value:string,x:number,y:number,size=11,bold=false)=>value.trim()
    ? 'BT /F'+(bold?'2':'1')+' '+size+' Tf 1 0 0 1 '+x+' '+y+' Tm <'+hexText(value)+'> Tj ET\n' : '';
  chunks.forEach((chunk,index)=>{
    let stream='0.09 0.30 0.27 rg 0 756 595 86 re f\n1 1 1 rg\n';
    stream+=text('Vitalia Health',42,801,22,true)+text('Informe de resultados de laboratorio',42,776,12);
    stream+='0.10 0.18 0.18 rg\n';
    if(index>0)stream+=text(input.folio+' - Continuación del informe',42,735,10,true);
    chunk.forEach((line,i)=>{stream+=text(line.text,42,714-i*18,10.5,line.bold);});
    stream+='0.09 0.30 0.27 rg\n'+text('Página '+(index+1)+' de '+chunks.length,42,48,10);
    const pageId=objects.length+1,streamId=pageId+1;
    kids.push(pageId);
    objects.push('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> /Contents '+streamId+' 0 R >>',
      '<< /Length '+Buffer.byteLength(stream)+' >>\nstream\n'+stream+'endstream');
  });
  objects[1]='<< /Type /Pages /Kids ['+kids.map(id=>id+' 0 R').join(' ')+'] /Count '+kids.length+' >>';
  let pdf='%PDF-1.4\n';
  const offsets:number[]=[];
  objects.forEach((object,i)=>{offsets.push(Buffer.byteLength(pdf));pdf+=(i+1)+' 0 obj\n'+object+'\nendobj\n';});
  const xref=Buffer.byteLength(pdf);
  pdf+='xref\n0 '+(objects.length+1)+'\n0000000000 65535 f \n'+offsets.map(v=>String(v).padStart(10,'0')+' 00000 n \n').join('');
  pdf+='trailer\n<< /Size '+(objects.length+1)+' /Root 1 0 R >>\nstartxref\n'+xref+'\n%%EOF\n';
  return Buffer.from(pdf,'ascii');
}
