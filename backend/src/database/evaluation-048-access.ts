import type {PoolClient,Pool} from 'pg';
import {grantNativeAppAccess} from './evaluation-047-native';
export const evaluationApi048='vitalia_eval048_api';
export const evaluationWorker048='vitalia_eval048_worker';
type Queryable=Pick<Pool,'query'>;

// Roles dedicados, sin herencia, pertenencia, propiedad ni privilegios globales.
export async function verifyEvaluation048Role(db:Queryable,role:typeof evaluationApi048|typeof evaluationWorker048){
  const result=await db.query<{ok:boolean}>(`SELECT current_user=$1
    AND NOT (r.rolsuper OR r.rolcreatedb OR r.rolcreaterole OR r.rolreplication OR r.rolbypassrls OR r.rolinherit)
    AND NOT EXISTS(SELECT 1 FROM pg_auth_members WHERE member=r.oid)
    AND NOT has_schema_privilege(current_user,'public','CREATE')
    AND NOT has_database_privilege(current_user,current_database(),'CREATE')
    AND NOT has_database_privilege(current_user,current_database(),'TEMP')
    AND NOT EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
      WHERE n.nspname='public' AND c.relowner=r.oid)
    AND NOT EXISTS(SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proowner=r.oid) AS ok
    FROM pg_roles r WHERE r.rolname=current_user`,[role]);
  if(result.rows[0]?.ok!==true)throw new Error('Rol 048 no cumple restricciones de ejecución.');
}

// Ejecutar como propietario durante la migración controlada. No crea roles,
// no cambia credenciales, no altera filas y no se invoca automáticamente.
export async function grantEvaluation048Access(tx:PoolClient){
  const roles=await tx.query<{rolname:string;restricted:boolean}>(`SELECT rolname,
    rolcanlogin AND NOT (rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls OR rolinherit)
    AND NOT EXISTS(SELECT 1 FROM pg_auth_members WHERE member=pg_roles.oid) AS restricted
    FROM pg_roles WHERE rolname=ANY($1::text[])`,[[evaluationApi048,evaluationWorker048]]);
  if(roles.rows.length!==2||roles.rows.some(r=>!r.restricted))throw new Error('Roles 048 ausentes o inseguros.');
  // No otorgar permisos a PUBLIC; conservar propietario y credenciales históricas.
  const db=(await tx.query<{name:string}>('SELECT current_database() AS name')).rows[0].name;
  if(!['vitalia_evaluacion_047','vitalia_restored'].includes(db))throw new Error('Base 048 fuera de alcance.');
  await tx.query(`REVOKE CREATE,TEMPORARY ON DATABASE "${db}" FROM PUBLIC`);
  await tx.query('REVOKE CREATE ON SCHEMA public FROM PUBLIC');
  await tx.query(`GRANT CONNECT ON DATABASE "${db}" TO ${evaluationApi048},${evaluationWorker048}`);
  await grantNativeAppAccess(tx,evaluationApi048);
  const marker=(await tx.query<{exists:boolean}>("SELECT to_regclass('public.vitalia_evaluation_047') IS NOT NULL AS exists")).rows[0].exists;
  if(marker)await tx.query(`GRANT SELECT ON public.vitalia_evaluation_047 TO ${evaluationApi048}`);
  await tx.query(`GRANT SELECT,INSERT,UPDATE ON public.vitalia_sil_main_pending_admissions,
    public.vitalia_sil_main_email_evidence TO ${evaluationApi048}`);
  await tx.query(`GRANT INSERT ON public.vitalia_sil_main_patient_profile_audit TO ${evaluationApi048}`);
  await tx.query(`GRANT SELECT,INSERT ON public.vitalia_sil_main_admission_audit,
    public.vitalia_sil_main_publication_notices TO ${evaluationApi048}`);
  await tx.query(`GRANT EXECUTE ON FUNCTION public.vitalia_sil_main_enqueue_notice(uuid) TO ${evaluationApi048}`);
  await tx.query(`GRANT USAGE ON SCHEMA public TO ${evaluationWorker048}`);
  // Solo metadatos necesarios para verificar la identidad y las huellas al arrancar.
  await tx.query(`GRANT SELECT ON public.vitalia_schema_migrations TO ${evaluationWorker048}`);
  if(marker)await tx.query(`GRANT SELECT ON public.vitalia_evaluation_047 TO ${evaluationWorker048}`);
  await tx.query(`GRANT SELECT,UPDATE ON public.vitalia_sil_main_publication_notices TO ${evaluationWorker048}`);
  await tx.query(`GRANT EXECUTE ON FUNCTION public.vitalia_sil_main_claim_notices(integer),
    public.vitalia_sil_main_settle_notice(uuid,uuid,text) TO ${evaluationWorker048}`);
  // Solo columnas necesarias para revalidar elegibilidad, nunca PDF ni hash.
  for(const [table,columns] of [
    ['sil_main_reports','id,order_id,lab_id,patient_id,published_at'],
    ['sil_main_orders','id,lab_id,patient_id,status'],
    ['accounts','id,email'],
    ['account_roles','account_id,role_code,active'],
    ['sil_main_patients','lab_id,patient_id,active'],
    ['sil_main_laboratories','id,active'],
    ['sil_main_email_evidence','account_id,email,revoked_at'],
  ])await tx.query(`GRANT SELECT (${columns}) ON public.vitalia_${table} TO ${evaluationWorker048}`);
}
