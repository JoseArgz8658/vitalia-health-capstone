import {documentDate,documentFields,documentFolio,documentLabel,documentPerson,uniqueField} from './document-fields';

export type DocumentAnalyte={examCode:string;analyte:string;unit:string};

const escape=(text:string)=>text.replace(/[.*+?^${}()|[\]\\]/g,'\\$&');
const withoutAccents=(text:string)=>text.normalize('NFD').replace(/\p{M}/gu,'');
const aliases:Record<string,string[]>={
  glucosa:['Glicemia','Glucemia','Glucosa en sangre'],
  hba1c:['Hb A1c','Hemoglobina glicosilada','Hemoglobina glucosilada','Hemoglobina glicosilada (HbA1c)'],
};
const decimal='[+-]?\\d{1,9}(?:[.,]\\d{1,4})?';
const qualitative='No reactivo|No reactiva|No detectado|No detectada|Reactivo|Reactiva|Positivo|Positiva|Negativo|Negativa|Detectado|Detectada|Indeterminado|Indeterminada';
const interval=`(?:${decimal}\\s*(?:-|–|a)\\s*${decimal}|[<>≤≥]=?\\s*${decimal})`;
const separator='[ \\t:|;]';
const boundary='(?=$|[ \\t|;])';

export function readDocumentMeasurements(text:string,analytes:DocumentAnalyte[],ocr=false){
  const lines=text.split(/\r?\n/).map(line=>withoutAccents(line).replace(/[^\S\t]/g,' ').replace(/−/g,'-').trim());
  const items=analytes.map(row=>{
    const name=documentLabel(row.analyte);
    // Errores conocidos en el rótulo HbA1c. No aplicar correcciones a cifras,
    // barras, identificadores ni unidades, incluso con OCR de alta confianza.
    const ocrLabels=ocr&&name==='hba1c'?['HbAlc','HbAıc','HbA l c']:[];
    const labels=[row.analyte,...(aliases[name]??[]),...ocrLabels].filter(Boolean)
      .sort((a,b)=>b.length-a.length).map(value=>escape(withoutAccents(value)));
    const label='^(?:'+labels.join('|')+')';
    const sameName=new RegExp(label+'(?=$|[ \\t:|;(])','i');
    const unit=escape(withoutAccents(row.unit)).replace(/\//g,'\\s*/\\s*');
    const withUnit=new RegExp(label+separator+'+('+decimal+')[ \\t|;]*('+unit+')'+boundary+
      '(?:'+separator+'+('+interval+'))?'+separator+'*$','i');
    const unitInLabel=new RegExp(label+'[ \\t]*\\(('+unit+')\\)'+separator+'+('+decimal+')'+boundary+
      '(?:'+separator+'+('+interval+'))?'+separator+'*$','i');
    const categorical=new RegExp(label+separator+'+('+qualitative+')'+separator+'*$','i');
    const matches=lines.filter(line=>{
      const nameMatch=sameName.exec(line);
      // El PDF propio y algunos informes externos imprimen un encabezado
      // independiente con el nombre de la prestación antes de las filas.
      return nameMatch&&line.slice(nameMatch[0].length).replace(/[\s:|;]/g,'').length>0;
    });
    const quantities=matches.map(line=>{
      const after=withUnit.exec(line);
      const before=unitInLabel.exec(line);
      const raw=after?.[1]??before?.[2];
      const matchedUnit=after?.[2]??before?.[1];
      if(!raw||matchedUnit?.replace(/\s/g,'')!==row.unit.replace(/\s/g,'')||/^[+-]?[1-9]\d{0,2}[.,]\d{3}$/.test(raw))return null;
      return {raw,value:Number(raw.replace(',','.')),unit:matchedUnit,
        reference:after?.[3]??before?.[3]??null,qualitative:null};
    });
    const categories=matches.map(line=>categorical.exec(line)?.[1]??null);
    const first=quantities[0];
    if(first&&quantities.every(value=>value&&JSON.stringify(value)===JSON.stringify(first))){
      return {...row,suggestedValue:first.value,documentValue:first.raw,documentUnit:first.unit,
        referenceInterval:first.reference,qualitativeValue:null};
    }
    const category=categories[0];
    return {...row,suggestedValue:null,documentValue:null,documentUnit:null,referenceInterval:null,
      qualitativeValue:category&&categories.every(value=>value===category)?category:null};
  });
  // Una fila que coincide con varios códigos no acredita a qué examen pertenece.
  return items.map(item=>items.filter(other=>documentLabel(other.analyte)===documentLabel(item.analyte)).length>1
    ?{...item,suggestedValue:null,documentValue:null,documentUnit:null,referenceInterval:null,qualitativeValue:null}
    :item);
}

export function readResultsMetadata(text:string){
  const get=documentFields(text);
  const methods=get(['Método','Método analítico','Metodología','Técnica'],120);
  const method=uniqueField(methods);
  const reportedDate=(value:string)=>documentDate(value.replace(/^(\d{4}-\d{2}-\d{2}) (?:[01]\d|2[0-3]):[0-5]\d UTC$/,'$1'));
  return {
    authorizationDate:uniqueField(get(['Fecha de autorización','Fecha autorización','Fecha de autorización declarada','Fecha de validación'],30),reportedDate),
    examDate:uniqueField(get(['Fecha de examen','Fecha del examen','Fecha de toma','Fecha de muestra'],25),documentDate),
    issuingLaboratory:uniqueField(get(['Laboratorio emisor','Laboratorio','Emitido por'],150)),
    authorizationReference:uniqueField(get(['Referencia de autorización','Referencia de autorización externa',
      'Folio de autorización','Código de autorización','Número de autorización'],150),value=>
      value.length>=6?value:null),
    authorizedBy:uniqueField(get(['Profesional autorizante','Autorizado por','Profesional que autorizó los resultados','Validado por','Firma profesional'],120),documentPerson),
    reportFolio:uniqueField(get(['Folio informe','Folio de informe','Folio del informe','Folio','Número de informe','N° informe'],100),documentFolio),
    method,methodAmbiguous:methods.length>0&&!method,
  };
}

/** La vista previa de operador mantiene el cotejo de todas las muestras. */
export function suggestMainResults(text:string,barcodes:string[],analytes:DocumentAnalyte[],ocr=false){
  const documentCodes=new Set(Array.from(text.matchAll(
    /(?<![\p{L}\p{N}_-])LAB-[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}(?![\p{L}\p{N}_-])/giu,
  ),match=>match[0].toUpperCase()));
  if(!barcodes.length||documentCodes.size!==barcodes.length||
    barcodes.some(code=>!documentCodes.has(code.toUpperCase()))){
    return {state:'sample_mismatch' as const,items:[]};
  }
  return {state:'text_ready' as const,items:readDocumentMeasurements(text,analytes,ocr),metadata:readResultsMetadata(text)};
}
