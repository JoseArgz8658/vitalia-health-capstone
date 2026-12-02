const express=require('express');
const request=require('supertest');
const {createSilMainRouter}=require('../dist/sil/main-router');
const {createRegistrationEmailVerifier}=require('../dist/auth/registration-email-verifier');
const email='controlado@dominio-controlado.cl',id='11111111-1111-4111-8111-111111111111';
test('OTP de correo existente se liga a sesión y no acepta otro destinatario',async()=>{
  let code,recorded=0;
  const verifier=createRegistrationEmailVerifier({provider:'gmail',from:'ensayo@gmail.com',appPassword:'a'.repeat(16),signingKey:Buffer.alloc(32)},Date.now,
    async(_config,address,_subject,body)=>{expect(address).toBe(email);code=body.match(/\b\d{8}\b/)[0];return true;});
  const auth={find:async()=>({id,email,role:'paciente'})};
  const service={patientEmailVerificationTarget:async()=>({email,binding:'credential'}),
    confirmPatientEmail:async(_id,consume)=>{consume(email,'credential');recorded++;return {verified:true};}};
  const app=express();
  app.use(express.json(),createSilMainRouter(auth,service,undefined,verifier));
  const submit=(body,token='a')=>request(app).post('/patient/email-verification')
    .set('Authorization','Bearer '+token.repeat(64)).send(body);
  expect((await submit({email:'otro@dominio-controlado.cl'})).status).toBe(400);
  expect((await submit({})).status).toBe(200);
  expect((await submit({code},'b')).status).toBe(400);
  expect(recorded).toBe(0);
  expect((await submit({code})).status).toBe(200);
  expect(recorded).toBe(1);
  expect((await submit({code})).status).toBe(400);
});
