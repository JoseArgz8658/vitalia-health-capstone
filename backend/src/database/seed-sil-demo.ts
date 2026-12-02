import {createHash,randomBytes} from 'node:crypto';
import type {PoolClient} from 'pg';
import {hashPassword} from '../auth/password';
import {readDatabaseConfig} from './config';
import {createDatabasePool} from './pool';
import {inspectSyntheticSeed} from './inspect-sil-demo';

const digest=(input:string|Buffer)=>createHash('sha256').update(input).digest('hex');
function id(key:string){
  const hex=digest('vitalia-showcase-v2:'+key);
  return [hex.slice(0,8),hex.slice(8,12),'4'+hex.slice(13,16),
    '8'+hex.slice(17,20),hex.slice(20,32)].join('-');
}
const labId=(index:number)=>id('lab:'+index);
const siteId=(lab:number,index:number)=>id('site:'+lab+':'+index);
const operatorId=(index:number)=>id('operator:'+index);
const patientId=(index:number)=>id('patient:'+index);
const labs=['Laboratorio Clínico Alto Canelo','Laboratorio Clínico Bahía Arrayán'];
// Inventario acotado para evaluación académica 047; no reutiliza las claves de la carga anterior.
const operatorIndices=[1,2,3,4,8,9,10] as const;
const operatorsPerLab=4;
const patientsPerFirstLab=12;
const historicalReports=54;
const totalOrders=100;
const pendingRequests=12;
const hasPublishedReport=(index:number)=>index<=historicalReports || index%4===0;
const hasAttachedReport=(index:number)=>hasPublishedReport(index) || index%4===1;
const firstNames=['Francisca','Daniela','Martín','Valentina','Cristóbal','Camila','Javiera','Felipe','Sofía','Tomás','Paula','Antonia'];
const surnames=['Valenzuela','Araya','Sepúlveda','Contreras','Rojas','Mella','Fuentes','Tapia','Soto','Navarro','Vidal','Salinas','Leiva','Carrasco','Peña','Molina','Parra'];
const slug=(name:string)=>name.normalize('NFD').replace(/\p{M}/gu,'').toLowerCase();
const patientName=(index:number)=>[firstNames[(index-1)%12],surnames[Math.floor((index-1)/12)]];
function email(role:string,index:number){
  if(role==='operador'){
    const domain=index<=4?'altocanelo.example':'bahiaarrayan.example';
    const site=['central','norte'][(index-1)%2];
    return slug(firstNames[index-1]+'.'+surnames[index-1])+'.'+site+'@'+domain;
  }
  const [first,last]=patientName(role==='por-activar'?index+20:index);
  return slug(first+last+String(24+index%60))+'@correo.example';
}

export const evaluationAccountIds = {
  reviewer:operatorId(3),
  longitudinalPatient:patientId(1),
};

export const evaluationEmails = {
  reviewer: email('operador',3),
  secondaryReviewer: email('operador',9),
  longitudinalPatient: email('paciente',1),
};

// Inventario público de identidades sintéticas sin contraseñas ni tokens.
// Las claves de evaluación permanecen en la configuración DPAPI local.
export const evaluationAccessAccounts = {
  operators:operatorIndices.map(index=>({
    email:email('operador',index),
    laboratory:labs[index<=operatorsPerLab?0:1],
  })),
  patients:Array.from({length:20},(_,i)=>({
    email:email('paciente',i+1),
    laboratory:labs[i<patientsPerFirstLab?0:1],
  })),
};

export function pdf(lines:string[]){
  const stream='BT /F1 15 Tf 50 740 Td '+lines.map(line=>'('+line+') Tj').join(' 0 -28 Td ')+' ET';
  const objects=[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    '<< /Length '+stream.length+' >>\nstream\n'+stream+'\nendstream',
  ];
  let output='%PDF-1.4\n';
  const offsets=objects.map((object,index)=>{
    const offset=output.length;
    output+=(index+1)+' 0 obj\n'+object+'\nendobj\n';
    return String(offset).padStart(10,'0')+' 00000 n \n';
  });
  return Buffer.from(output+'xref\n0 6\n0000000000 65535 f \n'+offsets.join('')+
    'trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n'+output.length+'\n%%EOF\n','ascii');
}

export async function seed(tx:PoolClient,admin:string,credentials:{operator:string;patient:string}){
  const operatorHash=await hashPassword(credentials.operator);
  const patientHash=await hashPassword(credentials.patient);
  async function account(accountId:string,address:string,role:string,hash:string){
    await tx.query('INSERT INTO vitalia_accounts(id,email,role_code,password_hash) VALUES ($1,$2,$3,$4)',
      [accountId,address,role,hash]);
  }
  const audit=async(key:string,lab:string,actor:string,action:string,order:string|null,date:Date)=>
    tx.query(`INSERT INTO vitalia_sil_main_audit(id,lab_id,actor_id,action,order_id,details,created_at)
      VALUES ($1,$2,$3,$4,$5,'{"showcase":true,"origin":"synthetic_seed"}',$6)`,
      [id('audit:'+key),lab,actor,action,order,date]);
  const day=86400000;
  const anchor=Math.floor(Date.now()/day)*day;
  const date=(days:number)=>new Date(anchor-days*day);
  for(let lab=0;lab<2;lab++){
    await tx.query('INSERT INTO vitalia_sil_main_laboratories(id,display_name,created_by,created_at) VALUES ($1,$2,$3,$4)',
      [labId(lab),labs[lab],admin,date(740)]);
    await audit('lab:'+lab,labId(lab),admin,'laboratory_created',null,date(740));
    for(let site=0;site<2;site++){
      await tx.query(`INSERT INTO vitalia_sil_main_sites(id,lab_id,name,address,commune,region)
        VALUES ($1,$2,$3,$4,$5,$6)`,[siteId(lab,site),labId(lab),
        ['Casa matriz','Sede Norte'][site],
        ['Paseo del Canelo','Pasaje del Mirador','Camino del Arrayán'][site]+' '+(100+site),
        (lab===0?['Providencia','Conchalí','Ñuñoa']:['Valparaíso','Viña del Mar','Quilpué'])[site],
        lab===0?'Metropolitana de Santiago':'Valparaíso']);
      await audit('site:'+lab+':'+site,labId(lab),admin,'site_created',null,date(739));
    }
  }
  for(const index of operatorIndices){
    const lab=index<=operatorsPerLab?0:1;
    const scope=index%3;
    await account(operatorId(index),email('operador',index),'operador_laboratorio',operatorHash);
    await tx.query(`INSERT INTO vitalia_sil_main_staff
      (lab_id,account_id,kind,granted_by,can_review_reports,site_access_mode)
      VALUES ($1,$2,'operator',$3,$4,$5)`,
      [labId(lab),operatorId(index),admin,scope===0,scope===0?'all':'selected']);
    for(let site=0;site<scope;site++){
      await tx.query('INSERT INTO vitalia_sil_main_staff_sites(lab_id,account_id,site_id) VALUES ($1,$2,$3)',
        [labId(lab),operatorId(index),siteId(lab,site)]);
    }
    await audit('staff:'+index,labId(lab),admin,'staff_granted',null,date(738));
  }
  for(let index=1;index<=20;index++){
    const lab=index<=patientsPerFirstLab?0:1;
    await account(patientId(index),email('paciente',index),'paciente',patientHash);
    const person=id('person:'+index);
    await tx.query(`INSERT INTO vitalia_people(id,account_id,first_name,first_surname,birth_date)
      VALUES ($1,$2,$3,$4,$5)`,[person,patientId(index),
      ...patientName(index),
      date(365*(20+index%55))]);
    await tx.query('INSERT INTO vitalia_patient_profiles(person_id) VALUES ($1)',[person]);
    await tx.query(`INSERT INTO vitalia_sil_main_patients
      (lab_id,patient_id,verified_by,identity_evidence_reference,identity_checked_at)
      VALUES ($1,$2,$3,$4,$5)`,[labId(lab),patientId(index),operatorId(lab===0?3:9),
      'IDENTIDAD-FICTICIA-'+index,date(737)]);
  }
  for(let index=1;index<=totalOrders;index++){
    const lab=index<=85?0:1;
    const actor=operatorId(lab===0?3:9);
    const patient=patientId(index<=historicalReports?1:lab===0?2+(index-55)%11:13+(index-86)%8);
    const site=siteId(lab,index<=historicalReports?0:index%2);
    const order=id('order:'+index);
    const created=date(index<=historicalReports?(historicalReports-index)*13+2:1+index%170);
    const published=hasPublishedReport(index);
    const status=published?'report_published':hasAttachedReport(index)?'report_attached':'registered';
    const glucose=(84+index%29+(index%10)/10).toFixed(1);
    const includesA1c=index%3===0;
    const a1c=(5.1+(index%13)/10).toFixed(1);
    await tx.query(`INSERT INTO vitalia_sil_main_orders
      (id,lab_id,patient_id,site_id,status,created_by,created_at)
      VALUES ($1,$2,$3,$4,$5,$6,$7)`,[order,labId(lab),patient,site,status,actor,created]);
    await tx.query(`INSERT INTO vitalia_sil_main_order_exams(order_id,exam_code)
      SELECT $1::uuid,unnest($2::text[])`,[order,includesA1c?['glicemia','hba1c']:['glicemia']]);
    const request=pdf(['Vitalia | Solicitud ficticia '+index,'Observacion: Control de seguimiento simulado','Glicemia',...(includesA1c?['HbA1c']:[])]);
    await tx.query(`INSERT INTO vitalia_sil_main_medical_requests
      (id,order_id,lab_id,patient_id,document_reference,prescriber_name,request_date,file_name,
       pdf_data,pdf_sha256,patient_identity_confirmed,human_review_confirmed,received_by,received_at)
      VALUES ($1,$2,$3,$4,$5,'Profesional ficticio',$6::timestamptz::date,$7,$8,$9,true,true,$10,$6)`,
      [id('request:'+index),order,labId(lab),patient,'SOL-SIM-'+index,created,
        'solicitud-simulada-'+index+'.pdf',request,digest(request),actor]);
    await audit('order:'+index,labId(lab),actor,'order_created',order,created);
    if(status==='registered')continue;
    const report=pdf(['Vitalia | Informe ficticio '+index,'Fecha: '+created.toISOString().slice(0,10),
      'Glucosa: '+glucose+' mg/dL',...(includesA1c?['HbA1c: '+a1c+' %']:[]),'Documento de simulacion, sin uso clinico']);
    const publication=new Date(created.getTime()+day);
    await tx.query(`INSERT INTO vitalia_sil_main_reports
      (id,order_id,lab_id,patient_id,file_name,pdf_data,pdf_sha256,issuing_laboratory,
       external_authorization_ref,authorized_professional_name,externally_authorized_at,
       patient_match_confirmed,attached_by,attached_at,published_by,published_at)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,'Profesional ficticio',$10,true,$11,$10,$12,$13)`,
      [id('report:'+index),order,labId(lab),patient,'informe-simulado-'+index+'.pdf',report,digest(report),
        labs[lab],'AUT-SIM-'+index,created,
        actor,published?actor:null,published?publication:null]);
    await audit('report:'+index,labId(lab),actor,'report_attached',order,created);
    if(published)await audit('published:'+index,labId(lab),actor,'report_published',order,publication);
  }
  for(let index=1;index<=pendingRequests;index++){
    const lab=index<=8?0:1;
    const actor=operatorId(lab===0?3:9);
    const pending=pdf(['Vitalia | Derivacion ficticia '+index,'Glicemia']);
    await tx.query(`INSERT INTO vitalia_sil_main_pending_requests
      (id,lab_id,site_id,uploaded_by,patient_email,file_name,pdf_data,pdf_sha256,extraction_status,created_at)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)`,
      [id('pending:'+index),labId(lab),siteId(lab,index%2),actor,email('por-activar',index),
        'derivacion-simulada-'+index+'.pdf',pending,digest(pending),index%4?'text_ready':'needs_ocr',date(index%31)]);
    await audit('pending:'+index,labId(lab),actor,'pending_request_saved',null,date(index%31));
  }
}

async function retire(tx:PoolClient){
  const ids=[labId(0),labId(1)];
  const seededLabs=await tx.query<{id:string;active:boolean}>(`
    SELECT l.id,l.active FROM public.vitalia_sil_main_laboratories l
    JOIN public.vitalia_sil_main_audit a ON a.lab_id=l.id
    WHERE (l.id,a.id) IN (($1::uuid,$2::uuid),($3::uuid,$4::uuid))
      AND a.action='laboratory_created'
      AND a.details @> '{"showcase":true,"origin":"synthetic_seed"}'
    FOR UPDATE OF l`,[ids[0],id('audit:lab:0'),ids[1],id('audit:lab:1')]);
  if(seededLabs.rows.length!==ids.length){
    throw new Error('No se identificaron los dos laboratorios de evaluación.');
  }
  const outsideSeed=await tx.query<{found:boolean}>(`SELECT EXISTS(
    SELECT 1 FROM public.vitalia_sil_main_patients
     WHERE lab_id=ANY($1::uuid[]) AND patient_id<>ALL($2::uuid[])
    UNION ALL
    SELECT 1 FROM public.vitalia_sil_main_staff
     WHERE lab_id=ANY($1::uuid[]) AND account_id<>ALL($3::uuid[])
    UNION ALL
    SELECT 1 FROM public.vitalia_sil_main_pending_requests
     WHERE lab_id=ANY($1::uuid[]) AND id<>ALL($4::uuid[])
  ) AS found`,[ids,Array.from({length:20},(_,i)=>patientId(i+1)),
    operatorIndices.map(operatorId),
    Array.from({length:pendingRequests},(_,i)=>id('pending:'+(i+1)))]);
  if(outsideSeed.rows[0].found){
    throw new Error('Hay pacientes, personal o solicitudes agregados después de la carga. Revisa esos vínculos antes de archivar.');
  }
  await tx.query(`UPDATE public.vitalia_sil_main_laboratories SET active=false
    WHERE id=ANY($1::uuid[]) AND active`,[ids]);
}

export const inventoryForSeed=(tx:PoolClient)=>inspectSyntheticSeed(tx,id,email);

async function main(){
  const [confirmation,rawEmail]=process.argv.slice(2);
  const adminEmail=rawEmail?.trim().toLowerCase();
  const config=readDatabaseConfig(process.env);
  if(!['--cargar-demostracion','--archivar-demostracion','--inventariar-demostracion'].includes(confirmation) || !adminEmail || config.database!=='vitalia' ||
    process.env.VITALIA_SIL_MAIN_MODE!=='YES'){
    throw new Error('Uso en el SIL principal: [--cargar-demostracion | --archivar-demostracion | --inventariar-demostracion] correo-del-administrador-existente');
  }
  const pool=createDatabasePool(config);
  try{
    const tx=await pool.connect();
    try{
      await tx.query(confirmation==='--inventariar-demostracion'
        ? 'BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY' : 'BEGIN');
      const identity=await tx.query('SELECT current_database() AS database');
      if(identity.rows[0].database!=='vitalia')throw new Error('La base de destino debe ser vitalia.');
      await tx.query("SELECT pg_advisory_xact_lock(hashtext('vitalia-sil-demo-seed'))");
      const schema=await tx.query(`SELECT EXISTS(
        SELECT 1 FROM public.vitalia_schema_migrations WHERE version='047_sil_main_staff_sites'
      ) AS ready`);
      if(!schema.rows[0].ready)throw new Error('La carga requiere el esquema SIL 047.');
      const marker=await tx.query(`SELECT EXISTS(
        SELECT 1 FROM public.vitalia_sil_main_audit
        WHERE id=$1 AND lab_id=$2 AND action='laboratory_created'
          AND details @> '{"showcase":true,"origin":"synthetic_seed"}'
      ) AS loaded`,[id('audit:lab:0'),labId(0)]);
      if(confirmation==='--cargar-demostracion' && marker.rows[0].loaded){
        await tx.query('COMMIT');
        console.info('La demostración ya está cargada. Se conservaron sus datos y credenciales.');
        return;
      }
      const administrator=await tx.query<{id:string}>(`SELECT a.id FROM public.vitalia_accounts a
        JOIN public.vitalia_account_roles r ON r.account_id=a.id
        WHERE a.email=$1 AND r.role_code='administrador' AND r.active`,[adminEmail]);
      const admin=administrator.rows[0]?.id;
      if(!admin)throw new Error('El correo debe pertenecer a un administrador activo de Vitalia.');
      if(confirmation==='--inventariar-demostracion'){
        const inventory=await inventoryForSeed(tx);
        console.info(JSON.stringify(inventory,null,2));
        await tx.query('COMMIT');
        return;
      }
      if(confirmation==='--archivar-demostracion'){
        await retire(tx);
        await tx.query('COMMIT');
        console.info('Laboratorios de evaluación archivados. Se conservó la auditoría.');
        return;
      }
      const credentials={
        operator:randomBytes(32).toString('hex'),
        patient:randomBytes(32).toString('hex'),
      };
      await seed(tx,admin,credentials);
      await tx.query('COMMIT');
      console.info('Carga completada: 2 laboratorios, 4 sedes, 7 operadores, 20 pacientes y 100 órdenes de evaluación.');
      console.info('Operadores DEMO: '+[1,2,3].map(index=>email('operador',index)).join(', '));
      console.info('Contraseña de operador DEMO: '+credentials.operator);
      console.info('Paciente DEMO: '+email('paciente',1));
      console.info('Contraseña de paciente DEMO: '+credentials.patient);
    } catch(error){
      await tx.query('ROLLBACK');
      throw error;
    } finally {
      tx.release();
    }
  } finally {
    await pool.end();
  }
}

if(require.main===module)void main().catch(error=>{
  const message=error instanceof Error?error.message:'error de inicialización';
  console.error('Carga DEMO:',message);
  process.exitCode=1;
});
