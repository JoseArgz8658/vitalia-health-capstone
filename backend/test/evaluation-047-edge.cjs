'use strict';

const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {registerInEdge} = require('./evaluation-047-registration.cjs');
const dockerRoot = 'http://127.0.0.1:5173';

async function postanalyticalJourney(root, sessions, credentials, fixtures, newSession) {
  const sil='/api/sil/main';
  const call=async (token,method,path,status,body,headers={})=>{
    const response=await fetch(root+path,{method,signal:AbortSignal.timeout(20000),
      headers:{...(token?{Authorization:'Bearer '+token}:{}),...headers},body});
    assert.equal(response.status,status,method+' '+path.split('?')[0]);
    return response;
  };
  const json={'Content-Type':'application/json'};
  const operator=sessions.operador_laboratorio;
  const patient=sessions.paciente;
  await call(patient,'GET',sil+'/administration-overview',403);
  const directory=await (await call(operator,'GET',sil+'/labs',200)).json();
  const base=sil+'/labs/'+directory.laboratories[0].id;
  const linkedEmail=newSession.user.email;
  const link=await (await call(newSession.token,'POST',sil+'/patient/link-code',201,'{}',json)).json();
  await call(operator,'POST',base+'/patient-link-code',200,JSON.stringify({
    code:link.code,identityReference:'IDENTIDAD-FICTICIA-CI',identityConfirmed:true,
  }),json);
  const registered=await (await call(operator,'GET',
    base+'/patients?search='+encodeURIComponent(linkedEmail),200)).json();
  assert.equal(registered.patients.length,1,'Registro vinculado al laboratorio');
  const {sites}=await (await call(operator,'GET',base+'/sites',200)).json();
  const site=sites.find(entry=>entry.name==='Casa matriz');
  assert.ok(site,'Sede Casa matriz disponible');
  const search=encodeURIComponent(credentials.paciente.email);
  const matched=await (await call(operator,'GET',base+'/patients?search='+search,200)).json();
  assert.equal(matched.patients.length,1,'Paciente longitudinal disponible');
  const source=Buffer.from(fixtures['solicitud-evaluacion.pdf'],'base64');
  const now=new Date().toISOString();
  const medicalHeaders={'Content-Type':'application/pdf','x-request-filename':'solicitud-evaluacion.pdf'};
  const preview=await (await call(operator,'POST',base+'/medical-requests/preview',200,source,medicalHeaders)).json();
  assert.equal(preview.state,'text_ready');
  assert.ok(preview.suggestedExams.some(exam=>exam.code==='glicemia'));
  const created=await (await call(operator,'POST',base+'/medical-requests',201,source,{
    ...medicalHeaders,'x-request-site-id':site.id,'x-request-patient-id':matched.patients[0].id,
    'x-request-exam-codes':'glicemia','x-request-reference':'SOL-EVAL-047',
    'x-request-prescriber':'Profesional Ficticia','x-request-date':now.slice(0,10),
    'x-request-identity-confirmed':'true','x-request-reviewed':'true',
  })).json();
  const order=base+'/orders/'+created.order.id;
  const pdf=Buffer.from(fixtures['informe-evaluacion.pdf'],'base64');
  const report=await (await call(operator,'POST',order+'/report',201,pdf,{
    'Content-Type':'application/pdf','x-report-filename':'informe-evaluacion.pdf',
    'x-report-authorized-professional':'Profesional Ficticia',
    'x-report-authorization-ref':'AUT-EVAL-047','x-report-authorized-at':now,
    'x-report-patient-confirmed':'true',
  })).json();
  const file=sil+'/patient/reports/'+report.report.id+'/file';
  await call(patient,'GET',file,404);
  await call(operator,'GET',order+'/report/file',200);
  await call(operator,'POST',order+'/report/publish',201,JSON.stringify({operatorReviewConfirmed:true}),json);
  const downloaded=await call(patient,'GET',file,200);
  assert.ok(Buffer.from(await downloaded.arrayBuffer()).equals(pdf),'PDF publicado y descargado sin alteraciones');
  const audit=await (await call(operator,'GET',order+'/clinical/audit',200)).json();
  assert.ok(audit.events.some(event=>event.action==='report_published'),'Publicación auditada');
  const chat = sil+'/patient/reports/'+report.report.id+'/chat';
  const question = JSON.stringify({question:'¿Qué mide la glicemia?'});
  await call(newSession.token,'POST',chat,404,question,json);
  const {response} = await (await call(patient,'POST',chat,200,question,json)).json();
  assert.equal(response.source,'catalogo');
  assert.equal(response.approved,false);
  assert.match(response.answer,/glucosa|azúcar/i);
  console.log('Evaluación 047: registro, vinculación, recepción, publicación, descarga y auditoría verificadas.');
  return { order, file };
}

async function verifyPersistedReport(credentials, fixtures, receipt) {
  const login = async account => {
    const response = await fetch(dockerRoot+'/api/auth/login',{
      method:'POST',signal:AbortSignal.timeout(15000),
      headers:{'Content-Type':'application/json'},body:JSON.stringify(account),
    });
    assert.equal(response.status,200,'Nuevo inicio de sesión después de reanudar');
    return (await response.json()).token;
  };
  const get = (path,token) => fetch(dockerRoot+path,{
    signal:AbortSignal.timeout(15000),headers:{Authorization:'Bearer '+token},
  });
  const file = await get(receipt.file,await login(credentials.paciente));
  assert.equal(file.status,200,'El informe publicado sigue disponible');
  assert.deepEqual(Buffer.from(await file.arrayBuffer()),
    Buffer.from(fixtures['informe-evaluacion.pdf'],'base64'));
  const audit = await get(receipt.order+'/clinical/audit',await login(credentials.operador));
  assert.equal(audit.status,200);
  const {events} = await audit.json();
  assert.ok(events.some(event=>event.action==='report_published'),'La publicación permanece en la auditoría');
  console.log('Reinicio Compose 047: se conservan el PDF publicado y la auditoría.');

}

async function main(){
  const {credentials, fixtures, registrationEmail, nativeRoot, receipt} = JSON.parse(readFileSync(0, 'utf8').trim());
  if (process.argv[2] === '--verify-restart') {
    await verifyPersistedReport(credentials,fixtures,receipt);
    return;
  }
  const {chromium} = require(process.env.VITALIA_JOURNEY_PLAYWRIGHT);
  if (nativeRoot && !/^http:\/\/127\.0\.0\.1:[0-9]+$/.test(nativeRoot)) {
    throw new Error('El ensayo nativo exige un origen local explícito.');
  }
  const root = nativeRoot || dockerRoot;
  const sessions={};
  let createdLab;
  const cases=[
    [credentials.administrador,'#/administracion','Operadores y permisos'],
    [credentials.operador,'#/laboratorio','Recibir solicitud'],
    [credentials.paciente,'','Mis informes'],
  ];
  const browser=await chromium.launch({
    channel:'msedge',
    args:['--host-resolver-rules=MAP vitalia-evaluacion.test 127.0.0.1, EXCLUDE localhost'],
  });
  try{
    for (const [account,route,expected] of cases){
      const page=await browser.newPage({viewport:{width:1440,height:1050}});
      try{
        const foreign=new Set();
        page.on('request',request=>{
          const url=new URL(request.url());
          if (['http:','https:'].includes(url.protocol) && url.origin!==root) foreign.add(url.origin);
        });
        await page.goto(root+'/'+route,{waitUntil:'domcontentloaded'});
        const field=page.getByRole('textbox').first();
        const bounds=await field.boundingBox({timeout:15000});
        assert.ok(bounds,'Correo visible');
        await page.mouse.click(bounds.x+bounds.width/2,bounds.y+bounds.height/2);
        await page.locator('input:focus:not([type="password"])').fill(account.email);
        await page.keyboard.press('Tab');
        await page.locator('input[type="password"]:focus').fill(account.password);
        const [login]=await Promise.all([
          page.waitForResponse(response=>response.url()===root+'/api/auth/login' && response.request().method()==='POST'),
          page.getByRole('button',{name:'Iniciar sesión',exact:true}).click(),
        ]);
        assert.equal(login.status(),200);
        const authenticated=await login.json();
        assert.equal(authenticated.user.role,account.mode);
        sessions[account.mode]=authenticated.token;
        await page.getByRole('button',{name:expected,exact:true}).first().waitFor({timeout:15000});
        assert.deepEqual([...foreign],[],'La aplicación solicitó un origen ajeno a localhost.');
        console.log('Edge 047: panel verificado para '+account.mode+'.');
        if (account.mode === 'administrador') {
          await page.getByRole('button',{name:'Registrar laboratorio',exact:true}).click();
          const input = page.locator('input:focus');
          await input.waitFor();
          await input.evaluate(() => new Promise(done =>
            requestAnimationFrame(() => requestAnimationFrame(done))));
          const displayName = 'Laboratorio ficticio desde Edge ' + Date.now();
          await input.pressSequentially(displayName,{delay:15});
          assert.equal(await input.inputValue(), displayName);
          const [created] = await Promise.all([
            page.waitForResponse(response => response.url() === root+'/api/sil/main/labs' &&
              response.request().method() === 'POST'),
            page.keyboard.press('Enter'),
          ]);
          assert.equal(created.status(),201,'Alta desde el panel administrativo');
          createdLab = (await created.json()).laboratory;
          assert.ok(createdLab?.id);
          console.log('Edge 047: el administrador creó un laboratorio (HTTP 201).');
        }
      } catch (error) {
        // Playwright puede incluir valores de campos en sus mensajes internos.
        throw new Error(account.mode+': falló la verificación del panel ('+error.name+').');
      } finally {
        await page.close();
      }
    }
    const registered=await registerInEdge(browser,registrationEmail,nativeRoot);
    const published = await postanalyticalJourney(root,sessions,credentials,fixtures,registered);
    await require('./evaluation-047-native-journey.cjs').verifyAdministration(root, sessions, createdLab);
    if (!nativeRoot) console.log(JSON.stringify(published));
  } finally {
    await browser.close();
  }
}
if (require.main === module) {
  main().catch(error=>{console.error(error.message);process.exitCode=1;});
}
module.exports = {postanalyticalJourney};
