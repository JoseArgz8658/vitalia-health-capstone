import { Router } from 'express';
import {RegistrationCodeInvalid,RegistrationCodeLimited,RegistrationEmailUnavailable} from './registration-email-verifier';
import { createAccountAwareAttemptLimiter } from './login-limit';
import {
  type PatientRegistrar, RegistrationInputError, RegistrationEvaluationEmailError,
  RegistrationBusyError,
} from './registration';

export function createRegistrationRouter(register: PatientRegistrar) {
  const router = Router();
  const allow = createAccountAwareAttemptLimiter();
  router.use((_req, res, next) => { res.set('Cache-Control', 'no-store'); next(); });
  router.post('/register', async (req, res) => {
    if (!allow(req.ip ?? req.socket.remoteAddress ?? 'local', req.body?.email)) {
      res.set('Retry-After', '900').status(429).json({
        error: { code: 'TOO_MANY_ATTEMPTS', message: 'Espera antes de volver a intentar.' },
      });
      return;
    }
    let result:Awaited<ReturnType<PatientRegistrar>>;
    try { result=await register(req.body); }
    catch (error) {
      if(error instanceof RegistrationCodeInvalid){
        res.status(422).json({error:{code:'REGISTRATION_CODE_INVALID'}});return;
      }
      if(error instanceof RegistrationCodeLimited){
        res.set('Retry-After','900').status(429).json({error:{code:'TOO_MANY_ATTEMPTS'}});return;
      }
      if(error instanceof RegistrationEmailUnavailable){
        res.status(503).json({error:{code:'REGISTRATION_EMAIL_UNAVAILABLE'}});return;
      }
      if (error instanceof RegistrationEvaluationEmailError) {
        res.status(400).json({ error: {
          code: 'EVALUATION_EMAIL_REQUIRED', message: error.message,
        } });
        return;
      }
      if (error instanceof RegistrationInputError) {
        res.status(400).json({ error: {
          code: 'INVALID_REGISTRATION',
          message: 'Revisa el correo y la contraseña: se requieren al menos 12 caracteres.',
        } });
        return;
      }
      if (error instanceof RegistrationBusyError) {
        res.set('Retry-After', '1').status(503).json({
          error: { code: 'REGISTRATION_BUSY', message: 'Intenta nuevamente en unos momentos.' },
        });
        return;
      }
      throw error;
    }
    res.status(202).json({ message: 'Solicitud de registro procesada.',
      ...(result?.verificationRequired?{verificationRequired:true}:{}) });
  });
  return router;
}
