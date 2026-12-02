import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';
import { z } from 'zod';
import { readdir, readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import type { PoolClient } from 'pg';
import { hashPassword } from '../auth/password';
import { readDatabaseConfig } from './config';
import { createDatabasePool } from './pool';
import { inventoryForSeed, seed, evaluationEmails, evaluationAccountIds, pdf } from './seed-sil-demo';
import { evaluationDatabase as database, evaluationSecrets, grantNativeAppAccess,
  isEvaluationInstance, nativeOwner, nativeRuntime, verifyNativeIdentity } from './evaluation-047-native';

const owner = 'vitalia_eval047';
const administratorId = 'e4047000-0000-4000-8000-000000000047';
const administratorEmail = 'administracion@evaluacion.example.invalid';
// Credenciales determinísticas exclusivamente para las identidades de evaluación.
export function evaluationAccessCredentials(derive:(purpose:string)=>string){
  return {
    administrador:{email:administratorEmail,password:derive('administrator'),mode:'administrador'},
    operador:{email:evaluationEmails.reviewer,password:derive('operator'),mode:'operador_laboratorio'},
    operadorBahia:{email:evaluationEmails.secondaryReviewer,password:derive('operator'),mode:'operador_laboratorio'},
    paciente:{email:evaluationEmails.longitudinalPatient,password:derive('patient'),mode:'paciente'},
  };
}
export function evaluationFixtureDocuments(currentFixturePatientEmail:string) {
  const date = new Date().toISOString().slice(0,10);
  const series = randomBytes(8).toString('hex');
  return {
    'solicitud-evaluacion.pdf':pdf([
      'Solicitud ficticia para uso academico',
      'Serie academica: '+series,
      'Paciente: Francisca Valenzuela',
      'Correo: '+currentFixturePatientEmail,
      'Profesional solicitante: Profesionista Ficticia',
      'Fecha de solicitud: '+date,
      'Glicemia',
    ]).toString('base64'),
    'informe-evaluacion.pdf':pdf([
      'Informe ficticio para uso academico',
      'Serie academica: '+series,
      'Paciente: Francisca Valenzuela',
      'Fecha: '+date,
      'Glucosa: 98.4 mg/dL',
      'Autorizacion externa ficticia: AUT-EVAL-047',
    ]).toString('base64'),
  };
}

const table = 'public.vitalia_evaluation_047';
const migrationPath = resolve(__dirname, '../../database/migrations');

const checksum = (sql: string) =>
  createHash('sha256').update(sql.replace(/\r\n/g, '\n')).digest('hex');

export async function readPlan() {
  const filenames = (await readdir(migrationPath)).filter(name =>
    /^\d{3}_[a-z_]+\.sql$/.test(name)).sort();
  const numbers = Array.from({length:47}, (_, i) => i + 1)
    .filter(number => number < 33 || number > 37);
  return Promise.all(numbers.map(async number => {
    const matches = filenames.filter(name => Number(name.slice(0, 3)) === number);
    if (matches.length !== 1) throw new Error('Migración ausente o duplicada: '+number);
    const filename = matches[0];
    const sql = await readFile(resolve(migrationPath, filename), 'utf8');
    return {version:filename.slice(0, -4), sql, checksum:checksum(sql)};
  }));
}

async function verifyHistory(tx: PoolClient, plan: Awaited<ReturnType<typeof readPlan>>) {
  const rows = (await tx.query<{version:string;checksum:string}>(
    'SELECT version,checksum FROM public.vitalia_schema_migrations ORDER BY version')).rows;
  if (rows.length !== plan.length || plan.some((entry, i) =>
    rows[i].version !== entry.version || rows[i].checksum !== entry.checksum)) {
    throw new Error('El historial de la evaluación no coincide con las migraciones 001–032 y 038–047.');
  }
}

export async function verifyEvaluationSchema(tx: PoolClient, instance: string) {
  if (!isEvaluationInstance(instance)) throw new Error('Identidad de evaluación inválida.');
  const stored = (await tx.query<{ instance_id: string }>(
    `SELECT instance_id FROM ${table} WHERE singleton`)).rows;
  if (stored.length !== 1 || stored[0].instance_id !== instance) {
    throw new Error('La base pertenece a otra instalación de evaluación.');
  }
  await verifyHistory(tx, await readPlan());
}

const accessRecord = z.object({
  email:z.email().max(254).transform(email=>email.trim().toLowerCase()),
  password:z.string().min(12).max(128),
}).strict();
const customAccessSchema = z.object({
  administrador:accessRecord,
  operador:accessRecord,
  paciente:accessRecord,
}).strict().refine(value=>new Set([
  value.administrador.email,value.operador.email,value.paciente.email,
]).size===3);

export function validateEvaluationAccess(input:unknown){
  const parsed=customAccessSchema.safeParse(input);
  if(!parsed.success) throw new Error('Indica tres correos distintos y contraseñas de al menos 12 caracteres.');
  return parsed.data;
}


// Reconstruir únicamente la base 047 ya identificada por su marca privada.
// Este procedimiento elimina todos los datos 047 existentes, no los de 046.
function legacySeedId(key:string) {
  const h=createHash('sha256').update('vitalia-showcase-v1:'+key).digest('hex');
  return [h.slice(0,8),h.slice(8,12),'4'+h.slice(13,16),
    '8'+h.slice(17,20),h.slice(20,32)].join('-');
}
function currentSeedId(key:string) {
  const h=createHash('sha256').update('vitalia-showcase-v2:'+key).digest('hex');
  return [h.slice(0,8),h.slice(8,12),'4'+h.slice(13,16),
    '8'+h.slice(17,20),h.slice(20,32)].join('-');
}

async function initializeEvaluation(tx:PoolClient,plan:Awaited<ReturnType<typeof readPlan>>,
  instance:string,passwords:{administrator:string;operator:string;patient:string},native:boolean) {
  await tx.query(`CREATE TABLE public.vitalia_schema_migrations (
    version text PRIMARY KEY, checksum text NOT NULL, applied_at timestamptz NOT NULL DEFAULT now())`);
  for (const entry of plan) {
    await tx.query(entry.sql);
    await tx.query('INSERT INTO public.vitalia_schema_migrations(version,checksum) VALUES($1,$2)',
      [entry.version,entry.checksum]);
  }
  await tx.query(`CREATE TABLE ${table} (
    singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
    instance_id text NOT NULL CHECK(length(instance_id)=32))`);
  await tx.query(`INSERT INTO ${table}(instance_id) VALUES($1)`,[instance]);
  await tx.query(`INSERT INTO public.vitalia_accounts(id,email,password_hash,role_code)
    VALUES($1,$2,$3,'administrador')`,[administratorId,administratorEmail,await hashPassword(passwords.administrator)]);
  await seed(tx,administratorId,passwords);
  if(native)await grantNativeAppAccess(tx);
}

async function verifyResetBoundary(tx:PoolClient,instance:string,
  plan:Awaited<ReturnType<typeof readPlan>>) {
  const marker=await tx.query<{instance_id:string}>(`SELECT instance_id FROM ${table} WHERE singleton`);
  if(marker.rows.length!==1||marker.rows[0].instance_id!==instance) {
    throw new Error('La base 047 pertenece a otra instalación. No se borró ningún registro.');
  }
  await verifyHistory(tx,plan);
  const otherSchemas=await tx.query<{count:number}>(`SELECT count(*)::int AS count
    FROM pg_namespace WHERE nspname NOT IN ('public','information_schema')
      AND left(nspname,3)<>'pg_'`);
  if(otherSchemas.rows[0].count!==0) {
    throw new Error('La base contiene esquemas adicionales. No se reemplazó el escenario.');
  }
  const active=await tx.query<{count:number}>(`SELECT count(*)::int AS count FROM pg_stat_activity
    WHERE datname=current_database() AND pid<>pg_backend_pid() AND backend_type='client backend'`);
  if(active.rows[0].count!==0) {
    throw new Error('Hay otras conexiones activas en 047. Detén la aplicación de evaluación antes de reconstruir.');
  }
  const ids=[legacySeedId('lab:0'),legacySeedId('audit:lab:0'),
    legacySeedId('lab:1'),legacySeedId('audit:lab:1'),
    currentSeedId('lab:0'),currentSeedId('audit:lab:0'),
    currentSeedId('lab:1'),currentSeedId('audit:lab:1')];
  const provenance=await tx.query<{n:number}>(`SELECT count(*)::int AS n FROM public.vitalia_sil_main_audit
    WHERE (lab_id,id) IN (($1::uuid,$2::uuid),($3::uuid,$4::uuid),
                          ($5::uuid,$6::uuid),($7::uuid,$8::uuid))
      AND action='laboratory_created'
      AND details='{"showcase":true,"origin":"synthetic_seed"}'::jsonb`,ids);
  if(provenance.rows[0].n!==2) {
    throw new Error('No se pudo demostrar el origen de la carga sintética 047. No se borró ningún registro.');
  }
}

export async function runEvaluation(command: string, env: NodeJS.ProcessEnv, input?: unknown) {
  const config = readDatabaseConfig(env);
  const key = env.VITALIA_047_KEY ?? '';
  const instance = env.VITALIA_047_INSTANCE ?? '';
  const native = env.VITALIA_RUNTIME === nativeRuntime;
  const expectedRole = native ? nativeOwner : owner;
  const validTarget = native ? config.host === '127.0.0.1'
    : env.VITALIA_RUNTIME === 'container' && config.host === 'postgres' && config.port === 5432;
  if (!['--prepare', '--status', '--credentials', '--fixtures', '--custom-credentials', '--replace-scenario'].includes(command) ||
      (command==='--custom-credentials' && native) ||
      env.VITALIA_SIL_MAIN_MODE !== 'YES' || !validTarget ||
      config.database !== database || config.user !== expectedRole || !isEvaluationInstance(instance)) {
    throw new Error('Se requiere la configuración dedicada de Vitalia evaluación 047.');
  }
  if (command==='--replace-scenario' &&
      env.VITALIA_047_RESET_PROOF!=='REEMPLAZAR_047_'+instance) {
    throw new Error('La reconstrucción requiere confirmación explícita para esta instalación 047.');
  }
  const { instance: marker, derive } = evaluationSecrets(key);
  if (!timingSafeEqual(Buffer.from(marker), Buffer.from(instance))) {
    throw new Error('La identidad de la instalación no coincide.');
  }
  if (config.password !== derive(native ? 'native-owner' : 'postgres')) {
    throw new Error('La credencial de PostgreSQL no coincide con la instalación.');
  }
  const passwords = {
    administrator:derive('administrator'), operator:derive('operator'), patient:derive('patient'),
  };
  const customAccess=command==='--custom-credentials' ? validateEvaluationAccess(input) : null;
  const plan = await readPlan();
  const pool = createDatabasePool(config);
  try {
    const tx = await pool.connect();
    try {
      await tx.query(['--prepare','--custom-credentials','--replace-scenario'].includes(command) ? 'BEGIN' : 'BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY');
      await tx.query("SET LOCAL lock_timeout = '5s'");
      await tx.query("SELECT pg_advisory_xact_lock(hashtext('vitalia-evaluacion-047'))");
      if (native) await verifyNativeIdentity(tx, instance, nativeOwner);
      const info = (await tx.query<{name:string;actor:string;marker:string|null;empty:boolean}>(`SELECT
        current_database() AS name,current_user AS actor,to_regclass($1) AS marker,
        NOT EXISTS (SELECT FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
          WHERE n.nspname NOT IN ('pg_catalog','information_schema')
            AND left(n.nspname,3)<>'pg_') AS empty`, [table])).rows[0];
      if (info.name !== database || info.actor !== expectedRole) {
        throw new Error('Conexión de PostgreSQL fuera del entorno de evaluación.');
      }
      if(command==='--replace-scenario') {
        if(!info.marker)throw new Error('El escenario 047 no existe. Ejecuta Preparar, no reconstruir.');
        await verifyResetBoundary(tx,instance,plan);
        // DROP/CREATE y la carga nueva ocurren en UNA transacción. Cualquier error
        // revierte todo, incluida la carga anterior y su auditoría.
        await tx.query('DROP SCHEMA public CASCADE');
        await tx.query('CREATE SCHEMA public');
        await initializeEvaluation(tx,plan,instance,passwords,native);
      } else if (!info.marker) {
        if (command !== '--prepare' || !info.empty) throw new Error('La base no está vacía o no tiene la marca de evaluación.');
        await initializeEvaluation(tx,plan,instance,passwords,native);
      } else {
        const stored = (await tx.query<{instance_id:string}>(`SELECT instance_id FROM ${table}`)).rows;
        if (stored.length !== 1 || stored[0].instance_id !== instance) {
          throw new Error('La base pertenece a otra instalación de evaluación.');
        }
      }
      await verifyHistory(tx,plan);
      const inventory=await inventoryForSeed(tx);
      const missing=inventory.inventory.filter(item=>item.matched!==item.expected);
      if (!inventory.originVerified || missing.length > 0) {
        if (!inventory.originVerified) throw new Error(
          'La instalación 047 contiene un escenario anterior o una carga de origen no verificable. '+
          'Se conservaron todos sus registros; no se actualiza ni elimina automáticamente. '+
          'Para utilizar el inventario 047 compacto, prepara una instalación dedicada vacía y verificada.');
        throw new Error('Faltan registros originales de evaluación. Revisa el inventario: '+
          missing.map(item=>item.table).join(', '));
      }
      if (customAccess) {
        const targets=[
          {id:administratorId,role:'administrador',...customAccess.administrador},
          {id:evaluationAccountIds.reviewer,role:'operador_laboratorio',...customAccess.operador},
          {id:evaluationAccountIds.longitudinalPatient,role:'paciente',...customAccess.paciente},
        ];
        const ids=targets.map(item=>item.id);
        const actual=await tx.query<{id:string;role_code:string;active:boolean}>(`
          SELECT a.id,a.role_code,EXISTS(
            SELECT 1 FROM public.vitalia_account_roles r
            WHERE r.account_id=a.id AND r.role_code=a.role_code AND r.active
          ) AS active
          FROM public.vitalia_accounts a WHERE a.id=ANY($1::uuid[])
          FOR UPDATE OF a`,[ids]);
        if (actual.rows.length!==3 || targets.some(item=>!actual.rows.some(
          row=>row.id===item.id && row.role_code===item.role && row.active))) {
          throw new Error('No coinciden las tres identidades y roles originales de evaluación.');
        }
        const duplicates=await tx.query(
          `SELECT 1 FROM public.vitalia_accounts
           WHERE email=ANY($1::text[]) AND id<>ALL($2::uuid[]) LIMIT 1`,
          [targets.map(item=>item.email),ids]);
        if(duplicates.rows.length) throw new Error('Un correo ya pertenece a otra cuenta. No se modificó ningún usuario.');
        for (const item of targets) {
          const hash=await hashPassword(item.password);
          const changed=await tx.query(
            `UPDATE public.vitalia_accounts
             SET email=$1,password_hash=$2
             WHERE id=$3 AND role_code=$4 RETURNING id`,
            [item.email,hash,item.id,item.role]);
          if(changed.rowCount!==1) throw new Error('No se pudo actualizar la cuenta de evaluación.');
        }
      }
      const currentFixturePatientEmail = command==='--fixtures'
        ? (await tx.query<{email:string}>(
            'SELECT email FROM public.vitalia_accounts WHERE id=$1',
            [evaluationAccountIds.longitudinalPatient])).rows[0]?.email
        : null;
      if(command==='--fixtures' && !currentFixturePatientEmail) {
        throw new Error('No existe el paciente longitudinal de evaluación.');
      }
      await tx.query('SET CONSTRAINTS ALL IMMEDIATE');
      await tx.query('COMMIT');
      if (command === '--fixtures' && currentFixturePatientEmail) return evaluationFixtureDocuments(currentFixturePatientEmail);
      return command === '--custom-credentials' ? {personalized:true,accounts:3} : command === '--credentials' 
        ? evaluationAccessCredentials(derive)
        : {schema:47, migrations:plan.length, ...inventory};
    } catch (error) {
      await tx.query('ROLLBACK');
      throw error;
    } finally {
      tx.release();
    }
  } finally {
    await pool.end();
  }
}

async function readPersonalizationFromStdin() {
  let encoded='';
  for await (const chunk of process.stdin) {
    encoded+=String(chunk);
    if(encoded.length>16000) throw new Error('Entrada de credenciales demasiado extensa.');
  }
  try {
    return JSON.parse(Buffer.from(encoded.trim(),'base64').toString('utf8')) as unknown;
  } catch {
    throw new Error('No se pudo interpretar la configuración local de accesos.');
  }
}

if (require.main === module) {
  const command=process.argv[2];
  void (async()=>{
    const input=command==='--custom-credentials' ? await readPersonalizationFromStdin() : undefined;
    return runEvaluation(command,process.env,input);
  })().then(result=>console.info(JSON.stringify(result,null,2)))
    .catch(error=>{
      console.error(error instanceof Error ? error.message : 'Falló la verificación de evaluación 047.');
      process.exitCode=1;
    });
}
