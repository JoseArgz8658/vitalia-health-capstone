import {createSilService} from './sil/service';
import {createSilMainService} from './sil/main-service';
import {createPublicationNoticeProcessor,verifyPublicationNoticeSchema} from './sil/publication-worker';
import {evaluationApi048,evaluationWorker048,verifyEvaluation048Role} from './database/evaluation-048-access';
import {createCareHistoryService} from './care/history';
import {createCareInboxService} from './care/inbox';
import {createCareUploadService} from './care/upload';
import {createCareCatalogService} from './care/catalog';
import {createCredentialVerificationService} from './professional-credentials/service';
import {createTeamService} from './team/service';
import {createOnboardingService} from './onboarding/service';
import {createInstitutionService} from './institutions/service';
import {createProfileService} from './profiles/service';
import {createExamAssistantService} from './exam-assistant/service';
import {createExamAssistant} from './exam-assistant/local-model';
import {createExplanationService} from './explanations/service';
import {createExplanationGenerator} from './explanations/local-generator';
import {createReviewService} from './reviews/service';
import {createProfessionalService} from './professional/service';
import {createAssignmentService} from './assignments/service';
import {createProcessingService} from './processing/service';
import { type S3Client } from '@aws-sdk/client-s3';
import { readStorageConfig } from './storage/config';
import { createStorageClient, checkPrivateBucket } from './storage/s3';
import { createDocumentService, documentDatabase } from './documents/service';
import { s3DocumentStorage } from './documents/storage-adapter';
import { type Server } from 'node:http';
import { type Pool } from 'pg';
import { createApp } from './app';
import { readConfig } from './config';
import { readDatabaseConfig } from './database/config';
import { createDatabasePool } from './database/pool';
import { checkDatabaseAvailability } from './database/availability';
import { createCredentialAuthenticator } from './auth/credentials';
import { issueSession, findSessionAccount, revokeSession } from './auth/sessions';
import { createPatientRegistrar } from './auth/registration';
import {createRegistrationEmailVerifier} from './auth/registration-email-verifier';
import {readEmailRecoveryConfig} from './sil/patient-email-recovery';
import { access } from 'node:fs/promises';
import { isAbsolute, join } from 'node:path';
import { verifyEvaluationSchema } from './database/evaluation-047';
import { verifyEvaluation048History } from './database/evaluation-048-upgrade';
import { evaluationDatabase, isEvaluationInstance, nativeApp, nativeRuntime,
  verifyNativeIdentity } from './database/evaluation-047-native';

async function main(): Promise<void> {
  let pool: Pool | undefined;
  let publicationPool: Pool | undefined;
  let storage: S3Client | undefined;
  let server: Server | undefined;
  let closing: Promise<void> | undefined;
  let stopPublicationNotices:(()=>Promise<void>)|undefined;
  let stopPreadmissionMaintenance:(()=>Promise<void>)|undefined;
  function shutdown(code = 0): Promise<void> {
    process.exitCode = Math.max(Number(process.exitCode ?? 0), code);
    if (!closing) closing = (async () => {
      if (server?.listening) {
        const current = server;
        await new Promise<void>(resolve => {
          const timer = setTimeout(() => current.closeAllConnections(), 10000);
          timer.unref();
          current.close(() => { clearTimeout(timer); resolve(); });
        });
      }
      await stopPublicationNotices?.();
      await stopPreadmissionMaintenance?.();
      storage?.destroy();
      if(publicationPool){
        try{await publicationPool.end();}catch{process.exitCode=1;}
      }
      if (pool) {
        try { await pool.end(); }
        catch { console.error('No se pudo cerrar PostgreSQL.'); process.exitCode = 1; }
      }
    })();
    return closing;
  }
  try {
    const config = readConfig(process.env);
    const dbConfig = readDatabaseConfig(process.env);
    const evaluation = process.env.VITALIA_EVALUATION_047 === 'YES';
    const native = process.env.VITALIA_RUNTIME === nativeRuntime;
    const instance = process.env.VITALIA_047_INSTANCE;
    let nativeWeb: { path: string; port: number } | undefined;
    if (native) {
      const path = process.env.VITALIA_047_NATIVE_WEB ?? '';
      if (!evaluation || process.env.VITALIA_SIL_MAIN_MODE !== 'YES' ||
          config.HOST !== '127.0.0.1' || dbConfig.host !== '127.0.0.1' ||
          dbConfig.database !== evaluationDatabase || dbConfig.user !== nativeApp ||
          !isEvaluationInstance(instance) || !isAbsolute(path)) {
        throw new Error('Configuración de evaluación nativa inválida.');
      }
      await access(join(path, 'index.html'));
      await access(join(path, 'main.dart.js'));
      nativeWeb = { path, port: config.PORT };
    }
    const database = createDatabasePool(dbConfig);
    pool = database;
    await checkDatabaseAvailability(database);
    if (native && isEvaluationInstance(instance)) {
      const tx = await database.connect();
      try {
        await tx.query('BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY');
        await verifyNativeIdentity(tx, instance, nativeApp);
        await verifyEvaluationSchema(tx, instance);
        await tx.query('COMMIT');
      } catch (error) {
        await tx.query('ROLLBACK');
        throw error;
      } finally {
        tx.release();
      }
    }
    const schema = await database.query<{ ready: boolean }>(
      `SELECT to_regclass('public.vitalia_accounts') IS NOT NULL
       AND to_regclass('public.vitalia_sessions') IS NOT NULL
       AND to_regclass('public.vitalia_documents') IS NOT NULL
       AND to_regclass('public.vitalia_document_audit') IS NOT NULL
       AND to_regclass('public.vitalia_document_processing') IS NOT NULL
       AND to_regclass('public.vitalia_patient_assignments') IS NOT NULL
       AND to_regclass('public.vitalia_assignment_audit') IS NOT NULL
       AND to_regclass('public.vitalia_professional_access_audit') IS NOT NULL
       AND to_regclass('public.vitalia_professional_reviews') IS NOT NULL
       AND to_regclass('public.vitalia_exam_explanations') IS NOT NULL
       AND to_regclass('public.vitalia_explanation_audit') IS NOT NULL
       AND to_regclass('public.vitalia_exam_assistant_threads') IS NOT NULL
       AND to_regclass('public.vitalia_exam_assistant_turns') IS NOT NULL
       AND to_regclass('public.vitalia_exam_assistant_audit') IS NOT NULL
       AND to_regclass('public.vitalia_care_contacts') IS NOT NULL
       AND to_regclass('public.vitalia_care_access_audit') IS NOT NULL
       AND to_regclass('public.vitalia_approved_review_refs') IS NOT NULL
       AND EXISTS(SELECT 1 FROM public.vitalia_schema_migrations WHERE version='025_preliminary_assistant') AS ready`,
    );
    if (schema.rows[0]?.ready !== true) throw new Error('Faltan migraciones de acceso.');
    if (process.env.VITALIA_SIL_MAIN_MODE==='YES') {
      const mainSchema=await database.query<{ready:boolean}>(
        `SELECT to_regclass('public.vitalia_sil_main_laboratories') IS NOT NULL
           AND to_regclass('public.vitalia_sil_main_staff') IS NOT NULL
           AND to_regclass('public.vitalia_sil_main_patients') IS NOT NULL
           AND to_regclass('public.vitalia_sil_main_orders') IS NOT NULL
           AND to_regclass('public.vitalia_sil_main_reports') IS NOT NULL
           AND EXISTS(SELECT 1 FROM public.vitalia_schema_migrations
             WHERE version='038_sil_main_postanalytical')
           AND EXISTS(SELECT 1 FROM public.vitalia_schema_migrations
             WHERE version='040_sil_main_clinical_access')
           AND to_regclass('public.vitalia_sil_main_pending_requests') IS NOT NULL
           AND EXISTS(SELECT 1 FROM public.vitalia_schema_migrations
             WHERE version='041_sil_main_pending_referrals') AS ready`);
      if(mainSchema.rows[0]?.ready!==true) {
        throw new Error('SIL principal solicitado sin esquema 041: activación bloqueada.');
      }
    }
    const authenticate = await createCredentialAuthenticator(database,{guardPatientSession:process.env.VITALIA_SIL_MAIN_MODE==='YES'});
    const mainRegistration=process.env.VITALIA_SIL_MAIN_MODE==='YES';
    const mailConfig=mainRegistration?readEmailRecoveryConfig(process.env):null;
    const publicationOutbox=mainRegistration&&process.env.VITALIA_SIL_PUBLICATION_OUTBOX==='YES';
    const preadmissionEnabled=mainRegistration&&process.env.VITALIA_SIL_PREADMISSION==='YES';
    // Las extensiones no se activan por mera presencia accidental de tablas.
    if(publicationOutbox||preadmissionEnabled){
      // El candidato 048 para Docker exige roles separados. 047 no cambia.
      if(!evaluation||native||process.env.VITALIA_RUNTIME!=='container'||
        dbConfig.user!==evaluationApi048)throw new Error('048 requiere identidad Docker restringida.');
      await verifyPublicationNoticeSchema(database);
      await verifyEvaluation048Role(database,evaluationApi048);
      if(publicationOutbox){
        const password=process.env.VITALIA_048_WORKER_PASSWORD;
        if(!password||password===dbConfig.password)throw new Error('Falta credencial separada del worker.');
        publicationPool=createDatabasePool({...dbConfig,user:evaluationWorker048,password});
        await checkDatabaseAvailability(publicationPool);
        await verifyEvaluation048Role(publicationPool,evaluationWorker048);
      }
    }
    const register = createPatientRegistrar(database,{demoOnly:evaluation,
      persistVerifiedEmail:publicationOutbox,
      emailVerifier:mainRegistration?createRegistrationEmailVerifier(mailConfig):undefined,
      // Reserved synthetic identities remain available for offline 047 tests only.
      syntheticRegistration:evaluation&&!mailConfig});
    const auth = {
      authenticate,
      issue: (id: Parameters<typeof issueSession>[1],
        mode?: Parameters<typeof issueSession>[2], hash?: string) => issueSession(database, id,mode,hash),
      find: (token:string) => findSessionAccount(database, token),
      revoke: (token:string) => revokeSession(database, token),
    };
    const silMain = createSilMainService(database,{
      allowLocalModel:!evaluation||(!native&&process.env.VITALIA_047_OLLAMA==='YES'),
      allowRequestOcr:process.env.VITALIA_SIL_REQUEST_OCR==='YES',
      // Solo se habilitará tras migración aprobada; 047 sigue sin esta capacidad.
      allowPreadmission:preadmissionEnabled,
      allowPublicationOutbox:publicationOutbox,
    });
    if (evaluation && !native) {
      if (process.env.VITALIA_RUNTIME !== 'container' ||
          process.env.VITALIA_SIL_MAIN_MODE !== 'YES') {
        throw new Error('La evaluación local solo admite el SIL principal en contenedor.');
      }
      const identity = await database.query<{dedicated:boolean}>(`SELECT
        current_database()='vitalia_evaluacion_047' AND current_user=$1
        AND to_regclass('public.vitalia_evaluation_047') IS NOT NULL
        AND to_regclass('public.vitalia_sil_main_staff_sites') IS NOT NULL
        AND EXISTS (SELECT FROM public.vitalia_schema_migrations
          WHERE version='047_sil_main_staff_sites') AS dedicated`,
        [publicationOutbox||preadmissionEnabled?evaluationApi048:'vitalia_eval047']);
      if (identity.rows[0]?.dedicated !== true) {
        throw new Error('La evaluación requiere la base dedicada con esquema 047.');
      }
      const marker = await database.query<{ok:boolean}>(
        'SELECT EXISTS (SELECT FROM public.vitalia_evaluation_047 WHERE singleton AND instance_id=$1) AS ok',
        [process.env.VITALIA_047_INSTANCE],
      );
      if (marker.rows[0]?.ok !== true) {
        throw new Error('La API y la base corresponden a instalaciones diferentes.');
      }
      // Verificar todas las huellas antes de servir tráfico. No permitir iniciar
      // una base 048 como 047 con el propietario ni activar un candidato incompleto.
      if (!isEvaluationInstance(instance)) throw new Error('Identidad Docker inválida.');
      const tx = await database.connect();
      try {
        await tx.query('BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY');
        if (publicationOutbox || preadmissionEnabled) await verifyEvaluation048History(tx, instance);
        else await verifyEvaluationSchema(tx, instance);
        await tx.query('COMMIT');
      } catch (error) {
        await tx.query('ROLLBACK');
        throw error;
      } finally {
        tx.release();
      }
    }
    if (evaluation) {
      // El SIL principal guarda sus PDF en PostgreSQL. Las rutas legadas
      // que requieren S3 quedan sin registrar en la evaluación dedicada.
      server = createApp(auth,register,undefined,undefined,undefined,undefined,
        undefined,undefined,undefined,createProfileService(documentDatabase(database),{protectVerifiedIdentity:mainRegistration}),
        undefined,undefined,undefined,undefined,undefined,undefined,undefined,undefined,
        undefined,silMain,nativeWeb).listen(config.PORT, config.HOST);
    } else {
      const storageConfig = readStorageConfig(process.env);
      storage = createStorageClient(storageConfig);
      await checkPrivateBucket(storage, storageConfig);
      const careUpload = createCareUploadService(documentDatabase(database));
      const documents = createDocumentService(documentDatabase(database), s3DocumentStorage(storage, storageConfig), careUpload);
      server = createApp(auth, register, documents, createProcessingService(database), createAssignmentService(documentDatabase(database)), createProfessionalService(documentDatabase(database), s3DocumentStorage(storage, storageConfig)), createReviewService(documentDatabase(database)), createExplanationService(documentDatabase(database), createExplanationGenerator()), createExamAssistantService(documentDatabase(database), createExamAssistant()), createProfileService(documentDatabase(database),{protectVerifiedIdentity:mainRegistration}), createInstitutionService(documentDatabase(database)), createOnboardingService(documentDatabase(database)), createTeamService(documentDatabase(database)), createCredentialVerificationService(documentDatabase(database)), createCareCatalogService(database), careUpload, createCareInboxService(documentDatabase(database), s3DocumentStorage(storage, storageConfig)), createCareHistoryService(documentDatabase(database)), createSilService(database), silMain).listen(config.PORT, config.HOST);
    }
    server.on('listening', () => {
      console.info('Vitalia API iniciada en el entorno local.');
      if(publicationOutbox){
        const processor=createPublicationNoticeProcessor(publicationPool!);
        stopPublicationNotices=processor.start();
      }
      if(preadmissionEnabled){
        let running:Promise<number|void>|undefined;
        const sweep=()=>{
          if(running)return;
          running=silMain.sweepExpiredPreadmissions().catch(()=>{
            console.error('No se pudo completar el vencimiento de admisiones.');
          }).finally(()=>{running=undefined;});
        };
        const timer=setInterval(sweep,60000);timer.unref();sweep();
        stopPreadmissionMaintenance=async()=>{clearInterval(timer);await running;};
      }
    });
    server.on('error', () => {
      console.error('No se pudo iniciar el servidor. Revisa el puerto y la dirección configurados.');
      void shutdown(1);
    });
    process.on('SIGINT', () => { void shutdown(); });
    process.on('SIGTERM', () => { void shutdown(); });
  } catch {
    if (process.env.VITALIA_RUNTIME === nativeRuntime) {
      console.error('No se pudo iniciar Vitalia nativa. Ejecuta Verificar y revisa la base 047, la compilación y el puerto.');
    } else {
      console.error('No se pudo iniciar Vitalia API. Revisa configuración, PostgreSQL, S3 y las migraciones de acceso y documentos.');
    }
    await shutdown(1);
  }
}
void main();
