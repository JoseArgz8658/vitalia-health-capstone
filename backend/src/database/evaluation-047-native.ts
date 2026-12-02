import { createHash, createHmac, pbkdf2Sync, randomBytes } from 'node:crypto';
import { Client, type PoolClient } from 'pg';

export const evaluationDatabase = 'vitalia_evaluacion_047';
export const nativeOwner = 'vitalia_native047_owner';
export const nativeApp = 'vitalia_native047_app';
export const nativeRuntime = 'native-evaluation';

export function isEvaluationInstance(value: string | undefined): value is string {
  return /^[a-f0-9]{32}$/.test(value ?? '');
}

export function evaluationSecrets(key: string) {
  if (!/^[a-f0-9]{64}$/.test(key)) throw new Error('Clave de evaluación inválida.');
  return {
    instance: createHash('sha256').update(key).digest('hex').slice(0, 32),
    derive: (purpose: string) => createHmac('sha256', Buffer.from(key, 'hex'))
      .update('vitalia-evaluacion-047:' + purpose).digest('hex'),
  };
}

const identityLabel = (instance: string) => 'vitalia-native047:' + instance;

export async function verifyNativeIdentity(tx: Pick<PoolClient, 'query'>, instance: string, role: string) {
  if (!isEvaluationInstance(instance) || ![nativeOwner, nativeApp].includes(role)) {
    throw new Error('Identidad nativa inválida.');
  }
  const { rows } = await tx.query<{ valid: boolean }>(`
    SELECT current_database() = $1 AND current_user = $2 AND d.datdba = owner.oid
      AND pg_catalog.shobj_description(d.oid, 'pg_database') = $5
      AND pg_catalog.shobj_description(actor.oid, 'pg_authid') = $5
      AND NOT (actor.rolsuper OR actor.rolcreatedb OR actor.rolcreaterole OR actor.rolreplication
        OR actor.rolbypassrls OR actor.rolinherit)
      AND NOT EXISTS (SELECT FROM pg_catalog.pg_auth_members WHERE member = actor.oid)
      AND current_setting('server_version_num')::integer BETWEEN 160000 AND 169999
      AND inet_server_addr() = '127.0.0.1'::inet
      AND ($2 <> $4 OR (
        NOT has_schema_privilege(current_user, 'public', 'CREATE')
        AND NOT has_database_privilege(current_user, d.oid, 'CREATE, TEMP')
      ))
      AS valid
    FROM pg_catalog.pg_database d, pg_catalog.pg_roles actor, pg_catalog.pg_roles owner
    WHERE d.datname = current_database() AND actor.rolname = current_user AND owner.rolname = $3
  `, [evaluationDatabase, role, nativeOwner, nativeApp, identityLabel(instance)]);
  if (rows[0]?.valid !== true) throw new Error('PostgreSQL 16 no corresponde a la evaluación nativa autorizada.');
}

// Solo el propietario de la base aplica este conjunto de permisos en la transacción de instalación.
export async function grantNativeAppAccess(tx: PoolClient, role: typeof nativeApp|'vitalia_eval048_api'=nativeApp) {
  if(![nativeApp,'vitalia_eval048_api'].includes(role))throw new Error('Rol de ejecución inválido.');
  const writeTables = [
    'people', 'person_identifiers',
    'sil_main_laboratories', 'sil_main_staff', 'sil_main_operator_invites', 'sil_main_sites',
    'sil_main_patient_link_codes', 'sil_main_pending_requests', 'sil_main_orders',
    'sil_main_reports', 'sil_main_result_sets', 'sil_main_patient_invites', 'sil_main_patient_recovery',
  ];
  const appendTables = [
    'accounts', 'account_roles', 'patient_profiles', 'professional_profiles',
    'patient_measurements', 'sil_main_patients', 'sil_main_order_exams',
    'sil_main_medical_requests', 'sil_main_audit', 'sil_main_samples', 'sil_main_patient_security_audit',
  ];
  const replaceTables = ['sessions', 'sil_main_staff_sites'];
  const readTables = [
    'regions', 'provinces', 'communes', 'schema_migrations',
    ...(role===nativeApp?['evaluation_047']:[]),
    'sil_exam_catalog', 'sil_exam_analytes', 'sil_exam_containers', 'sil_containers',
  ];
  const grant = (privileges: string, names: string[]) => tx.query(
    `GRANT ${privileges} ON ${names.map(name => 'public.vitalia_' + name).join(', ')} TO ${role}`);
  await tx.query(`GRANT USAGE ON SCHEMA public TO ${role}`);
  await grant('SELECT', readTables);
  await grant('SELECT, INSERT, UPDATE', writeTables);
  await grant('SELECT, INSERT', appendTables);
  await grant('SELECT, INSERT, DELETE', replaceTables);
  // PostgreSQL requiere UPDATE en alguna columna de las tablas bloqueadas con FOR SHARE.
  await tx.query(`GRANT UPDATE (password_hash) ON public.vitalia_accounts TO ${role}`);
  await tx.query(`GRANT UPDATE (created_at) ON public.vitalia_account_roles TO ${role}`);
  await tx.query(`GRANT UPDATE (identity_checked_at,verified_by,identity_evidence_reference) ON public.vitalia_sil_main_patients TO ${role}`);
  await tx.query(`GRANT DELETE ON public.vitalia_sil_main_patient_recovery TO ${role}`);
  await tx.query(`GRANT USAGE ON SEQUENCE public.vitalia_sil_main_order_seq TO ${role}`);
}

export function postgresVerifier(password: string) {
  const salt = randomBytes(16);
  const iterations = 4096;
  const secret = pbkdf2Sync(password, salt, iterations, 32, 'sha256');
  const clientKey = createHmac('sha256', secret).update('Client Key').digest();
  const stored = createHash('sha256').update(clientKey).digest('base64');
  const server = createHmac('sha256', secret).update('Server Key').digest('base64');
  return `SCRAM-SHA-256$${iterations}:${salt.toString('base64')}$${stored}:${server}`;
}

export interface NativeProvision {
  port: number;
  key: string;
  user: string;
  password: string;
}

export async function provisionNative(input: NativeProvision) {
  const { port, key, user, password } = input;
  if (!Number.isInteger(port) || port < 1 || port > 65535 || !user || !password) {
    throw new Error('Configuración de aprovisionamiento inválida.');
  }
  const { instance, derive } = evaluationSecrets(key);
  const label = identityLabel(instance);
  const client = new Client({
    host: '127.0.0.1', port, database: 'postgres', user, password, ssl: false,
    connectionTimeoutMillis: 4000, query_timeout: 15000, statement_timeout: 12000,
    options: '-c search_path=pg_catalog',
  });
  await client.connect();
  try {
    const capabilities = await client.query<{ valid: boolean }>(`
      SELECT current_database() = 'postgres' AND current_setting('server_version_num')::integer
        BETWEEN 160000 AND 169999 AND inet_server_addr() = '127.0.0.1'::inet
        AND rolsuper AS valid FROM pg_roles WHERE rolname = current_user
    `);
    if (capabilities.rows[0]?.valid !== true) {
      throw new Error('La preparación requiere PostgreSQL 16 local y un administrador autorizado.');
    }
    const lock = await client.query<{ locked: boolean }>(
      "SELECT pg_try_advisory_lock(hashtext('vitalia-native047-provision')) AS locked");
    if (!lock.rows[0]?.locked) throw new Error('Ya hay una preparación nativa en curso.');
    const roles = await client.query<{ name: string; marker: string; restricted: boolean }>(`
      SELECT rolname AS name, shobj_description(oid, 'pg_authid') AS marker,
        rolcanlogin AND NOT (rolsuper OR rolcreatedb OR rolcreaterole OR rolinherit OR rolreplication OR rolbypassrls)
        AND NOT EXISTS (SELECT FROM pg_auth_members WHERE member = pg_roles.oid) AS restricted
      FROM pg_roles WHERE rolname IN ($1, $2)
    `, [nativeOwner, nativeApp]);
    const destination = await client.query<{ owner: string; marker: string; open: boolean }>(`
      SELECT pg_get_userbyid(datdba) AS owner, shobj_description(oid, 'pg_database') AS marker,
        datallowconn AS open FROM pg_database WHERE datname = $1
    `, [evaluationDatabase]);
    const existing = destination.rows[0];
    if (roles.rows.some(row => row.marker !== label || !row.restricted) ||
        (existing && (existing.owner !== nativeOwner || existing.marker !== label || !existing.open ||
          roles.rows.length !== 2))) {
      throw new Error('La base o los roles dedicados ya existen con otra identidad. Instalación bloqueada.');
    }
    if (existing) return;
    if (roles.rows.length === 0) {
      await client.query('BEGIN');
      try {
        for (const [role, purpose] of [[nativeOwner, 'native-owner'], [nativeApp, 'native-app']]) {
          await client.query(`CREATE ROLE ${role} LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE
            NOINHERIT NOREPLICATION NOBYPASSRLS PASSWORD '${postgresVerifier(derive(purpose))}'`);
          await client.query(`COMMENT ON ROLE ${role} IS '${label}'`);
        }
        await client.query('COMMIT');
      } catch (error) {
        await client.query('ROLLBACK');
        throw error;
      }
    } else if (roles.rows.length !== 2) {
      throw new Error('El conjunto de roles nativos está incompleto. Instalación bloqueada.');
    }
    // CREATE DATABASE es no transaccional. Hasta confirmar su marca y ACL permanece cerrada.
    await client.query(`CREATE DATABASE ${evaluationDatabase} OWNER ${nativeOwner}
      TEMPLATE template0 ENCODING 'UTF8' ALLOW_CONNECTIONS false`);
    await client.query('BEGIN');
    try {
      await client.query(`COMMENT ON DATABASE ${evaluationDatabase} IS '${label}'`);
      await client.query(`REVOKE ALL ON DATABASE ${evaluationDatabase} FROM PUBLIC`);
      await client.query(`GRANT CONNECT ON DATABASE ${evaluationDatabase} TO ${nativeApp}`);
      await client.query(`ALTER DATABASE ${evaluationDatabase} ALLOW_CONNECTIONS true`);
      await client.query('COMMIT');
    } catch (error) {
      await client.query('ROLLBACK');
      throw error;
    }
  } finally {
    await client.end();
  }
}
