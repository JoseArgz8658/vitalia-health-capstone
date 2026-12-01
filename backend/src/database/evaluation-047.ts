import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';
import { readdir, readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import type { PoolClient } from 'pg';
import { hashPassword } from '../auth/password';
import { readDatabaseConfig } from './config';
import { createDatabasePool } from './pool';
import { inventoryForSeed, seed, evaluationEmails, pdf } from './seed-sil-demo';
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

export async function runEvaluation(command: string, env: NodeJS.ProcessEnv) {
  const config = readDatabaseConfig(env);
  const key = env.VITALIA_047_KEY ?? '';
  const instance = env.VITALIA_047_INSTANCE ?? '';
  const native = env.VITALIA_RUNTIME === nativeRuntime;
  const expectedRole = native ? nativeOwner : owner;
  const validTarget = native ? config.host === '127.0.0.1'
    : env.VITALIA_RUNTIME === 'container' && config.host === 'postgres' && config.port === 5432;
  if (!['--prepare', '--status', '--credentials', '--fixtures'].includes(command) ||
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
  const plan = await readPlan();
  const pool = createDatabasePool(config);
  try {
    const tx = await pool.connect();
    try {
      await tx.query(command === '--prepare' ? 'BEGIN' : 'BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY');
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
        throw new Error('Faltan registros originales de evaluación. Revisa el inventario: '+
          missing.map(item=>item.table).join(', '));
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
            'Correo: '+evaluationEmails.longitudinalPatient,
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
      return command === '--credentials' 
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

if (require.main === module) {
  runEvaluation(process.argv[2],process.env).then(result=>console.info(JSON.stringify(result,null,2)))
    .catch(error=>{
      console.error(error instanceof Error ? error.message : 'Falló la verificación de evaluación 047.');
      process.exitCode=1;
    });
}
