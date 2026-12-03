import {randomUUID,createHash,randomBytes} from 'node:crypto';
import {hashPassword} from '../auth/password';
import {type Pool,type PoolClient} from 'pg';
import {createSilPatientRecoveryDemo} from './patient-recovery-demo';
import {readPdfText} from '../pdf/reader';
import {readOcr} from '../ocr/reader';
import {normalizeRut,profileInput} from '../profiles/validation';
import {type z} from 'zod';
export const admissionProfileInput=profileInput.omit({preferredCommuneCode:true});
type AdmissionProfile=z.infer<typeof admissionProfileInput>;
export const preadmissionInput=admissionProfileInput.omit({revision:true});
type Preadmission=z.infer<typeof preadmissionInput>;
type AdmissionReason='initial_admission'|'document_review'|'identity_rectification';
import {readResultsMetadata,suggestMainResults} from './main-results-preview';
import {createAuthorizationEvidenceCache,matchingAuthorizationEvidence} from './result-authorization-evidence';
import {approvedResultDigest,renderGeneratedReport,type ReportValue} from './main-generated-report';
import {readReferral} from './main-referral-identity';
import {documentLabel} from './document-fields';
import {identifyDocument} from '../documents/file-validation';
import {createSilPatientReportOverview} from './patient-report-overview';
import {createExamAssistant} from '../exam-assistant/local-model';
import {createSilPatientEducation} from './patient-education';

export class SilMainAccessDenied extends Error {}
export class SilMainNotFound extends Error {}
export class SilMainConflict extends Error {
  constructor(readonly code='INVALID_STATE') { super(code); }
}

export function documentIdentityIssues(text:string,profile:{
  rut:string|null;rutVerified:boolean;name:string;birthDate:string|null;
}|null, method:'pdf'|'ocr') {
  const {suggestedPatient:patient,identityNeedsReview}=readReferral(text,[]);
  const issues:{code:string;severity:'warning'|'blocking';field:string}[]=[];
  const identifier=patient.identifier?normalizeRut(patient.identifier):null;
  if(identifier&&profile?.rutVerified&&profile.rut&&identifier!==normalizeRut(profile.rut)){
    issues.push({code:'DOCUMENT_PATIENT_MISMATCH',severity:method==='pdf'?'blocking':'warning',field:'identifier'});
  }else if(identityNeedsReview){
    issues.push({code:'DOCUMENT_IDENTITY_AMBIGUOUS',severity:'warning',field:'identifier'});
  }
  if(patient.fullName&&profile?.name&&documentLabel(patient.fullName)!==documentLabel(profile.name)){
    issues.push({code:'DOCUMENT_NAME_MISMATCH',severity:'warning',field:'fullName'});
  }
  if(patient.birthDate&&profile?.birthDate&&patient.birthDate!==profile.birthDate){
    issues.push({code:'DOCUMENT_BIRTH_DATE_MISMATCH',severity:'warning',field:'birthDate'});
  }
  return issues;
}


type MedicalRequestInput={
  fileName:string;prescriberName:string;documentReference?:string;
  requestDate:string;patientIdentityConfirmed:true;humanReviewConfirmed:true;
};

function checkMedicalRequest(input:MedicalRequestInput,bytes:Buffer){
  identifyDocument(bytes,'application/pdf',input.fileName);
  const date=new Date(input.requestDate+'T00:00:00Z');
  if(bytes.length<8||bytes.length>2*1024*1024||
     !input.patientIdentityConfirmed||!input.humanReviewConfirmed||
     !Number.isFinite(date.getTime())||date.toISOString().slice(0,10)!==input.requestDate||
     date.getTime()>Date.now())throw new SilMainConflict();
}

type SiteFields={name:string;address:string;commune:string;region?:string;phone?:string;email?:string};
type SiteAccess={mode:'all'|'selected';siteIds:string[]};
const allSites:SiteAccess={mode:'all',siteIds:[]};
const siteFields='id,name,address,commune,region,phone,email,active,created_at AS "createdAt",updated_at AS "updatedAt"';

export const administrativeAuditActions = ['laboratory_created','operator_invited','operator_activated','staff_granted','operator_review_permission_changed','operator_membership_disabled','operator_membership_enabled','operator_invitation_revoked','site_created','site_updated','site_activated','site_deactivated','operator_sites_changed'] as const;
type AdministrativeAuditFilter={
  action?:typeof administrativeAuditActions[number]; actor?:string; days?:number;
};
type Queryable=Pick<Pool,'query'>;

export function createSilMainService(db:Pool, {allowLocalModel=true,allowRequestOcr=false,allowPreadmission=false,allowPublicationOutbox=false} = {}) {
  async function preadmissionReady(tx:Queryable){
    if(!allowPreadmission)throw new SilMainConflict();
    const result=await tx.query<{ready:boolean}>(`SELECT
      to_regclass('public.vitalia_sil_main_pending_admissions') IS NOT NULL AND
      to_regclass('public.vitalia_sil_main_admission_audit') IS NOT NULL AND
      to_regclass('public.vitalia_sil_main_email_evidence') IS NOT NULL AS ready`);
    if(result.rows[0]?.ready!==true)throw new SilMainConflict();
  }
  async function preadmissionAudit(tx:Queryable,labId:string,id:string,actorId:string|null,
    action:'created'|'consumed'|'cancelled'|'expired'|'rectified',reason:string,fields:string[]=[]){
    await tx.query(`INSERT INTO public.vitalia_sil_main_admission_audit
      (id,lab_id,admission_id,actor_id,action,reason,changed_fields)
      VALUES($1,$2,$3,$4,$5,$6,$7)`,[randomUUID(),labId,id,actorId,action,reason,fields]);
  }
  async function closePreadmission(tx:Queryable,labId:string,id:string,actorId:string|null,state:'cancelled'|'expired'){
    // Inhabilitar primero la invitación; mismo orden de bloqueos que activación.
    const found=await tx.query<{invitationId:string}>(`SELECT invitation_id AS "invitationId"
      FROM public.vitalia_sil_main_pending_admissions WHERE id=$1 AND lab_id=$2 AND state='pending'`,[id,labId]);
    if(!found.rows.length)throw new SilMainNotFound();
    const invitation=await tx.query(`UPDATE public.vitalia_sil_main_patient_invites SET expires_at=LEAST(expires_at,CURRENT_TIMESTAMP)
      WHERE id=$1 AND lab_id=$2 AND used_at IS NULL RETURNING id`,[found.rows[0].invitationId,labId]);
    if(!invitation.rows.length)throw new SilMainConflict();
    const closed=await tx.query(`UPDATE public.vitalia_sil_main_pending_admissions
      SET state=$3,first_name=NULL,additional_names=NULL,first_surname=NULL,second_surname=NULL,
      birth_date=NULL,rut=NULL,phone=NULL,revision=revision+1
      WHERE id=$1 AND lab_id=$2 AND state='pending'
      AND ($3='cancelled' OR expires_at<=CURRENT_TIMESTAMP) RETURNING id`,[id,labId,state]);
    if(!closed.rows.length)throw new SilMainConflict();
    await preadmissionAudit(tx,labId,id,actorId,state,state==='expired'?'expiration':'operator_cancelled');
  }
  type RequestPreview=ReturnType<typeof readReferral>&{
    state:'text_ready'|'needs_ocr'|'rejected';method:'direct'|'ocr';
  };
  const requestCache=new Map<string,{expires:number;preview:RequestPreview}>();
  const authorizationEvidence=createAuthorizationEvidenceCache();
  async function readRequest(labId:string,bytes:Buffer):Promise<RequestPreview>{
    const now=Date.now();
    for(const [key,entry] of requestCache)if(entry.expires<=now)requestCache.delete(key);
    const key=labId+':'+createHash('sha256').update(bytes).digest('hex');
    const existing=requestCache.get(key);
    if(existing)return existing.preview;
    if(readingPdf)throw new SilMainConflict();
    readingPdf=true;
    try {
      const catalog=(await db.query<{code:string;name:string}>(
        'SELECT code,name FROM public.vitalia_sil_exam_catalog WHERE active ORDER BY name')).rows;
      const direct=await readPdfText(bytes);
      let preview:RequestPreview={...readReferral(direct.text??'',catalog),state:direct.status,method:'direct'};
      const sparse=direct.status==='text_ready'&&(direct.text?.trim().length??0)<90&&
        !preview.suggestedExams.length&&!preview.suggestedPatient.identifier&&!preview.suggestedPatient.email;
      if(allowRequestOcr&&(direct.status==='needs_ocr'||sparse)){
        const scanned=await readOcr(bytes,'pdf',20000);
        if(scanned.status==='requires_review'&&scanned.text?.trim()&&scanned.pages.length&&
          !scanned.incidents.length&&scanned.pages.every(page=>Number.isFinite(page.confidence)&&page.confidence>=65)){
          preview={...readReferral(scanned.text,catalog),state:'text_ready',method:'ocr'};
        }
      }
      if(requestCache.size>=32)requestCache.delete(requestCache.keys().next().value!);
      requestCache.set(key,{expires:Date.now()+(preview.state==='text_ready'?120000:15000),preview});
      return preview;
    }finally{readingPdf=false;}
  }
  async function referralMatch(labId:string,preview:RequestPreview){
    if(preview.identityNeedsReview)return {status:'conflict'};
    const {identifier,email,birthDate,fullName}=preview.suggestedPatient;
    const rut=identifier?normalizeRut(identifier):null;
    if(!rut&&!email)return {status:'insufficient'};
    const matches=await db.query<{id:string;name:string;email:string;rut:string|null;birthDate:string|null;emailVerified:boolean}>(`
      SELECT a.id,a.email,concat_ws(' ',p.first_name,p.additional_names,p.first_surname,p.second_surname) AS name,
        i.normalized_value AS rut,p.birth_date::text AS "birthDate",
        ${allowPublicationOutbox?`EXISTS(SELECT 1 FROM public.vitalia_sil_main_email_evidence e
          WHERE e.account_id=a.id AND e.email=a.email AND e.revoked_at IS NULL)`:'false'} AS "emailVerified"
      FROM public.vitalia_sil_main_patients lp
      JOIN public.vitalia_accounts a ON a.id=lp.patient_id AND a.role_code='paciente'
      JOIN public.vitalia_account_roles ar ON ar.account_id=a.id AND ar.role_code='paciente' AND ar.active
      LEFT JOIN public.vitalia_people p ON p.account_id=a.id
      LEFT JOIN public.vitalia_person_identifiers i ON i.person_id=p.id AND i.country_code='CL'
        AND i.identifier_type='RUT' AND i.verification_status='verified'
      WHERE lp.lab_id=$1 AND lp.active AND (i.normalized_value=$2 OR a.email=$3)
      LIMIT 3`,[labId,rut,email]);
    if(!matches.rows.length)return {status:'not_found'};
    const [candidate]=matches.rows;
    if(matches.rows.length!==1||(rut&&candidate.rut&&rut!==candidate.rut)||
       (email&&email!==candidate.email)||(birthDate&&candidate.birthDate&&birthDate!==candidate.birthDate)||
       (fullName&&candidate.name&&documentLabel(fullName)!==documentLabel(candidate.name)))
      return {status:'conflict'};
    const via=rut&&candidate.rut===rut?'verified_rut':
      email&&candidate.email===email?(candidate.emailVerified?'verified_email':'account_email'):null;
    if(!via)return {status:'not_found'};
    return {status:'candidate',via,patient:{id:candidate.id,name:candidate.name||candidate.email,email:candidate.email}};
  }
  // Reutilizar la lógica educativa validada, pero con consultas SQL propias
  // del SIL principal. No se lee ninguna tabla *_demo.
  const mainOverview=createSilPatientReportOverview(db,undefined,'main',allowRequestOcr);
  const mainEducation=createSilPatientEducation(db,createExamAssistant({allowLocalModel}),mainOverview,'main');
  async function audit(tx:Pick<PoolClient,'query'>,labId:string,actorId:string,
    action:'laboratory_created'|'operator_invited'|'operator_activated'|
      'staff_granted'|'operator_review_permission_changed'|'patient_identity_linked'|
      'order_created'|'medical_request_received'|'medical_request_downloaded'|
      'report_attached'|'report_review_accessed'|'report_published'|'report_downloaded'|
      'sample_received'|'results_recorded'|'results_approved'|'results_returned'|
      'patient_invited'|'patient_activated'|
      'pending_request_saved'|'pending_request_downloaded'|'pending_request_completed'|
      'pending_request_cancelled'|'operator_membership_disabled'|
      'operator_membership_enabled'|'operator_invitation_revoked'|
      'site_created'|'site_updated'|'site_activated'|'site_deactivated'|
      'operator_sites_changed',
    orderId:string|null=null,details:Record<string,unknown>={}) {
    await tx.query(
      `INSERT INTO public.vitalia_sil_main_audit
       (id,lab_id,order_id,actor_id,action,details)
       VALUES($1,$2,$3,$4,$5,$6::jsonb)`,
      [randomUUID(),labId,orderId,actorId,action,JSON.stringify(details)]);
  }
  async function operator(labId:string,accountId:string,query:Queryable=db,
    requireReview=false){
    const check=await query.query(
      `SELECT 1 FROM public.vitalia_sil_main_staff s
       JOIN public.vitalia_sil_main_laboratories l ON l.id=s.lab_id AND l.active
       JOIN public.vitalia_account_roles r
         ON r.account_id=s.account_id
         AND r.role_code='operador_laboratorio' AND r.active
       WHERE s.lab_id=$1 AND s.account_id=$2
         AND s.kind='operator' AND s.active
         AND (NOT $3::boolean OR s.can_review_reports)
       FOR SHARE OF s,l,r`,[labId,accountId,requireReview]);
    if(!check.rows.length)throw new SilMainAccessDenied();
  }
  // La ficha es global a la cuenta. Solo se consulta desde un vínculo activo.
  async function admissionPatient(tx:PoolClient,labId:string,operatorId:string,patientId:string){
    await operator(labId,operatorId,tx);
    const result=await tx.query<{email:string}>(`SELECT a.email
      FROM public.vitalia_sil_main_patients p
      JOIN public.vitalia_accounts a ON a.id=p.patient_id
      JOIN public.vitalia_account_roles r ON r.account_id=a.id AND r.role_code='paciente' AND r.active
      WHERE p.lab_id=$1 AND p.patient_id=$2 AND p.active
      FOR UPDATE OF p FOR SHARE OF r`,[labId,patientId]);
    if(!result.rows.length)throw new SilMainNotFound();
    return result.rows[0].email;
  }
  // Identidad de emisión derivada de la cuenta autenticada, nunca del correo
  // interpretado como un nombre. No otorga credenciales clínicas.
  async function reportIssuer(tx:PoolClient,accountId:string){
    const row=(await tx.query<{email:string;name:string|null}>(`
      SELECT a.email,NULLIF(concat_ws(' ',p.first_name,p.additional_names,
        p.first_surname,p.second_surname),'') AS name
      FROM public.vitalia_accounts a
      LEFT JOIN public.vitalia_people p ON p.account_id=a.id
      WHERE a.id=$1`,[accountId])).rows[0];
    if(!row)throw new SilMainAccessDenied();
    return row;
  }

  async function admissionProfile(tx:PoolClient,patientId:string){
    const row=(await tx.query<{
      id:string;revision:string;firstName:string;additionalNames:string|null;
      firstSurname:string;secondSurname:string|null;birthDate:string|null;
      phone:string|null;identifierId:string|null;rut:string|null;rutVerified:boolean;
    }>(`SELECT p.id,p.updated_at::text AS revision,p.first_name AS "firstName",
      p.additional_names AS "additionalNames",p.first_surname AS "firstSurname",
      p.second_surname AS "secondSurname",p.birth_date::text AS "birthDate",p.phone,
      i.id AS "identifierId",i.normalized_value AS rut,
      COALESCE(i.verification_status='verified',false) AS "rutVerified"
      FROM public.vitalia_people p LEFT JOIN public.vitalia_person_identifiers i
        ON i.person_id=p.id AND i.country_code='CL' AND i.identifier_type='RUT'
      WHERE p.account_id=$1`,[patientId])).rows[0];
    return row??null;
  }
  function reportPatient(profile:Awaited<ReturnType<typeof admissionProfile>>){
    if(!profile)return null;
    const name=[profile.firstName,profile.additionalNames,profile.firstSurname,profile.secondSurname]
      .filter(Boolean).join(' ');
    return {name,birthDate:profile.birthDate,rut:profile.rut,rutVerified:profile.rutVerified,
      complete:Boolean(profile.firstName&&profile.firstSurname&&profile.birthDate)};
  }
  function publicAdmissionProfile(row:Awaited<ReturnType<typeof admissionProfile>>){
    if(!row)return null;
    const {id:_id,identifierId:_identifier,...profile}=row;
    return profile;
  }
  async function admissionHistory(tx:PoolClient,labId:string,patientId:string){
    const result=await tx.query(`SELECT a.created_at AS "createdAt",u.email AS "actorEmail",
      a.details->>'reason' AS reason,a.details->'changedFields' AS "changedFields",
      a.details->>'reference' AS reference
      FROM public.vitalia_sil_main_audit a JOIN public.vitalia_accounts u ON u.id=a.actor_id
      WHERE a.lab_id=$1 AND a.action='patient_identity_linked'
        AND a.details->>'operation'='profile_identity_reviewed' AND a.details->>'patientId'=$2
      ORDER BY a.created_at DESC,a.id DESC LIMIT 10`,[labId,patientId]);
    return result.rows;
  }
  async function transaction<T>(operation:(tx:PoolClient)=>Promise<T>):Promise<T>{
    const tx=await db.connect();
    let failed=false;
    try{
      await tx.query('BEGIN');
      const value=await operation(tx);
      await tx.query('COMMIT');
      return value;
    }catch(error){
      try{await tx.query('ROLLBACK');}catch{failed=true;}
      throw error;
    }finally{tx.release(failed);}
  }

  // Alcance explícito por sede; la autorización se verifica en PostgreSQL.
  // 'all' conserva el acceso histórico; 'selected' nunca incluye órdenes sin sede.
  async function applySiteAccess(tx:PoolClient,labId:string,accountId:string,
    access:SiteAccess){
    const ids=access.siteIds;
    if(ids.length>100 || new Set(ids).size!==ids.length ||
       (access.mode==='all'&&ids.length!==0) ||
       (access.mode==='selected'&&ids.length===0))throw new SilMainConflict();
    if(ids.length){
      const valid=await tx.query<{id:string}>(
        `SELECT id FROM public.vitalia_sil_main_sites
         WHERE lab_id=$1 AND active AND id=ANY($2::uuid[]) FOR SHARE`,
        [labId,ids]);
      if(valid.rows.length!==ids.length)throw new SilMainConflict();
    }
    const updated=await tx.query(
      `UPDATE public.vitalia_sil_main_staff SET site_access_mode=$3
       WHERE lab_id=$1 AND account_id=$2 AND kind='operator' RETURNING account_id`,
      [labId,accountId,access.mode]);
    if(!updated.rows.length)throw new SilMainNotFound();
    await tx.query(
      `DELETE FROM public.vitalia_sil_main_staff_sites WHERE lab_id=$1 AND account_id=$2`,
      [labId,accountId]);
    if(ids.length){
      await tx.query(
        `INSERT INTO public.vitalia_sil_main_staff_sites(lab_id,account_id,site_id)
         SELECT $1,$2,unnest($3::uuid[])`,[labId,accountId,ids]);
    }
  }
  async function requireOrderSite(tx:PoolClient,labId:string,orderId:string,accountId:string){
    const result=await tx.query(
      `SELECT 1 FROM public.vitalia_sil_main_orders o
       JOIN public.vitalia_sil_main_staff s
         ON s.lab_id=o.lab_id AND s.account_id=$3 AND s.kind='operator' AND s.active
       WHERE o.id=$1 AND o.lab_id=$2 AND
         (s.site_access_mode='all' OR EXISTS (
           SELECT 1 FROM public.vitalia_sil_main_staff_sites ss
           WHERE ss.lab_id=o.lab_id AND ss.account_id=$3 AND ss.site_id=o.site_id))
       FOR SHARE OF o,s`,[orderId,labId,accountId]);
    if(!result.rows.length)throw new SilMainNotFound();
  }
  async function requirePendingSite(tx:PoolClient,labId:string,pendingId:string,accountId:string){
    const result=await tx.query(
      `SELECT 1 FROM public.vitalia_sil_main_pending_requests p
       JOIN public.vitalia_sil_main_staff s
         ON s.lab_id=p.lab_id AND s.account_id=$3 AND s.kind='operator' AND s.active
       WHERE p.id=$1 AND p.lab_id=$2 AND
         (s.site_access_mode='all' OR EXISTS (
           SELECT 1 FROM public.vitalia_sil_main_staff_sites ss
           WHERE ss.lab_id=p.lab_id AND ss.account_id=$3 AND ss.site_id=p.site_id))
       FOR SHARE OF p,s`,[pendingId,labId,accountId]);
    if(!result.rows.length)throw new SilMainNotFound();
  }

  let readingPdf=false;

  async function chooseSite(tx:PoolClient,labId:string,operatorId:string,siteId?:string){
    const sites=await tx.query<{id:string}>(
      `SELECT si.id FROM public.vitalia_sil_main_sites si
       JOIN public.vitalia_sil_main_staff st ON st.lab_id=si.lab_id
         AND st.account_id=$2 AND st.active AND st.kind='operator'
       WHERE si.lab_id=$1 AND si.active AND ($3::uuid IS NULL OR si.id=$3)
         AND (st.site_access_mode='all' OR EXISTS(
           SELECT 1 FROM public.vitalia_sil_main_staff_sites ss
           WHERE ss.lab_id=si.lab_id AND ss.account_id=$2 AND ss.site_id=si.id))
       ORDER BY si.id LIMIT 2 FOR SHARE OF si,st`,[labId,operatorId,siteId??null]);
    if(sites.rows.length>1 || (siteId && !sites.rows.length))throw new SilMainConflict();
    if(!sites.rows.length){
      const member=await tx.query<{mode:string}>(
        `SELECT site_access_mode AS mode FROM public.vitalia_sil_main_staff
         WHERE lab_id=$1 AND account_id=$2 FOR SHARE`,[labId,operatorId]);
      if(member.rows[0]?.mode!=='all')throw new SilMainAccessDenied();
    }
    return sites.rows[0]?.id??null;
  }

  async function insertOrder(tx:PoolClient,labId:string,patientId:string,examCodes:string[],operatorId:string,siteId?:string){
    const patient=await tx.query(
      `SELECT 1 FROM public.vitalia_sil_main_patients
       WHERE lab_id=$1 AND patient_id=$2 AND active FOR SHARE`,[labId,patientId]);
    if(!patient.rows.length)throw new SilMainNotFound();
    const codes=await tx.query(
      `SELECT code FROM public.vitalia_sil_exam_catalog
       WHERE active AND code=ANY($1::text[])`,[examCodes]);
    if(codes.rows.length!==examCodes.length || new Set(examCodes).size!==examCodes.length)
      throw new SilMainConflict();
    const site=await chooseSite(tx,labId,operatorId,siteId);
    const id=randomUUID();
    const inserted=await tx.query(
      `INSERT INTO public.vitalia_sil_main_orders
       (id,lab_id,patient_id,created_by,site_id) VALUES($1,$2,$3,$4,$5)
       RETURNING id,order_number AS "orderNumber",status`,
      [id,labId,patientId,operatorId,site]);
    for(const code of examCodes){
      await tx.query(
        `INSERT INTO public.vitalia_sil_main_order_exams(order_id,exam_code)
         VALUES($1,$2)`,[id,code]);
    }
    await audit(tx,labId,operatorId,'order_created',id,{exams:examCodes.length,siteId:site});
    return {order:{...inserted.rows[0],id,labId,patientId,examCodes,siteId:site}};
  }

  async function insertMedicalRequest(tx:PoolClient,labId:string,orderId:string,patientId:string,
    operatorId:string,input:MedicalRequestInput,bytes:Buffer){
    const id=randomUUID();
    // Referencia administrativa propia de Vitalia. No procede del médico
    // ni debe ser digitada por el operador: identifica esta solicitud recibida.
    const reference='SOL-'+id;
    const saved=await tx.query(
      `INSERT INTO public.vitalia_sil_main_medical_requests(
        id,order_id,lab_id,patient_id,document_reference,
        prescriber_name,request_date,file_name,pdf_data,pdf_sha256,
        patient_identity_confirmed,human_review_confirmed,received_by
      ) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,true,true,$11)
      ON CONFLICT DO NOTHING RETURNING id`,
      [id,orderId,labId,patientId,reference,input.prescriberName,
        input.requestDate,input.fileName,bytes,createHash('sha256').update(bytes).digest('hex'),operatorId]);
    if(!saved.rows.length)throw new SilMainConflict();
    await audit(tx,labId,operatorId,'medical_request_received',orderId,{requestId:id});
    return {request:{id,orderId,documentReference:reference,status:'received'}};
  }

  async function clinicalOrder(tx:PoolClient,labId:string,orderId:string){
    const order=await tx.query<{status:string}>(
      'SELECT status FROM public.vitalia_sil_main_orders WHERE id=$1 AND lab_id=$2 FOR UPDATE',
      [orderId,labId]);
    if(!order.rows.length)throw new SilMainNotFound();
    return order.rows[0].status;
  }
  async function containersFor(tx:PoolClient,orderId:string){
    return (await tx.query<{code:string;label:string;barcode:string|null}>(
      `SELECT DISTINCT c.code,c.label,s.barcode
       FROM public.vitalia_sil_main_order_exams e
       JOIN public.vitalia_sil_exam_containers m ON m.exam_code=e.exam_code
       JOIN public.vitalia_sil_containers c ON c.code=m.container_code
       LEFT JOIN public.vitalia_sil_main_samples s
         ON s.order_id=e.order_id AND s.container_code=c.code
       WHERE e.order_id=$1 ORDER BY c.code`,[orderId])).rows;
  }
  async function analytesFor(tx:PoolClient,orderId:string){
    return (await tx.query<{examCode:string;analyte:string;unit:string}>(
      `SELECT e.exam_code AS "examCode",a.analyte,a.unit
       FROM public.vitalia_sil_main_order_exams e
       JOIN public.vitalia_sil_exam_analytes a ON a.exam_code=e.exam_code
       WHERE e.order_id=$1 ORDER BY e.exam_code,a.analyte`,[orderId])).rows;
  }

  return {
    patientRecovery:createSilPatientRecoveryDemo(db,'main',{requireVerifiedEmail:allowPublicationOutbox}),
    getPatientReportOverview:mainOverview,
    askPatientReport:mainEducation.ask,
    async laboratoriesFor(accountId:string,role:string){
      const res=role==='administrador'
        ?await db.query(
          `SELECT id,display_name AS "displayName",active
           FROM public.vitalia_sil_main_laboratories ORDER BY display_name`)
        :await db.query(
          `SELECT l.id,l.display_name AS "displayName",l.active,s.can_review_reports AS "canReviewReports",
                  s.site_access_mode AS "siteAccessMode",s.created_at AS "linkedAt"
           FROM public.vitalia_sil_main_laboratories l
           JOIN public.vitalia_sil_main_staff s ON s.lab_id=l.id
           WHERE s.account_id=$1 AND s.kind='operator' AND s.active AND l.active
           ORDER BY l.display_name`,[accountId]);
      return {laboratories:res.rows};
    },

    // Administración: consulta de personal por laboratorio, sin credenciales.
    // Solo se expone mediante una ruta protegida por el rol administrador.
    async listStaff(labId:string){
      const found=await db.query(
        `SELECT s.account_id AS "accountId",
                a.email,
                s.active,
                s.can_review_reports AS "canReviewReports",
                s.site_access_mode AS "siteAccessMode",
                ARRAY(SELECT ss.site_id FROM public.vitalia_sil_main_staff_sites ss
                      WHERE ss.lab_id=s.lab_id AND ss.account_id=s.account_id
                      ORDER BY ss.site_id) AS "siteIds"
         FROM public.vitalia_sil_main_staff s
         JOIN public.vitalia_sil_main_laboratories l
           ON l.id=s.lab_id AND l.active
         JOIN public.vitalia_accounts a ON a.id=s.account_id
         JOIN public.vitalia_account_roles r
           ON r.account_id=a.id
           AND r.role_code='operador_laboratorio' AND r.active
         WHERE s.lab_id=$1 AND s.kind='operator'
         ORDER BY a.email,s.account_id
         LIMIT 200`,[labId]);
      return {staff:found.rows};
    },

    async createLaboratory(name:string,adminId:string){
      return transaction(async tx=>{
        const id=randomUUID();
        const row=await tx.query(
          `INSERT INTO public.vitalia_sil_main_laboratories
           (id,display_name,created_by) VALUES($1,$2,$3)
           RETURNING id,display_name AS "displayName"`,[id,name,adminId]);
        await audit(tx,id,adminId,'laboratory_created');
        return {laboratory:row.rows[0]};
      });
    },

    async administrationOverview(){
      const overview=await db.query(
        `WITH order_counts AS (
           SELECT lab_id,site_id,count(*)::int AS total,
             count(*) FILTER (WHERE status='report_published')::int AS published
           FROM public.vitalia_sil_main_orders GROUP BY lab_id,site_id
         ), operators AS (
           SELECT s.lab_id,count(*)::int AS total
           FROM public.vitalia_sil_main_staff s
           JOIN public.vitalia_account_roles r ON r.account_id=s.account_id
             AND r.role_code='operador_laboratorio' AND r.active
           WHERE s.kind='operator' AND s.active GROUP BY s.lab_id
         ), sites AS (
           SELECT s.lab_id,jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,
             'address',s.address,'commune',s.commune,'region',s.region,'active',s.active,
             'orders',coalesce(o.total,0),'published',coalesce(o.published,0))
             ORDER BY s.name,s.id) AS entries
           FROM public.vitalia_sil_main_sites s
           LEFT JOIN order_counts o ON o.lab_id=s.lab_id AND o.site_id=s.id
           GROUP BY s.lab_id
         )
         SELECT l.id,l.display_name AS name,l.active,coalesce(p.total,0) AS operators,
           coalesce(s.entries,'[]'::jsonb) AS sites,coalesce(o.total,0) AS "unassignedOrders",
           coalesce(o.published,0) AS "unassignedPublished"
         FROM public.vitalia_sil_main_laboratories l
         LEFT JOIN sites s ON s.lab_id=l.id LEFT JOIN operators p ON p.lab_id=l.id
         LEFT JOIN order_counts o ON o.lab_id=l.id AND o.site_id IS NULL
         ORDER BY l.display_name,l.id`);
      return {laboratories:overview.rows};
    },

    async listSites(labId:string,actorId:string,role:string){
      return transaction(async tx=>{
        if(role!=='administrador')await operator(labId,actorId,tx);
        const found=await tx.query(
          `SELECT ${siteFields} FROM public.vitalia_sil_main_sites si
           WHERE si.lab_id=$1 AND ($2::boolean OR si.active)
             AND ($2::boolean OR EXISTS (
               SELECT 1 FROM public.vitalia_sil_main_staff st
               WHERE st.lab_id=si.lab_id AND st.account_id=$3 AND st.kind='operator' AND st.active
                 AND (st.site_access_mode='all' OR EXISTS (
                   SELECT 1 FROM public.vitalia_sil_main_staff_sites ss
                   WHERE ss.lab_id=si.lab_id AND ss.account_id=$3 AND ss.site_id=si.id))))
           ORDER BY lower(si.name),si.id`,
          [labId,role==='administrador',actorId]);
        return {sites:found.rows};
      });
    },

    async saveSite(labId:string,adminId:string,input:SiteFields,siteId?:string){
      return transaction(async tx=>{
        const lab=await tx.query(
          'SELECT 1 FROM public.vitalia_sil_main_laboratories WHERE id=$1 AND active FOR UPDATE',[labId]);
        if(!lab.rows.length)throw new SilMainNotFound();
        const id=siteId??randomUUID();
        const duplicate=await tx.query(
          `SELECT 1 FROM public.vitalia_sil_main_sites
           WHERE lab_id=$1 AND lower(btrim(name))=lower($2) AND id<>$3`,[labId,input.name,id]);
        if(duplicate.rows.length)throw new SilMainConflict();
        const args=[id,labId,input.name,input.address,input.commune,input.region??null,input.phone??null,input.email??null];
        const saved=siteId?await tx.query(
          `UPDATE public.vitalia_sil_main_sites SET name=$3,address=$4,commune=$5,
             region=$6,phone=$7,email=$8,updated_at=CURRENT_TIMESTAMP
           WHERE id=$1 AND lab_id=$2 RETURNING ${siteFields}`,args)
          :await tx.query(
          `INSERT INTO public.vitalia_sil_main_sites(id,lab_id,name,address,commune,region,phone,email)
           VALUES($1,$2,$3,$4,$5,$6,$7,$8) RETURNING ${siteFields}`,args);
        if(!saved.rows.length)throw new SilMainNotFound();
        await audit(tx,labId,adminId,siteId?'site_updated':'site_created',null,{siteId:id});
        return {site:saved.rows[0]};
      });
    },

    async setSiteActive(labId:string,adminId:string,siteId:string,active:boolean){
      return transaction(async tx=>{
        const lab=await tx.query(
          'SELECT 1 FROM public.vitalia_sil_main_laboratories WHERE id=$1 AND active FOR UPDATE',[labId]);
        if(!lab.rows.length)throw new SilMainNotFound();
        const updated=await tx.query(
          `UPDATE public.vitalia_sil_main_sites SET active=$3,updated_at=CURRENT_TIMESTAMP
           WHERE id=$1 AND lab_id=$2 AND active<>$3 RETURNING ${siteFields}`,[siteId,labId,active]);
        if(!updated.rows.length)throw new SilMainNotFound();
        await audit(tx,labId,adminId,active?'site_activated':'site_deactivated',null,{siteId});
        return {site:updated.rows[0]};
      });
    },

    async patientSites(patientId:string){
      const found=await db.query(
        `SELECT s.id,s.name,s.address,s.commune,s.region,s.phone,s.email,
                l.display_name AS "laboratoryName"
         FROM public.vitalia_sil_main_sites s
         JOIN public.vitalia_sil_main_laboratories l ON l.id=s.lab_id AND l.active
         JOIN public.vitalia_sil_main_patients p ON p.lab_id=s.lab_id AND p.active
         WHERE p.patient_id=$1 AND s.active ORDER BY l.display_name,s.name,s.id`,[patientId]);
      return {sites:found.rows};
    },

    async listOperatorInvitations(labId:string,limit:number,offset:number){
      const found=await db.query(
        `SELECT id,email,created_at AS "createdAt",expires_at AS "expiresAt",
                CASE WHEN consumed_at IS NOT NULL THEN 'activated'
                     WHEN revoked_at IS NOT NULL THEN 'revoked'
                     WHEN expires_at<=CURRENT_TIMESTAMP THEN 'expired'
                     ELSE 'pending' END AS status
         FROM public.vitalia_sil_main_operator_invites
         WHERE lab_id=$1
         ORDER BY created_at DESC,id DESC
         LIMIT $2 OFFSET $3`,[labId,limit+1,offset]);
      return {invitations:found.rows.slice(0,limit),hasMore:found.rows.length>limit};
    },

    async listAdministrativeAudit(labId:string,limit:number,offset:number,
      filters:AdministrativeAuditFilter={}){
      // No devolver details: solamente etiquetas de objetivos administrativos.
      // Las invitaciones y sedes se unen por el laboratorio del evento.
      const found=await db.query(
        `SELECT e.id,e.action,e.created_at AS "createdAt",a.email AS "actorEmail",
           COALESCE(si.name,inv.email,target.email) AS "targetLabel",
           CASE WHEN si.id IS NOT NULL THEN 'site'
                WHEN inv.id IS NOT NULL OR target.id IS NOT NULL THEN 'operator'
                ELSE NULL END AS "targetKind",
           CASE WHEN e.action='operator_review_permission_changed'
             AND jsonb_typeof(e.details->'enabled')='boolean'
             THEN (e.details->>'enabled')::boolean ELSE NULL END AS "reviewEnabled"
         FROM public.vitalia_sil_main_audit e
         JOIN public.vitalia_accounts a ON a.id=e.actor_id
         LEFT JOIN public.vitalia_sil_main_sites si
           ON si.lab_id=e.lab_id AND si.id::text=e.details->>'siteId'
         LEFT JOIN public.vitalia_sil_main_operator_invites inv
           ON inv.lab_id=e.lab_id AND inv.id::text=e.details->>'inviteId'
         LEFT JOIN public.vitalia_sil_main_staff st
           ON st.lab_id=e.lab_id AND st.account_id::text=e.details->>'accountId'
           AND st.kind='operator'
         LEFT JOIN public.vitalia_accounts target ON target.id=st.account_id
         WHERE e.lab_id=$1 AND e.action=ANY($4::text[])
           AND ($5::text IS NULL OR e.action=$5)
           AND ($6::text IS NULL OR strpos(lower(a.email),lower($6))>0)
           AND ($7::int IS NULL OR e.created_at >= CURRENT_TIMESTAMP - make_interval(days=>$7))
         ORDER BY e.created_at DESC,e.id DESC
         LIMIT $2 OFFSET $3`,[labId,limit+1,offset,administrativeAuditActions,
           filters.action??null,filters.actor??null,filters.days??null]);
      return {events:found.rows.slice(0,limit),hasMore:found.rows.length>limit};
    },

    async revokeOperatorInvitation(labId:string,inviteId:string,adminId:string){
      return transaction(async tx=>{
        const revoked=await tx.query(
          `UPDATE public.vitalia_sil_main_operator_invites
           SET revoked_at=CURRENT_TIMESTAMP
           WHERE id=$1 AND lab_id=$2 AND consumed_at IS NULL
             AND revoked_at IS NULL AND expires_at>CURRENT_TIMESTAMP
           RETURNING id`,[inviteId,labId]);
        if(!revoked.rows.length)throw new SilMainNotFound();
        await audit(tx,labId,adminId,'operator_invitation_revoked',null,{inviteId});
        return {status:'revoked'};
      });
    },

    async inviteOperator(labId:string,email:string,adminId:string,siteAccess:SiteAccess=allSites){
      const code=randomBytes(32).toString('base64url');
      const digest=createHash('sha256').update(code).digest('hex');
      const normalized=email.trim().toLowerCase();
      return transaction(async tx=>{
        const lab=await tx.query(
          'SELECT 1 FROM public.vitalia_sil_main_laboratories WHERE id=$1 AND active FOR UPDATE',
          [labId]);
        if(!lab.rows.length)throw new SilMainNotFound();
        const existing=await tx.query(
          'SELECT 1 FROM public.vitalia_accounts WHERE email=$1',[normalized]);
        if(existing.rows.length)throw new SilMainConflict();
        const recent=await tx.query<{total:number}>(
          `SELECT count(*)::int AS total
           FROM public.vitalia_sil_main_operator_invites
           WHERE lab_id=$1 AND email=$2
             AND created_at>CURRENT_TIMESTAMP-INTERVAL '1 hour'`,
          [labId,normalized]);
        if((recent.rows[0]?.total??0)>=3)throw new SilMainConflict();
        await tx.query(
          `UPDATE public.vitalia_sil_main_operator_invites
           SET revoked_at=CURRENT_TIMESTAMP
           WHERE lab_id=$1 AND email=$2
             AND consumed_at IS NULL AND revoked_at IS NULL`,
          [labId,normalized]);
        const id=randomUUID();
        const expiresAt=new Date(Date.now()+24*60*60*1000);
        // Comprobar el alcance antes de crear una invitación con código.
        if(siteAccess.mode==='selected'){
          if(!siteAccess.siteIds.length||new Set(siteAccess.siteIds).size!==siteAccess.siteIds.length)
            throw new SilMainConflict();
          const valid=await tx.query(
            `SELECT id FROM public.vitalia_sil_main_sites
             WHERE lab_id=$1 AND active AND id=ANY($2::uuid[]) FOR SHARE`,
            [labId,siteAccess.siteIds]);
          if(valid.rows.length!==siteAccess.siteIds.length)throw new SilMainConflict();
        }else if(siteAccess.siteIds.length)throw new SilMainConflict();
        await tx.query(
          `INSERT INTO public.vitalia_sil_main_operator_invites
           (id,lab_id,email,token_hash,issued_by,expires_at,site_access_mode,site_ids)
           VALUES($1,$2,$3,$4,$5,$6,$7,$8::uuid[])`,
          [id,labId,normalized,digest,adminId,expiresAt,siteAccess.mode,siteAccess.siteIds]);
        await audit(tx,labId,adminId,'operator_invited',null,{inviteId:id});
        // Se entrega una única vez, por canal verificado externo.
        return {invitation:{labId,email:normalized,code,expiresAt}};
      });
    },

    async activateOperator(email:string,code:string,password:string){
      // Calcular scrypt fuera de la transacción para reducir el bloqueo.
      const credential=await hashPassword(password);
      const normalized=email.trim().toLowerCase();
      const digest=createHash('sha256').update(code).digest('hex');
      return transaction(async tx=>{
        const result=await tx.query<{id:string;labId:string;siteAccessMode:'all'|'selected';siteIds:string[]}>(
          `SELECT id,lab_id AS "labId",site_access_mode AS "siteAccessMode",site_ids AS "siteIds"
           FROM public.vitalia_sil_main_operator_invites
           WHERE email=$1 AND token_hash=$2 AND consumed_at IS NULL
             AND revoked_at IS NULL AND expires_at>CURRENT_TIMESTAMP
           FOR UPDATE`,[normalized,digest]);
        if(!result.rows.length)throw new SilMainAccessDenied();
        const invite=result.rows[0];
        const exists=await tx.query(
          'SELECT 1 FROM public.vitalia_accounts WHERE email=$1 FOR UPDATE',[normalized]);
        if(exists.rows.length)throw new SilMainConflict();
        const accountId=randomUUID();
        await tx.query(
          `INSERT INTO public.vitalia_accounts
           (id,email,password_hash,role_code)
           VALUES($1,$2,$3,'operador_laboratorio')`,
          [accountId,normalized,credential]);
        await tx.query(
          `INSERT INTO public.vitalia_sil_main_staff
           (lab_id,account_id,kind,granted_by)
           SELECT $1,$2,'operator',issued_by
           FROM public.vitalia_sil_main_operator_invites WHERE id=$3`,
          [invite.labId,accountId,invite.id]);
        await applySiteAccess(tx,invite.labId,accountId,
          {mode:invite.siteAccessMode,siteIds:invite.siteIds});
        await tx.query(
          `UPDATE public.vitalia_sil_main_operator_invites
           SET consumed_at=CURRENT_TIMESTAMP WHERE id=$1`,[invite.id]);
        await audit(tx,invite.labId,accountId,'operator_activated',
          null,{inviteId:invite.id});
        return {status:'activated'};
      });
    },

    async grantStaff(labId:string,identity:string|{email:string},adminId:string,siteAccess:SiteAccess=allSites){
      return transaction(async tx=>{
        const lab=await tx.query(
          'SELECT 1 FROM public.vitalia_sil_main_laboratories WHERE id=$1 AND active FOR UPDATE',
          [labId]);
        if(!lab.rows.length)throw new SilMainNotFound();
        let accountId: string;
        if(typeof identity==='string'){
          accountId=identity;
        }else{
          const account=await tx.query<{id:string}>(
            `SELECT a.id FROM public.vitalia_accounts a
             JOIN public.vitalia_account_roles r ON r.account_id=a.id
             WHERE a.email=$1 AND r.role_code='operador_laboratorio' AND r.active
             FOR SHARE OF a,r`,[identity.email]);
          if(!account.rows.length)throw new SilMainNotFound();
          accountId=account.rows[0].id;
        }
        const check=await tx.query(
          `SELECT 1 FROM public.vitalia_account_roles
           WHERE account_id=$1 AND role_code='operador_laboratorio' AND active`,
          [accountId]);
        if(!check.rows.length)throw new SilMainAccessDenied();
        const created=await tx.query(
          `INSERT INTO public.vitalia_sil_main_staff
           (lab_id,account_id,kind,granted_by) VALUES($1,$2,'operator',$3)
           ON CONFLICT(lab_id,account_id) DO NOTHING RETURNING lab_id`,
          [labId,accountId,adminId]);
        if(!created.rows.length)throw new SilMainConflict();
        await applySiteAccess(tx,labId,accountId,siteAccess);
        await audit(tx,labId,adminId,'staff_granted',null,{accountId,kind:'operator'});
        return {membership:{labId,accountId,kind:'operator',active:true,
          canReviewReports:false,siteAccessMode:siteAccess.mode,siteIds:siteAccess.siteIds}};
      });
    },

    async setStaffSites(labId:string,accountId:string,adminId:string,siteAccess:SiteAccess){
      return transaction(async tx=>{
        const lab=await tx.query(
          'SELECT 1 FROM public.vitalia_sil_main_laboratories WHERE id=$1 AND active FOR UPDATE',[labId]);
        if(!lab.rows.length)throw new SilMainNotFound();
        const membership=await tx.query(
          `SELECT 1 FROM public.vitalia_sil_main_staff
           WHERE lab_id=$1 AND account_id=$2 AND kind='operator' FOR UPDATE`,
          [labId,accountId]);
        if(!membership.rows.length)throw new SilMainNotFound();
        await applySiteAccess(tx,labId,accountId,siteAccess);
        await audit(tx,labId,adminId,'operator_sites_changed',null,
          {accountId,mode:siteAccess.mode,siteIds:siteAccess.siteIds});
        return {membership:{labId,accountId,siteAccessMode:siteAccess.mode,
          siteIds:siteAccess.siteIds}};
      });
    },

    async setReviewPermission(labId:string,accountId:string,adminId:string,enabled:boolean){
      return transaction(async tx=>{
        const lab=await tx.query(
          'SELECT 1 FROM public.vitalia_sil_main_laboratories WHERE id=$1 AND active FOR UPDATE',
          [labId]);
        if(!lab.rows.length)throw new SilMainNotFound();
        await operator(labId,accountId,tx);
        const changed=await tx.query(
          `UPDATE public.vitalia_sil_main_staff SET can_review_reports=$3
           WHERE lab_id=$1 AND account_id=$2 AND can_review_reports<>$3
           RETURNING account_id`,[labId,accountId,enabled]);
        if(changed.rows.length){
          await audit(tx,labId,adminId,'operator_review_permission_changed',null,
            {accountId,enabled});
        }
        return {membership:{labId,accountId,canReviewReports:enabled}};
      });
    },

    // Suspende o restablece solamente la membresía de ESTE laboratorio;
    // no elimina la cuenta ni altera permisos en otros laboratorios.
    async setStaffMembershipActive(labId:string,accountId:string,
      adminId:string,enabled:boolean){
      return transaction(async tx=>{
        const lab=await tx.query(
          'SELECT 1 FROM public.vitalia_sil_main_laboratories WHERE id=$1 AND active FOR UPDATE',
          [labId]);
        if(!lab.rows.length)throw new SilMainNotFound();
        const existing=await tx.query<{active:boolean;roleActive:boolean}>(
          `SELECT s.active,
             EXISTS(SELECT 1 FROM public.vitalia_account_roles r
               WHERE r.account_id=s.account_id
                 AND r.role_code='operador_laboratorio' AND r.active)
               AS "roleActive"
           FROM public.vitalia_sil_main_staff s
           WHERE s.lab_id=$1 AND s.account_id=$2 AND s.kind='operator'
           FOR UPDATE`,[labId,accountId]);
        const current=existing.rows[0];
        if(!current)throw new SilMainNotFound();
        if(current.active===enabled || (enabled&&!current.roleActive))
          throw new SilMainConflict();
        const updated=await tx.query<{active:boolean;canReviewReports:boolean}>(
          `UPDATE public.vitalia_sil_main_staff
           SET active=$3,can_review_reports=CASE
             WHEN $3::boolean THEN can_review_reports ELSE false END
           WHERE lab_id=$1 AND account_id=$2
             AND kind='operator' AND active<>$3
           RETURNING active,can_review_reports AS "canReviewReports"`,
          [labId,accountId,enabled]);
        const membership=updated.rows[0];
        if(!membership)throw new SilMainConflict();
        await audit(tx,labId,adminId,enabled?
          'operator_membership_enabled':'operator_membership_disabled',
          null,{accountId});
        return {membership:{
          labId,accountId,active:membership.active,
          canReviewReports:membership.canReviewReports,
        }};
      });
    },

    async associatePatient(labId:string,patientId:string,operatorId:string,
      evidenceReference:string) {
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        const account=await tx.query(
          `SELECT 1 FROM public.vitalia_account_roles
           WHERE account_id=$1 AND role_code='paciente' AND active`,[patientId]);
        if(!account.rows.length)throw new SilMainNotFound();
        const enrolled=await tx.query(
          `INSERT INTO public.vitalia_sil_main_patients
           (lab_id,patient_id,verified_by,identity_evidence_reference)
           VALUES($1,$2,$3,$4)
           ON CONFLICT(lab_id,patient_id) DO NOTHING RETURNING patient_id`,
          [labId,patientId,operatorId,evidenceReference]);
        if(!enrolled.rows.length)throw new SilMainConflict();
        await audit(tx,labId,operatorId,'patient_identity_linked');
        return {patientId,labId,linked:true};
      });
    },

    async getAdmissionProfile(labId:string,operatorId:string,patientId:string){
      return transaction(async tx=>{
        const email=await admissionPatient(tx,labId,operatorId,patientId);
        await tx.query('SELECT pg_advisory_xact_lock(hashtext($1),hashtext($2))',['vitalia-profile',patientId]);
        return {email,profile:publicAdmissionProfile(await admissionProfile(tx,patientId)),
          history:await admissionHistory(tx,labId,patientId)};
      });
    },
    async saveAdmissionProfile(labId:string,operatorId:string,patientId:string,
      input:AdmissionProfile,reason:AdmissionReason){
      const parsed=admissionProfileInput.safeParse(input);
      if(!parsed.success||!parsed.data.birthDate)throw new SilMainConflict();
      const value=parsed.data;
      try{return await transaction(async tx=>{
        const email=await admissionPatient(tx,labId,operatorId,patientId);
        // Mismo bloqueo que el editor del paciente: no se sobrescriben cambios concurrentes.
        await tx.query('SELECT pg_advisory_xact_lock(hashtext($1),hashtext($2))',['vitalia-profile',patientId]);
        const current=await admissionProfile(tx,patientId);
        if((current?.revision??null)!==value.revision)throw new SilMainConflict();
        if(current?.rut&&!value.rut)throw new SilMainConflict();
        // No reasignar resultados históricos cambiando el RUT ya acreditado.
        // Ese caso requiere una investigación y procedimiento de rectificación separados.
        if(current?.rutVerified&&current.rut!==value.rut)throw new SilMainConflict();
        if((!current&&reason!=='initial_admission')||(current&&reason==='initial_admission'))
          throw new SilMainConflict();
        const keys=['firstName','additionalNames','firstSurname','secondSurname','birthDate','phone','rut'] as const;
        const changedFields=keys.filter(key=>(current?.[key]??null)!==value[key]);
        const identityChanged=changedFields.some(key=>key!=='phone');
        if(current?.rutVerified&&identityChanged&&reason!=='identity_rectification')
          throw new SilMainConflict();
        const id=current?.id??randomUUID();
        if(current)await tx.query(`UPDATE public.vitalia_people SET first_name=$2,additional_names=$3,
          first_surname=$4,second_surname=$5,birth_date=$6,phone=$7,
          updated_at=clock_timestamp() WHERE id=$1`,
          [id,value.firstName,value.additionalNames,value.firstSurname,value.secondSurname,value.birthDate,value.phone]);
        else await tx.query(`INSERT INTO public.vitalia_people
          (id,account_id,first_name,additional_names,first_surname,second_surname,birth_date,phone)
          VALUES($1,$2,$3,$4,$5,$6,$7,$8)`,
          [id,patientId,value.firstName,value.additionalNames,value.firstSurname,value.secondSurname,value.birthDate,value.phone]);
        if(value.rut){
          if(current?.identifierId)await tx.query(`UPDATE public.vitalia_person_identifiers
            SET normalized_value=$2,verification_status='verified' WHERE id=$1`,
            [current.identifierId,value.rut]);
          else await tx.query(`INSERT INTO public.vitalia_person_identifiers
            (id,person_id,country_code,identifier_type,normalized_value,verification_status)
            VALUES($1,$2,'CL','RUT',$3,'verified')`,[randomUUID(),id,value.rut]);
        }
        await tx.query('INSERT INTO public.vitalia_patient_profiles(person_id) VALUES($1) ON CONFLICT DO NOTHING',[id]);
        const reference='FIC-PRESENCIAL-'+randomUUID();
        // 047 conserva la categoría de cotejo/vínculo; operación explícita en details.
        // No se registran valores personales ni números de documentos en auditoría.
        await tx.query(`UPDATE public.vitalia_sil_main_patients
          SET verified_by=$3,identity_evidence_reference=$4,identity_checked_at=CURRENT_TIMESTAMP
          WHERE lab_id=$1 AND patient_id=$2 AND active`,[labId,patientId,operatorId,reference]);
        await audit(tx,labId,operatorId,'patient_identity_linked',null,{
          operation:'profile_identity_reviewed',patientId,reference,reason,changedFields:[
            ...changedFields,...(value.rut&&!current?.rutVerified?['rutVerification']:[]),
          ],
        });
        return {email,profile:publicAdmissionProfile(await admissionProfile(tx,patientId)),
          history:await admissionHistory(tx,labId,patientId)};
      });}catch(error){
        if(['23505','23514','23503'].includes((error as {code?:string})?.code??''))
          throw new SilMainConflict();
        throw error;
      }
    },

    async issuePatientLinkCode(patientId:string){
      return transaction(async tx=>{
        await tx.query('SELECT pg_advisory_xact_lock(hashtext($1))',
          ['sil-patient-link:'+patientId]);
        const recent=await tx.query<{total:number}>(
          `SELECT count(*)::int AS total
           FROM public.vitalia_sil_main_patient_link_codes
           WHERE patient_id=$1 AND created_at>CURRENT_TIMESTAMP-INTERVAL '1 hour'`,
          [patientId]);
        if((recent.rows[0]?.total??0)>=3)throw new SilMainConflict();
        await tx.query(
          `UPDATE public.vitalia_sil_main_patient_link_codes
           SET revoked_at=CURRENT_TIMESTAMP
           WHERE patient_id=$1 AND consumed_at IS NULL AND revoked_at IS NULL
             AND expires_at>CURRENT_TIMESTAMP`,[patientId]);
        const code=randomBytes(32).toString('base64url');
        const result=await tx.query<{expiresAt:Date}>(
          `INSERT INTO public.vitalia_sil_main_patient_link_codes
           (id,patient_id,token_hash,expires_at)
           VALUES($1,$2,$3,CURRENT_TIMESTAMP+INTERVAL '15 minutes')
           RETURNING expires_at AS "expiresAt"`,
          [randomUUID(),patientId,createHash('sha256').update(code).digest('hex')]);
        return {code,expiresAt:result.rows[0].expiresAt};
      });
    },

    async redeemPatientLinkCode(labId:string,operatorId:string,code:string,
      evidenceReference:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        const result=await tx.query<{id:string;patientId:string}>(
          `SELECT c.id,c.patient_id AS "patientId"
           FROM public.vitalia_sil_main_patient_link_codes c
           JOIN public.vitalia_account_roles r
             ON r.account_id=c.patient_id AND r.role_code='paciente' AND r.active
           WHERE c.token_hash=$1 AND c.consumed_at IS NULL AND c.revoked_at IS NULL
             AND c.expires_at>CURRENT_TIMESTAMP
           FOR UPDATE OF c FOR SHARE OF r`,
          [createHash('sha256').update(code).digest('hex')]);
        const claim=result.rows[0];
        if(!claim)throw new SilMainNotFound();
        const linked=await tx.query(
          `INSERT INTO public.vitalia_sil_main_patients
           (lab_id,patient_id,verified_by,identity_evidence_reference)
           VALUES($1,$2,$3,$4)
           ON CONFLICT(lab_id,patient_id) DO NOTHING RETURNING patient_id`,
          [labId,claim.patientId,operatorId,evidenceReference]);
        if(!linked.rows.length)throw new SilMainConflict();
        await tx.query(
          `UPDATE public.vitalia_sil_main_patient_link_codes
           SET consumed_at=CURRENT_TIMESTAMP,lab_id=$2 WHERE id=$1`,
          [claim.id,labId]);
        await audit(tx,labId,operatorId,'patient_identity_linked',null,{linkCodeId:claim.id});
        return {linked:true};
      });
    },

    async createOrder(labId:string,patientId:string,examCodes:string[],operatorId:string,siteId?:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        return insertOrder(tx,labId,patientId,examCodes,operatorId,siteId);
      });
    },

    async listPatients(labId:string,operatorId:string,
      {limit,offset,search}:{limit:number;offset:number;search:string}){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        const result=await tx.query(
          `SELECT a.id,a.email,concat_ws(' ',p.first_name,p.additional_names) AS "givenNames",
             concat_ws(' ',p.first_surname,p.second_surname) AS "familyNames",
             CASE WHEN ri.id IS NOT NULL THEN 'verified'
               WHEN p.id IS NOT NULL THEN 'declared' ELSE 'missing' END AS "identityStatus"
           FROM public.vitalia_sil_main_patients lp
           JOIN public.vitalia_accounts a ON a.id=lp.patient_id
           JOIN public.vitalia_account_roles r
             ON r.account_id=a.id AND r.role_code='paciente' AND r.active
           LEFT JOIN public.vitalia_people p ON p.account_id=a.id
           LEFT JOIN public.vitalia_person_identifiers ri ON ri.person_id=p.id
             AND ri.country_code='CL' AND ri.identifier_type='RUT' AND ri.verification_status='verified'
           WHERE lp.lab_id=$1 AND lp.active
             AND (strpos(lower(concat_ws(' ',a.email,p.first_name,p.additional_names,
                  p.first_surname,p.second_surname)),lower($2))>0
               OR ri.normalized_value=$5)
           ORDER BY a.email,a.id LIMIT $3 OFFSET $4`,
          [labId,search,limit+1,offset,normalizeRut(search)]);
        if(allowPreadmission)await preadmissionReady(tx);
        return {patients:result.rows.slice(0,limit),hasMore:result.rows.length>limit,
          ...(allowPreadmission?{preadmissionEnabled:true}:{})};
      });
    },

    // Agregados del laboratorio, no el subconjunto de últimas 50 órdenes.
    // El permiso se comprueba antes de leer los conteos y la consulta no
    // devuelve identidades, documentos ni resultados clínicos.
    async operatorSummary(labId:string,operatorId:string){
      await operator(labId,operatorId);
      const result=await db.query<{
        ordersTotal:string; registered:string; inReview:string;
        published:string; pendingRequests:string
      }>(
        `SELECT
          (SELECT count(*) FROM public.vitalia_sil_main_orders o
             WHERE o.lab_id=l.id AND (st.site_access_mode='all' OR EXISTS(
               SELECT 1 FROM public.vitalia_sil_main_staff_sites ss
               WHERE ss.lab_id=l.id AND ss.account_id=$2 AND ss.site_id=o.site_id))) AS "ordersTotal",
          (SELECT count(*) FROM public.vitalia_sil_main_orders o
             WHERE o.lab_id=l.id AND (st.site_access_mode='all' OR EXISTS(
               SELECT 1 FROM public.vitalia_sil_main_staff_sites ss
               WHERE ss.lab_id=l.id AND ss.account_id=$2 AND ss.site_id=o.site_id)) AND o.status='registered') AS registered,
          (SELECT count(*) FROM public.vitalia_sil_main_orders o
             WHERE o.lab_id=l.id AND (st.site_access_mode='all' OR EXISTS(
               SELECT 1 FROM public.vitalia_sil_main_staff_sites ss
               WHERE ss.lab_id=l.id AND ss.account_id=$2 AND ss.site_id=o.site_id)) AND o.status='report_attached') AS "inReview",
          (SELECT count(*) FROM public.vitalia_sil_main_orders o
             WHERE o.lab_id=l.id AND (st.site_access_mode='all' OR EXISTS(
               SELECT 1 FROM public.vitalia_sil_main_staff_sites ss
               WHERE ss.lab_id=l.id AND ss.account_id=$2 AND ss.site_id=o.site_id)) AND o.status='report_published') AS published,
          (SELECT count(*) FROM public.vitalia_sil_main_pending_requests p
             WHERE p.lab_id=l.id AND (st.site_access_mode='all' OR EXISTS(
               SELECT 1 FROM public.vitalia_sil_main_staff_sites ss
               WHERE ss.lab_id=l.id AND ss.account_id=$2 AND ss.site_id=p.site_id)) AND p.status='pending') AS "pendingRequests"
        FROM public.vitalia_sil_main_laboratories l
        JOIN public.vitalia_sil_main_staff st ON st.lab_id=l.id
          AND st.account_id=$2 AND st.kind='operator' AND st.active
        WHERE l.id=$1 AND l.active`,
        [labId,operatorId]);
      if(!result.rows.length)throw new SilMainNotFound();
      const counts=result.rows[0];
      // PostgreSQL devuelve count() como bigint de texto.
      const toCount=(value:string)=>{
        // count() de PostgreSQL llega como entero decimal, nunca como null.
        // Evitar presentar 0 si una respuesta malformada trae null o vacío.
        if(typeof value!=='string'||!/^(0|[1-9][0-9]*)$/.test(value)){
          throw new SilMainConflict();
        }
        const number=Number(value);
        if(!Number.isSafeInteger(number))throw new SilMainConflict();
        return number;
      };
      return {summary:{
        ordersTotal:toCount(counts.ordersTotal),
        registered:toCount(counts.registered),
        inReview:toCount(counts.inReview),
        published:toCount(counts.published),
        pendingRequests:toCount(counts.pendingRequests),
      }};
    },

    async listOrders(labId:string,accountId:string,role:string,
      limit:number,offset:number,filters:{search?:string;status?:string;patientId?:string;siteId?:string}={}){
      const search=filters.search??null;
      const folio=search?.match(/^(?:VH-)?0*(\d+)$/i)?.[1]??null;
      if(role!=='administrador')await operator(labId,accountId);
      const results=await db.query(
        `SELECT o.id,o.order_number AS "orderNumber",o.status,
           o.patient_id AS "patientId",o.created_at AS "createdAt",
           CASE WHEN NOT $8 THEN NULLIF(concat_ws(' ',p.first_name,p.first_surname),'') END AS "patientName",
           o.site_id AS "siteId",s.name AS "siteName",
           ARRAY(SELECT e.exam_code FROM public.vitalia_sil_main_order_exams e
             WHERE e.order_id=o.id ORDER BY e.exam_code) AS "examCodes"
         FROM public.vitalia_sil_main_orders o
         JOIN public.vitalia_sil_main_laboratories l ON l.id=o.lab_id AND l.active
         LEFT JOIN public.vitalia_sil_main_sites s ON s.lab_id=o.lab_id AND s.id=o.site_id
         JOIN public.vitalia_accounts a ON a.id=o.patient_id
         LEFT JOIN public.vitalia_people p ON p.account_id=o.patient_id
         WHERE o.lab_id=$1
           AND ($4::text IS NULL OR o.order_number::text=$5 OR strpos(lower(a.email),lower($4))>0
             OR (NOT $8 AND strpos(lower(concat_ws(' ',p.first_name,p.first_surname)),lower($4))>0))
           AND ($6::text IS NULL OR o.status=$6)
           AND ($7::uuid IS NULL OR o.patient_id=$7)
           AND ($10::uuid IS NULL OR o.site_id=$10)
           AND ($8::boolean OR EXISTS (
             SELECT 1 FROM public.vitalia_sil_main_staff st
             WHERE st.lab_id=o.lab_id AND st.account_id=$9 AND st.active AND st.kind='operator'
               AND (st.site_access_mode='all' OR EXISTS(
                 SELECT 1 FROM public.vitalia_sil_main_staff_sites ss
                 WHERE ss.lab_id=o.lab_id AND ss.account_id=$9 AND ss.site_id=o.site_id))))
         ORDER BY o.created_at DESC,o.id LIMIT $2 OFFSET $3`,
        [labId,limit+1,offset,search,folio,filters.status??null,filters.patientId??null,
          role==='administrador',accountId,filters.siteId??null]);
      return {orders:results.rows.slice(0,limit),hasMore:results.rows.length>limit};
    },

    async clinicalDetails(labId:string,orderId:string,operatorId:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await requireOrderSite(tx,labId,orderId,operatorId);
        const status=await clinicalOrder(tx,labId,orderId);
        const containers=await containersFor(tx,orderId);
        const analytes=await analytesFor(tx,orderId);
        const result=await tx.query(
          'SELECT status,values_json AS values FROM public.vitalia_sil_main_result_sets WHERE order_id=$1',
          [orderId]);
        const request=await tx.query<{present:boolean}>(
          `SELECT EXISTS(SELECT 1 FROM public.vitalia_sil_main_medical_requests
             WHERE lab_id=$1 AND order_id=$2) AS present`,[labId,orderId]);
        const notice=allowPublicationOutbox&&status==='report_published'
          ? (await tx.query(`SELECT n.status,n.attempts,n.updated_at AS "updatedAt",
              n.next_attempt_at AS "nextAttemptAt" FROM public.vitalia_sil_main_publication_notices n
              JOIN public.vitalia_sil_main_reports r ON r.id=n.report_id
              WHERE r.lab_id=$1 AND r.order_id=$2`,[labId,orderId])).rows[0]??null : null;
        const issuer=status==='registered'&&result.rows[0]?.status==='approved'
          ? await reportIssuer(tx,operatorId):null;
        const patient=issuer?reportPatient(await admissionProfile(tx,
          (await tx.query<{id:string}>('SELECT patient_id AS id FROM public.vitalia_sil_main_orders WHERE id=$1 AND lab_id=$2',
            [orderId,labId])).rows[0].id)):null;
        const values=result.rows[0]?.values;
        const recorded=issuer&&Array.isArray(values)&&values.length
          ? (await tx.query<{evidence:unknown}>(`SELECT details->'authorizationEvidence' AS evidence
             FROM public.vitalia_sil_main_audit
             WHERE lab_id=$1 AND order_id=$2 AND action='results_recorded'
             ORDER BY created_at DESC,id DESC LIMIT 1`,[labId,orderId])).rows[0]?.evidence:null;
        const reportAuthorization=recorded&&Array.isArray(values)
          ? matchingAuthorizationEvidence(recorded,values):null;
        return {status,containers,analytes,results:result.rows[0]??null,
          ...(reportAuthorization?{reportAuthorization}:{}),
          ...(issuer?{reportIssuer:issuer,reportPatient:{name:patient?.name??null,complete:patient?.complete??false}}:{}),
          hasMedicalRequest:request.rows[0].present,
          ...(allowPublicationOutbox?{publicationNotice:notice}:{})};
      });
    },

    async recentOrderActivity(labId:string,orderId:string,operatorId:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await requireOrderSite(tx,labId,orderId,operatorId);
        const order=await tx.query(
          'SELECT 1 FROM public.vitalia_sil_main_orders WHERE id=$1 AND lab_id=$2',
          [orderId,labId]);
        if(!order.rows.length)throw new SilMainNotFound();
        const limit=30;
        const events=await tx.query<{action:string;createdAt:Date;staffEmail:string|null}>(
          `SELECT a.action,a.created_at AS "createdAt",
             CASE WHEN a.action<>'report_downloaded' THEN actor.email END AS "staffEmail"
           FROM public.vitalia_sil_main_audit a
           JOIN public.vitalia_accounts actor ON actor.id=a.actor_id
           WHERE a.lab_id=$1 AND a.order_id=$2
           ORDER BY a.created_at DESC,a.id LIMIT $3`,[labId,orderId,limit+1]);
        return {events:events.rows.slice(0,limit),hasOlder:events.rows.length>limit};
      });
    },

    async receiveSample(labId:string,orderId:string,operatorId:string,code:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await requireOrderSite(tx,labId,orderId,operatorId);
        if(await clinicalOrder(tx,labId,orderId)!=='registered')throw new SilMainConflict();
        const container=(await containersFor(tx,orderId)).find(item=>item.code===code);
        if(!container||container.barcode)throw new SilMainConflict();
        const barcode='LAB-'+randomUUID().toUpperCase();
        await tx.query(
          `INSERT INTO public.vitalia_sil_main_samples
           (order_id,lab_id,container_code,barcode,received_by) VALUES($1,$2,$3,$4,$5)`,
          [orderId,labId,code,barcode,operatorId]);
        await audit(tx,labId,operatorId,'sample_received',orderId,{containerCode:code});
        return {barcode};
      });
    },

    async previewAnalytes(labId:string,orderId:string,operatorId:string,bytes:Buffer){
      const {status,containers,analytes,results}=await this.clinicalDetails(labId,orderId,operatorId);
      const barcodes=containers.flatMap(row=>row.barcode?[row.barcode]:[]);
      if(status!=='registered'||!analytes.length||!barcodes.length||barcodes.length!==containers.length||
        (results&&results.status!=='returned'))throw new SilMainConflict();
      if(bytes.length<8||bytes.length>2*1024*1024)throw new SilMainConflict();
      identifyDocument(bytes,'application/pdf','resultados.pdf');
      if(readingPdf)throw new SilMainConflict();
      readingPdf=true;
      const scope={labId,orderId,operatorId};
      authorizationEvidence.discard(scope);
      try {
        const reading=await readPdfText(bytes);
        if(reading.status==='text_ready'&&reading.text){
          const preview=suggestMainResults(reading.text,barcodes,analytes);
          let evidenceToken:string|null=null;
          let issues:ReturnType<typeof documentIdentityIssues>=[];
          const identity=readReferral(reading.text,[]);
          const patient=identity.suggestedPatient;
          const completeMetadata=!!(preview.metadata?.authorizedBy&&preview.metadata.authorizationReference&&
            preview.metadata.authorizationDate&&preview.items.every(item=>item.suggestedValue!==null));
          if(preview.state==='text_ready'&&(completeMetadata||patient.identifier||patient.fullName||
            patient.birthDate||identity.identityNeedsReview)){
            const profile=await transaction(async tx=>{
              await operator(labId,operatorId,tx);
              await requireOrderSite(tx,labId,orderId,operatorId);
              const order=(await tx.query<{patientId:string}>(
                'SELECT patient_id AS "patientId" FROM public.vitalia_sil_main_orders WHERE id=$1 AND lab_id=$2',
                [orderId,labId])).rows[0];
              if(!order)throw new SilMainNotFound();
              return reportPatient(await admissionProfile(tx,order.patientId));
            });
            issues=documentIdentityIssues(reading.text,profile,'pdf');
            if(profile?.complete&&!issues.length&&completeMetadata)evidenceToken=authorizationEvidence.issue(scope,preview,bytes);
          }
          if(issues.some(issue=>issue.severity==='blocking'))
            return {state:'identity_mismatch',items:[],method:'pdf',requiresReview:true,issues};
          return {...preview,method:'pdf',requiresReview:true,...(issues.length?{issues}:{}),...(evidenceToken?{evidenceToken}:{})};
        }
        if(reading.status!=='needs_ocr'||!allowRequestOcr){
          return {state:reading.status==='needs_ocr'?'needs_ocr':'unreadable',items:[],requiresReview:true};
        }
        // Un escaneo no acredita identidad ni exactitud numérica. Los códigos
        // de muestra y unidades deben coincidir exactamente, sin correcciones OCR.
        const scanned=await readOcr(bytes,'pdf',20000);
        if(scanned.status!=='requires_review'||!scanned.text?.trim()){
          return {state:'needs_ocr',items:[],method:'ocr',requiresReview:true};
        }
        if(!scanned.pages.length||scanned.incidents.length||
           scanned.pages.some(page=>!Number.isFinite(page.confidence)||page.confidence<70)){
          return {state:'ocr_low_confidence',items:[],method:'ocr',requiresReview:true};
        }
        return {...suggestMainResults(scanned.text,barcodes,analytes,true),method:'ocr',requiresReview:true};
      } finally {
        readingPdf=false;
      }
    },

    async recordAnalytes(labId:string,orderId:string,operatorId:string,
      values:{examCode:string;analyte:string;numericValue:number}[],evidenceToken?:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await requireOrderSite(tx,labId,orderId,operatorId);
        if(await clinicalOrder(tx,labId,orderId)!=='registered')throw new SilMainConflict();
        const containers=await containersFor(tx,orderId);
        if(!containers.length||containers.some(item=>!item.barcode))throw new SilMainConflict();
        const expected=await analytesFor(tx,orderId);
        const provided=new Map(values.map(row=>[row.examCode+'|'+row.analyte,row.numericValue]));
        if(!expected.length||provided.size!==values.length||expected.length!==values.length||
          expected.some(row=>!provided.has(row.examCode+'|'+row.analyte)))throw new SilMainConflict();
        const previous=await tx.query<{status:string;values:unknown}>(
          'SELECT status,values_json AS values FROM public.vitalia_sil_main_result_sets WHERE order_id=$1',[orderId]);
        if(previous.rows.length&&previous.rows[0].status!=='returned')throw new SilMainConflict();
        const payload=expected.map(row=>({...row,numericValue:provided.get(row.examCode+'|'+row.analyte)!}));
        const evidence=authorizationEvidence.consume({labId,orderId,operatorId},evidenceToken,payload);
        await tx.query(
          `INSERT INTO public.vitalia_sil_main_result_sets(order_id,lab_id,status,values_json)
           VALUES($1,$2,'pending',$3::jsonb) ON CONFLICT(order_id) DO UPDATE
           SET status='pending',values_json=EXCLUDED.values_json`,[orderId,labId,JSON.stringify(payload)]);
        await audit(tx,labId,operatorId,'results_recorded',orderId,{
          count:payload.length,...(previous.rows.length?{previous:previous.rows[0].values}:{}),
          ...(evidence?{authorizationEvidence:evidence}:{}),
        });
        return {status:'pending',...(evidenceToken?{authorizationEvidenceStored:!!evidence}:{})};
      });
    },

    async reviewAnalytes(labId:string,orderId:string,operatorId:string,
      decision:'approved'|'returned',reason?:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx,true);
        await requireOrderSite(tx,labId,orderId,operatorId);
        if(await clinicalOrder(tx,labId,orderId)!=='registered')throw new SilMainConflict();
        const result=await tx.query(
          `UPDATE public.vitalia_sil_main_result_sets SET status=$2
           WHERE order_id=$1 AND status='pending' RETURNING order_id`,[orderId,decision]);
        if(!result.rows.length)throw new SilMainConflict();
        await audit(tx,labId,operatorId,decision==='approved'?'results_approved':'results_returned',
          orderId,reason?{reason}:{});
        return {status:decision};
      });
    },

    async patientInvitationStatus(labId:string,operatorId:string,email:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        const linked=await tx.query(
          `SELECT 1 FROM public.vitalia_sil_main_patients p
           JOIN public.vitalia_accounts a ON a.id=p.patient_id
           JOIN public.vitalia_account_roles r ON r.account_id=a.id AND r.role_code='paciente' AND r.active
           WHERE p.lab_id=$1 AND p.active AND a.email=$2`,[labId,email]);
        if(linked.rows.length)return {status:'active'};
        const recent=await tx.query<{status:string;expiresAt:Date}>(
          `SELECT CASE WHEN used_at IS NOT NULL THEN 'used'
             WHEN expires_at>CURRENT_TIMESTAMP THEN 'pending' ELSE 'expired' END AS status,
             expires_at AS "expiresAt"
           FROM public.vitalia_sil_main_patient_invites WHERE lab_id=$1 AND email=$2
           ORDER BY expires_at DESC,id DESC LIMIT 1`,[labId,email]);
        const item=recent.rows[0];
        return item?{status:item.status,expiresAt:item.expiresAt}:{status:'not_found'};
      });
    },

    async listPreadmissions(labId:string,operatorId:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await preadmissionReady(tx);
        await tx.query('SELECT pg_advisory_xact_lock(hashtext($1))',['sil-preadmissions:'+labId]);
        const result=await tx.query(`SELECT p.id,i.email,concat_ws(' ',p.first_name,p.additional_names,p.first_surname,p.second_surname) AS name,
          p.expires_at AS "expiresAt",p.revision::text AS revision
          FROM public.vitalia_sil_main_pending_admissions p
          JOIN public.vitalia_sil_main_patient_invites i ON i.id=p.invitation_id AND i.lab_id=p.lab_id
          WHERE p.lab_id=$1 AND p.state='pending' AND p.expires_at>CURRENT_TIMESTAMP
          ORDER BY p.created_at DESC,p.id LIMIT 100`,[labId]);
        return {admissions:result.rows};
      });
    },
    async createPreadmission(labId:string,operatorId:string,email:string,input:Preadmission){
      const parsed=preadmissionInput.safeParse(input);
      if(!parsed.success||!parsed.data.birthDate)throw new SilMainConflict();
      const value=parsed.data;
      try{return await transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await preadmissionReady(tx);
        await tx.query('SELECT pg_advisory_xact_lock(hashtext($1))',['sil-preadmissions:'+labId]);
        await tx.query('SELECT pg_advisory_xact_lock(hashtext($1))',['sil-patient-invite:'+labId+':'+email]);
        const duplicate=await tx.query(`SELECT 1 FROM public.vitalia_accounts WHERE email=$1
          UNION ALL SELECT 1 FROM public.vitalia_sil_main_pending_admissions p
           JOIN public.vitalia_sil_main_patient_invites i ON i.id=p.invitation_id
           WHERE p.lab_id=$2 AND p.state='pending' AND p.expires_at>CURRENT_TIMESTAMP
             AND (i.email=$1 OR ($3::text IS NOT NULL AND p.rut=$3))
          UNION ALL SELECT 1 FROM public.vitalia_person_identifiers
           WHERE country_code='CL' AND identifier_type='RUT' AND normalized_value=$3`,[email,labId,value.rut]);
        if(duplicate.rows.length)throw new SilMainConflict();
        await tx.query(`UPDATE public.vitalia_sil_main_patient_invites SET expires_at=CURRENT_TIMESTAMP
          WHERE lab_id=$1 AND email=$2 AND used_at IS NULL AND expires_at>CURRENT_TIMESTAMP`,[labId,email]);
        const code=randomBytes(32).toString('base64url'), invitationId=randomUUID(), id=randomUUID();
        const reference='PRE-PRESENCIAL-'+randomUUID();
        const invitation=await tx.query<{expiresAt:Date}>(`INSERT INTO public.vitalia_sil_main_patient_invites
          (id,lab_id,issued_by,email,token_hash,identity_reference,expires_at)
          VALUES($1,$2,$3,$4,$5,$6,CURRENT_TIMESTAMP+INTERVAL '24 hours')
          RETURNING expires_at AS "expiresAt"`,
          [invitationId,labId,operatorId,email,createHash('sha256').update(code).digest('hex'),reference]);
        const expiresAt=invitation.rows[0].expiresAt;
        await tx.query(`INSERT INTO public.vitalia_sil_main_pending_admissions
          (id,lab_id,invitation_id,created_by,identity_checked_by,first_name,additional_names,first_surname,
           second_surname,birth_date,rut,phone,expires_at)
          VALUES($1,$2,$3,$4,$4,$5,$6,$7,$8,$9,$10,$11,$12)`,
          [id,labId,invitationId,operatorId,value.firstName,value.additionalNames,value.firstSurname,
            value.secondSurname,value.birthDate,value.rut,value.phone,expiresAt]);
        await preadmissionAudit(tx,labId,id,operatorId,'created','initial_admission',
          ['firstName','firstSurname','birthDate','identityVerification',
            ...(value.additionalNames?['additionalNames']:[]),...(value.secondSurname?['secondSurname']:[]),
            ...(value.rut?['rut']:[]),...(value.phone?['phone']:[])]);
        await audit(tx,labId,operatorId,'patient_invited',null,{inviteId:invitationId});
        return {id,email,code,expiresAt,reference};
      });}catch(error){
        if(['23505','23503','23514'].includes((error as {code?:string})?.code??''))throw new SilMainConflict();
        throw error;
      }
    },
    async getPreadmission(labId:string,operatorId:string,id:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await preadmissionReady(tx);
        const result=await tx.query(`SELECT p.id,i.email,p.revision::text AS revision,
          p.first_name AS "firstName",p.additional_names AS "additionalNames",
          p.first_surname AS "firstSurname",p.second_surname AS "secondSurname",
          p.birth_date::text AS "birthDate",p.rut,p.phone,p.expires_at AS "expiresAt"
          FROM public.vitalia_sil_main_pending_admissions p
          JOIN public.vitalia_sil_main_patient_invites i ON i.id=p.invitation_id AND i.lab_id=p.lab_id
          WHERE p.id=$1 AND p.lab_id=$2 AND p.state='pending' AND p.expires_at>CURRENT_TIMESTAMP
            AND i.used_at IS NULL AND i.expires_at>CURRENT_TIMESTAMP`,[id,labId]);
        if(!result.rows.length)throw new SilMainNotFound();
        return {admission:result.rows[0]};
      });
    },
    async updatePreadmission(labId:string,operatorId:string,id:string,revision:string,input:Preadmission){
      const parsed=preadmissionInput.safeParse(input);
      if(!parsed.success||!parsed.data.birthDate||!/^\d{1,18}$/.test(revision))throw new SilMainConflict();
      const value=parsed.data;
      try{return await transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await preadmissionReady(tx);
        await tx.query('SELECT pg_advisory_xact_lock(hashtext($1))',['sil-preadmissions:'+labId]);
        // El canje y la cancelación bloquean primero la invitación.
        const invitation=await tx.query(`SELECT i.id FROM public.vitalia_sil_main_patient_invites i
          JOIN public.vitalia_sil_main_pending_admissions p ON p.invitation_id=i.id AND p.lab_id=i.lab_id
          WHERE p.id=$1 AND p.lab_id=$2 AND i.used_at IS NULL AND i.expires_at>CURRENT_TIMESTAMP
          FOR UPDATE OF i`,[id,labId]);
        if(!invitation.rows.length)throw new SilMainNotFound();
        const row=(await tx.query<Preadmission&{revision:string}>(`SELECT revision::text AS revision,
          first_name AS "firstName",additional_names AS "additionalNames",first_surname AS "firstSurname",
          second_surname AS "secondSurname",birth_date::text AS "birthDate",rut,phone
          FROM public.vitalia_sil_main_pending_admissions
          WHERE id=$1 AND lab_id=$2 AND state='pending' AND expires_at>CURRENT_TIMESTAMP FOR UPDATE`,[id,labId])).rows[0];
        if(!row||row.revision!==revision)throw new SilMainConflict();
        if(value.rut){
          const duplicate=await tx.query(`SELECT 1 FROM public.vitalia_person_identifiers
            WHERE country_code='CL' AND identifier_type='RUT' AND normalized_value=$1
            UNION ALL SELECT 1 FROM public.vitalia_sil_main_pending_admissions
            WHERE lab_id=$2 AND id<>$3 AND state='pending' AND expires_at>CURRENT_TIMESTAMP AND rut=$1`,
            [value.rut,labId,id]);
          if(duplicate.rows.length)throw new SilMainConflict();
        }
        const keys=['firstName','additionalNames','firstSurname','secondSurname','birthDate','rut','phone'] as const;
        const changes=keys.filter(key=>row[key]!==value[key]);
        await tx.query(`UPDATE public.vitalia_sil_main_pending_admissions
          SET first_name=$3,additional_names=$4,first_surname=$5,second_surname=$6,
          birth_date=$7,rut=$8,phone=$9,identity_checked_by=$10,
          identity_checked_at=clock_timestamp(),revision=revision+1
          WHERE id=$1 AND lab_id=$2`,[id,labId,value.firstName,value.additionalNames,value.firstSurname,
          value.secondSurname,value.birthDate,value.rut,value.phone,operatorId]);
        await preadmissionAudit(tx,labId,id,operatorId,'rectified','identity_rectification',
          [...changes,'identityVerification']);
        return {updated:true};
      });}catch(error){
        if(['23505','23503','23514'].includes((error as {code?:string})?.code??''))throw new SilMainConflict();
        throw error;
      }
    },
    async sweepExpiredPreadmissions(){
      return transaction(async tx=>{
        await preadmissionReady(tx);
        // No se requiere una sesión humana. Se atribuye el vencimiento al
        // proceso del sistema, sin inventar un actor. No se leen datos personales.
        const rows=await tx.query<{id:string;labId:string}>(`SELECT p.id,p.lab_id AS "labId"
          FROM public.vitalia_sil_main_pending_admissions p
          JOIN public.vitalia_sil_main_patient_invites i ON i.id=p.invitation_id AND i.lab_id=p.lab_id
          WHERE p.state='pending' AND p.expires_at<=CURRENT_TIMESTAMP AND i.used_at IS NULL
          ORDER BY p.expires_at,p.id LIMIT 50 FOR UPDATE OF i SKIP LOCKED`);
        for(const row of rows.rows)await closePreadmission(tx,row.labId,row.id,null,'expired');
        return rows.rows.length;
      });
    },
    async cancelPreadmission(labId:string,operatorId:string,id:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await preadmissionReady(tx);
        await tx.query('SELECT pg_advisory_xact_lock(hashtext($1))',['sil-preadmissions:'+labId]);
        await closePreadmission(tx,labId,id,operatorId,'cancelled');
        return {cancelled:true};
      });
    },
    async invitePatient(labId:string,operatorId:string,email:string,identityReference:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await tx.query('SELECT pg_advisory_xact_lock(hashtext($1))',
          ['sil-patient-invite:'+labId+':'+email]);
        const account=await tx.query('SELECT 1 FROM public.vitalia_accounts WHERE email=$1',[email]);
        if(account.rows.length)throw new SilMainConflict();
        // No invalidar ni reemplazar mediante invitación tradicional una ficha pendiente.
        // La marca se conserva incluso si se deshabilita la extensión.
        const preadmission=await tx.query(`SELECT 1 FROM public.vitalia_sil_main_patient_invites
          WHERE lab_id=$1 AND email=$2 AND used_at IS NULL AND expires_at>CURRENT_TIMESTAMP
            AND identity_reference LIKE 'PRE-PRESENCIAL-%'`,[labId,email]);
        if(preadmission.rows.length)throw new SilMainConflict();
        await tx.query(
          `UPDATE public.vitalia_sil_main_patient_invites SET expires_at=CURRENT_TIMESTAMP
           WHERE lab_id=$1 AND email=$2 AND used_at IS NULL AND expires_at>CURRENT_TIMESTAMP`,
          [labId,email]);
        const code=randomBytes(32).toString('base64url');
        const id=randomUUID();
        const invite=await tx.query<{expiresAt:Date}>(
          `INSERT INTO public.vitalia_sil_main_patient_invites
           (id,lab_id,issued_by,email,token_hash,identity_reference,expires_at)
           VALUES($1,$2,$3,$4,$5,$6,CURRENT_TIMESTAMP+INTERVAL '24 hours')
           RETURNING expires_at AS "expiresAt"`,
          [id,labId,operatorId,email,createHash('sha256').update(code).digest('hex'),identityReference]);
        await audit(tx,labId,operatorId,'patient_invited',null,{inviteId:id});
        return {email,code,expiresAt:invite.rows[0].expiresAt};
      });
    },

    async activatePatient(email:string,code:string,password:string){
      return transaction(async tx=>{
        const data=await tx.query<{id:string;labId:string;issuedBy:string;reference:string}>(
          `SELECT id,lab_id AS "labId",issued_by AS "issuedBy",identity_reference AS reference
           FROM public.vitalia_sil_main_patient_invites
           WHERE email=$1 AND token_hash=$2 AND used_at IS NULL
           AND expires_at>CURRENT_TIMESTAMP FOR UPDATE`,
          [email,createHash('sha256').update(code).digest('hex')]);
        const invite=data.rows[0];
        if(!invite)throw new SilMainAccessDenied();
        await operator(invite.labId,invite.issuedBy,tx);
        const pre=invite.reference.startsWith('PRE-PRESENCIAL-');
        let pending:{id:string;first_name:string;additional_names:string|null;first_surname:string;second_surname:string|null;
          birth_date:string;rut:string|null;phone:string|null;identity_checked_by:string}|undefined;
        if(pre){
          await preadmissionReady(tx);
          pending=(await tx.query<{id:string;first_name:string;additional_names:string|null;first_surname:string;second_surname:string|null;
              birth_date:string;rut:string|null;phone:string|null;identity_checked_by:string}>(
            `SELECT id,first_name,additional_names,first_surname,second_surname,birth_date::text,rut,phone,identity_checked_by
             FROM public.vitalia_sil_main_pending_admissions
             WHERE invitation_id=$1 AND lab_id=$2 AND state='pending' AND expires_at>CURRENT_TIMESTAMP FOR UPDATE`,
             [invite.id,invite.labId])).rows[0];
          if(!pending)throw new SilMainAccessDenied();
          await operator(invite.labId,pending.identity_checked_by,tx);
        }
        const id=randomUUID();
        const created=await tx.query(
          `INSERT INTO public.vitalia_accounts(id,email,role_code,password_hash)
           VALUES($1,$2,'paciente',$3) ON CONFLICT(email) DO NOTHING RETURNING id`,
          [id,email,await hashPassword(password)]);
        if(!created.rows.length)throw new SilMainAccessDenied();
        await tx.query(
          `INSERT INTO public.vitalia_sil_main_patients
           (lab_id,patient_id,verified_by,identity_evidence_reference) VALUES($1,$2,$3,$4)`,
          [invite.labId,id,invite.issuedBy,invite.reference]);
        if(pending){
          const personId=randomUUID();
          try{
            await tx.query(`INSERT INTO public.vitalia_people
              (id,account_id,first_name,additional_names,first_surname,second_surname,birth_date,phone)
              VALUES($1,$2,$3,$4,$5,$6,$7,$8)`,
              [personId,id,pending.first_name,pending.additional_names,pending.first_surname,
                pending.second_surname,pending.birth_date,pending.phone]);
            if(pending.rut)await tx.query(`INSERT INTO public.vitalia_person_identifiers
              (id,person_id,country_code,identifier_type,normalized_value,verification_status)
              VALUES($1,$2,'CL','RUT',$3,'verified')`,[randomUUID(),personId,pending.rut]);
            await tx.query('INSERT INTO public.vitalia_patient_profiles(person_id) VALUES($1)',[personId]);
          }catch(error){
            if(['23505','23503','23514'].includes((error as {code?:string})?.code??''))throw new SilMainConflict();
            throw error;
          }
          // El código de preadmisión se entrega exclusivamente al buzón, no al operador.
          await tx.query(`INSERT INTO public.vitalia_sil_main_email_evidence(account_id,email,method)
            VALUES($1,$2,'invitation_otp')`,[id,email]);
          await tx.query(`UPDATE public.vitalia_sil_main_pending_admissions SET state='consumed',
            consumed_account_id=$2,first_name=NULL,additional_names=NULL,first_surname=NULL,second_surname=NULL,
            birth_date=NULL,rut=NULL,phone=NULL,revision=revision+1 WHERE id=$1 AND state='pending'`,[pending.id,id]);
          await preadmissionAudit(tx,invite.labId,pending.id,id,'consumed','activation');
        }
        await tx.query('UPDATE public.vitalia_sil_main_patient_invites SET used_at=CURRENT_TIMESTAMP WHERE id=$1',[invite.id]);
        await audit(tx,invite.labId,id,'patient_activated',null,{inviteId:invite.id});
        return {activated:true};
      });
    },

    async previewMedicalRequest(labId:string,operatorId:string,fileName:string,bytes:Buffer){
      await operator(labId,operatorId);
      identifyDocument(bytes,'application/pdf',fileName);
      if(bytes.length<8||bytes.length>2*1024*1024)throw new SilMainConflict();
      const preview=await readRequest(labId,bytes);
      return {...preview,patientMatch:await referralMatch(labId,preview)};
    },

    // La derivación se conserva antes de que el paciente active la cuenta.
    // Los datos del PDF son sugerencias, nunca validación de identidad.
    async savePendingMedicalRequest(labId:string,operatorId:string,
      fileName:string,bytes:Buffer,patientEmail:string|null,siteId?:string){
      await operator(labId,operatorId);
      identifyDocument(bytes,'application/pdf',fileName);
      if(bytes.length<8||bytes.length>2*1024*1024)throw new SilMainConflict();
      const {state:extractionStatus,...suggestions}=await readRequest(labId,bytes);
      const email=patientEmail;
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        const site=await chooseSite(tx,labId,operatorId,siteId);
        const id=randomUUID();
        const saved=await tx.query<{createdAt:Date}>(
          `INSERT INTO public.vitalia_sil_main_pending_requests
           (id,lab_id,uploaded_by,patient_email,file_name,pdf_data,
            pdf_sha256,extraction_status,suggestions_json,site_id)
           VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9::jsonb,$10)
           ON CONFLICT(lab_id,pdf_sha256) DO NOTHING
           RETURNING created_at AS "createdAt"`,
          [id,labId,operatorId,email,fileName,bytes,
           createHash('sha256').update(bytes).digest('hex'),
           extractionStatus,JSON.stringify(suggestions),site]);
        if(!saved.rows.length)throw new SilMainConflict();
        await audit(tx,labId,operatorId,'pending_request_saved',null,{pendingId:id});
        return {pending:{
          id,fileName,patientEmail:email,extractionStatus,siteId:site,status:'pending',
          suggestions,createdAt:saved.rows[0].createdAt,
        }};
      });
    },

    async listPendingMedicalRequests(labId:string,operatorId:string,
      limit:number,offset:number){
      await operator(labId,operatorId);
      const found=await db.query(
        `SELECT id,file_name AS "fileName",
                patient_email AS "patientEmail",
                extraction_status AS "extractionStatus",
                suggestions_json AS suggestions,
                created_at AS "createdAt",status,site_id AS "siteId"
         FROM public.vitalia_sil_main_pending_requests p
         WHERE p.lab_id=$1 AND p.status='pending'
           AND EXISTS(SELECT 1 FROM public.vitalia_sil_main_staff st
             WHERE st.lab_id=$1 AND st.account_id=$4 AND st.kind='operator' AND st.active
               AND (st.site_access_mode='all' OR EXISTS (
                 SELECT 1 FROM public.vitalia_sil_main_staff_sites ss
                 WHERE ss.lab_id=$1 AND ss.account_id=$4 AND ss.site_id=p.site_id)))
         ORDER BY created_at DESC,id DESC LIMIT $2 OFFSET $3`,
        [labId,limit,offset,operatorId]);
      return {pending:found.rows};
    },

    async downloadPendingMedicalRequest(labId:string,pendingId:string,operatorId:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await requirePendingSite(tx,labId,pendingId,operatorId);
        const response=await tx.query<{fileName:string;bytes:Buffer;sha256:string}>(
          `SELECT file_name AS "fileName",pdf_data AS bytes,pdf_sha256 AS sha256
           FROM public.vitalia_sil_main_pending_requests
           WHERE id=$1 AND lab_id=$2 AND status='pending'`,[pendingId,labId]);
        const file=response.rows[0];
        if(!file)throw new SilMainNotFound();
        if(file.bytes.length>2*1024*1024||
          createHash('sha256').update(file.bytes).digest('hex')!==file.sha256)
          throw new SilMainConflict();
        await audit(tx,labId,operatorId,'pending_request_downloaded',null,{pendingId});
        return {fileName:file.fileName,bytes:file.bytes};
      });
    },

    // El paciente activado debe estar vinculado a ESTE laboratorio.
    // Orden, PDF y cierre del pendiente se confirman en una sola transacción.
    async completePendingMedicalRequest(labId:string,pendingId:string,
      operatorId:string,patientId:string,patientEmail:string,
      examCodes:string[],input:Omit<MedicalRequestInput,'fileName'>,siteId?:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await requirePendingSite(tx,labId,pendingId,operatorId);
        const response=await tx.query<{fileName:string;bytes:Buffer;sha256:string;patientEmail:string|null;siteId:string|null}>(
          `SELECT file_name AS "fileName",pdf_data AS bytes,pdf_sha256 AS sha256,
                  patient_email AS "patientEmail",site_id AS "siteId"
           FROM public.vitalia_sil_main_pending_requests
           WHERE id=$1 AND lab_id=$2 AND status='pending'
           FOR UPDATE`,[pendingId,labId]);
        const pending=response.rows[0];
        if(!pending)throw new SilMainNotFound();
        // Una derivación recibida para un correo no debe cerrarse
        // vinculándola a otro paciente del mismo laboratorio.
        if(pending.patientEmail!==null && pending.patientEmail!==patientEmail)
          throw new SilMainConflict();
        if(createHash('sha256').update(pending.bytes).digest('hex')!==pending.sha256)
          throw new SilMainConflict();
        checkMedicalRequest({...input,fileName:pending.fileName},pending.bytes);
        const verified=await tx.query(
          `SELECT 1 FROM public.vitalia_accounts a
           JOIN public.vitalia_account_roles ar
             ON ar.account_id=a.id AND ar.role_code='paciente' AND ar.active
           JOIN public.vitalia_sil_main_patients p
             ON p.patient_id=a.id AND p.active
           WHERE a.id=$1 AND p.lab_id=$2 AND a.email=$3
           FOR SHARE OF a,ar,p`,[patientId,labId,patientEmail]);
        if(!verified.rows.length)throw new SilMainNotFound();
        const {order}=await insertOrder(tx,labId,patientId,examCodes,operatorId,siteId??pending.siteId??undefined);
        const {request}=await insertMedicalRequest(
          tx,labId,order.id,patientId,operatorId,
          {...input,fileName:pending.fileName},pending.bytes);
        await tx.query(
          `UPDATE public.vitalia_sil_main_pending_requests
           SET status='completed',order_id=$1,completed_by=$2,
               completed_at=CURRENT_TIMESTAMP
           WHERE id=$3 AND lab_id=$4 AND status='pending'`,
          [order.id,operatorId,pendingId,labId]);
        await audit(tx,labId,operatorId,'pending_request_completed',order.id,
          {pendingId,requestId:request.id});
        return {order,request,pending:{id:pendingId,status:'completed'}};
      });
    },

    // Solo un operador activo del laboratorio puede cerrar una derivación
    // pendiente. Se conserva el PDF para auditoría, sin generar una orden.
    // El bloqueo de fila serializa la decisión con cualquier finalización.
    async cancelPendingMedicalRequest(labId:string,pendingId:string,
      operatorId:string,reason:
        'unreadable_document'|'duplicate_request'|'incorrect_information'|
        'patient_mismatch'|'request_withdrawn'|'other'){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await requirePendingSite(tx,labId,pendingId,operatorId);
        const current=await tx.query<{status:string}>(
          `SELECT status FROM public.vitalia_sil_main_pending_requests
           WHERE id=$1 AND lab_id=$2 FOR UPDATE`,[pendingId,labId]);
        if(!current.rows.length)throw new SilMainNotFound();
        if(current.rows[0].status!=='pending')throw new SilMainConflict();
        const closed=await tx.query(
          `UPDATE public.vitalia_sil_main_pending_requests
           SET status='cancelled',closed_by=$3,closed_at=CURRENT_TIMESTAMP,
               closure_reason=$4
           WHERE id=$1 AND lab_id=$2 AND status='pending'
           RETURNING id`,[pendingId,labId,operatorId,reason]);
        if(closed.rowCount!==1)throw new SilMainConflict();
        await audit(tx,labId,operatorId,'pending_request_cancelled',null,
          {pendingId,reason});
        return {pending:{id:pendingId,status:'cancelled',reason}};
      });
    },

    async createOrderFromMedicalRequest(labId:string,patientId:string,examCodes:string[],
      operatorId:string,input:MedicalRequestInput,bytes:Buffer,siteId?:string){
      checkMedicalRequest(input,bytes);
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        const {order}=await insertOrder(tx,labId,patientId,examCodes,operatorId,siteId);
        const {request}=await insertMedicalRequest(tx,labId,order.id,patientId,operatorId,input,bytes);
        return {order,request};
      });
    },

    async attachMedicalRequest(labId:string,orderId:string,operatorId:string,
      input:MedicalRequestInput,bytes:Buffer){
      checkMedicalRequest(input,bytes);
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await requireOrderSite(tx,labId,orderId,operatorId);
        const order=await tx.query<{patientId:string;status:string}>(
          `SELECT patient_id AS "patientId",status
           FROM public.vitalia_sil_main_orders
           WHERE id=$1 AND lab_id=$2 FOR UPDATE`,[orderId,labId]);
        if(!order.rows.length)throw new SilMainNotFound();
        if(order.rows[0].status!=='registered')throw new SilMainConflict();
        return insertMedicalRequest(tx,labId,orderId,order.rows[0].patientId,operatorId,input,bytes);
      });
    },

    async downloadMedicalRequest(labId:string,orderId:string,actorId:string){
      return transaction(async tx=>{
        await operator(labId,actorId,tx);
        await requireOrderSite(tx,labId,orderId,actorId);
        const file=await tx.query<{
          id:string;fileName:string;bytes:Buffer;sha256:string
        }>(
          `SELECT id,file_name AS "fileName",pdf_data AS bytes,pdf_sha256 AS sha256
           FROM public.vitalia_sil_main_medical_requests
           WHERE lab_id=$1 AND order_id=$2`,[labId,orderId]);
        if(!file.rows.length)throw new SilMainNotFound();
        const item=file.rows[0];
        if(item.bytes.length>2*1024*1024 ||
          createHash('sha256').update(item.bytes).digest('hex')!==item.sha256)
          throw new SilMainConflict();
        await audit(tx,labId,actorId,'medical_request_downloaded',orderId,{requestId:item.id});
        return {fileName:item.fileName,bytes:item.bytes};
      });
    },

    async previewExternalReport(labId:string,orderId:string,operatorId:string,bytes:Buffer){
      const patient=await transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await requireOrderSite(tx,labId,orderId,operatorId);
        if(await clinicalOrder(tx,labId,orderId)!=='registered')throw new SilMainConflict('REPORT_EXISTS');
        const {rows:[order]}=await tx.query<{patientId:string}>(
          'SELECT patient_id AS "patientId" FROM public.vitalia_sil_main_orders WHERE id=$1 AND lab_id=$2',[orderId,labId]);
        if(!order)throw new SilMainNotFound();
        return reportPatient(await admissionProfile(tx,order.patientId));
      });
      identifyDocument(bytes,'application/pdf','informe.pdf');
      if(bytes.length<8||bytes.length>2*1024*1024||readingPdf)throw new SilMainConflict();
      readingPdf=true;
      try {
        const direct=await readPdfText(bytes);
        if(direct.status==='text_ready'&&direct.text){
          const metadata=readResultsMetadata(direct.text);
          if(!allowRequestOcr||Object.values(metadata).some(value=>typeof value==='string')||direct.text.length>=90)
            return {state:'text_ready',method:'pdf',metadata,issues:documentIdentityIssues(direct.text,patient,'pdf')};
        }
        if(allowRequestOcr&&direct.status!=='rejected'){
          const scan=await readOcr(bytes,'pdf',20000);
          if(scan.status==='requires_review'&&scan.text?.trim()&&scan.pages.length&&!scan.incidents.length&&
            scan.pages.every(page=>Number.isFinite(page.confidence)&&page.confidence>=70))
            return {state:'text_ready',method:'ocr',metadata:readResultsMetadata(scan.text),
              issues:documentIdentityIssues(scan.text,patient,'ocr')};
        }
        return {state:direct.status==='rejected'?'unreadable':'needs_review'};
      }finally{readingPdf=false;}
    },

    async attachReport(labId:string,orderId:string,operatorId:string,
      input:{fileName:string;authorizedProfessionalName:string;
        authorizationReference:string;externallyAuthorizedAt:string;
        patientMatchConfirmed:true},bytes:Buffer){
      identifyDocument(bytes,'application/pdf',input.fileName);
      if(bytes.length<8 || bytes.length>2*1024*1024 || !input.patientMatchConfirmed)
        throw new SilMainConflict();
      const date=new Date(input.externallyAuthorizedAt);
      if(!Number.isFinite(date.getTime()) || date.getTime()>Date.now())
        throw new SilMainConflict();
      return transaction(async tx=>{
        await operator(labId,operatorId,tx);
        await requireOrderSite(tx,labId,orderId,operatorId);
        const row=await tx.query<{
          patientId:string;status:string;displayName:string
        }>(
          `SELECT o.patient_id AS "patientId",o.status,
              l.display_name AS "displayName"
           FROM public.vitalia_sil_main_orders o
           JOIN public.vitalia_sil_main_laboratories l ON l.id=o.lab_id
           WHERE o.id=$1 AND o.lab_id=$2 FOR UPDATE OF o`,
          [orderId,labId]);
        if(!row.rows.length)throw new SilMainNotFound();
        if(row.rows[0].status!=='registered')throw new SilMainConflict('REPORT_EXISTS');
        const internal=await tx.query<{blocked:boolean}>(
          `SELECT (EXISTS(SELECT 1 FROM public.vitalia_sil_main_samples WHERE order_id=$1)
              OR EXISTS(SELECT 1 FROM public.vitalia_sil_main_result_sets WHERE order_id=$1))
            AND NOT EXISTS(SELECT 1 FROM public.vitalia_sil_main_result_sets
              WHERE order_id=$1 AND status='approved') AS blocked`,[orderId]);
        if(internal.rows[0].blocked)throw new SilMainConflict('RESULTS_NOT_APPROVED');
        // Recheck independent of preview, which is optional when OCR fails.
        const profile=reportPatient(await admissionProfile(tx,row.rows[0].patientId));
        if(profile?.rutVerified){
          const direct=await readPdfText(bytes);
          if(direct.status==='text_ready'&&direct.text&&
            documentIdentityIssues(direct.text,profile,'pdf').some(issue=>issue.severity==='blocking'))
            throw new SilMainConflict('DOCUMENT_PATIENT_MISMATCH');
        }
        const id=randomUUID();
        await tx.query(
          `INSERT INTO public.vitalia_sil_main_reports
           (id,order_id,lab_id,patient_id,file_name,pdf_data,pdf_sha256,
            issuing_laboratory,external_authorization_ref,authorized_professional_name,
            externally_authorized_at,patient_match_confirmed,attached_by)
           VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,true,$12)`,
          [id,orderId,labId,row.rows[0].patientId,input.fileName,
           bytes,createHash('sha256').update(bytes).digest('hex'),
           row.rows[0].displayName,input.authorizationReference,
           input.authorizedProfessionalName,date,operatorId]);
        await tx.query(
          `UPDATE public.vitalia_sil_main_orders
           SET status='report_attached' WHERE id=$1 AND lab_id=$2`,
          [orderId,labId]);
        await audit(tx,labId,operatorId,'report_attached',orderId,{reportId:id});
        return {report:{id,orderId,status:'report_attached'}};
      });
    },

    // La aprobación interna del registro numérico no es una autorización clínica.
    // Exigir una autorización profesional declarada, igual que para un PDF externo.
    // El PDF y la transición a report_attached se persisten juntos; no se publica aquí.
    async generateReport(labId:string,orderId:string,operatorId:string,input:{
      authorizedProfessionalName:string;authorizationReference:string;
      externallyAuthorizedAt:string;patientMatchConfirmed:true;resultsAuthorized:true;
      issuerIdentity?:{firstName:string;firstSurname:string;confirmed:true;previousName?:string};
    }){
      const date=new Date(input.externallyAuthorizedAt);
      if(!input.patientMatchConfirmed||!input.resultsAuthorized||
        !Number.isFinite(date.getTime())||date.getTime()>Date.now()||
        input.authorizedProfessionalName.trim().length<3||
        input.authorizationReference.trim().length<6)throw new SilMainConflict();
      return transaction(async tx=>{
        await operator(labId,operatorId,tx,true);
        await requireOrderSite(tx,labId,orderId,operatorId);
        const row=(await tx.query<{
          patientId:string;status:string;displayName:string;orderNumber:string;
          site:string|null;address:string|null;
        }>(`SELECT o.patient_id AS "patientId",o.status,
              l.display_name AS "displayName",o.order_number::text AS "orderNumber",
              s.name AS site,s.address
            FROM public.vitalia_sil_main_orders o
            JOIN public.vitalia_sil_main_laboratories l ON l.id=o.lab_id
            LEFT JOIN public.vitalia_sil_main_sites s ON s.lab_id=o.lab_id AND s.id=o.site_id
            WHERE o.id=$1 AND o.lab_id=$2 FOR UPDATE OF o`,[orderId,labId])).rows[0];
        if(!row)throw new SilMainNotFound();
        if(row.status!=='registered')throw new SilMainConflict('REPORT_EXISTS');
        const stored=(await tx.query<{values:unknown}>(`
          SELECT values_json AS values FROM public.vitalia_sil_main_result_sets
          WHERE order_id=$1 AND lab_id=$2 AND status='approved'`,[orderId,labId])).rows[0];
        if(!stored||!Array.isArray(stored.values)||!stored.values.length)throw new SilMainConflict('RESULTS_NOT_APPROVED');
        const expected=await analytesFor(tx,orderId);
        const catalog=(await tx.query<{code:string;name:string}>(`
          SELECT c.code,c.name FROM public.vitalia_sil_main_order_exams e
          JOIN public.vitalia_sil_exam_catalog c ON c.code=e.exam_code
          WHERE e.order_id=$1`,[orderId])).rows;
        const byExam=new Map(catalog.map(e=>[e.code,e.name]));
        const keys=new Set<string>();
        const values:ReportValue[]=[];
        for(const v of stored.values){
          if(!v||typeof v.examCode!=='string'||typeof v.analyte!=='string'||
            typeof v.unit!=='string'||typeof v.numericValue!=='number'||
            !Number.isFinite(v.numericValue))throw new SilMainConflict();
          const key=v.examCode+'|'+v.analyte;
          const examName=byExam.get(v.examCode);
          if(!examName||keys.has(key)||!expected.some(e=>e.examCode===v.examCode&&
            e.analyte===v.analyte&&e.unit===v.unit))throw new SilMainConflict();
          keys.add(key);
          values.push({examCode:v.examCode,examName,analyte:v.analyte,unit:v.unit,numericValue:v.numericValue});
        }
        if(expected.length!==values.length)throw new SilMainConflict();
        const reviewed=(await tx.query<{actor:string;approvedAt:Date}>(`
          SELECT a.created_at AS "approvedAt",u.email AS actor
          FROM public.vitalia_sil_main_audit a JOIN public.vitalia_accounts u ON u.id=a.actor_id
          WHERE a.lab_id=$1 AND a.order_id=$2 AND a.action='results_approved'
          ORDER BY a.created_at DESC,a.id DESC LIMIT 1`,[labId,orderId])).rows[0];
        if(!reviewed)throw new SilMainConflict();
        await admissionPatient(tx,labId,operatorId,row.patientId);
        await tx.query('SELECT pg_advisory_xact_lock(hashtext($1),hashtext($2))',
          ['vitalia-profile',row.patientId]);
        const profile=await admissionProfile(tx,row.patientId);
        if(!profile?.firstName||!profile.firstSurname||!profile.birthDate)throw new SilMainConflict('PATIENT_PROFILE_INCOMPLETE');
        const patientName=[profile.firstName,profile.additionalNames,profile.firstSurname,profile.secondSurname]
          .filter(Boolean).join(' ');
        let issuer=await reportIssuer(tx,operatorId);
        let issuerIdentityRegistered=false;
        let issuerIdentityCorrected=false;
        if(!issuer.name){
          const identity=input.issuerIdentity;
          if(!identity?.confirmed||identity.previousName!==undefined||
            !identity.firstName.trim()||identity.firstName.trim().length>75||
            !identity.firstSurname.trim()||identity.firstSurname.trim().length>75)
            throw new SilMainConflict();
          // Únicamente crear una identidad personal ausente para la propia cuenta.
          // No modificar una ficha existente, ni crear un perfil profesional.
          const inserted=await tx.query(`INSERT INTO public.vitalia_people
            (id,account_id,first_name,first_surname)
            VALUES($1,$2,$3,$4) ON CONFLICT(account_id) DO NOTHING`,
            [randomUUID(),operatorId,identity.firstName.trim(),identity.firstSurname.trim()]);
          issuerIdentityRegistered=inserted.rowCount===1;
          if(!issuerIdentityRegistered)throw new SilMainConflict();
          issuer=await reportIssuer(tx,operatorId);
        }else if(input.issuerIdentity){
          const identity=input.issuerIdentity;
          if(!identity.confirmed||identity.previousName!==issuer.name||
            !identity.firstName.trim()||identity.firstName.trim().length>75||
            !identity.firstSurname.trim()||identity.firstSurname.trim().length>75)
            throw new SilMainConflict('ISSUER_NAME_CONFLICT');
          // Rectificación explícita de la propia cuenta operadora, no de una
          // identidad verificada ni de una cuenta con otros roles activos.
          await tx.query('SELECT pg_advisory_xact_lock(hashtext($1),hashtext($2))',
            ['vitalia-profile',operatorId]);
          const changed=await tx.query(`UPDATE public.vitalia_people p
            SET first_name=$3,first_surname=$4,additional_names=NULL,second_surname=NULL,
                updated_at=clock_timestamp()
            WHERE p.account_id=$1
              AND NULLIF(concat_ws(' ',p.first_name,p.additional_names,p.first_surname,p.second_surname),'')=$2
              AND NOT EXISTS(SELECT 1 FROM public.vitalia_person_identifiers i
                WHERE i.person_id=p.id AND i.verification_status='verified')
              AND NOT EXISTS(SELECT 1 FROM public.vitalia_account_roles r
                WHERE r.account_id=$1 AND r.active AND r.role_code<>'operador_laboratorio')
            RETURNING p.id`,[operatorId,identity.previousName,identity.firstName.trim(),identity.firstSurname.trim()]);
          if(changed.rowCount!==1)throw new SilMainConflict('ISSUER_NAME_CONFLICT');
          issuerIdentityCorrected=true;
          issuer=await reportIssuer(tx,operatorId);
        }
        if(!issuer.name)throw new SilMainConflict();
        const id=randomUUID(),folio='VH-'+row.orderNumber.padStart(6,'0');
        const reportFolio='INF-'+folio;
        let bytes:Buffer;
        try{
          bytes=renderGeneratedReport({
            laboratory:row.displayName,site:row.site,address:row.address,folio,reportId:id,
            reportFolio,generatedBy:issuer.name,
            patientName,birthDate:profile.birthDate,rut:profile.rutVerified?profile.rut:null,
            authorizedProfessionalName:input.authorizedProfessionalName.trim(),
            authorizationReference:input.authorizationReference.trim(),authorizedAt:date,
            approvedBy:reviewed.actor,approvedAt:reviewed.approvedAt,generatedAt:new Date(),values,
          });
          identifyDocument(bytes,'application/pdf','informe-'+folio+'.pdf');
        }catch{throw new SilMainConflict();}
        if(bytes.length<8||bytes.length>2*1024*1024)throw new SilMainConflict();
        const reportSha=createHash('sha256').update(bytes).digest('hex');
        await tx.query(`
          INSERT INTO public.vitalia_sil_main_reports
           (id,order_id,lab_id,patient_id,file_name,pdf_data,pdf_sha256,
            issuing_laboratory,external_authorization_ref,authorized_professional_name,
            externally_authorized_at,patient_match_confirmed,attached_by)
           VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,true,$12)`,
          [id,orderId,labId,row.patientId,'informe-'+folio+'.pdf',
           bytes,reportSha,row.displayName,
           input.authorizationReference.trim(),input.authorizedProfessionalName.trim(),date,operatorId]);
        await tx.query(`UPDATE public.vitalia_sil_main_orders
          SET status='report_attached' WHERE id=$1 AND lab_id=$2`,[orderId,labId]);
        await audit(tx,labId,operatorId,'report_attached',orderId,
          {reportId:id,reportFolio,source:'generated_from_approved_results',
            reportSha,approvedResultSha:approvedResultDigest(values),resultCount:values.length,issuerIdentityRegistered,issuerIdentityCorrected});
        return {report:{id,orderId,folio:reportFolio,status:'report_attached'}};
      });
    },

    async reportForReview(labId:string,orderId:string,operatorId:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx,true);
        await requireOrderSite(tx,labId,orderId,operatorId);
        const rows=await tx.query<{
          id:string;fileName:string;data:Buffer;sha256:string
        }>(
          `SELECT r.id,r.file_name AS "fileName",r.pdf_data AS data,
                  r.pdf_sha256 AS sha256
           FROM public.vitalia_sil_main_reports r
           JOIN public.vitalia_sil_main_orders o
             ON o.id=r.order_id AND o.lab_id=r.lab_id
           WHERE r.order_id=$1 AND r.lab_id=$2
             AND o.status='report_attached' AND r.published_at IS NULL
           FOR SHARE OF r`,
          [orderId,labId]);
        if(!rows.rows.length)throw new SilMainNotFound();
        const item=rows.rows[0];
        if(item.data.length>2*1024*1024 ||
           createHash('sha256').update(item.data).digest('hex')!==item.sha256)
          throw new SilMainConflict();
        await audit(tx,labId,operatorId,'report_review_accessed',
          orderId,{reportId:item.id});
        return {fileName:item.fileName,bytes:item.data};
      });
    },

    async publishReport(labId:string,orderId:string,operatorId:string){
      return transaction(async tx=>{
        await operator(labId,operatorId,tx,true);
        await requireOrderSite(tx,labId,orderId,operatorId);
        const report=await tx.query<{id:string}>(
          `UPDATE public.vitalia_sil_main_reports r
           SET published_at=CURRENT_TIMESTAMP,published_by=$3
           FROM public.vitalia_sil_main_orders o
           WHERE r.order_id=o.id AND r.order_id=$1 AND r.lab_id=$2
             AND o.lab_id=$2 AND o.status='report_attached'
             AND r.published_at IS NULL AND r.patient_match_confirmed
             AND EXISTS (
               SELECT 1 FROM public.vitalia_sil_main_audit a
               WHERE a.lab_id=$2 AND a.order_id=$1 AND a.actor_id=$3
                 AND a.action='report_review_accessed'
                 AND a.details->>'reportId'=r.id::text
             )
           RETURNING r.id`,[orderId,labId,operatorId]);
        if(!report.rows.length)throw new SilMainConflict();
        await tx.query(
          `UPDATE public.vitalia_sil_main_orders
           SET status='report_published'
           WHERE id=$1 AND lab_id=$2 AND status='report_attached'`,
          [orderId,labId]);
        await audit(tx,labId,operatorId,'report_published',orderId,
          {reportId:report.rows[0].id});
        if(allowPublicationOutbox){
          const queued=await tx.query<{ok:boolean}>(
            'SELECT public.vitalia_sil_main_enqueue_notice($1) AS ok',[report.rows[0].id]);
          if(queued.rows[0]?.ok!==true)throw new SilMainConflict();
        }
        return {publication:{orderId,reportId:report.rows[0].id,
          status:'report_published'},...(allowPublicationOutbox?{notification:'pending' as const}:{})};
      });
    },

    async reportNotificationRecipient(reportId:string){
      const recipient=await db.query<{email:string}>(
        `SELECT a.email FROM public.vitalia_sil_main_reports r
         JOIN public.vitalia_sil_main_orders o
           ON o.id=r.order_id AND o.lab_id=r.lab_id AND o.patient_id=r.patient_id
         JOIN public.vitalia_accounts a ON a.id=r.patient_id
         JOIN public.vitalia_account_roles ar
           ON ar.account_id=a.id AND ar.role_code='paciente' AND ar.active
         JOIN public.vitalia_sil_main_patients p
           ON p.patient_id=a.id AND p.lab_id=r.lab_id AND p.active
         JOIN public.vitalia_sil_main_laboratories l ON l.id=r.lab_id AND l.active
         WHERE r.id=$1 AND r.published_at IS NOT NULL AND o.status='report_published'`,
        [reportId]);
      return recipient.rows[0]?.email??null;
    },

    async patientEmailVerificationTarget(patientId:string){
      if(!allowPublicationOutbox)throw new SilMainConflict();
      const row=(await db.query<{email:string;password_hash:string}>(`SELECT a.email,a.password_hash
        FROM public.vitalia_accounts a JOIN public.vitalia_account_roles r
          ON r.account_id=a.id AND r.role_code='paciente' AND r.active
        WHERE a.id=$1 AND a.role_code='paciente'`,[patientId])).rows[0];
      if(!row)throw new SilMainAccessDenied();
      return {email:row.email,binding:createHash('sha256').update(JSON.stringify([patientId,row.password_hash])).digest('hex')};
    },
    async confirmPatientEmail(patientId:string,consume:(email:string,binding:string)=>void){
      if(!allowPublicationOutbox)throw new SilMainConflict();
      return transaction(async tx=>{
        const row=(await tx.query<{email:string;password_hash:string}>(`SELECT a.email,a.password_hash
          FROM public.vitalia_accounts a JOIN public.vitalia_account_roles r
            ON r.account_id=a.id AND r.role_code='paciente' AND r.active
          WHERE a.id=$1 AND a.role_code='paciente' FOR UPDATE OF a FOR SHARE OF r`,[patientId])).rows[0];
        if(!row)throw new SilMainAccessDenied();
        consume(row.email,createHash('sha256').update(JSON.stringify([patientId,row.password_hash])).digest('hex'));
        await tx.query(`INSERT INTO public.vitalia_sil_main_email_evidence(account_id,email,method)
          VALUES($1,$2,'authenticated_otp')
          ON CONFLICT(account_id,email) DO UPDATE SET method='authenticated_otp',
            verified_at=clock_timestamp(),revoked_at=NULL`,[patientId,row.email]);
        return {verified:true};
      });
    },
    async patientProfile(patientId:string){
      const profile=await db.query(
        `SELECT a.email,concat_ws(' ',p.first_name,p.additional_names) AS "givenNames",
           concat_ws(' ',p.first_surname,p.second_surname) AS "familyNames",
           ri.normalized_value AS identifier,
           coalesce(ri.verification_status='verified',false) AS "identifierVerified",
           p.birth_date::text AS "birthDate",p.phone,
           p.id IS NOT NULL AS "hasProfile",
           coalesce((
             SELECT jsonb_agg(jsonb_build_object('laboratory',l.display_name,
               'linkedAt',lp.identity_checked_at) ORDER BY l.display_name,l.id)
             FROM public.vitalia_sil_main_patients lp
             JOIN public.vitalia_sil_main_laboratories l ON l.id=lp.lab_id AND l.active
             WHERE lp.patient_id=a.id AND lp.active
           ),'[]'::jsonb) AS associations
         FROM public.vitalia_accounts a
         LEFT JOIN public.vitalia_people p ON p.account_id=a.id
         LEFT JOIN public.vitalia_person_identifiers ri ON ri.person_id=p.id
           AND ri.country_code='CL' AND ri.identifier_type='RUT'
         WHERE a.id=$1 AND a.role_code='paciente'`,[patientId]);
      if(!profile.rows.length)throw new SilMainNotFound();
      if(!allowPublicationOutbox)return {profile:profile.rows[0]};
      const evidence=await db.query<{verified:boolean}>(`SELECT EXISTS(
        SELECT 1 FROM public.vitalia_sil_main_email_evidence
        WHERE account_id=$1 AND email=$2 AND revoked_at IS NULL) AS verified`,
        [patientId,profile.rows[0].email]);
      return {profile:{...profile.rows[0],emailVerificationEnabled:true,emailVerified:evidence.rows[0]?.verified===true}};
    },

    async patientReports(patientId:string,options:{
      search?:string;laboratory?:string;site?:string;exam?:string;period?:'30d'|'90d'|'12m';
      limit?:number;offset?:number;facets?:'1';
    }={}){
      const search=options.search??null;
      const folio=search?.match(/^(?:VH-)?0*(\d+)$/i)?.[1]??null;
      const period=options.period
        ? {'30d':'30 days','90d':'90 days','12m':'12 months'}[options.period]
        : null;
      const found=await db.query(
        `WITH authorized AS (
           SELECT r.id,r.file_name AS "fileName",r.issuing_laboratory AS "issuingLaboratory",
             r.externally_authorized_at AS "externallyAuthorizedAt",r.published_at AS "publishedAt",
             o.id AS order_id,o.order_number,r.pdf_sha256 AS sha256,
             s.name AS "siteName",s.commune AS "siteCommune",s.address AS "siteAddress"
           FROM public.vitalia_sil_main_reports r
           JOIN public.vitalia_sil_main_orders o
             ON o.id=r.order_id AND o.lab_id=r.lab_id AND o.patient_id=r.patient_id
           JOIN public.vitalia_sil_main_patients p
             ON p.lab_id=r.lab_id AND p.patient_id=r.patient_id AND p.active
           JOIN public.vitalia_sil_main_laboratories l ON l.id=r.lab_id AND l.active
           LEFT JOIN public.vitalia_sil_main_sites s ON s.lab_id=o.lab_id AND s.id=o.site_id
           WHERE r.patient_id=$1 AND r.published_at IS NOT NULL AND o.status='report_published'
         ), filtered AS (
           SELECT * FROM authorized a
           WHERE ($2::text IS NULL OR a.order_number::text=$3
             OR strpos(lower(a."issuingLaboratory"),lower($2))>0
             OR strpos(lower(a."fileName"),lower($2))>0
             OR EXISTS (
               SELECT 1 FROM public.vitalia_sil_main_order_exams e
               JOIN public.vitalia_sil_exam_catalog c ON c.code=e.exam_code
               WHERE e.order_id=a.order_id AND strpos(lower(c.name),lower($2))>0))
             AND ($4::text IS NULL OR a."issuingLaboratory"=$4)
             AND ($5::text IS NULL OR EXISTS (
               SELECT 1 FROM public.vitalia_sil_main_order_exams e
               WHERE e.order_id=a.order_id AND e.exam_code=$5))
             AND ($6::interval IS NULL OR a."publishedAt">=now()-$6::interval)
             AND ($10::text IS NULL OR a."siteName"=$10)
         ), page AS (
           SELECT a.id,a."fileName",a."issuingLaboratory",a."externallyAuthorizedAt",a."publishedAt",
             'VH-' || lpad(a.order_number::text,6,'0') AS "orderNumber",
             ARRAY(SELECT c.name FROM public.vitalia_sil_main_order_exams e
               JOIN public.vitalia_sil_exam_catalog c ON c.code=e.exam_code
               WHERE e.order_id=a.order_id ORDER BY c.name) AS "examNames",
             a.sha256,a."siteName",a."siteCommune",a."siteAddress"
           FROM filtered a ORDER BY a."publishedAt" DESC,a.id LIMIT $7 OFFSET $8
         )
         SELECT (SELECT count(*)::int FROM filtered) AS total,
           coalesce((SELECT jsonb_agg(page ORDER BY page."publishedAt" DESC,page.id)
                     FROM page),'[]'::jsonb) AS reports,
           CASE WHEN $9::boolean THEN jsonb_build_object(
             'laboratories', ARRAY(SELECT DISTINCT "issuingLaboratory" FROM authorized ORDER BY 1),
             'sites', ARRAY(SELECT DISTINCT "siteName" FROM authorized WHERE "siteName" IS NOT NULL ORDER BY 1),
             'exams', coalesce((
               SELECT jsonb_agg(exam ORDER BY exam.name,exam.code) FROM (
                 SELECT DISTINCT c.code,c.name FROM authorized a
                 JOIN public.vitalia_sil_main_order_exams e ON e.order_id=a.order_id
                 JOIN public.vitalia_sil_exam_catalog c ON c.code=e.exam_code
               ) exam),'[]'::jsonb)
           ) END AS filters`,
        [patientId,search,folio,options.laboratory??null,options.exam??null,period,
          options.limit??50,options.offset??0,options.facets==='1',options.site??null]);
      const {total=0,reports=[],filters}=found.rows[0]??{};
      return {total,reports,...(filters?{filters}:{})};
    },

    async downloadPatientReport(patientId:string,reportId:string){
      const file=await db.query<{
        id:string;labId:string;orderId:string;fileName:string;bytes:Buffer;sha256:string
      }>(
        `SELECT r.id,r.lab_id AS "labId",r.order_id AS "orderId",
             r.file_name AS "fileName",r.pdf_data AS bytes,r.pdf_sha256 AS sha256
         FROM public.vitalia_sil_main_reports r
         JOIN public.vitalia_sil_main_orders o
           ON o.id=r.order_id AND o.lab_id=r.lab_id AND o.patient_id=r.patient_id
         JOIN public.vitalia_sil_main_patients p
           ON p.lab_id=r.lab_id AND p.patient_id=r.patient_id AND p.active
         JOIN public.vitalia_sil_main_laboratories l ON l.id=r.lab_id AND l.active
         WHERE r.id=$1 AND r.patient_id=$2 AND r.published_at IS NOT NULL
           AND o.status='report_published'`,[reportId,patientId]);
      if(!file.rows.length)throw new SilMainNotFound();
      const item=file.rows[0];
      if(item.bytes.length>2*1024*1024 ||
         createHash('sha256').update(item.bytes).digest('hex')!==item.sha256)
        throw new SilMainConflict();
      await audit(db,item.labId,patientId,'report_downloaded',item.orderId,
        {reportId:item.id});
      return {fileName:item.fileName,bytes:item.bytes};
    },
  };
}

export type SilMainServices=ReturnType<typeof createSilMainService>;
