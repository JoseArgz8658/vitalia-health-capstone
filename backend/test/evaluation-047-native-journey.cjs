'use strict';

const assert = require('node:assert/strict');
const {randomUUID} = require('node:crypto');

async function verifyAdministration(root, sessions, createdLab) {
  const api = '/api/sil/main';
  async function call(token, method, path, expected, data) {
    const response = await fetch(root + path, {
      method, signal:AbortSignal.timeout(15000),
      headers:{
        ...(token ? {Authorization:'Bearer ' + token} : {}),
        ...(data ? {'Content-Type':'application/json', Origin:root} : {}),
      },
      body:data && JSON.stringify(data),
    });
    assert.equal(response.status, expected, method + ' ' + path);
    return response.json();
  }

  const admin = sessions.administrador;
  const operator = sessions.operador_laboratorio;
  const patient = sessions.paciente;
  const displayName = 'Laboratorio ficticio nativo ' + randomUUID();
  const laboratory = createdLab ?? (await call(admin, 'POST', api+'/labs', 201, {displayName})).laboratory;
  const lab = api+'/labs/'+laboratory.id;
  const {site} = await call(admin, 'POST', lab+'/sites', 201, {
    name:'Sede ficticia de prueba', address:'Calle de prueba 100', commune:'Santiago',
    region:'Metropolitana de Santiago',
  });
  const email = 'operador-native-'+randomUUID()+'@example.invalid';
  const password = randomUUID();
  const {invitation} = await call(admin, 'POST', lab+'/operator-invitations', 201, {
    email, siteAccess:{mode:'selected',siteIds:[site.id]},
  });
  await call(null, 'POST', api+'/operators/activate', 201, {email,password,code:invitation.code});
  await call(null, 'POST', api+'/operators/activate', 403, {email,password,code:invitation.code});
  const login = await call(null, 'POST', '/api/auth/login', 200, {mode:'operador_laboratorio',email,password});
  const {staff} = await call(admin, 'GET', lab+'/staff', 200);
  const member = staff.find(item => item.email === email);
  assert.deepEqual(member.siteIds, [site.id]);
  await call(admin, 'POST', lab+'/staff/review-permission', 200, {accountId:login.user.id,enabled:true});
  const {events} = await call(admin, 'GET', lab+'/administrative-audit', 200);
  for (const action of ['laboratory_created','site_created','operator_activated']) {
    assert.ok(events.some(event => event.action === action), action);
  }
  await call(patient, 'POST', api+'/labs', 403, {displayName});
  await call(operator, 'POST', api+'/labs', 403, {displayName});
  await call(admin, 'POST', lab+'/sites/state', 404, {siteId:randomUUID(), active:false});
  const {laboratories} = await call(operator, 'GET', api+'/labs', 200);
  const patientEmail = 'paciente-invitado-'+randomUUID()+'@example.invalid';
  const patientInvite = await call(operator, 'POST',
    api+'/labs/'+laboratories[0].id+'/patient-invitations', 201, {
      email:patientEmail, identityReference:'IDENTIDAD-FICTICIA-NATIVA', identityConfirmed:true,
    });
  await call(null, 'POST', api+'/patients/activate', 201, {
    email:patientEmail,password,code:patientInvite.code,
  });
  const patientLogin = await call(null, 'POST', '/api/auth/login', 200, {
    mode:'paciente',email:patientEmail,password,
  });
  assert.equal(patientLogin.user.role, 'paciente');
  console.log('Evaluación nativa: laboratorio, sede, invitación, permiso, auditoría y denegaciones comprobados.');
}

module.exports = {verifyAdministration};
