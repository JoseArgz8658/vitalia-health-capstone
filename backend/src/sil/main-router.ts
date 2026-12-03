import {sendPublicationNotice} from './publication-notice';
import {randomUUID,createHash} from 'node:crypto';
import {createRegistrationEmailVerifier,RegistrationCodeInvalid,RegistrationEmailUnavailable,RegistrationCodeLimited}
  from '../auth/registration-email-verifier';
import {readEmailRecoveryConfig,deliverableRecoveryAddress,sendPatientEmail} from './patient-email-recovery';

import {readFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {validateTerritorialCatalog} from '../database/territorial-catalog';
import express,{Router,type ErrorRequestHandler} from 'express';
import {z} from 'zod';
import {type AuthServices} from '../auth/router';
import {isSessionToken} from '../auth/sessions';
import {createLoginAttemptLimiter,createAccountAwareAttemptLimiter} from '../auth/login-limit';
import {createSilPatientRecoveryRouterDemo} from './patient-recovery-router-demo';
import {DocumentInputError} from '../documents/file-validation';
import {SilEducationNotFound,SilEducationBusy,SilEducationUnavailable}
  from './patient-education';
import {
  admissionProfileInput,preadmissionInput,administrativeAuditActions,SilMainAccessDenied,SilMainNotFound,SilMainConflict,type SilMainServices
} from './main-service';

const identityEvidence=z.union([
  z.object({identityConfirmed:z.literal(true),identityMethod:z.literal('in_person_document')}).strict(),
  z.object({identityConfirmed:z.literal(true),identityReference:z.string().trim().min(6).max(150)}).strict(),
]);
function admissionReference(evidence:z.infer<typeof identityEvidence>,prefix:string):string{
  return 'identityReference' in evidence?evidence.identityReference:prefix+'-PRESENCIAL-'+randomUUID();
}

let siteTerritories: ReturnType<typeof readSiteTerritories>|undefined;
async function readSiteTerritories(){
 const file=await readFile(resolve(__dirname,'../../database/catalogs/chile-cut-2018.json'),'utf8');
 return validateTerritorialCatalog(JSON.parse(file));
}
function getSiteTerritories(){
 return siteTerritories??=readSiteTerritories().catch(error=>{
   siteTerritories=undefined;
   throw error;
 });
}

const uuid=z.uuid();
const examCode=z.string().regex(/^[a-z0-9_]{3,40}$/);
const pdfFileName=z.string().trim().min(5).max(120).regex(/[.]pdf$/i)
  .refine(value=>!/[\/\\\x00-\x1f]/.test(value));
const medicalRequest=z.object({
  fileName:pdfFileName,
  prescriberName:z.string().trim().min(3).max(150),
  // Compatibilidad con clientes anteriores. La referencia administrativa se
  // asigna siempre en el servidor al persistir el PDF, nunca desde este valor.
  documentReference:z.string().trim().min(6).max(150).optional(),
  requestDate:z.iso.date(),
  patientIdentityConfirmed:z.literal(true),
  humanReviewConfirmed:z.literal(true),
});
function medicalRequestHeaders(req:express.Request){
  try {
    const legacyReference=req.get('x-request-reference');
    return {
      fileName:decodeURIComponent(req.get('x-request-filename')??''),
      prescriberName:decodeURIComponent(req.get('x-request-prescriber')??''),
      documentReference:legacyReference?decodeURIComponent(legacyReference):undefined,
      requestDate:req.get('x-request-date'),
      patientIdentityConfirmed:req.get('x-request-identity-confirmed')==='true',
      humanReviewConfirmed:req.get('x-request-reviewed')==='true',
    };
  } catch {
    return undefined;
  }
}
const laboratoryId=uuid;
const labPath=async(req:express.Request,res:express.Response,next:express.NextFunction)=>{
  if(!laboratoryId.safeParse(req.params.labId).success){
    res.status(404).json({error:{code:'NOT_FOUND'}});return;
  }
  next();
};

/**
 * Rutas exclusivas de Vitalia PRINCIPAL. Nunca reutilizan un permiso
 * de DEMO ni obtienen un laboratorio de una variable de entorno.
 * Todos los recursos de operador se limitan por labId y pertenencia activa.
 */
export function createSilMainRouter(auth:Pick<AuthServices,'find'>,
  main:SilMainServices, notifyPublication=sendPublicationNotice,
  verifyExistingEmail=createRegistrationEmailVerifier(readEmailRecoveryConfig(process.env),Date.now,
    (config,email,_subject,body)=>sendPatientEmail(config,email,'Confirma tu correo - Vitalia Health',
      body.replace('código de registro','código de verificación').replace('solicitaste el registro','solicitaste esta verificación')))) {
  const router=Router();
  const allowOperatorActivation=createAccountAwareAttemptLimiter();
  // Activación pública solo con invitación de 256 bits ya emitida por admin.
  // No requiere contraseña de otro usuario ni permite elegir un rol.
  router.post('/operators/activate',async(req,res)=>{
    res.set('Cache-Control','private, no-store');
    if(!allowOperatorActivation(req.ip??req.socket.remoteAddress??'local',req.body?.email)){
      res.status(429).json({error:{code:'RATE_LIMITED'}});return;
    }
    const data=z.object({
      email:z.string().trim().toLowerCase().pipe(z.email().max(254)),
      code:z.string().regex(/^[A-Za-z0-9_-]{43}$/),
      password:z.string().refine(v=>[...v].length>=12
        && Buffer.byteLength(v,'utf8')<=1024),
    }).strict().safeParse(req.body);
    if(!data.success){
      res.status(400).json({error:{code:'INVALID_INVITATION'}});return;
    }
    res.status(201).json(await main.activateOperator(
      data.data.email,data.data.code,data.data.password));
  });
  const allowPatientActivation=createAccountAwareAttemptLimiter();
  router.post('/patients/activate',async(req,res)=>{
    res.set('Cache-Control','no-store');
    if(!allowPatientActivation(req.ip??req.socket.remoteAddress??'local',req.body?.email)){
      res.status(429).json({error:{code:'RATE_LIMITED'}});return;
    }
    const data=z.object({
      email:z.string().trim().toLowerCase().pipe(z.email().max(254)),
      code:z.string().regex(/^[A-Za-z0-9_-]{43}$/),
      password:z.string().refine(v=>[...v].length>=12&&Buffer.byteLength(v,'utf8')<=1024),
    }).strict().safeParse(req.body);
    if(!data.success){res.status(400).json({error:{code:'INVALID_INVITATION'}});return;}
    res.status(201).json(await main.activatePatient(data.data.email,data.data.code,data.data.password));
  });
  router.use('/patient/recovery',createSilPatientRecoveryRouterDemo(auth,main.patientRecovery,'main'));
  router.use(async(req,res,next)=>{
    res.set('Cache-Control','private, no-store');
    const tokenParts=req.get('Authorization')?.split(' ');
    const token=tokenParts?.length===2 &&
      tokenParts[0].toLowerCase()==='bearer' &&
      isSessionToken(tokenParts[1])?tokenParts[1]:null;
    const account=token?await auth.find(token):null;
    if(!account){
      res.status(401).json({error:{code:'UNAUTHORIZED'}});return;
    }
    res.locals.account=account;
    next();
  });
  const administrator=(req:express.Request,res:express.Response,next:express.NextFunction)=>{
    if(res.locals.account.role!=='administrador'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    next();
  };
  const patient=(req:express.Request,res:express.Response,next:express.NextFunction)=>{
    if(res.locals.account.role!=='paciente'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    next();
  };
  const staff=(req:express.Request,res:express.Response,next:express.NextFunction)=>{
    if(!['administrador','operador_laboratorio'].includes(
      res.locals.account.role)){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    next();
  };

  router.get('/labs',staff,async(_req,res)=>{
    const result=await main.laboratoriesFor(
      res.locals.account.id,res.locals.account.role);
    res.json(result);
  });

  const siteInput=z.object({
    name:z.string().trim().min(2).max(120),
    // La misma regla de la interfaz se exige también ante clientes directos de la API.
    address:z.string().trim().min(3).max(200).refine(value =>
      /[A-Za-zÁÉÍÓÚÜÑáéíóúüñ]/.test(value) &&
      /\b\d{1,6}[A-Za-z]?\b|\bs\s*\/?\s*n\b/i.test(value)),
    commune:z.string().trim().min(2).max(100),
    region:z.string().trim().min(2).max(100),
    phone:z.string().trim().regex(/^[+0-9 ()-]{5,32}$/).optional(),
    email:z.string().trim().toLowerCase().pipe(z.email().max(254)).optional(),
  });
  const sitePath='/labs/:labId/sites';
  router.get('/administration-overview',administrator,async(_req,res)=>{
    res.json(await main.administrationOverview());
  });
  router.get('/site-territories',administrator,async(_req,res)=>{
    res.json(await getSiteTerritories());
  });
  router.get(sitePath,staff,labPath,async(req,res)=>{
    const {id,role}=res.locals.account;
    res.json(await main.listSites(req.params.labId as string,id,role));
  });
  const hasSelectedTerritory=async(fields:{region:string;commune:string})=>{
    const catalog=await getSiteTerritories();
    const region=catalog.regions.find(item=>item.name===fields.region);
    const provinceCodes=new Set(catalog.provinces
      .filter(item=>item.regionCode===region?.code).map(item=>item.code));
    return catalog.communes.some(item=>item.name===fields.commune &&
      provinceCodes.has(item.provinceCode));
  };
  router.post(sitePath,administrator,labPath,async(req,res)=>{
    const data=siteInput.extend({siteId:uuid.optional()}).strict().safeParse(req.body);
    if(!data.success){res.status(400).json({error:{code:'INVALID_SITE'}});return;}
    const {siteId,...fields}=data.data;
    if(!await hasSelectedTerritory(fields)){
      res.status(400).json({error:{code:'INVALID_SITE_TERRITORY'}});return;
    }

    res.status(siteId?200:201).json(await main.saveSite(
      req.params.labId as string,res.locals.account.id,fields,siteId));
  });
  router.post(sitePath+'/state',administrator,labPath,async(req,res)=>{
    const data=z.object({siteId:uuid,active:z.boolean()}).strict().safeParse(req.body);
    if(!data.success){res.status(400).json({error:{code:'INVALID_SITE'}});return;}
    res.json(await main.setSiteActive(req.params.labId as string,res.locals.account.id,
      data.data.siteId,data.data.active));
  });
  router.get('/patient/sites',patient,async(_req,res)=>{
    res.json(await main.patientSites(res.locals.account.id));
  });

  router.post('/labs',administrator,async(req,res)=>{
    const data=z.object({displayName:z.string().trim().min(3).max(150)})
      .strict().safeParse(req.body);
    if(!data.success){
      res.status(400).json({error:{code:'INVALID_LABORATORY'}});return;
    }
    res.status(201).json(await main.createLaboratory(
      data.data.displayName,res.locals.account.id));
  });

  const adminHistoryPage=z.object({
    limit:z.coerce.number().int().min(1).max(50).default(20),
    offset:z.coerce.number().int().min(0).max(10000).default(0),
  }).strict();

  router.get('/labs/:labId/operator-invitations',administrator,labPath,async(req,res)=>{
    const page=adminHistoryPage.safeParse(req.query);
    if(!page.success){
      res.status(400).json({error:{code:'INVALID_PAGINATION'}});return;
    }
    res.json(await main.listOperatorInvitations(
      req.params.labId as string,page.data.limit,page.data.offset));
  });

  router.get('/labs/:labId/administrative-audit',administrator,labPath,async(req,res)=>{
    const page=adminHistoryPage.extend({
      action:z.enum(administrativeAuditActions).optional(),
      actor:z.string().trim().min(1).max(254).optional(),
      days:z.coerce.number().int().min(1).max(365).optional(),
    }).strict().safeParse(req.query);
    if(!page.success){
      res.status(400).json({error:{code:'INVALID_PAGINATION'}});return;
    }
    const {limit,offset,...filters}=page.data;
    res.json(await main.listAdministrativeAudit(
      req.params.labId as string,limit,offset,filters));
  });

  router.post('/labs/:labId/operator-invitations/revoke',administrator,labPath,
    async(req,res)=>{
      const data=z.object({invitationId:uuid}).strict().safeParse(req.body);
      if(!data.success){
        res.status(400).json({error:{code:'INVALID_INVITATION'}});return;
      }
      res.json(await main.revokeOperatorInvitation(
        req.params.labId as string,data.data.invitationId,res.locals.account.id));
    });

  const siteAccessSchema=z.discriminatedUnion('mode',[
    z.object({mode:z.literal('all'),siteIds:z.array(uuid).length(0)}).strict(),
    z.object({mode:z.literal('selected'),siteIds:z.array(uuid).min(1).max(100)}).strict(),
  ]);

  router.post('/labs/:labId/operator-invitations',administrator,labPath,
    async(req,res)=>{
      const data=z.object({
        email:z.string().trim().toLowerCase().pipe(z.email().max(254)),
        siteAccess:siteAccessSchema.optional(),
      }).strict().safeParse(req.body);
      if(!data.success){
        res.status(400).json({error:{code:'INVALID_INVITATION'}});return;
      }
      const {email,siteAccess}=data.data;
      res.status(201).json(siteAccess
        ?await main.inviteOperator(req.params.labId as string,email,
          res.locals.account.id,siteAccess)
        :await main.inviteOperator(req.params.labId as string,email,res.locals.account.id));
    });

  // La lista de operadores se limita al laboratorio seleccionado y al administrador.
  router.get('/labs/:labId/staff',administrator,labPath,async(req,res)=>{
    res.json(await main.listStaff(req.params.labId as string));
  });

  router.post('/labs/:labId/staff',administrator,labPath,async(req,res)=>{
    const data=z.union([
      z.object({accountId:uuid,siteAccess:siteAccessSchema.optional()}).strict(),
      z.object({email:z.string().trim().toLowerCase().pipe(z.email().max(254)),
        siteAccess:siteAccessSchema.optional()}).strict(),
    ]).safeParse(req.body);
    if(!data.success){
      res.status(400).json({error:{code:'INVALID_STAFF'}});return;
    }
    const identity='accountId' in data.data?data.data.accountId:{email:data.data.email};
    const siteAccess=data.data.siteAccess;
    res.status(201).json(siteAccess
      ?await main.grantStaff(req.params.labId as string,identity,
        res.locals.account.id,siteAccess)
      :await main.grantStaff(req.params.labId as string,identity,res.locals.account.id));
  });

  // El mismo operador puede trabajar en una, varias o todas las sedes.
  router.post('/labs/:labId/staff/sites',administrator,labPath,async(req,res)=>{
    const parsed=z.object({
      accountId:uuid,siteAccess:siteAccessSchema,
    }).strict().safeParse(req.body);
    if(!parsed.success){
      res.status(400).json({error:{code:'INVALID_STAFF_SITES'}});return;
    }
    res.json(await main.setStaffSites(req.params.labId as string,
      parsed.data.accountId,res.locals.account.id,parsed.data.siteAccess));
  });

  router.post('/labs/:labId/staff/membership',administrator,labPath,async(req,res)=>{
    const data=z.object({accountId:uuid,active:z.boolean()}).strict().safeParse(req.body);
    if(!data.success){
      res.status(400).json({error:{code:'INVALID_STAFF_MEMBERSHIP'}});return;
    }
    res.json(await main.setStaffMembershipActive(
      req.params.labId as string,data.data.accountId,
      res.locals.account.id,data.data.active));
  });

  router.post('/labs/:labId/staff/review-permission',administrator,labPath,async(req,res)=>{
    const data=z.object({accountId:uuid,enabled:z.boolean()}).strict().safeParse(req.body);
    if(!data.success){
      res.status(400).json({error:{code:'INVALID_STAFF'}});return;
    }
    res.json(await main.setReviewPermission(
      req.params.labId as string,data.data.accountId,res.locals.account.id,data.data.enabled));
  });

  router.get('/labs/:labId/patients',staff,labPath,async(req,res)=>{
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    const page=z.object({
      limit:z.coerce.number().int().min(1).max(50).default(20),
      offset:z.coerce.number().int().min(0).max(10000).default(0),
      search:z.string().trim().max(120).default(''),
    }).strict().safeParse(req.query);
    if(!page.success){res.status(400).json({error:{code:'INVALID_PAGE'}});return;}
    res.json(await main.listPatients(req.params.labId as string,res.locals.account.id,page.data));
  });

  const admissionPath='/labs/:labId/patients/:patientId/profile';
  router.get(admissionPath,staff,labPath,async(req,res)=>{
    res.set('Cache-Control','private, no-store');
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    const id=uuid.safeParse(req.params.patientId);
    if(!id.success||Object.keys(req.query).length){
      res.status(400).json({error:{code:'INVALID_PROFILE'}});return;
    }
    res.json(await main.getAdmissionProfile(req.params.labId as string,res.locals.account.id,id.data));
  });
  router.post(admissionPath,staff,labPath,async(req,res)=>{
    res.set('Cache-Control','private, no-store');
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    const id=uuid.safeParse(req.params.patientId);
    const data=z.object({
      profile:admissionProfileInput,identityConfirmed:z.literal(true),
      reason:z.enum(['initial_admission','document_review','identity_rectification']),
    }).strict().safeParse(req.body);
    if(!id.success||!data.success||!data.data.profile.birthDate||Object.keys(req.query).length){
      res.status(400).json({error:{code:'INVALID_PROFILE'}});return;
    }
    res.json(await main.saveAdmissionProfile(req.params.labId as string,res.locals.account.id,
      id.data,data.data.profile,data.data.reason));
  });

  router.post('/labs/:labId/patients',staff,labPath,async(req,res)=>{
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    const data=z.object({
      patientId:uuid,
      identityEvidenceReference:z.string().trim().min(6).max(150),
      identityVerified:z.literal(true),
    }).strict().safeParse(req.body);
    if(!data.success){
      res.status(400).json({error:{code:'INVALID_PATIENT_LINK'}});return;
    }
    res.status(201).json(await main.associatePatient(
      req.params.labId as string,data.data.patientId,
      res.locals.account.id,data.data.identityEvidenceReference));
  });

  // Conteos administrativos sin información identificatoria de pacientes.
  // Nunca son públicos ni se comparten entre laboratorios.
  router.get('/labs/:labId/summary',staff,labPath,async(req,res)=>{
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    res.json(await main.operatorSummary(
      req.params.labId as string,res.locals.account.id));
  });

  router.get('/labs/:labId/orders',staff,labPath,async(req,res)=>{
    const data=z.object({
      limit:z.coerce.number().int().min(1).max(50).default(20),
      offset:z.coerce.number().int().min(0).max(10000).default(0),
      search:z.string().trim().min(1).max(254).optional(),
      status:z.enum(['registered','report_attached','report_published']).optional(),
      patientId:uuid.optional(),
      siteId:uuid.optional(),
    }).strict().safeParse(req.query);
    if(!data.success){res.status(400).json({error:{code:'INVALID_PAGE'}});return;}
    if(res.locals.account.role!=='operador_laboratorio'&&(data.data.search||data.data.patientId)){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    const {limit,offset,...filters}=data.data;
    res.json(await main.listOrders(
      req.params.labId as string,res.locals.account.id,res.locals.account.role,
      limit,offset,filters));
  });

  const allowPatientInvite=createLoginAttemptLimiter();
  const preadmissionPath='/labs/:labId/preadmissions';
  router.get(preadmissionPath,staff,labPath,async(req,res)=>{
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    if(Object.keys(req.query).length){res.status(400).json({error:{code:'INVALID_PROFILE'}});return;}
    res.json(await main.listPreadmissions(req.params.labId as string,res.locals.account.id));
  });
  router.post(preadmissionPath,staff,labPath,async(req,res)=>{
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    const data=z.object({email:z.string().trim().toLowerCase().pipe(z.email().max(254)),
      profile:preadmissionInput,identityConfirmed:z.literal(true)}).strict().safeParse(req.body);
    if(!data.success||!data.data.profile.birthDate||Object.keys(req.query).length){
      res.status(400).json({error:{code:'INVALID_PROFILE'}});return;
    }
    if(!allowPatientInvite(res.locals.account.id)){
      res.status(429).json({error:{code:'RATE_LIMITED'}});return;
    }
    const config=readEmailRecoveryConfig(process.env);
    const email=data.data.email;
    // El candidato no expone un código de respaldo: solo control de buzón.
    // En evaluación solo se admite un destinatario expresamente autorizado.
    if(config?.provider!=='gmail'||!deliverableRecoveryAddress(email)||
      (process.env.VITALIA_EVALUATION_047==='YES'&&
       !(process.env.VITALIA_047_REGISTRATION_EMAIL_ALLOWLIST??'').split(',')
        .some(item=>item.trim().toLowerCase()===email))){
      res.status(503).json({error:{code:'PREADMISSION_EMAIL_UNAVAILABLE'}});return;
    }
    const result=await main.createPreadmission(req.params.labId as string,res.locals.account.id,email,data.data.profile);
    let delivery:'accepted'|'failed'='failed';
    try{
      const sent=await sendPatientEmail(config,email,'Activa tu cuenta - Vitalia Health',
        'Abre Vitalia Health, selecciona Activar acceso con invitación e ingresa tu correo y este código:\n\n'+
        result.code+'\n\nVence en 24 horas. No compartas el código. Si no solicitaste acceso, ignora este mensaje.');
      if(sent)delivery='accepted';
    }catch{/* La ficha permanece pendiente y el operador puede cancelarla. */}
    res.status(201).json({id:result.id,email:result.email,expiresAt:result.expiresAt,
      identityReference:result.reference,delivery});
  });
  router.get(preadmissionPath+'/:id',staff,labPath,async(req,res)=>{
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    const id=uuid.safeParse(req.params.id);
    if(!id.success||Object.keys(req.query).length){res.status(400).json({error:{code:'INVALID_PROFILE'}});return;}
    res.json(await main.getPreadmission(req.params.labId as string,res.locals.account.id,id.data));
  });
  router.post(preadmissionPath+'/:id',staff,labPath,async(req,res)=>{
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    const id=uuid.safeParse(req.params.id);
    const data=z.object({revision:z.string().regex(/^\d{1,18}$/),
      profile:preadmissionInput,identityConfirmed:z.literal(true)}).strict().safeParse(req.body);
    if(!id.success||!data.success||!data.data.profile.birthDate||Object.keys(req.query).length){
      res.status(400).json({error:{code:'INVALID_PROFILE'}});return;
    }
    res.json(await main.updatePreadmission(req.params.labId as string,res.locals.account.id,id.data,
      data.data.revision,data.data.profile));
  });
  router.post(preadmissionPath+'/:id/cancel',staff,labPath,async(req,res)=>{
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    const id=uuid.safeParse(req.params.id);
    if(!id.success||!z.object({}).strict().safeParse(req.body).success||Object.keys(req.query).length){
      res.status(400).json({error:{code:'INVALID_PROFILE'}});return;
    }
    res.json(await main.cancelPreadmission(req.params.labId as string,res.locals.account.id,id.data));
  });
  router.get('/labs/:labId/patient-invitations/status',staff,labPath,async(req,res)=>{
    res.set('Cache-Control','private, no-store');
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    const data=z.object({email:z.string().trim().toLowerCase().pipe(z.email().max(254))}).strict().safeParse(req.query);
    if(!data.success){res.status(400).json({error:{code:'INVALID_INVITATION'}});return;}
    res.json(await main.patientInvitationStatus(req.params.labId as string,
      res.locals.account.id,data.data.email));
  });
  router.post('/labs/:labId/patient-invitations',staff,labPath,async(req,res)=>{
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    if(!allowPatientInvite(res.locals.account.id)){
      res.status(429).json({error:{code:'RATE_LIMITED'}});return;
    }
    res.set('Cache-Control','private, no-store');
    const {email,...evidence}=req.body??{};
    const address=z.string().trim().toLowerCase().pipe(z.email().max(254)).safeParse(email);
    const data=identityEvidence.safeParse(evidence);
    if(!data.success||!address.success){res.status(400).json({error:{code:'INVALID_INVITATION'}});return;}
    const reference=admissionReference(data.data,'ADM');
    const invite=await main.invitePatient(req.params.labId as string,res.locals.account.id,
      address.data,reference);
    const config=readEmailRecoveryConfig(process.env);
    let delivery:'accepted'|'failed'|'manual'='manual';
    if(config&&deliverableRecoveryAddress(address.data)){
      const sent=await sendPatientEmail(config,address.data,'Activa tu cuenta - Vitalia Health',
        'El laboratorio ha generado una invitación para tu cuenta de Vitalia Health.\n'+
        'Abre Vitalia Health, selecciona Activar acceso con invitación e ingresa tu correo y este código:\n\n'+
        invite.code+'\n\nVence en 24 horas. Si no solicitaste el acceso, ignora este correo. No compartas el código.');
      delivery=sent?'accepted':'failed';
    }
    // El código de respaldo solo se entrega al operador autorizado.
    res.status(201).json({...invite,identityReference:reference,delivery});
  });

  const allowPatientLinkAttempt=createLoginAttemptLimiter();
  router.post('/patient/link-code',patient,async(req,res)=>{
    res.set('Cache-Control','private, no-store');
    if(!z.object({}).strict().safeParse(req.body).success){
      res.status(400).json({error:{code:'INVALID_LINK_REQUEST'}});return;
    }
    res.status(201).json(await main.issuePatientLinkCode(res.locals.account.id));
  });

  router.post('/labs/:labId/patient-link-code',staff,labPath,async(req,res)=>{
    res.set('Cache-Control','private, no-store');
    const account=res.locals.account;
    if(account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    if(!allowPatientLinkAttempt(account.id)){
      res.status(429).json({error:{code:'RATE_LIMITED'}});return;
    }
    const {code,...evidence}=req.body??{};
    const token=z.string().regex(/^[A-Za-z0-9_-]{43}$/).safeParse(code);
    const data=identityEvidence.safeParse(evidence);
    if(!data.success||!token.success){
      res.status(400).json({error:{code:'INVALID_LINK_REQUEST'}});return;
    }
    const reference=admissionReference(data.data,'VIN');
    const result=await main.redeemPatientLinkCode(req.params.labId as string,
      account.id,token.data,reference);
    res.json('identityMethod' in data.data?{...result,identityReference:reference}:result);
  });

  // Derivaciones pendientes: sin cuenta ni orden hasta que un operador
  // verifique identidad y el paciente active su acceso al laboratorio.
  router.post('/labs/:labId/medical-requests/pending',staff,labPath,
    express.raw({type:'application/pdf',limit:'2mb'}),async(req,res)=>{
      if(res.locals.account.role!=='operador_laboratorio'){
        res.status(403).json({error:{code:'FORBIDDEN'}});return;
      }
      let name:string,email:string;
      try{
        name=decodeURIComponent(req.get('x-request-filename')??'');
        email=decodeURIComponent(req.get('x-request-patient-email')??'').trim().toLowerCase();
      }catch{
        res.status(400).json({error:{code:'INVALID_PENDING_REQUEST'}});return;
      }
      const validName=pdfFileName.safeParse(name);
      const validEmail=z.union([z.literal(''),z.email().max(254)]).safeParse(email);
      const site=uuid.optional().safeParse(req.get('x-request-site-id'));
      if(!site.success||!validName.success||!validEmail.success||!Buffer.isBuffer(req.body)){
        res.status(400).json({error:{code:'INVALID_PENDING_REQUEST'}});return;
      }
      res.status(201).json(await main.savePendingMedicalRequest(
        req.params.labId as string,res.locals.account.id,
        validName.data,req.body,email||null,...(site.data?[site.data]:[])));
    });

  router.get('/labs/:labId/medical-requests/pending',staff,labPath,async(req,res)=>{
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    const page=z.object({
      limit:z.coerce.number().int().min(1).max(50).default(20),
      offset:z.coerce.number().int().min(0).max(10000).default(0),
    }).strict().safeParse(req.query);
    if(!page.success){res.status(400).json({error:{code:'INVALID_PAGE'}});return;}
    res.json(await main.listPendingMedicalRequests(req.params.labId as string,
      res.locals.account.id,page.data.limit,page.data.offset));
  });

  router.get('/labs/:labId/medical-requests/pending/:pendingId/file',
    staff,labPath,async(req,res)=>{
      if(res.locals.account.role!=='operador_laboratorio'){
        res.status(403).json({error:{code:'FORBIDDEN'}});return;
      }
      if(!uuid.safeParse(req.params.pendingId).success){
        res.status(404).json({error:{code:'NOT_FOUND'}});return;
      }
      const file=await main.downloadPendingMedicalRequest(req.params.labId as string,
        req.params.pendingId as string,res.locals.account.id);
      res.set('Cache-Control','private, no-store');
      res.set('X-Content-Type-Options','nosniff');
      res.set('Content-Type','application/pdf');
      res.set('Content-Disposition',"attachment; filename*=UTF-8''"+
        encodeURIComponent(file.fileName));
      res.set('Content-Length',String(file.bytes.length));
      res.send(file.bytes);
    });

  router.post('/labs/:labId/medical-requests/pending/:pendingId/complete',
    staff,labPath,async(req,res)=>{
      if(res.locals.account.role!=='operador_laboratorio'){
        res.status(403).json({error:{code:'FORBIDDEN'}});return;
      }
      if(!uuid.safeParse(req.params.pendingId).success){
        res.status(404).json({error:{code:'NOT_FOUND'}});return;
      }
      const parsed=medicalRequest.omit({fileName:true}).extend({
        patientId:uuid,
        siteId:uuid.optional(),
        patientEmail:z.email().max(254).transform(s=>s.trim().toLowerCase()),
        examCodes:z.array(examCode).min(1).max(6)
          .refine(items=>new Set(items).size===items.length),
      }).strict().safeParse(req.body);
      if(!parsed.success){
        res.status(400).json({error:{code:'INVALID_PENDING_COMPLETION'}});return;
      }
      const {patientId,patientEmail,examCodes,siteId,...request}=parsed.data;
      res.status(201).json(await main.completePendingMedicalRequest(
        req.params.labId as string,req.params.pendingId as string,
        res.locals.account.id,patientId,patientEmail,examCodes,request,...(siteId?[siteId]:[])));
    });

  router.post('/labs/:labId/medical-requests/pending/:pendingId/cancel',
    staff,labPath,async(req,res)=>{
      if(res.locals.account.role!=='operador_laboratorio'){
        res.status(403).json({error:{code:'FORBIDDEN'}});return;
      }
      if(!uuid.safeParse(req.params.pendingId).success){
        res.status(404).json({error:{code:'NOT_FOUND'}});return;
      }
      const parsed=z.object({
        reason:z.enum([
          'unreadable_document','duplicate_request','incorrect_information',
          'patient_mismatch','request_withdrawn','other',
        ]),
      }).strict().safeParse(req.body);
      if(!parsed.success){
        res.status(400).json({error:{code:'INVALID_PENDING_CLOSURE'}});return;
      }
      res.status(200).json(await main.cancelPendingMedicalRequest(
        req.params.labId as string,req.params.pendingId as string,
        res.locals.account.id,parsed.data.reason));
    });

  const clinicalPath='/labs/:labId/orders/:orderId/clinical';
  const clinicalOperator=(req:express.Request,res:express.Response,next:express.NextFunction)=>{
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    if(!uuid.safeParse(req.params.orderId).success){
      res.status(404).json({error:{code:'NOT_FOUND'}});return;
    }
    next();
  };
  router.get(clinicalPath,staff,labPath,clinicalOperator,async(req,res)=>{
    res.json(await main.clinicalDetails(req.params.labId as string,req.params.orderId as string,res.locals.account.id));
  });
  router.get(clinicalPath+'/audit',staff,labPath,clinicalOperator,async(req,res)=>{
    res.json(await main.recentOrderActivity(req.params.labId as string,
      req.params.orderId as string,res.locals.account.id));
  });
  router.post(clinicalPath+'/samples',staff,labPath,clinicalOperator,async(req,res)=>{
    const data=z.object({containerCode:examCode}).strict().safeParse(req.body);
    if(!data.success){res.status(400).json({error:{code:'INVALID_SAMPLE'}});return;}
    res.status(201).json(await main.receiveSample(req.params.labId as string,
      req.params.orderId as string,res.locals.account.id,data.data.containerCode));
  });
  router.post(clinicalPath+'/results/preview',staff,labPath,clinicalOperator,
    express.raw({type:'application/pdf',limit:'2mb'}),async(req,res)=>{
      if(!Buffer.isBuffer(req.body)){
        res.status(400).json({error:{code:'INVALID_RESULTS_PDF'}});return;
      }
      res.json(await main.previewAnalytes(req.params.labId as string,
        req.params.orderId as string,res.locals.account.id,req.body));
    });
  router.post(clinicalPath+'/results',staff,labPath,clinicalOperator,async(req,res)=>{
    const data=z.object({values:z.array(z.object({
      examCode,analyte:z.string().trim().min(1).max(100),numericValue:z.number().min(-1e9).max(1e9),
    }).strict()).min(1).max(100),evidenceToken:z.uuid().optional()}).strict().safeParse(req.body);
    if(!data.success){res.status(400).json({error:{code:'INVALID_RESULTS'}});return;}
    res.status(201).json(await main.recordAnalytes(req.params.labId as string,
      req.params.orderId as string,res.locals.account.id,data.data.values,data.data.evidenceToken));
  });
  router.post(clinicalPath+'/review',staff,labPath,clinicalOperator,async(req,res)=>{
    const data=z.discriminatedUnion('decision',[
      z.object({decision:z.literal('approved')}).strict(),
      z.object({decision:z.literal('returned'),reason:z.string().trim().min(5).max(300)}).strict(),
    ]).safeParse(req.body);
    if(!data.success){res.status(400).json({error:{code:'INVALID_REVIEW'}});return;}
    res.json(await main.reviewAnalytes(req.params.labId as string,req.params.orderId as string,
      res.locals.account.id,data.data.decision,'reason' in data.data?data.data.reason:undefined));
  });

  router.post(clinicalPath+'/report',staff,labPath,clinicalOperator,async(req,res)=>{
    const data=z.object({
      authorizedProfessionalName:z.string().trim().min(3).max(150),
      authorizationReference:z.string().trim().min(6).max(150),
      externallyAuthorizedAt:z.iso.datetime({offset:true}),
      patientMatchConfirmed:z.literal(true),
      resultsAuthorized:z.literal(true),
      issuerIdentity:z.object({
        firstName:z.string().trim().min(1).max(75),
        firstSurname:z.string().trim().min(1).max(75),
        confirmed:z.literal(true),
        previousName:z.string().min(1).max(303).optional(),
      }).strict().optional(),
    }).strict().safeParse(req.body);
    if(!data.success){res.status(400).json({error:{code:'INVALID_REPORT'}});return;}
    res.status(201).json(await main.generateReport(req.params.labId as string,
      req.params.orderId as string,res.locals.account.id,data.data));
  });

  router.post('/labs/:labId/orders',staff,labPath,async(req,res)=>{
    if(res.locals.account.role!=='operador_laboratorio'){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    const data=z.object({
      patientId:uuid,
        siteId:uuid.optional(),
      examCodes:z.array(examCode).min(1).max(6)
        .refine(items=>new Set(items).size===items.length),
    }).strict().safeParse(req.body);
    if(!data.success){res.status(400).json({error:{code:'INVALID_ORDER'}});return;}
    res.status(201).json(await main.createOrder(
      req.params.labId as string,data.data.patientId,
      data.data.examCodes,res.locals.account.id,...(data.data.siteId?[data.data.siteId]:[])));
  });

  router.post('/labs/:labId/medical-requests/preview',staff,labPath,
    express.raw({type:'application/pdf',limit:'2mb'}),async(req,res)=>{
      if(res.locals.account.role!=='operador_laboratorio'){
        res.status(403).json({error:{code:'FORBIDDEN'}});return;
      }
      const file=pdfFileName.safeParse(medicalRequestHeaders(req)?.fileName);
      if(!file.success||!Buffer.isBuffer(req.body)){
        res.status(400).json({error:{code:'INVALID_MEDICAL_REQUEST'}});return;
      }
      res.json(await main.previewMedicalRequest(
        req.params.labId as string,res.locals.account.id,file.data,req.body));
    });

  router.post('/labs/:labId/medical-requests',staff,labPath,
    express.raw({type:'application/pdf',limit:'2mb'}),async(req,res)=>{
      if(res.locals.account.role!=='operador_laboratorio'){
        res.status(403).json({error:{code:'FORBIDDEN'}});return;
      }
      const data=medicalRequest.extend({
        patientId:uuid,
        siteId:uuid.optional(),
        examCodes:z.array(examCode).min(1).max(6)
          .refine(items=>new Set(items).size===items.length),
      }).safeParse({
        ...medicalRequestHeaders(req),
        patientId:req.get('x-request-patient-id'),
        siteId:req.get('x-request-site-id'),
        examCodes:req.get('x-request-exam-codes')?.split(','),
      });
      if(!data.success||!Buffer.isBuffer(req.body)){
        res.status(400).json({error:{code:'INVALID_MEDICAL_REQUEST'}});return;
      }
      const {patientId,examCodes,siteId,...request}=data.data;
      res.status(201).json(await main.createOrderFromMedicalRequest(
        req.params.labId as string,patientId,examCodes,res.locals.account.id,request,req.body,...(siteId?[siteId]:[])));
    });

  router.post('/labs/:labId/orders/:orderId/medical-request',staff,labPath,
    express.raw({type:'application/pdf',limit:'2mb'}),async(req,res)=>{
      if(res.locals.account.role!=='operador_laboratorio'){
        res.status(403).json({error:{code:'FORBIDDEN'}});return;
      }
      if(!uuid.safeParse(req.params.orderId).success||!Buffer.isBuffer(req.body)){
        res.status(400).json({error:{code:'INVALID_MEDICAL_REQUEST'}});return;
      }
      const data=medicalRequest.safeParse(medicalRequestHeaders(req));
      if(!data.success){
        res.status(400).json({error:{code:'INVALID_MEDICAL_REQUEST'}});return;
      }
      res.status(201).json(await main.attachMedicalRequest(
        req.params.labId as string,req.params.orderId as string,
        res.locals.account.id,data.data,req.body));
    });
  router.get('/labs/:labId/orders/:orderId/medical-request/file',
    staff,labPath,async(req,res)=>{
      if(!uuid.safeParse(req.params.orderId).success){
        res.status(404).json({error:{code:'NOT_FOUND'}});return;
      }
      if(res.locals.account.role!=='operador_laboratorio'){
        res.status(403).json({error:{code:'FORBIDDEN'}});return;
      }
      const file=await main.downloadMedicalRequest(
        req.params.labId as string,req.params.orderId as string,
        res.locals.account.id);
      res.set('Cache-Control','private, no-store');
      res.set('X-Content-Type-Options','nosniff');
      res.set('Content-Type','application/pdf');
      res.set('Content-Disposition',
        "attachment; filename*=UTF-8''"+encodeURIComponent(file.fileName));
      res.set('Content-Length',String(file.bytes.length));
      res.send(file.bytes);
    });

  router.post('/labs/:labId/orders/:orderId/report/preview',staff,labPath,
    express.raw({type:'application/pdf',limit:'2mb'}),async(req,res)=>{
      if(res.locals.account.role!=='operador_laboratorio'){
        res.status(403).json({error:{code:'FORBIDDEN'}});return;
      }
      if(!uuid.safeParse(req.params.orderId).success||!Buffer.isBuffer(req.body)){
        res.status(400).json({error:{code:'INVALID_REPORT'}});return;
      }
      res.json(await main.previewExternalReport(req.params.labId as string,
        req.params.orderId as string,res.locals.account.id,req.body));
    });

  router.post('/labs/:labId/orders/:orderId/report',staff,labPath,
    express.raw({type:'application/pdf',limit:'2mb'}),async(req,res)=>{
      if(res.locals.account.role!=='operador_laboratorio'){
        res.status(403).json({error:{code:'FORBIDDEN'}});return;
      }
      if(!uuid.safeParse(req.params.orderId).success || !Buffer.isBuffer(req.body)){
        res.status(400).json({error:{code:'INVALID_REPORT'}});return;
      }
      let input:Record<string,unknown>;
      try{
        input={
          fileName:decodeURIComponent(req.get('x-report-filename')??''),
          authorizedProfessionalName:decodeURIComponent(req.get('x-report-authorized-professional')??''),
          authorizationReference:decodeURIComponent(req.get('x-report-authorization-ref')??''),
          externallyAuthorizedAt:req.get('x-report-authorized-at'),
          patientMatchConfirmed:req.get('x-report-patient-confirmed')==='true',
        };
      }catch{
        res.status(400).json({error:{code:'INVALID_REPORT'}});return;
      }
      const data=z.object({
        fileName:z.string().trim().min(5).max(120).regex(/[.]pdf$/i)
          .refine(v=>!/[\/\\\x00-\x1f]/.test(v)),
        authorizedProfessionalName:z.string().trim().min(3).max(150),
        authorizationReference:z.string().trim().min(6).max(150),
        externallyAuthorizedAt:z.iso.datetime({offset:true}),
        patientMatchConfirmed:z.literal(true),
      }).strict().safeParse(input);
      if(!data.success){
        res.status(400).json({error:{code:'INVALID_REPORT'}});return;
      }
      res.status(201).json(await main.attachReport(
        req.params.labId as string,req.params.orderId as string,
        res.locals.account.id,data.data,req.body));
    });

  router.get('/labs/:labId/orders/:orderId/report/file',
    staff,labPath,async(req,res)=>{
      if(res.locals.account.role!=='operador_laboratorio'){
        res.status(403).json({error:{code:'FORBIDDEN'}});return;
      }
      if(!uuid.safeParse(req.params.orderId).success){
        res.status(404).json({error:{code:'NOT_FOUND'}});return;
      }
      const file=await main.reportForReview(
        req.params.labId as string,req.params.orderId as string,
        res.locals.account.id);
      res.set('Cache-Control','private, no-store');
      res.set('X-Content-Type-Options','nosniff');
      res.set('Content-Type','application/pdf');
      res.set('Content-Disposition',
        "attachment; filename*=UTF-8''"+encodeURIComponent(file.fileName));
      res.set('Content-Length',String(file.bytes.length));
      res.send(file.bytes);
    });

  router.post('/labs/:labId/orders/:orderId/report/publish',staff,labPath,
    async(req,res)=>{
      if(res.locals.account.role!=='operador_laboratorio'){
        res.status(403).json({error:{code:'FORBIDDEN'}});return;
      }
      if(!uuid.safeParse(req.params.orderId).success){
        res.status(404).json({error:{code:'NOT_FOUND'}});return;
      }
      const data=z.object({
        operatorReviewConfirmed:z.literal(true),
      }).strict().safeParse(req.body);
      if(!data.success){
        res.status(400).json({error:{code:'INVALID_PUBLICATION'}});return;
      }
      const published=await main.publishReport(
        req.params.labId as string,req.params.orderId as string,res.locals.account.id);
      // 048: la transacción ya encoló el aviso. No usar el envío inmediato.
      if(published.notification==='pending'){
        res.status(201).json(published);return;
      }
      // Compatibilidad 047: solo la transacción ganadora llega al correo.
      // El fallo SMTP no revierte la publicación.
      let notification:'accepted'|'failed'|'skipped'='failed';
      try {
        notification=await notifyPublication(
          ()=>main.reportNotificationRecipient(published.publication.reportId));
      } catch { /* La publicación ya está confirmada en PostgreSQL. */ }
      res.status(201).json({...published,notification});
    });

  router.post('/patient/reports/overview',patient,async(req,res)=>{
    const data=z.object({
      reportIds:z.array(uuid).min(1).max(4)
        .refine(items=>new Set(items).size===items.length),
    }).strict().safeParse(req.body);
    if(!data.success){
      res.status(400).json({error:{code:'INVALID_REPORT_SELECTION'}});return;
    }
    res.json(await main.getPatientReportOverview(
      res.locals.account.id,data.data.reportIds));
  });
  router.post('/patient/reports/:id/chat',patient,async(req,res)=>{
    const data=z.object({
      question:z.string().trim().min(3).max(400),
      simple:z.boolean().optional(),
    }).strict().safeParse(req.body);
    if(!uuid.safeParse(req.params.id).success || !data.success){
      res.status(400).json({error:{code:'INVALID_QUESTION'}});return;
    }
    res.json({response:await main.askPatientReport(
      res.locals.account.id,req.params.id as string,
      data.data.question,data.data.simple)});
  });
  const allowEmailProof=createAccountAwareAttemptLimiter();
  // Nunca aceptar email ni id de cuenta enviados por el cliente. El desafío
  // solo vale para la cuenta autenticada, su credencial actual y esta sesión.
  router.post('/patient/email-verification',patient,async(req,res)=>{
    const data=z.object({code:z.string().regex(/^\d{8}$/).optional()}).strict().safeParse(req.body);
    if(!data.success||Object.keys(req.query).length){
      res.status(400).json({error:{code:'INVALID_CODE'}});return;
    }
    if(!allowEmailProof(req.ip??req.socket.remoteAddress??'local',res.locals.account.id)){
      res.status(429).json({error:{code:'RATE_LIMITED'}});return;
    }
    const sessionBinding=createHash('sha256').update(req.get('Authorization')??'').digest('hex');
    if(!data.data.code){
      const target=await main.patientEmailVerificationTarget(res.locals.account.id);
      await verifyExistingEmail.issue(target.email,target.binding+sessionBinding);
      res.json({verificationRequired:true});return;
    }
    res.json(await main.confirmPatientEmail(res.locals.account.id,(email,binding)=>
      verifyExistingEmail.consume(email,binding+sessionBinding,data.data.code!)));
  });
  router.get('/patient/profile',patient,async(_req,res)=>{
    res.json(await main.patientProfile(res.locals.account.id));
  });
  router.get('/patient/reports',patient,async(req,res)=>{
    if(Object.keys(req.query).length===0){
      res.json(await main.patientReports(res.locals.account.id));return;
    }
    const options=z.object({
      search:z.string().trim().min(1).max(150).optional(),
      laboratory:z.string().trim().min(1).max(150).optional(),
      site:z.string().trim().min(1).max(150).optional(),
      exam:z.string().regex(/^[a-z0-9_]{1,64}$/).optional(),
      period:z.enum(['30d','90d','12m']).optional(),
      limit:z.coerce.number().int().min(1).max(50).optional(),
      facets:z.literal('1').optional(),
      offset:z.coerce.number().int().min(0).max(100000).optional(),
    }).strict().safeParse(req.query);
    if(!options.success){res.status(400).json({error:{code:'INVALID_PAGE'}});return;}
    res.json(await main.patientReports(res.locals.account.id,options.data));
  });
  router.get('/patient/reports/:id/file',patient,async(req,res)=>{
    if(!uuid.safeParse(req.params.id).success){
      res.status(404).json({error:{code:'NOT_FOUND'}});return;
    }
    const file=await main.downloadPatientReport(
      res.locals.account.id,req.params.id as string);
    res.set('Cache-Control','private, no-store');
    res.set('X-Content-Type-Options','nosniff');
    res.set('Content-Type','application/pdf');
    res.set('Content-Disposition',
      "attachment; filename*=UTF-8''"+encodeURIComponent(file.fileName));
    res.set('Content-Length',String(file.bytes.length));
    res.send(file.bytes);
  });

  const errors:ErrorRequestHandler=(error,_req,res,next)=>{
    if(error instanceof SilEducationNotFound){
      res.status(404).json({error:{code:'NOT_FOUND'}});return;
    }
    if(error instanceof SilEducationBusy){
      res.status(429).json({error:{code:'ASSISTANT_RATE_LIMIT'}});return;
    }
    if(error instanceof SilEducationUnavailable){
      res.status(503).json({error:{code:'ASSISTANT_UNAVAILABLE'}});return;
    }
    if(error instanceof RegistrationCodeInvalid){
      res.status(400).json({error:{code:'INVALID_CODE'}});return;
    }
    if(error instanceof RegistrationCodeLimited){
      res.status(429).json({error:{code:'RATE_LIMITED'}});return;
    }
    if(error instanceof RegistrationEmailUnavailable){
      res.status(503).json({error:{code:'EMAIL_VERIFICATION_UNAVAILABLE'}});return;
    }
    if(error instanceof SilMainAccessDenied){
      res.status(403).json({error:{code:'FORBIDDEN'}});return;
    }
    if(error instanceof SilMainNotFound){
      res.status(404).json({error:{code:'NOT_FOUND'}});return;
    }
    if(error instanceof SilMainConflict){
      res.status(409).json({error:{code:error.code}});return;
    }
    if(error instanceof DocumentInputError){
      res.status(400).json({error:{code:'INVALID_REPORT'}});return;
    }
    if((error as {type?:string}).type==='entity.too.large'){
      res.status(413).json({error:{code:'PAYLOAD_TOO_LARGE'}});return;
    }
    next(error);
  };
  router.use(errors);
  return router;
}
