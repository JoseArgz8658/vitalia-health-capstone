import {readFile,readdir} from 'node:fs/promises';
import {resolve} from 'node:path';
import {createHash} from 'node:crypto';
import {type PoolClient} from 'pg';
import {readDatabaseConfig} from './config';
import {createDatabasePool} from './pool';
import {silMainRehearsedPlan} from './sil-migration-policy';

const old012='012_preliminary_assistant';
const newer012='012_profiles_locations';
const foundation='038_sil_main_postanalytical';
const reviewName='039_sil_main_operator_review';
const clinicalName='040_sil_main_clinical_access';
const referralsName='041_sil_main_pending_referrals';
const closureName='042_sil_main_pending_closure';
const membershipName='043_sil_main_operator_membership';
const inviteName='044_sil_main_operator_invite_revocation';
const linkName='045_sil_main_patient_link_codes';
const sitesName='046_sil_main_laboratory_sites';
const finalName='047_sil_main_staff_sites';
const sha=(sql:string)=>createHash('sha256')
  .update(sql.replace(/\r\n/g,'\n')).digest('hex');

async function main(){
  const args=process.argv.slice(2);
  const rehearse046=args.length===1&&args[0]==='--rehearse-to-046';
  const rehearse=rehearse046||(args.length===1&&args[0]==='--rehearse');
  const targetVersion=rehearse046?sitesName:finalName;
  const apply=args.length===1&&args[0]==='--apply';
  const status=args.length===1&&args[0]==='--status';
  if(!apply&&!status&&!rehearse){
    console.error('Uso: node dist/database/migrate-main-sil.js --status|--apply|--rehearse|--rehearse-to-046');
    process.exitCode=1;return;
  }
  const config=readDatabaseConfig(process.env);
  const expectedDatabase=rehearse?'vitalia_restored':'vitalia';
  if(config.database!==expectedDatabase ||
    process.env.VITALIA_SIL_DEMO==='YES' ||
    process.env.VITALIA_SIL_PORTAL_MIGRATION_DEMO==='YES'){
    console.error('BLOQUEADO: la base no corresponde al modo de migración solicitado.');
    process.exitCode=1;return;
  }
  if(rehearse &&
    (process.env.VITALIA_ISOLATED_REHEARSAL!=='YES' ||
     process.env.PGHOST!=='127.0.0.1' || config.user!=='vitalia_restore')){
    console.error('BLOQUEADO: el ensayo requiere una copia temporal y conexión loopback explícita.');
    process.exitCode=1;return;
  }
  if(apply &&
    (process.env.VITALIA_MAIN_SIL_APPLY!=='CONFIRMED_AFTER_ISOLATED_TEST' ||
     !/^[a-fA-F0-9]{64}$/.test(process.env.VITALIA_MAIN_BACKUP_SHA256??''))){
    console.error('BLOQUEADO: se exige respaldo verificable y aprobación de migración.');
    process.exitCode=1;return;
  }
  const directory=resolve(__dirname,'../../database/migrations');
  const files=(await readdir(directory)).filter(file=>/^\d{3}_[a-z_]+\.sql$/.test(file));
  const plan=[...silMainRehearsedPlan(files),foundation+'.sql',reviewName+'.sql',
    clinicalName+'.sql',referralsName+'.sql',closureName+'.sql',membershipName+'.sql',inviteName+'.sql',linkName+'.sql',sitesName+'.sql',...(rehearse046?[]:[finalName+'.sql'])];
  const expectedCount=12+plan.length;
  if(!plan.every(file=>files.includes(file)))throw new Error('Faltan migraciones del SIL principal.');
  const allFiles=[
    ...files.filter(file=>/^0(?:0[1-9]|1[01])_/.test(file)),
    ...plan,
  ];
  const code=new Map<string,string>();
  for(const file of allFiles) {
    const version=file.slice(0,-4);
    code.set(version,await readFile(resolve(directory,file),'utf8'));
  }

  const pool=createDatabasePool(config);
  const client=await pool.connect();
  let broken=false;
  try{
    await client.query(status?'BEGIN READ ONLY':'BEGIN');
    await client.query("SET LOCAL lock_timeout = '5s'");
    await client.query(
      'SELECT pg_advisory_xact_lock(hashtext($1))',['vitalia-health-migrations']);
    const db=await client.query<{database:string;isolated:boolean}>(
      `SELECT current_database() AS database,
        current_user='vitalia_restore' AND inet_server_addr()='127.0.0.1'::inet AS isolated`);
    if(db.rows[0]?.database!==expectedDatabase || (rehearse && db.rows[0].isolated!==true)){
      throw new Error('La conexión no corresponde a la base solicitada.');
    }
    const history=await client.query<{version:string;checksum:string}>(
      'SELECT version,checksum FROM public.vitalia_schema_migrations ORDER BY version');
    const ledger=new Map(history.rows.map(row=>[row.version,row.checksum]));
    for(const [version,sql] of code){
      if(Number(version.slice(0,3))<=11 && ledger.get(version)!==sha(sql)){
        throw new Error('Checksum histórico no coincide: '+version);
      }
    }
    if(!ledger.has(old012)|| !/^[a-f0-9]{64}$/.test(ledger.get(old012)??'')){
      throw new Error('Historial 012 original no coincide.');
    }
    if([...ledger.keys()].some(v=>/^03[3-7]_/.test(v))){
      throw new Error('Migraciones DEMO 033-037 detectadas: operación bloqueada.');
    }
    const legacySchema=await client.query<{ok:boolean}>(
      `SELECT EXISTS(SELECT 1 FROM information_schema.columns
        WHERE table_schema='public'
        AND table_name='vitalia_exam_assistant_threads'
        AND column_name='processing_id' AND data_type='uuid')
        AND EXISTS(SELECT 1 FROM information_schema.columns
        WHERE table_schema='public'
        AND table_name='vitalia_exam_assistant_threads'
        AND column_name='review_id' AND is_nullable='YES') AS ok`);
    if(legacySchema.rows[0]?.ok!==true)
      throw new Error('Esquema legado de asistente 012 incompatible.');

    const already=ledger.has(targetVersion);
    if(already){
      for(const version of plan.map(name=>name.slice(0,-4))){
        if(ledger.get(version)!==sha(code.get(version)!)){
          throw new Error('Migración aplicada con huella inesperada: '+version);
        }
      }
      if(history.rows.length!==expectedCount)throw new Error('Historial SIL inesperado.');
      console.info('SIL principal '+targetVersion+' verificado por historial y huellas. Sin cambios.');
      await client.query('COMMIT');
      return;
    }
    // Cada actualización incremental verifica todo el prefijo aplicado.
    const baseline=[reviewName,clinicalName,referralsName,closureName,membershipName,inviteName,linkName,sitesName]
      .reverse().find(version=>ledger.has(version));
    if(baseline){
      if(rehearse046)throw new Error('El ensayo hasta 046 exige una base legada de prueba.');
      const previousLength=plan.indexOf(baseline+'.sql')+1;
      const previous=plan.slice(0,previousLength).map(file=>file.slice(0,-4));
      if(history.rows.length!==12+previousLength ||
        previous.some(version=>ledger.get(version)!==sha(code.get(version)!))){
        throw new Error('Historial previo incompleto o alterado: '+baseline);
      }
      if(status){
        console.info('Historial y huellas verificados hasta '+baseline+'. Solo lectura.');
        console.info('Pendientes: '+plan.slice(previousLength).join(', '));
        await client.query('COMMIT');
        return;
      }
      if(baseline===sitesName){
        await client.query(`LOCK TABLE public.vitalia_sil_main_staff,
          public.vitalia_sil_main_operator_invites IN ACCESS EXCLUSIVE MODE`);
        await client.query(`CREATE TEMP TABLE _sil_046_staff ON COMMIT DROP AS
          SELECT to_jsonb(t) AS row FROM public.vitalia_sil_main_staff t`);
        await client.query(`CREATE TEMP TABLE _sil_046_invites ON COMMIT DROP AS
          SELECT to_jsonb(t) AS row FROM public.vitalia_sil_main_operator_invites t`);
      }
      for(const file of plan.slice(previousLength)){
        const version=file.slice(0,-4);
        const sql=code.get(version)!;
        await client.query(sql);
        await client.query(
          'INSERT INTO public.vitalia_schema_migrations(version,checksum) VALUES($1,$2)',
          [version,sha(sql)]);
      }
      if(baseline===sitesName){
        const verification=await client.query<{ok:boolean}>(`WITH
          staff AS (SELECT to_jsonb(t)-'site_access_mode' AS row
            FROM public.vitalia_sil_main_staff t WHERE site_access_mode='all'),
          invites AS (SELECT to_jsonb(t)-'site_access_mode'-'site_ids' AS row
            FROM public.vitalia_sil_main_operator_invites t
            WHERE site_access_mode='all' AND cardinality(site_ids)=0)
          SELECT NOT EXISTS((TABLE _sil_046_staff EXCEPT ALL TABLE staff)
            UNION ALL (TABLE staff EXCEPT ALL TABLE _sil_046_staff)
            UNION ALL (TABLE _sil_046_invites EXCEPT ALL TABLE invites)
            UNION ALL (TABLE invites EXCEPT ALL TABLE _sil_046_invites))
            AND NOT EXISTS(SELECT 1 FROM public.vitalia_sil_main_staff_sites) AS ok`);
        if(!verification.rows[0].ok)
          throw new Error('El salto 046 → 047 modificó membresías o invitaciones históricas.');
      }
      await client.query('COMMIT');
      console.info('SIL principal actualizado desde '+baseline+' hasta '+finalName+'.');
      return;
    }
    if(history.rows.length!==12 ||
      [...plan].some(file=>ledger.has(file.slice(0,-4))) ||
      [...ledger.keys()].some(v=>/^01[3-9]_|^02[0-9]_|^03[0-2]_/.test(v))){
      throw new Error('Historial parcial o inesperado. No se puede aplicar automáticamente.');
    }

    if(status){
      console.info('Historial legado verificado. El plan principal todavía está pendiente.');
      await client.query('COMMIT');
      return;
    }

    // Capturar en tablas TEMPORALES las filas históricas (no se imprimen).
    // Un UPDATE/DELETE inadvertido provoca ROLLBACK de toda la migración.
    await client.query(`CREATE TEMP TABLE _sil_original_rows
      (relation text NOT NULL,snapshot jsonb NOT NULL) ON COMMIT DROP`);
    const relations=await client.query<{tablename:string}>(
      `SELECT tablename FROM pg_tables
       WHERE schemaname='public' AND left(tablename,8)='vitalia_'
         AND tablename NOT IN('vitalia_schema_migrations','vitalia_sessions')
       ORDER BY tablename`);
    for(const row of relations.rows) {
      const name=row.tablename;
      if(!/^vitalia_[a-z_]+$/.test(name))throw new Error('Nombre de tabla inválido.');
      await client.query(
        `INSERT INTO _sil_original_rows
         SELECT $1,to_jsonb(t) FROM public."${name}" t`,[name]);
    }
    await client.query(`INSERT INTO _sil_original_rows
      VALUES('vitalia_roles','{"code":"operador_laboratorio"}'::jsonb),
            ('vitalia_roles','{"code":"validador_laboratorio"}'::jsonb)`);
    await client.query(`CREATE TEMP TABLE _sil_original_sessions ON COMMIT DROP AS
      SELECT to_jsonb(s)||jsonb_build_object('active_role',a.role_code) AS snapshot
      FROM public.vitalia_sessions s
      JOIN public.vitalia_accounts a ON a.id=s.account_id`);

    // Cada una se ejecuta dentro de la MISMA transacción PostgreSQL;
    // no permitir estados parcialmente actualizados en Vitalia principal.
    for(const file of plan){
      const version=file.slice(0,-4);
      const sql=code.get(version)!;
      await client.query(sql);
      await client.query(
        'INSERT INTO public.vitalia_schema_migrations(version,checksum) VALUES($1,$2)',
        [version,sha(sql)]);
      console.info('Migración ejecutada en transacción: '+version);
    }
    await client.query('SET CONSTRAINTS ALL IMMEDIATE');
    for(const row of relations.rows){
      const name=row.tablename;
      const data=await client.query<{changed:boolean}>(
        `WITH before_rows AS (
           SELECT snapshot FROM _sil_original_rows WHERE relation=$1
         ),after_rows AS(
           SELECT CASE WHEN $1='vitalia_documents'
              AND to_jsonb(t)->'care_flow'='false'::jsonb
             THEN to_jsonb(t)-'care_flow' ELSE to_jsonb(t) END AS snapshot
           FROM public."${name}" t
         )
         SELECT EXISTS(
           (TABLE before_rows EXCEPT ALL TABLE after_rows)
           UNION ALL
           (TABLE after_rows EXCEPT ALL TABLE before_rows)
         ) AS changed`,[name]);
      if(data.rows[0]?.changed!==false){
        throw new Error('Datos históricos alterados en: '+name);
      }
    }
    const sessions=await client.query<{changed:boolean}>(
      `SELECT EXISTS(
        (SELECT snapshot FROM _sil_original_sessions
         EXCEPT ALL SELECT to_jsonb(s) FROM public.vitalia_sessions s)
        UNION ALL
        (SELECT to_jsonb(s) FROM public.vitalia_sessions s
         EXCEPT ALL SELECT snapshot FROM _sil_original_sessions)
       ) AS changed`);
    if(sessions.rows[0]?.changed!==false)
      throw new Error('Sesiones originales alteradas.');
    const verified=await client.query<{ok:boolean}>(
      `SELECT
        (SELECT count(*)=$3 FROM public.vitalia_schema_migrations)
        AND EXISTS(SELECT 1 FROM public.vitalia_schema_migrations
          WHERE version='012_preliminary_assistant')
        AND EXISTS(SELECT 1 FROM public.vitalia_schema_migrations
          WHERE version='012_profiles_locations')
        AND EXISTS(SELECT 1 FROM public.vitalia_schema_migrations
          WHERE version=$1)
        AND EXISTS(SELECT 1 FROM public.vitalia_schema_migrations WHERE version=$2)
        AND NOT EXISTS (
          (SELECT id,role_code FROM public.vitalia_accounts
           EXCEPT ALL SELECT account_id,role_code FROM public.vitalia_account_roles)
          UNION ALL
          (SELECT account_id,role_code FROM public.vitalia_account_roles
           EXCEPT ALL SELECT id,role_code FROM public.vitalia_accounts)
        )
        AND to_regclass('public.vitalia_sil_main_result_sets') IS NOT NULL
        AS ok`,[foundation,targetVersion,expectedCount]);
    if(verified.rows[0]?.ok!==true)throw new Error('Estado final inválido.');
    await client.query('COMMIT');
    console.info(rehearse
      ?'SIL PRINCIPAL ENSAYADO EN COPIA AISLADA hasta '+targetVersion+'. Migraciones: '+expectedCount+'.'
      :'SIL principal migrado 012–032 + 038–047; DEMO 033–037 omitida.');
    console.info('Historial, cuentas y sesiones originales preservados.');
  }catch(error){
    try{await client.query('ROLLBACK');}catch{broken=true;}
    process.exitCode=1;
    console.error('MIGRACIÓN NO COMPLETADA: transacción revertida o abortada.');
    console.error(error instanceof Error?error.message:'Error inesperado.');
  }finally{
    client.release(broken);
    await pool.end();
  }
}
void main().catch(()=>{
  process.exitCode=1;
  console.error('No se pudo planificar el SIL principal.');
});
