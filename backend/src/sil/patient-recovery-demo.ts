import {createHash,randomBytes,randomUUID,timingSafeEqual} from 'node:crypto';
import {type Pool,type PoolClient} from 'pg';
import {hashPassword,verifyPassword} from '../auth/password';
import {setTimeout as delay} from 'node:timers/promises';
import {deliverableRecoveryAddress,issueEmailRecoveryCode,readEmailRecoveryConfig,
  sendEmailRecoveryCode,verifyEmailRecoveryCode} from './patient-email-recovery';

export class SilRecoveryRejected extends Error {}
export class SilRecoveryBusy extends Error {}
export class SilEmailRecoveryUnavailable extends Error {}

const digest=(value:string)=>createHash('sha256').update(value,'utf8').digest('hex');
const sameDigest=(left:string,right:string)=>
  timingSafeEqual(Buffer.from(left,'hex'),Buffer.from(right,'hex'));

export function createSilPatientRecoveryDemo(db:Pick<Pool,'connect'>, mode:'demo'|'main'='demo',
  {requireVerifiedEmail=false}={}){
  const main=mode==='main';
  // Solo 048 tiene constancia persistente de control del correo. 047 conserva su flujo anterior.
  const verifiedMode=main&&requireVerifiedEmail;
  const emailConfig=main?readEmailRecoveryConfig(process.env):null;
  const keys=main?'vitalia_sil_main_patient_recovery':'vitalia_sil_patient_recovery_demo';
  const events=main?'vitalia_sil_main_patient_security_audit':'vitalia_sil_patient_security_audit_demo';
  let busy=false;
  async function transact<T>(work:(client:PoolClient)=>Promise<T>):Promise<T>{
    if(busy)throw new SilRecoveryBusy();
    busy=true;
    let client:PoolClient|undefined;
    let discard=false;
    try{
      client=await db.connect();
      await client.query('BEGIN');
      const result=await work(client);
      await client.query('COMMIT');
      return result;
    }catch(error){
      if(client)try{await client.query('ROLLBACK');}catch{discard=true;}
      throw error;
    }finally{
      client?.release(discard);
      busy=false;
    }
  }

  async function lockPatient(client:PoolClient,email:string){
    const {rows}=await client.query<{id:string;password_hash:string}>(
      main
        ? `SELECT a.id,a.password_hash
           FROM public.vitalia_accounts a
           JOIN public.vitalia_account_roles r ON r.account_id=a.id AND r.role_code='paciente' AND r.active
           WHERE a.email=$1 AND a.role_code='paciente'
             ${verifiedMode?'':`AND EXISTS(SELECT 1 FROM public.vitalia_sil_main_patients p
               JOIN public.vitalia_sil_main_laboratories l ON l.id=p.lab_id AND l.active
               WHERE p.patient_id=a.id AND p.active)`}
           FOR UPDATE OF a,r`
        :       `SELECT a.id,a.password_hash
       FROM public.vitalia_accounts a
       JOIN public.vitalia_account_roles role ON role.account_id=a.id
       LEFT JOIN public.vitalia_sil_portal_access_demo portal ON portal.patient_id=a.id
       WHERE a.email=$1 AND a.email LIKE '%@example.invalid'
         AND a.role_code='paciente' AND role.role_code='paciente' AND role.active
         AND (portal.status IS NULL OR portal.status='active')
       FOR UPDATE OF a`,[email]);
    return rows[0];
  }

  async function canRecoverByEmail(client:PoolClient,patientId:string,email:string):Promise<boolean>{
    if(!deliverableRecoveryAddress(email))return false;
    if(!verifiedMode)return true;
    // Comprobar la dirección vigente y que su evidencia no se haya revocado.
    // El bloqueo evita revocaciones concurrentes durante la validación del código.
    const proof=await client.query(
      `SELECT 1 FROM public.vitalia_sil_main_email_evidence
       WHERE account_id=$1 AND email=$2 AND revoked_at IS NULL FOR SHARE`,[patientId,email]);
    return proof.rows.length===1;
  }

  async function audit(client:PoolClient,patientId:string,action:string){
    await client.query(
      `INSERT INTO public.${events} (id,patient_id,action)
       VALUES ($1,$2,$3)`,[randomUUID(),patientId,action]);
  }

  return {
    async requestEmail(email:string){
      if(!emailConfig)throw new SilEmailRecoveryUnavailable();
      const start=Date.now();
      try {
        const code=await transact(async client=>{
          const patient=await lockPatient(client,email);
          return patient && await canRecoverByEmail(client,patient.id,email)
            ? issueEmailRecoveryCode(emailConfig.signingKey,patient,email) : null;
        });
        if(code && !await sendEmailRecoveryCode(emailConfig,email,code)) {
          // Nunca registrar correo, código, respuesta del proveedor ni credenciales.
          console.warn('Vitalia: solicitud de correo de recuperación no aceptada por el proveedor.');
        }
      } finally {
        // Respuesta uniforme para cuentas existentes, inexistentes y no entregables.
        await delay(Math.max(0,5000-(Date.now()-start)));
      }
    },
    async generate(account:{id:string;email:string},currentPassword:string){
      return transact(async client=>{
        const patient=await lockPatient(client,account.email);
        if(!patient||patient.id!==account.id||
          !await verifyPassword(currentPassword,patient.password_hash))throw new SilRecoveryRejected();
        const key=randomBytes(32).toString('base64url');
        const issued=await client.query<{expires_at:Date}>(
          `INSERT INTO public.${keys}
           (patient_id,key_hash,credential_digest,expires_at)
           VALUES ($1,$2,$3,statement_timestamp()+INTERVAL '90 days')
           ON CONFLICT(patient_id) DO UPDATE SET
             key_hash=EXCLUDED.key_hash,credential_digest=EXCLUDED.credential_digest,
             expires_at=EXCLUDED.expires_at
           RETURNING expires_at`,[patient.id,digest(key),digest(patient.password_hash)]);
        await audit(client,patient.id,'recovery_key_generated');
        return {recoveryKey:key,expiresAt:issued.rows[0].expires_at};
      });
    },
    async recover(email:string,recoveryKey:string,password:string){
      return transact(async client=>{
        const patient=await lockPatient(client,email);
        // Consultar siempre la misma ruta de código y devolver el mismo error.
        const {rows}=await client.query<{key_hash:string;credential_digest:string}>(
          `SELECT key_hash,credential_digest FROM public.${keys}
           WHERE patient_id=$1 AND expires_at>statement_timestamp()`,[patient?.id??null]);
        const current=rows[0];
        const keyMatches=sameDigest(digest(recoveryKey),current?.key_hash??'0'.repeat(64));
        const backupValid=Boolean(patient && current && keyMatches &&
          sameDigest(digest(patient.password_hash),current.credential_digest));
        const emailValid=Boolean(patient && emailConfig && verifyEmailRecoveryCode(
          emailConfig.signingKey,patient,email,recoveryKey) &&
          await canRecoverByEmail(client,patient.id,email));
        if(!patient||(!backupValid&&!emailValid))throw new SilRecoveryRejected();
        const hash=await hashPassword(password);
        await client.query(
          'UPDATE public.vitalia_accounts SET password_hash=$2 WHERE id=$1',[patient.id,hash]);
        await client.query(
          `DELETE FROM public.${keys} WHERE patient_id=$1`,[patient.id]);
        await client.query(
          'DELETE FROM public.vitalia_sessions WHERE account_id=$1 AND active_role=\'paciente\'',[patient.id]);
        await audit(client,patient.id,'password_recovered');
      });
    },
  };
}
export type SilPatientRecoveryDemo=ReturnType<typeof createSilPatientRecoveryDemo>;
