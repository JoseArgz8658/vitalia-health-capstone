import { type Pool } from 'pg';
import { z } from 'zod';
import { DuplicateEmailError, insertPatientAccount } from '../accounts/repository';
import { hashPassword } from './password';
import {deliverableRecoveryAddress} from '../sil/patient-email-recovery';
import type {RegistrationEmailVerifier} from './registration-email-verifier';

const schema = z.object({
  email: z.string().trim().toLowerCase().pipe(z.email().max(254)),
  password: z.string().refine(value =>
    Buffer.byteLength(value, 'utf8') <= 1024 && Array.from(value).length >= 12),
  verificationCode:z.string().regex(/^\d{8}$/).optional(),
}).strict();

export class RegistrationInputError extends Error {
  constructor() { super('Datos de registro inválidos.'); this.name = 'RegistrationInputError'; }
}
export class RegistrationEvaluationEmailError extends Error {
  constructor() {
    super('Este correo no está habilitado para el registro directo. Solicita una invitación al laboratorio.');
    this.name = 'RegistrationEvaluationEmailError';
  }
}
export class RegistrationBusyError extends Error {
  constructor() { super('Registro ocupado.'); this.name = 'RegistrationBusyError'; }
}

// La evaluación conserva los datos de ensayo. Solo se habilitan correos
// controlados expresamente por el responsable de la instalación.
export function readEvaluationRegistrationEmails(raw:string|undefined):ReadonlySet<string>{
  const entries=(raw??'').split(',').map(value=>value.trim().toLowerCase()).filter(Boolean);
  if(entries.length>50 || entries.some(value=>!z.email().max(254).safeParse(value).success))
    throw new Error('Lista de correos de registro autorizados inválida.');
  return new Set(entries);
}

// Instanciar una vez al arrancar; nunca permite seleccionar un rol privilegiado.
export function createPatientRegistrar(db: Pick<Pool, 'query'>,
  options:{demoOnly?:boolean;allowedEvaluationEmails?:ReadonlySet<string>;
    emailVerifier?:RegistrationEmailVerifier;syntheticRegistration?:boolean;persistVerifiedEmail?:boolean}={}) {
  const allowed=new Set(options.allowedEvaluationEmails??[]);
  let registering = false;
  return async function registerPatient(input: unknown): Promise<void|{verificationRequired:true}> {
    const result = schema.safeParse(input);
    if (!result.success) throw new RegistrationInputError();
    const {email,password,verificationCode}=result.data;
    let verifiedRegistration=false;
    if(options.emailVerifier){
      const synthetic=options.syntheticRegistration===true && email.endsWith('@example.invalid');
      if(!synthetic){
        if(!deliverableRecoveryAddress(email))throw new RegistrationEvaluationEmailError();
        if(!verificationCode){
          await options.emailVerifier.issue(email,password);
          return {verificationRequired:true};
        }
        if(registering)throw new RegistrationBusyError();
        options.emailVerifier.consume(email,password,verificationCode);
        verifiedRegistration=options.persistVerifiedEmail===true;
      }else if(verificationCode)throw new RegistrationInputError();
    }else{
      if(verificationCode)throw new RegistrationInputError();
      if (options.demoOnly && !email.endsWith('@example.invalid') &&
          !allowed.has(email)) throw new RegistrationEvaluationEmailError();
    }
    if (registering) throw new RegistrationBusyError();
    registering = true;
    try {
      const passwordHash = await hashPassword(result.data.password);
      try {
        await insertPatientAccount(db, result.data.email, passwordHash,verifiedRegistration);
      } catch (error) {
        // No cambia una cuenta existente ni revela al solicitante si el correo ya estaba registrado.
        if (!(error instanceof DuplicateEmailError)) throw error;
      }
    } finally {
      registering = false;
    }
  };
}
export type PatientRegistrar = ReturnType<typeof createPatientRegistrar>;
