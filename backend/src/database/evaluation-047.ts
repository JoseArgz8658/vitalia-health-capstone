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
const table = 'public.vitalia_evaluation_047';
const migrationPath = resolve(__dirname, '../../database/migrations');

const checksum = (sql: string) =>
  createHash('sha256').update(sql.replace(/\r\n/g, '\n')).digest('hex');

async function readPlan() {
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

export async function runEvaluation(command: string, env: NodeJS.ProcessEnv, input?: unknown) {
  const config = readDatabaseConfig(env);
  const key = env.VITALIA_047_KEY ?? '';
  const instance = env.VITALIA_047_INSTANCE ?? '';
  const native = env.VITALIA_RUNTIME === nativeRuntime;
  const expectedRole = native ? nativeOwner : owner;
  const validTarget = native ? config.host === '127.0.0.1'
    : env.VITALIA_RUNTIME === 'container' && config.host === 'postgres' && config.port === 5432;
  if (!['--prepare', '--status', '--credentials', '--fixtures', '--custom-credentials'].includes(command) ||
      (command==='--custom-credentials' && native) ||
      env.VITALIA_SIL_MAIN_MODE !== 'YES' || !validTarget ||
      config.database !== database || config.user !== expectedRole || !isEvaluationInstance(instance)) {
    throw new Error('Se requiere la configuración dedicada de Vitalia evaluación 047.');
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
      await tx.query(['--prepare','--custom-credentials'].includes(command) ? 'BEGIN' : 'BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY');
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
      if (!info.marker) {
        if (command !== '--prepare' || !info.empty) throw new Error('La base no está vacía o no tiene la marca de evaluación.');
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
        if (native) await grantNativeAppAccess(tx);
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
      if (command === '--fixtures') {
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
      return command === '--custom-credentials' ? {personalized:true,accounts:3} : command === '--credentials' 
        ? {
            administrador:{email:administratorEmail,password:passwords.administrator,mode:'administrador'},
            operador:{email:evaluationEmails.reviewer,password:passwords.operator,mode:'operador_laboratorio'},
            operadorBahia:{email:evaluationEmails.secondaryReviewer,password:passwords.operator,mode:'operador_laboratorio'},
            paciente:{email:evaluationEmails.longitudinalPatient,password:passwords.patient,mode:'paciente'},
          }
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
