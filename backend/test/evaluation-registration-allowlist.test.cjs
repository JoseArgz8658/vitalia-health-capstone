'use strict';
const {createPatientRegistrar,readEvaluationRegistrationEmails,RegistrationEvaluationEmailError}
  =require('../dist/auth/registration');

test('registro de evaluación autoriza únicamente direcciones controladas explícitamente y conserva datos existentes',async()=>{
  const allow=readEvaluationRegistrationEmails(' Controlado@laboratorio.cl ,otro@laboratorio.cl ');
  expect([...allow]).toEqual(['controlado@laboratorio.cl','otro@laboratorio.cl']);
  expect(()=>readEvaluationRegistrationEmails('*@laboratorio.cl')).toThrow();
  expect(()=>readEvaluationRegistrationEmails('no-es-email')).toThrow();
  const db={query:jest.fn(async(_sql,args)=>({rows:[{
    id:args[0],email:args[1],role_code:'paciente',created_at:new Date(),
  }]}))};
  const register=createPatientRegistrar(db,{demoOnly:true,allowedEvaluationEmails:allow});
  const password='Clave-de-ensayo-2026!';
  await expect(register({email:'ajeno@laboratorio.cl',password})).rejects.toBeInstanceOf(RegistrationEvaluationEmailError);
  expect(db.query).not.toHaveBeenCalled();
  await register({email:'CONTROLADO@laboratorio.cl',password});
  await register({email:'ensayo@example.invalid',password});
  expect(db.query).toHaveBeenCalledTimes(2);
  expect(db.query.mock.calls[0][1]).toContain('controlado@laboratorio.cl');
  expect(db.query.mock.calls[0][1]).not.toContain(password);
});
