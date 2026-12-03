import {createHash} from 'node:crypto';
import {type Pool} from 'pg';
import {createLoginAttemptLimiter} from '../auth/login-limit';
import {readPdfText} from '../pdf/reader';
import {readOcr} from '../ocr/reader';
import {SilEducationBusy,SilEducationNotFound} from './patient-education';
import {normalize} from '../exam-assistant/contract';
import {approvedResultDigest,type ReportValue} from './main-generated-report';
import {readDocumentMeasurements,readResultsMetadata} from './main-results-preview';
import {educationalEvidence} from '../exam-assistant/knowledge';

type Analyte={examCode:string;analyte:string;unit:string};
type PublishedRow={
  id:string;orderNumber:string;laboratory:string;authorizedAt:Date;
  pdf:Buffer;sha:string;requestPdf:Buffer|null;requestSha:string|null;
  reference:string|null;analytes:Analyte[];labId?:string;
  generatedReportSha?:string|null;approvedResultSha?:string|null;approvedValues?:unknown;
};

const printable=(text:string)=>text.replace(/[\u0000-\u001f\u007f\p{Cf}]/gu,' ').trim();
function explanation(item:Analyte){
  return educationalEvidence({examen:item.analyte,fecha:null,
    resultados:[{nombre:item.analyte,valor:null,unidad:null,rango_referencia:null}],
  })[0]?.purpose??null;
}
type Measurement=Analyte&{value:number;explanation:string|null;documentValue?:string|null;referenceInterval?:string|null};
type QualitativeMeasurement=Analyte&{value:string};
function readMeasurements(items:ReturnType<typeof readDocumentMeasurements>):Measurement[]{
  return items.flatMap(item=>item.suggestedValue===null?[]:[{
    examCode:item.examCode,analyte:item.analyte,unit:item.unit,value:item.suggestedValue,
    documentValue:item.documentValue,referenceInterval:item.referenceInterval,explanation:explanation(item),
  }]);
}

function approvedMeasurements(row:PublishedRow):Measurement[]|null{
  if(!row.generatedReportSha||row.generatedReportSha!==row.sha||!row.approvedResultSha||
    !Array.isArray(row.approvedValues)||!row.approvedValues.length)return null;
  const accepted:Pick<ReportValue,'examCode'|'analyte'|'unit'|'numericValue'>[]=[];
  const seen=new Set<string>();
  for(const value of row.approvedValues){
    const expected=row.analytes.find(item=>value&&item.examCode===value.examCode&&item.analyte===value.analyte&&item.unit===value.unit);
    if(!expected||typeof value.numericValue!=='number'||!Number.isFinite(value.numericValue))return null;
    const key=JSON.stringify([expected.examCode,expected.analyte]);
    if(seen.has(key))return null;
    seen.add(key);
    accepted.push({...expected,numericValue:value.numericValue});
  }
  if(accepted.length!==row.analytes.length||approvedResultDigest(accepted)!==row.approvedResultSha)return null;
  return accepted.map(({numericValue,...item})=>({...item,value:numericValue,explanation:explanation(item)}));
}

export function readSilReferralObservation(text:string):string|null{
  const notes=[...new Set([...text.matchAll(
    /(?:^|\|)[ \t]*(?:observaci[oó]n(?:es)?(?: de la solicitud| m[eé]dic[ao]s?)?|motivo de (?:la )?derivaci[oó]n)[ \t]*:[ \t]*([^\r\n|]{1,500})(?=$|\|)/gimu,
  )].map(match=>printable(match[1])).filter(Boolean))];
  return notes.length===1?notes[0]:null;
}

function explainReferralObservation(observation:string|null):string|null{
  if(!observation)return null;
  const text=normalize(observation);
  if(/\b(?:control|seguimiento)\b/.test(text)){
    return 'En una solicitud, «control» o «seguimiento» suele indicar que el equipo quiere revisar cambios con el tiempo.';
  }
  if(/\b(?:ayuno|en ayunas)\b/.test(text)){
    return '«Ayuno» se refiere a un periodo sin comer antes de un examen. Confirma con el laboratorio la preparación que corresponde a tu solicitud.';
  }
  return null;
}

type ReadReport = {
  measurements:Measurement[];
  qualitativeMeasurements:QualitativeMeasurement[];
  measurementSource:'pdf'|'ocr'|'approved_results'|'unavailable';
  metadata:ReturnType<typeof readResultsMetadata>;
  observation:string|null;
};
export function createSilPatientReportOverview(db:Pick<Pool,'query'>,read=readPdfText,
  source:'demo'|'main'='demo',allowOcr=false){
  // Caché acotada de datos derivados, nunca de archivos ni texto clínico íntegro.
  // Siempre se comprueba propiedad y publicación en PostgreSQL antes de usarla.
  const cache=new Map<string,{until:number;data:ReadReport}>();
  const inFlight=new Map<string,Promise<ReadReport[]>>();
  const busy=new Set<string>();
  const allow=createLoginAttemptLimiter(Date.now,20);
  const valid=(pdf:Buffer|null,sha:string|null):pdf is Buffer=>
    !!pdf&&!!sha&&pdf.length<=2*1024*1024&&createHash('sha256').update(pdf).digest('hex')===sha;
  async function textFrom(pdf:Buffer|null,sha:string|null){
    if(!valid(pdf,sha))return '';
    try{
      const result=await read(pdf);
      return result.status==='text_ready'?(result.text??''):'';
    }catch{return '';}
  }
  const cacheKey=(patientId:string,row:PublishedRow)=>JSON.stringify([
    patientId,row.id,row.sha,row.requestSha,row.analytes,row.generatedReportSha,row.approvedResultSha,
    row.approvedResultSha?row.approvedValues:null,
    // No reutilizar resultados si el documento actual no coincide con la huella.
    valid(row.pdf,row.sha),valid(row.requestPdf,row.requestSha),
  ]);
  async function readOne(row:PublishedRow):Promise<ReadReport>{
    let text='',measurementSource:ReadReport['measurementSource']='unavailable';
    const documentVerified=valid(row.pdf,row.sha);
    const structured=documentVerified?approvedMeasurements(row):null;
    if(structured)measurementSource='approved_results';
    else if(documentVerified&&!row.approvedResultSha){
      try{
        const result=await read(row.pdf);
        if(result.status==='text_ready'&&result.text){
          text=result.text;measurementSource='pdf';
        }else if(result.status==='needs_ocr'&&allowOcr){
          const scanned=await readOcr(row.pdf,'pdf',15000);
          if(scanned.status==='requires_review'&&scanned.text?.trim()&&
            scanned.pages.length>0&&scanned.incidents.length===0&&
            scanned.pages.every(page=>Number.isFinite(page.confidence)&&page.confidence>=90)){
            text=scanned.text;measurementSource='ocr';
          }
        }
      }catch{ /* no entregar cifras no comprobables */ }
    }
    const parsed=structured?[]:readDocumentMeasurements(text,row.analytes,measurementSource==='ocr');
    const qualitativeMeasurements=parsed.flatMap(item=>item.qualitativeValue===null?[]:[{
      examCode:item.examCode,analyte:item.analyte,unit:item.unit,value:item.qualitativeValue,
    }]);
    return {measurements:structured??readMeasurements(parsed),qualitativeMeasurements,measurementSource,metadata:readResultsMetadata(text),
      observation:readSilReferralObservation(await textFrom(row.requestPdf,row.requestSha))};
  }
  return async(patientId:string,reportIds:string[])=>{
      const sql=source==='main'
        ? `SELECT r.id,'VH-' || lpad(o.order_number::text,6,'0') AS "orderNumber",
             r.issuing_laboratory AS laboratory,r.externally_authorized_at AS "authorizedAt",
             r.lab_id AS "labId",origin.details->>'reportSha' AS "generatedReportSha",
             origin.details->>'approvedResultSha' AS "approvedResultSha",approved.values_json AS "approvedValues",
             r.pdf_data AS pdf,r.pdf_sha256 AS sha,
             m.pdf_data AS "requestPdf",m.pdf_sha256 AS "requestSha",
             m.document_reference AS reference,
             COALESCE((SELECT jsonb_agg(jsonb_build_object(
               'examCode',e.exam_code,'analyte',a.analyte,'unit',a.unit)
               ORDER BY e.exam_code,a.analyte)
               FROM public.vitalia_sil_main_order_exams e
               JOIN public.vitalia_sil_exam_analytes a ON a.exam_code=e.exam_code
               WHERE e.order_id=o.id),'[]'::jsonb) AS analytes
           FROM public.vitalia_sil_main_reports r
           JOIN public.vitalia_sil_main_orders o
             ON o.id=r.order_id AND o.lab_id=r.lab_id AND o.patient_id=r.patient_id
           JOIN public.vitalia_sil_main_patients p
             ON p.lab_id=r.lab_id AND p.patient_id=r.patient_id AND p.active
           JOIN public.vitalia_sil_main_laboratories l ON l.id=r.lab_id AND l.active
           LEFT JOIN LATERAL (
             SELECT a.details FROM public.vitalia_sil_main_audit a
             WHERE a.lab_id=r.lab_id AND a.order_id=r.order_id AND a.action='report_attached'
               AND a.details->>'reportId'=r.id::text AND a.details->>'source'='generated_from_approved_results'
             ORDER BY a.created_at DESC,a.id DESC LIMIT 1
           ) origin ON true
           LEFT JOIN public.vitalia_sil_main_result_sets approved
             ON approved.order_id=o.id AND approved.lab_id=o.lab_id AND approved.status='approved'
               AND origin.details ? 'approvedResultSha'
           LEFT JOIN public.vitalia_sil_main_medical_requests m
             ON m.order_id=o.id AND m.lab_id=r.lab_id
             AND m.patient_id=r.patient_id AND m.human_review_confirmed
           WHERE r.patient_id=$1 AND r.id=ANY($2::uuid[])
             AND r.published_at IS NOT NULL AND o.status='report_published'
           ORDER BY r.externally_authorized_at,r.id`
        : `SELECT r.id,'VH-' || lpad(o.order_number::text,6,'0') AS "orderNumber",
           r.issuing_laboratory AS laboratory,r.externally_authorized_at AS "authorizedAt",
           r.pdf_data AS pdf,r.pdf_sha256 AS sha,
           m.pdf_data AS "requestPdf",m.pdf_sha256 AS "requestSha",m.document_reference AS reference,
           COALESCE((SELECT jsonb_agg(jsonb_build_object(
             'examCode',e.exam_code,'analyte',a.analyte,'unit',a.unit) ORDER BY e.exam_code,a.analyte)
             FROM public.vitalia_sil_order_exams e
             JOIN public.vitalia_sil_exam_analytes a ON a.exam_code=e.exam_code
             WHERE e.order_id=o.id),'[]'::jsonb) AS analytes
          FROM public.vitalia_sil_external_reports r
          JOIN public.vitalia_sil_orders o ON o.id=r.order_id AND o.patient_id=r.patient_id
          LEFT JOIN public.vitalia_sil_medical_requests_demo m ON m.order_id=o.id
            AND m.patient_id=r.patient_id AND m.request_review_confirmed
          WHERE r.patient_id=$1 AND r.id=ANY($2::uuid[]) AND r.published_at IS NOT NULL
            AND o.status='report_published'
          ORDER BY r.externally_authorized_at,r.id`;
      const found=await db.query<PublishedRow>(sql,[patientId,reportIds]);
      if(found.rows.length!==reportIds.length)throw new SilEducationNotFound();

      const now=Date.now();
      for(const [key,entry] of cache)if(entry.until<=now)cache.delete(key);
      const keys=found.rows.map(row=>cacheKey(patientId,row));
      const batchKey=JSON.stringify(keys);
      let documents:ReadReport[];
      if(keys.every(key=>cache.has(key))){
        documents=keys.map(key=>cache.get(key)!.data);
      }else{
        const existing=inFlight.get(batchKey);
        if(existing)documents=await existing;
        else{
          if(busy.has(patientId)||busy.size>=2||!allow(patientId))throw new SilEducationBusy();
          busy.add(patientId);
          const work=(async()=>{
            const results:ReadReport[]=[];
            for(let i=0;i<found.rows.length;i++){
              const key=keys[i];
              const data=cache.get(key)?.data??await readOne(found.rows[i]);
              results.push(data);
              if(cache.size>=256&&!cache.has(key))cache.delete(cache.keys().next().value!);
              // Reintentar lecturas fallidas tras un intervalo breve, no saturar.
              cache.set(key,{data,until:Date.now()+(data.measurementSource==='unavailable'?15000:5*60_000)});
            }
            return results;
          })();
          inFlight.set(batchKey,work);
          try{documents=await work;}finally{
            inFlight.delete(batchKey);busy.delete(patientId);
          }
        }
      }
      const reports=[];
      const groups=new Map<string,{
        analyte:string;unit:string;laboratory:string;issuingLaboratory:string|null;method:string|null;source:string;
        measurements:{orderNumber:string;authorizedAt:Date;value:number}[];
      }>();
      const seen=new Set<string>();
      for(let i=0;i<found.rows.length;i++){
        const row=found.rows[i];
        const {measurements,qualitativeMeasurements,observation,measurementSource,metadata}=documents[i];
        reports.push({id:row.id,orderNumber:row.orderNumber,laboratory:row.laboratory,
          authorizedAt:row.authorizedAt,measurements,qualitativeMeasurements,measurementSource,metadata,observation,
          observationExplanation:explainReferralObservation(observation),reference:row.reference});
        // Las sugerencias OCR no son cifras verificadas; no entran al cálculo.
        if(!['pdf','approved_results'].includes(measurementSource)||metadata.methodAmbiguous)continue;
        for(const item of measurements){
          const key=JSON.stringify([row.labId??row.laboratory,row.laboratory,
            normalize(metadata.issuingLaboratory??''),item.examCode,item.analyte,item.unit,
            normalize(metadata.method??''),measurementSource]);
          const dedup=JSON.stringify([key,row.sha]);
          if(seen.has(dedup))continue;
          seen.add(dedup);
          const group=groups.get(key)??{analyte:item.analyte,unit:item.unit,
            laboratory:row.laboratory,issuingLaboratory:metadata.issuingLaboratory,
            method:metadata.method,source:measurementSource,measurements:[]};
          group.measurements.push({orderNumber:row.orderNumber,authorizedAt:row.authorizedAt,value:item.value});
          groups.set(key,group);
        }
      }
      const statistics=[...groups.values()].filter(group=>group.measurements.length>1).map(group=>{
        const values=group.measurements.map(item=>item.value);
        return {...group,count:values.length,minimum:Math.min(...values),
          maximum:Math.max(...values),mean:values.reduce((sum,value)=>sum+value,0)/values.length};
      });
      return {reports,statistics};
  };
}
