import {createHmac, randomBytes, timingSafeEqual} from 'node:crypto';

const ttlSeconds = 15 * 60;
const prefixLength = 20;
const tokenLength = 52;
export const emailRecoveryCodePattern = /^[A-Za-z0-9_-]{70}$/;
type Patient = {id:string; password_hash:string};
export type EmailRecoveryConfig = {signingKey:Buffer; apiKey:string; from:string};

export function readEmailRecoveryConfig(env:NodeJS.ProcessEnv):EmailRecoveryConfig|null {
  const key=env.VITALIA_RECOVERY_SIGNING_KEY?.trim() ?? '';
  const apiKey=env.VITALIA_RECOVERY_RESEND_API_KEY?.trim() ?? '';
  const from=env.VITALIA_RECOVERY_FROM?.trim() ?? '';
  if(!/^[a-f0-9]{64}$/i.test(key) || !apiKey ||
    !/^[^\s@<>]+@[^\s@<>]+\.[^\s@<>]+$/.test(from)) return null;
  return {signingKey:Buffer.from(key,'hex'), apiKey, from};
}

function sign(key:Buffer, patient:Patient, email:string, prefix:Buffer):Buffer {
  return createHmac('sha256',key)
    .update('vitalia:patient-email-recovery:v1\0')
    .update(JSON.stringify([patient.id,email,patient.password_hash]))
    .update(prefix).digest();
}

export function issueEmailRecoveryCode(key:Buffer, patient:Patient, email:string,
  now=Date.now()):string {
  const prefix=Buffer.alloc(prefixLength);
  prefix.writeUInt32BE(Math.floor(now/1000)+ttlSeconds,0);
  randomBytes(16).copy(prefix,4);
  return Buffer.concat([prefix,sign(key,patient,email,prefix)]).toString('base64url');
}

export function verifyEmailRecoveryCode(key:Buffer,patient:Patient,email:string,
  code:string,now=Date.now()):boolean {
  if(!emailRecoveryCodePattern.test(code))return false;
  const bytes=Buffer.from(code,'base64url');
  if(bytes.length!==tokenLength || bytes.toString('base64url')!==code)return false;
  const expiry=bytes.readUInt32BE(0), seconds=Math.floor(now/1000);
  if(expiry<=seconds || expiry>seconds+ttlSeconds)return false;
  return timingSafeEqual(bytes.subarray(prefixLength),
    sign(key,patient,email,bytes.subarray(0,prefixLength)));
}

// No se envían mensajes a dominios de documentación, reservados o locales.
export function deliverableRecoveryAddress(email:string):boolean {
  const domain=email.split('@').at(-1)?.toLowerCase()??'';
  return domain.includes('.') && !/(^|\.)(example|invalid|localhost|test)$/.test(domain) &&
    !/(^|\.)example\.(com|net|org)$/.test(domain);
}

export async function sendEmailRecoveryCode(config:EmailRecoveryConfig,email:string,
  code:string,send:typeof fetch=fetch):Promise<boolean> {
  if(!deliverableRecoveryAddress(email))return false;
  try {
    const response=await send('https://api.resend.com/emails',{
      method:'POST',redirect:'error',
      headers:{Authorization:'Bearer '+config.apiKey,'Content-Type':'application/json'},
      signal:AbortSignal.timeout(4000),
      body:JSON.stringify({
        from:config.from,to:[email],subject:'Recupera tu acceso a Vitalia Health',
        text:'Ingresa este código en la opción Olvidé mi contraseña de Vitalia Health.\n\n'+
          code+'\n\nVence en 15 minutos y deja de servir al cambiar tu contraseña. '+
          'Si no solicitaste este cambio, ignora el mensaje. No compartas el código.',
      }),
    });
    if(response.body)await response.body.cancel().catch(()=>{});
    return response.ok;
  } catch {
    return false;
  }
}
