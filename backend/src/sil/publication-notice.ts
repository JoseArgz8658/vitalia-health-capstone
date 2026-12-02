import {deliverableRecoveryAddress,readEmailRecoveryConfig,sendPatientEmail} from './patient-email-recovery';

export async function sendPublicationNotice(recipient:()=>Promise<string|null>,
  env:NodeJS.ProcessEnv=process.env, send=sendPatientEmail):Promise<'accepted'|'failed'|'skipped'> {
  const config=readEmailRecoveryConfig(env);
  if(config?.provider!=='gmail')return 'skipped';
  const email=await recipient();
  if(!email||!deliverableRecoveryAddress(email))return 'skipped';
  if(env.VITALIA_EVALUATION_047==='YES' &&
     !(env.VITALIA_047_REGISTRATION_EMAIL_ALLOWLIST??'').split(',')
       .some(address=>address.trim().toLowerCase()===email.toLowerCase()))return 'skipped';
  const accepted=await send(config,email,'Nuevo documento disponible en Vitalia Health',
    'Hay un documento disponible en tu portal privado de Vitalia Health. '+
    'Ingresa a tu cuenta por el canal habitual y abre Mis informes.');
  return accepted?'accepted':'failed';
}
