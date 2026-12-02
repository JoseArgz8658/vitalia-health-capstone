'use strict';
jest.mock('node:timers/promises',()=>({setTimeout:jest.fn(async()=>{})}));
const mail=require('../dist/sil/patient-email-recovery');
const {createSilPatientRecoveryDemo,SilRecoveryRejected}=require('../dist/sil/patient-recovery-demo');
const {hashPassword}=require('../dist/auth/password');
const email='controlled@laboratorio.cl'; // synthetic; all sends are mocked
const id='11111111-1111-4111-8111-111111111111';
const key=Buffer.alloc(32,9);
let config,send;
beforeEach(()=>{
  config=jest.spyOn(mail,'readEmailRecoveryConfig').mockReturnValue({
    signingKey:key,apiKey:'mock',from:'sender@laboratorio.cl'
  });
  send=jest.spyOn(mail,'sendEmailRecoveryCode').mockResolvedValue(true);
});
afterEach(()=>jest.restoreAllMocks());

function setup({verified=true,linked=false,active=true,strict=true,password_hash='salted-hash',role='paciente'}={}){
  const row={id,password_hash};
  const query=jest.fn(async(sql,params)=>{
    if(sql.includes('SELECT a.id,a.password_hash')){
      const requiresLink=sql.includes('vitalia_sil_main_patients');
      return {rows:active&&role==='paciente'&&(!requiresLink||linked)?[row]:[]};
    }
    if(sql.includes('vitalia_sil_main_email_evidence')){
      expect(params).toEqual([id,email]);
      expect(sql).toContain('revoked_at IS NULL');
      expect(sql).toContain('FOR SHARE');
      return {rows:verified?[{one:1}]:[]};
    }
    if(sql.includes('RETURNING expires_at'))return {rows:[{expires_at:new Date()}]};
    return {rows:[]};
  });
  const client={query,release:jest.fn()};
  const service=createSilPatientRecoveryDemo({connect:async()=>client},'main',{requireVerifiedEmail:strict});
  return {service,query,row};
}

test('048: una cuenta independiente verificada recibe código y recupera acceso',async()=>{
  const {service,query,row}=setup();
  await service.requestEmail(email);
  expect(send).toHaveBeenCalledTimes(1);
  const code=send.mock.calls[0][2];
  expect(mail.verifyEmailRecoveryCode(key,row,email,code)).toBe(true);
  await service.recover(email,code,'UnaClaveNuevaSegura123');
  expect(query.mock.calls.some(([sql])=>sql.includes('UPDATE public.vitalia_accounts'))).toBe(true);
  expect(query.mock.calls.some(([sql])=>sql.includes('DELETE FROM public.vitalia_sessions'))).toBe(true);
  expect(query.mock.calls.some(([sql,params])=>sql.includes('patient_security_audit')&&params[2]==='password_recovered')).toBe(true);
});

test.each([{verified:false},{active:false},{role:'operador_laboratorio'}])
('048: rechaza recuperar sin evidencia vigente o rol activo: %j',async(options)=>{
  const {service,query,row}=setup(options);
  await service.requestEmail(email);
  expect(send).not.toHaveBeenCalled();
  const code=mail.issueEmailRecoveryCode(key,row,email);
  await expect(service.recover(email,code,'UnaClaveNuevaSegura123')).rejects.toBeInstanceOf(SilRecoveryRejected);
  expect(query.mock.calls.some(([sql])=>sql.includes('UPDATE public.vitalia_accounts'))).toBe(false);
});

test('048: incluso una cuenta vinculada requiere correo verificado',async()=>{
  const {service}=setup({verified:false,linked:true});
  await service.requestEmail(email);
  expect(send).not.toHaveBeenCalled();
});

test('048: permite clave de respaldo autenticada sin asociación ni correo verificado',async()=>{
  const password='UnaClaveOriginalSegura123';
  const {service}=setup({verified:false,password_hash:await hashPassword(password)});
  const result=await service.generate({id,email},password);
  expect(result.recoveryKey).toHaveLength(43);
  expect(send).not.toHaveBeenCalled();
});

test('047: conserva restricción anterior y no consulta tabla 048',async()=>{
  const a=setup({strict:false,linked:false});
  await a.service.requestEmail(email);
  expect(send).not.toHaveBeenCalled();
  const b=setup({strict:false,linked:true});
  await b.service.requestEmail(email);
  expect(send).toHaveBeenCalledTimes(1);
  expect([...a.query.mock.calls,...b.query.mock.calls].some(([sql])=>sql.includes('email_evidence'))).toBe(false);
});
