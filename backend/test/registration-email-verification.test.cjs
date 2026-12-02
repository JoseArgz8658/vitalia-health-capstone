'use strict';
const express=require('express');
const request=require('supertest');
const {createPatientRegistrar}=require('../dist/auth/registration');
const {createRegistrationEmailVerifier}=require('../dist/auth/registration-email-verifier');
const {createRegistrationRouter}=require('../dist/auth/registration-router');
const {verifyPassword}=require('../dist/auth/password');
const email='registro@laboratorio.cl';
const password='Clave-controlada-2026!';
const config={provider:'gmail',signingKey:Buffer.alloc(32,42),from:'vitalia-test@gmail.com',
  appPassword:'testpasswordonly'};
function setup(options={}){
  let time=Date.UTC(2026,11,2);
  const send=jest.fn(async()=>true);
  const db={query:jest.fn(async(_sql,params)=>({rows:[{
    id:params[0],email:params[1],role_code:'paciente',created_at:new Date(),
  }]}))};
  const verifier=createRegistrationEmailVerifier(options.disabled?null:config,()=>time,send);
  const app=express();
  app.use(express.json());
  app.use('/api/auth',createRegistrationRouter(createPatientRegistrar(db,{
    demoOnly:true,emailVerifier:verifier,syntheticRegistration:options.synthetic,
    allowedEvaluationEmails:new Set([email]),
  })));
  return {db,send,app,advance:(ms)=>{time+=ms;},
    post:(body)=>request(app).post('/api/auth/register').send(body),
    code:()=>send.mock.calls.at(-1)[3].match(/\b\d{8}\b/)[0]};
}
test('una dirección real requiere verificar el correo antes de crear la cuenta, incluso si estaba autorizada',async()=>{
  const h=setup();
  const start=await h.post({email:email.toUpperCase(),password}).expect(202);
  expect(start.body).toEqual({message:'Solicitud de registro procesada.',verificationRequired:true});
  expect(start.headers['cache-control']).toBe('no-store');
  expect(h.db.query).not.toHaveBeenCalled();
  expect(h.send.mock.calls[0].slice(1,3)).toEqual([email,'Verifica tu correo - Vitalia Health']);
  const code=h.code();
  expect(JSON.stringify(start.body)).not.toContain(code);
  expect(h.send.mock.calls[0][3]).not.toContain(password);
  const wrong=code==='00000000'?'11111111':'00000000';
  await h.post({email,password,verificationCode:wrong}).expect(422);
  await h.post({email:'otra@laboratorio.cl',password,verificationCode:code}).expect(422);
  await h.post({email,password:'Otra-clave-controlada!',verificationCode:code}).expect(422);
  expect(h.db.query).not.toHaveBeenCalled();
  const done=await h.post({email,password,verificationCode:code}).expect(202);
  expect(done.body).toEqual({message:'Solicitud de registro procesada.'});
  expect(h.db.query).toHaveBeenCalledTimes(1);
  const [sql,args]=h.db.query.mock.calls[0];
  expect(sql).toContain("'paciente'");
  expect(await verifyPassword(password,args[2])).toBe(true);
  await h.post({email,password,verificationCode:code}).expect(422);
  expect(h.db.query).toHaveBeenCalledTimes(1);
});
test('expiración, reenvío y cinco intentos fallidos invalidan códigos',async()=>{
  const h=setup();
  await h.post({email,password}).expect(202);
  const expired=h.code();
  h.advance(600001);
  await h.post({email,password,verificationCode:expired}).expect(422);
  await h.post({email,password}).expect(202);
  const current=h.code();
  const wrong=current==='00000000'?'11111111':'00000000';
  for(let i=0;i<5;i++)await h.post({email,password,verificationCode:wrong}).expect(422);
  await h.post({email,password,verificationCode:current}).expect(422);
  expect(h.db.query).not.toHaveBeenCalled();
});
test('reenvío limitado por correo; se conserva la respuesta uniforme ante duplicados',async()=>{
  const h=setup();
  h.db.query.mockRejectedValue({code:'23505',constraint:'vitalia_accounts_email_key'});
  await h.post({email,password}).expect(202);
  await h.post({email,password}).expect(202);
  await h.post({email,password}).expect(202);
  await h.post({email,password}).expect(429);
  const done=await h.post({email,password,verificationCode:h.code()}).expect(202);
  expect(done.body).toEqual({message:'Solicitud de registro procesada.'});
  expect(h.db.query.mock.calls[0][0]).not.toContain('UPDATE');
});
test('sin proveedor o con envío rechazado no se habilita la cuenta',async()=>{
  const h=setup({disabled:true});
  const r=await h.post({email,password}).expect(503);
  expect(r.body.error.code).toBe('REGISTRATION_EMAIL_UNAVAILABLE');
  await h.post({email,password,verificationCode:'12345678'}).expect(503);
  expect(h.send).not.toHaveBeenCalled();
  expect(h.db.query).not.toHaveBeenCalled();
  const failed=setup();
  failed.send.mockResolvedValueOnce(false);
  await failed.post({email,password}).expect(503);
  await failed.post({email,password,verificationCode:failed.code()}).expect(422);
  await failed.post({email:'persona@example.invalid',password}).expect(400);
  expect(failed.db.query).not.toHaveBeenCalled();
});
test('compatibilidad offline de evaluación no exime correos reales',async()=>{
  const h=setup({disabled:true,synthetic:true});
  await h.post({email,password}).expect(503);
  await h.post({email:'offline@example.invalid',password}).expect(202);
  expect(h.db.query).toHaveBeenCalledTimes(1);
});
