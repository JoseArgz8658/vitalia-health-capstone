import {createHmac,randomInt,timingSafeEqual} from 'node:crypto';
import {createLoginAttemptLimiter} from './login-limit';
import {deliverableRecoveryAddress,sendPatientEmail,type EmailRecoveryConfig} from '../sil/patient-email-recovery';

export class RegistrationCodeInvalid extends Error {}
export class RegistrationEmailUnavailable extends Error {}
export class RegistrationCodeLimited extends Error {}

const ttl=10*60*1000;
type Pending={digest:Buffer;expires:number;attempts:number;ready:boolean};

// Store only an HMAC of the code, email and password, never the password or code.
// Restart invalidates pending codes. The single-instance evaluation needs no new schema.
export function createRegistrationEmailVerifier(config:EmailRecoveryConfig|null,
  now:()=>number=Date.now,send:typeof sendPatientEmail=sendPatientEmail){
  const pending=new Map<string,Pending>();
  const perEmail=createLoginAttemptLimiter(now,3);
  const global=createLoginAttemptLimiter(now,15);
  function digest(email:string,password:string,code:string){
    if(!config)throw new RegistrationEmailUnavailable();
    return createHmac('sha256',config.signingKey)
      .update('vitalia:registration-code:v1\0')
      .update(JSON.stringify([email,password,code])).digest();
  }
  function cleanup(){
    for(const [email,item] of pending)if(item.expires<=now())pending.delete(email);
  }
  return {
    async issue(email:string,password:string){
      if(!config)throw new RegistrationEmailUnavailable();
      if(!deliverableRecoveryAddress(email))throw new RegistrationCodeInvalid();
      cleanup();
      if(pending.get(email)?.ready===false || pending.size>=1000 ||
        !perEmail(email)||!global('registration'))throw new RegistrationCodeLimited();
      const code=String(randomInt(0,100_000_000)).padStart(8,'0');
      const item={digest:digest(email,password,code),expires:now()+ttl,attempts:0,ready:false};
      pending.set(email,item);
      try{
        const ok=await send(config,email,'Verifica tu correo - Vitalia Health',
          'Tu código de registro en Vitalia Health es:\n\n'+code+
          '\n\nVence en 10 minutos. No compartas el código. Si no solicitaste el registro, ignora este mensaje.');
        if(!ok||pending.get(email)!==item||item.expires<=now())throw new RegistrationEmailUnavailable();
        item.ready=true;
      }catch{
        if(pending.get(email)===item)pending.delete(email);
        throw new RegistrationEmailUnavailable();
      }
    },
    consume(email:string,password:string,code:string){
      if(!config)throw new RegistrationEmailUnavailable();
      cleanup();
      const item=pending.get(email);
      if(!item||!item.ready)throw new RegistrationCodeInvalid();
      item.attempts++;
      if(!timingSafeEqual(item.digest,digest(email,password,code))){
        if(item.attempts>=5)pending.delete(email);
        throw new RegistrationCodeInvalid();
      }
      pending.delete(email);
    },
  };
}
export type RegistrationEmailVerifier=ReturnType<typeof createRegistrationEmailVerifier>;
