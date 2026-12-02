import {createHash} from 'node:crypto';
import type {Pool} from 'pg';
import nodemailer from 'nodemailer';
import {deliverableRecoveryAddress,readEmailRecoveryConfig,type EmailRecoveryConfig} from './patient-email-recovery';

type Queryable=Pick<Pool,'query'>;
type Gmail=Extract<EmailRecoveryConfig,{provider:'gmail'}>;
export type NoticeOutcome='accepted'|'retry'|'failed'|'skipped'|'uncertain';
type Claim={report_id:string;attempt_id:string;attempts:number};
type Mailer=(config:Gmail,email:string,reportId:string)=>Promise<NoticeOutcome>;

export async function verifyPublicationNoticeSchema(db:Queryable){
  const ready=await db.query<{ok:boolean}>(`SELECT
    to_regclass('public.vitalia_sil_main_publication_notices') IS NOT NULL AND
    to_regclass('public.vitalia_sil_main_email_evidence') IS NOT NULL AND
    to_regprocedure('public.vitalia_sil_main_enqueue_notice(uuid)') IS NOT NULL AND
    to_regprocedure('public.vitalia_sil_main_claim_notices(integer)') IS NOT NULL AND
    to_regprocedure('public.vitalia_sil_main_settle_notice(uuid,uuid,text)') IS NOT NULL AND
    EXISTS(SELECT 1 FROM public.vitalia_schema_migrations WHERE version='048_sil_admissions_notices') AS ok`);
  if(ready.rows[0]?.ok!==true)throw new Error('El procesador de avisos requiere migración 048 aprobada.');
}

// Solo un rechazo SMTP explícito o un error previo a DATA inequívoco se puede
// reintentar. No interpretar un timeout, ECONNRESET o caída durante DATA como rechazo.
export function classifyPublicationError(error:unknown):NoticeOutcome{
  const e=error as {responseCode?:unknown;command?:unknown;code?:unknown}|null;
  const command=typeof e?.command==='string'?e.command.toUpperCase():'';
  const response=typeof e?.responseCode==='number'?e.responseCode:0;
  if(/^(CONN|EHLO|HELO|STARTTLS|AUTH(?: .*)?|MAIL FROM|RCPT TO|DATA)$/.test(command)){
    if(response>=400&&response<500)return 'retry';
    if(response>=500&&response<600)return 'failed';
  }
  if(command==='CONN'&&['ECONNREFUSED','EDNS','ENOTFOUND','EAI_AGAIN'].includes(String(e?.code)))return 'retry';
  return 'uncertain';
}

export async function sendQueuedPublication(config:Gmail,email:string,reportId:string,
  createTransport:typeof nodemailer.createTransport=nodemailer.createTransport):Promise<NoticeOutcome>{
  if(!deliverableRecoveryAddress(email))return 'skipped';
  const transport=createTransport({
    host:'smtp.gmail.com',port:587,secure:false,requireTLS:true,
    auth:{user:config.from,pass:config.appPassword},tls:{minVersion:'TLSv1.2',rejectUnauthorized:true},
    connectionTimeout:4000,greetingTimeout:4000,socketTimeout:4000,
    logger:false,debug:false,disableFileAccess:true,disableUrlAccess:true,
  });
  let timer:ReturnType<typeof setTimeout>|undefined;
  try{
    const id=createHash('sha256').update('vitalia-publication-v1:'+reportId).digest('hex');
    const result=await Promise.race([
      transport.sendMail({
        from:{name:'Vitalia Health',address:config.from},to:[{name:'',address:email}],
        messageId:'<'+id+'@vitalia.invalid>',
        subject:'Nuevo documento disponible en Vitalia Health',
        text:'Hay un documento disponible en tu portal privado de Vitalia Health. Ingresa a tu cuenta por el canal habitual y abre Mis informes.',
      }),
      new Promise<never>((_,reject)=>{timer=setTimeout(()=>reject(new Error('smtp_deadline')),15000);}),
    ]);
    if(Array.isArray(result.accepted)&&result.accepted.includes(email))return 'accepted';
    // Sin aceptación explícita no conocemos el resultado de DATA.
    return 'uncertain';
  }catch(error){return classifyPublicationError(error);}
  finally{if(timer)clearTimeout(timer);transport.close();}
}

export function createPublicationNoticeProcessor(db:Queryable,
  env:NodeJS.ProcessEnv=process.env,send:Mailer=sendQueuedPublication){
  let running:Promise<boolean>|undefined;
  let timer:ReturnType<typeof setInterval>|undefined;
  let stopped=false;
  async function processOne(){
    const config=readEmailRecoveryConfig(env);
    // No consumir intentos por configuración ausente; la cola permanece.
    if(config?.provider!=='gmail')return false;
    const claimed=(await db.query<Claim>('SELECT * FROM public.vitalia_sil_main_claim_notices(1)')).rows[0];
    if(!claimed)return false;
    // Revalidar autorización, titularidad acreditada y lease justo antes de SMTP.
    const result=await db.query<{email:string}>(`SELECT a.email
      FROM public.vitalia_sil_main_publication_notices n
      JOIN public.vitalia_sil_main_reports r ON r.id=n.report_id AND r.published_at IS NOT NULL
      JOIN public.vitalia_sil_main_orders o ON o.id=r.order_id AND o.lab_id=r.lab_id
        AND o.patient_id=r.patient_id AND o.status='report_published'
      JOIN public.vitalia_accounts a ON a.id=r.patient_id
      JOIN public.vitalia_account_roles ar ON ar.account_id=a.id AND ar.role_code='paciente' AND ar.active
      JOIN public.vitalia_sil_main_patients p ON p.lab_id=r.lab_id AND p.patient_id=a.id AND p.active
      JOIN public.vitalia_sil_main_laboratories l ON l.id=r.lab_id AND l.active
      JOIN public.vitalia_sil_main_email_evidence e ON e.account_id=a.id AND e.email=a.email
        AND e.revoked_at IS NULL
      WHERE n.report_id=$1 AND n.attempt_id=$2 AND n.status='sending'
        AND n.lease_until>clock_timestamp()+interval '20 seconds'`,[claimed.report_id,claimed.attempt_id]);
    const email=result.rows[0]?.email;
    let outcome:NoticeOutcome='skipped';
    if(email&&deliverableRecoveryAddress(email)){
      try{outcome=await send(config,email,claimed.report_id);}
      catch{outcome='uncertain';}
    }
    await db.query('SELECT public.vitalia_sil_main_settle_notice($1,$2,$3)',
      [claimed.report_id,claimed.attempt_id,outcome]);
    return true;
  }
  function tick(){
    if(stopped)return Promise.resolve(false);
    if(running)return running;
    running=processOne().finally(()=>{running=undefined;});
    return running;
  }
  return {tick,start(){
    if(timer||stopped)throw new Error('Procesador de avisos ya iniciado o detenido.');
    const run=()=>{void tick().catch(()=>console.error('No se pudo procesar un aviso de publicación.'));};
    timer=setInterval(run,5000);timer.unref();run();
    return async()=>{stopped=true;if(timer)clearInterval(timer);await running?.catch(()=>false);};
  }};
}
