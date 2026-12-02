import {createHash,timingSafeEqual} from 'node:crypto';
import {open,readFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import type {PoolClient} from 'pg';
import {readDatabaseConfig} from './config';
import {createDatabasePool} from './pool';
import {evaluationAccessCredentials,evaluationFixtureDocuments,readPlan,verifyEvaluationSchema} from './evaluation-047';
import {evaluationDatabase,evaluationSecrets,isEvaluationInstance,postgresVerifier} from './evaluation-047-native';
import {evaluationAccountIds} from './seed-sil-demo';
import {evaluationApi048,evaluationWorker048,grantEvaluation048Access} from './evaluation-048-access';

export const version048='048_sil_admissions_notices';
export async function readCandidate048(){
  const sql=await readFile(resolve(__dirname,'../../database/candidates',version048+'.sql'),'utf8');
  return {sql,checksum:createHash('sha256').update(sql.replace(/\r\n/g,'\n')).digest('hex')};
}

export function validateUpgradeIntent(command:string,env:NodeJS.ProcessEnv){
  if(!['--status','--apply','--credentials','--fixtures'].includes(command))throw new Error('Usa --status, --credentials, --fixtures o --apply.');
  const config=readDatabaseConfig(env);
  const instance=env.VITALIA_047_INSTANCE;
  if(env.VITALIA_RUNTIME!=='container'||env.VITALIA_SIL_MAIN_MODE!=='YES'||
    config.host!=='postgres'||config.port!==5432||config.database!==evaluationDatabase||
    config.user!=='vitalia_eval047'||!isEvaluationInstance(instance))
      throw new Error('El candidato 048 exige la identidad Docker dedicada.');
  const secrets=evaluationSecrets(env.VITALIA_047_KEY??'');
  if(!timingSafeEqual(Buffer.from(instance),Buffer.from(secrets.instance))||
    config.password!==secrets.derive('postgres'))throw new Error('Identidad o credencial de propietario inválida.');
  // Mantener la misma protección que el migrador principal. No crea copias.
  if(command==='--apply'&&(env.VITALIA_MAIN_SIL_APPLY!=='CONFIRMED_AFTER_ISOLATED_TEST'||
    !/^[a-fA-F0-9]{64}$/.test(env.VITALIA_MAIN_BACKUP_SHA256??'')||
    env.VITALIA_048_UPGRADE_PROOF!=='ACTUALIZAR_048_'+instance))
      throw new Error('Actualización bloqueada: requiere autorización explícita y respaldo verificable previo.');
  return {config,instance,derive:secrets.derive};
}

// La huella declarada debe corresponder a un archivo pg_dump -Fc existente.
// La ruta de ejecución es fija y debe montarse en solo lectura por el operador.
// Esto verifica integridad de los bytes, no la restaurabilidad ni su procedencia.
export const backupEvidencePath048='/run/vitalia/backup-047.dump';
export async function verifyBackupEvidence048(expected:string,path=backupEvidencePath048){
  if(!/^[a-fA-F0-9]{64}$/.test(expected))throw new Error('Huella de respaldo inválida.');
  const file=await open(path,'r');
  try{
    const before=await file.stat();
    if(!before.isFile()||before.size<=5)throw new Error('Archivo de respaldo inválido.');
    const header=Buffer.alloc(5);
    const {bytesRead}=await file.read(header,0,header.length,0);
    if(bytesRead!==5||header.toString('ascii')!=='PGDMP')throw new Error('Se requiere un respaldo PostgreSQL en formato custom.');
    const hash=createHash('sha256');
    for await(const chunk of file.createReadStream({start:0,autoClose:false}))hash.update(chunk);
    const after=await file.stat();
    if(before.size!==after.size||before.mtimeMs!==after.mtimeMs||
      !timingSafeEqual(hash.digest(),Buffer.from(expected,'hex')))throw new Error('Respaldo alterado o huella no coincidente.');
  }finally{await file.close();}
}

export async function verifyEvaluation048History(tx:Pick<PoolClient,'query'>,instance:string){
  if(!isEvaluationInstance(instance))throw new Error('Identidad 048 inválida.');
  const marker=(await tx.query<{instance_id:string}>('SELECT instance_id FROM public.vitalia_evaluation_047 WHERE singleton')).rows;
  if(marker.length!==1||marker[0].instance_id!==instance)throw new Error('Identidad de evaluación distinta.');
  const candidate=await readCandidate048();
  const plan=[...await readPlan(),{version:version048,...candidate}];
  const rows=(await tx.query<{version:string;checksum:string}>(
    'SELECT version,checksum FROM public.vitalia_schema_migrations ORDER BY version')).rows;
  if(rows.length!==plan.length||rows.some((row,i)=>row.version!==plan[i].version||row.checksum!==plan[i].checksum))
    throw new Error('Historial 048 incompleto o alterado.');
}

// Primitiva transaccional. El llamador debe demostrar identidad, historial 047,
// ausencia de clientes y autorización. No se aplica desde el arranque normal.
export async function installCandidate048(tx:PoolClient,instance:string,derive:(purpose:string)=>string){
  if(!isEvaluationInstance(instance))throw new Error('Identidad 048 inválida.');
  const candidate=await readCandidate048();
  const roles=[evaluationApi048,evaluationWorker048] as const;
  const collisions=await tx.query('SELECT 1 FROM pg_roles WHERE rolname=ANY($1::text[])',[roles]);
  if(collisions.rows.length)throw new Error('Existen roles 048 previos. No se modificarán.');
  await tx.query(candidate.sql);
  for(const [role,purpose] of [[evaluationApi048,'048-api'],[evaluationWorker048,'048-worker']] as const){
    const verifier=postgresVerifier(derive(purpose));
    await tx.query(`CREATE ROLE ${role} LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT
      NOREPLICATION NOBYPASSRLS PASSWORD '${verifier}'`);
    await tx.query(`COMMENT ON ROLE ${role} IS 'vitalia-eval048:${instance}'`);
  }
  await grantEvaluation048Access(tx);
  await tx.query('INSERT INTO public.vitalia_schema_migrations(version,checksum) VALUES($1,$2)',
    [version048,candidate.checksum]);
  const tables=(await tx.query<{ok:boolean}>(`SELECT
    to_regclass('public.vitalia_sil_main_pending_admissions') IS NOT NULL AND
    to_regclass('public.vitalia_sil_main_admission_audit') IS NOT NULL AND
    to_regclass('public.vitalia_sil_main_email_evidence') IS NOT NULL AND
    to_regclass('public.vitalia_sil_main_patient_profile_audit') IS NOT NULL AND
    to_regclass('public.vitalia_sil_main_publication_notices') IS NOT NULL AS ok`)).rows[0];
  if(tables?.ok!==true)throw new Error('Candidato incompleto.');
}

export async function runEvaluation048(command:string,env:NodeJS.ProcessEnv){
  const {config,instance,derive}=validateUpgradeIntent(command,env);
  // Antes de abrir una conexión con privilegios de propietario.
  if(command==='--apply')await verifyBackupEvidence048(env.VITALIA_MAIN_BACKUP_SHA256??'');
  const pool=createDatabasePool(config);
  try{
    const tx=await pool.connect();
    let broken=false;
    try{
      await tx.query(command==='--apply'?'BEGIN':'BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY');
      await tx.query("SET LOCAL lock_timeout='5s'");
      await tx.query("SELECT pg_advisory_xact_lock(hashtext('vitalia-evaluacion-047'))");
      const identity=(await tx.query<{ok:boolean}>(`SELECT current_database()=$1 AND current_user='vitalia_eval047'
        AND current_setting('server_version_num')::integer BETWEEN 160000 AND 169999
        AND EXISTS(SELECT 1 FROM pg_database d JOIN pg_roles r ON r.oid=d.datdba
          WHERE d.datname=current_database() AND r.rolname=current_user)
        AND EXISTS(SELECT 1 FROM pg_roles WHERE rolname=current_user AND rolsuper) AS ok`,[evaluationDatabase])).rows[0];
      if(identity?.ok!==true)throw new Error('La conexión no corresponde al propietario Docker de evaluación.');
      const already=(await tx.query<{ok:boolean}>(
        'SELECT EXISTS(SELECT 1 FROM public.vitalia_schema_migrations WHERE version=$1) AS ok',[version048])).rows[0]?.ok;
      if(already){
        await verifyEvaluation048History(tx,instance);
        const email=command==='--fixtures'?(await tx.query<{email:string}>(
          'SELECT email FROM public.vitalia_accounts WHERE id=$1',
          [evaluationAccountIds.longitudinalPatient])).rows[0]?.email:undefined;
        if(command==='--fixtures'&&!email)throw new Error('Falta el paciente longitudinal de evaluación.');
        await tx.query('COMMIT');
        if(command==='--fixtures'&&email)return evaluationFixtureDocuments(email);
        if(command==='--credentials')return evaluationAccessCredentials(derive);
        return {schema:48,changed:false,verified:true};
      }
      await verifyEvaluationSchema(tx,instance);
      if(command==='--credentials'||command==='--fixtures')throw new Error('La consulta exige el historial 048 verificado.');
      if(command==='--status'){
        await tx.query('COMMIT');return {schema:47,changed:false,candidate:version048};
      }
      // No cerrar conexiones ajenas. El operador detiene la aplicación antes de migrar.
      const others=(await tx.query<{count:string}>(`SELECT count(*)::text AS count
        FROM pg_stat_activity WHERE datname=current_database() AND pid<>pg_backend_pid()
          AND backend_type='client backend'`)).rows[0]?.count;
      if(others!=='0')throw new Error('Detén Vitalia y otras conexiones de la base antes de actualizar.');
      await installCandidate048(tx,instance,derive);
      await verifyEvaluation048History(tx,instance);
      await tx.query('COMMIT');return {schema:48,changed:true,verified:true};
    }catch(error){
      try{await tx.query('ROLLBACK');}catch{broken=true;}
      throw error;
    }finally{tx.release(broken);}
  }finally{await pool.end();}
}

// CLI de mantenimiento: solo la petición explícita --credentials devuelve accesos de evaluación.
if(require.main===module){
  void runEvaluation048(process.argv[2],process.env).then(result=>console.info(JSON.stringify(result)))
    .catch(()=>{
      console.error('No se completó la operación 048. Comprueba identidad, historial, respaldo, autorización, roles y conexiones. No se aplican cambios parciales.');
      process.exitCode=1;
    });
}
