'use strict';

const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {registerInEdge} = require('./evaluation-047-registration.cjs');
const dockerRoot = 'http://127.0.0.1:5173';
// Fixture explícito, independiente del directorio dist (el instalador nativo
// compila el backend en una ubicación privada distinta del checkout).
const firstNames=['Francisca','Daniela','Martín','Valentina','Cristóbal','Camila',
  'Javiera','Felipe','Sofía','Tomás','Paula','Antonia'];
const surnames=['Valenzuela','Araya','Sepúlveda','Contreras','Rojas','Mella',
  'Fuentes','Tapia','Soto','Navarro'];
const slug=name=>name.normalize('NFD').replace(/\p{M}/gu,'').toLowerCase();
const evaluationAccessAccounts={
  operators:[1,2,3,4,8,9,10].map(index=>({
    email:slug(firstNames[index-1]+'.'+surnames[index-1]+'.'+
      ['central','norte'][(index-1)%2])+'@'+
      (index<=4?'altocanelo.example':'bahiaarrayan.example'),
    laboratory:index<=4?'Laboratorio Clínico Alto Canelo':'Laboratorio Clínico Bahía Arrayán',
  })),
  patients:Array.from({length:20},(_,offset)=>{
    const index=offset+1;
    return {
      email:slug(firstNames[offset%12]+(offset<12?'Valenzuela':'Araya')+
        String(24+index%60))+'@correo.example',
      laboratory:index<=12?'Laboratorio Clínico Alto Canelo':'Laboratorio Clínico Bahía Arrayán',
    };
  }),
};

async function verifySeedLogins(root, credentials){
  const entries=[
    ...evaluationAccessAccounts.operators.map(item=>({
      ...item,mode:'operador_laboratorio',password:credentials.operador.password,
    })),
    ...evaluationAccessAccounts.patients.map(item=>({
      ...item,mode:'paciente',password:credentials.paciente.password,
    })),
  ];
  assert.equal(evaluationAccessAccounts.operators.length,7);
  assert.equal(evaluationAccessAccounts.patients.length,20);
  for(const entry of entries){
    const login=await fetch(root+'/api/auth/login',{
      method:'POST',signal:AbortSignal.timeout(15000),
      headers:{'Content-Type':'application/json'},
      body:JSON.stringify({mode:entry.mode,email:entry.email,password:entry.password}),
    });
    assert.equal(login.status,200,'Inicio de sesión sintético '+entry.mode);
    const session=await login.json();
    assert.equal(session.user.role,entry.mode);
    const resource=entry.mode==='paciente'?'/api/sil/main/patient/profile':'/api/sil/main/labs';
    const response=await fetch(root+resource,{
      signal:AbortSignal.timeout(15000),headers:{Authorization:'Bearer '+session.token},
    });
    assert.equal(response.status,200,'Acceso autorizado '+entry.mode);
    const data=await response.json();
    const associations=entry.mode==='paciente'
      ?data.profile.associations.map(item=>item.laboratory)
      :data.laboratories.map(item=>item.displayName);
    assert.deepEqual(associations,[entry.laboratory], 'Asociación a laboratorio de la cuenta de evaluación');
  }
  console.log('Evaluación 047: acceso real y laboratorio asociado verificados para 7 operadores y 20 pacientes.');
}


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
  const ficha={revision:null,firstName:'Paciente',additionalNames:'De Prueba',
    firstSurname:'Evaluación',secondSurname:'Vitalia',birthDate:'1990-01-01',
    phone:'+56900000000',rut:'10.000.000-8',preferredCommuneCode:null};
  const saved=await (await call(newSession.token,'POST','/api/profile',200,JSON.stringify(ficha),json)).json();
  assert.equal(saved.profile.firstName,ficha.firstName);
  await call(newSession.token,'POST','/api/profile',409,JSON.stringify(ficha),json);
  const ownProfile=await (await call(newSession.token,'GET',sil+'/patient/profile',200)).json();
  assert.equal(ownProfile.profile.familyNames,'Evaluación Vitalia');
  assert.equal(ownProfile.profile.identifier,'10000000-8');
  assert.equal(ownProfile.profile.identifierVerified,false);
  await call(operator,'POST','/api/profile',403,JSON.stringify(ficha),json);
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
  assert.equal(registered.patients[0].identityStatus,'declared');
  const declaration=await (await call(operator,'GET',
    base+'/patients?search=10000000-8',200)).json();
  assert.deepEqual(declaration.patients,[],'Un RUT declarado no es una identidad verificada.');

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

async function verifyReportHistory(root, sessions, credentials, fixtures, newPatient) {
  const prefix = '/api/sil/main';
  const reportsPath = prefix+'/patient/reports';
  const json = {'Content-Type':'application/json'};
  const ask = async (token, path, status, method='GET', body, headers) => {
    const result = await fetch(root+path,{method,body,signal:AbortSignal.timeout(15000),
      headers:{...(token ? {Authorization:'Bearer '+token} : {}),...headers}});
    if (result.status !== status) {
      // Solo se registra el codigo de error, nunca el cuerpo ni datos de pacientes.
      const error = await result.clone().json().catch(() => null);
      const code = typeof error?.error?.code === 'string' ? error.error.code : 'unknown';
      assert.equal(result.status,status,method+' '+path.split('?')[0]+' (API: '+code+')');
    }
    return result;
  };
  const patient = sessions.paciente;
  const sofia = (await (await ask(null,'/api/auth/login',200,'POST',
    JSON.stringify(credentials.operadorBahia),json)).json()).token;
  const {laboratories} = await (await ask(sofia,prefix+'/labs',200)).json();
  assert.equal(laboratories.length,1);
  const [lab] = laboratories;
  assert.match(lab.displayName,/Bahía Arrayán/);
  assert.equal(lab.canReviewReports,true);
  assert.equal(lab.siteAccessMode,'all');
  const base = prefix+'/labs/'+lab.id;
  const {sites} = await (await ask(sofia,base+'/sites',200)).json();
  assert.equal(sites.length,2,'Sofía accede a las dos sedes activas de Bahía Arrayán.');
  const {code} = await (await ask(patient,prefix+'/patient/link-code',201,'POST','{}',json)).json();
  await ask(sofia,base+'/patient-link-code',200,'POST',JSON.stringify({
    code,identityReference:'IDENTIDAD-FICTICIA-EVALUACION',identityConfirmed:true,
  }),json);
  const {patients} = await (await ask(sofia,base+'/patients?search='+
    encodeURIComponent(credentials.paciente.email),200)).json();
  assert.equal(patients.length,1);
  const {order} = await (await ask(sofia,base+'/orders',201,'POST',JSON.stringify({
    patientId:patients[0].id,siteId:sites[0].id,examCodes:['glicemia'],
  }),json)).json();
  const clinical = (await (await ask(sofia,base+'/orders/'+order.id+'/clinical',200)).json());
  assert.equal(clinical.status,'registered','La orden nueva se mantiene registrable');
  assert.equal(clinical.results,null,'La orden nueva no contiene resultados previos');
  const path = base+'/orders/'+order.id+'/report';
  const {report} = await (await ask(sofia,path,201,'POST',
    Buffer.from(fixtures['informe-evaluacion.pdf'],'base64'),{
      'Content-Type':'application/pdf','x-report-filename':'informe-bahia-qa.pdf',
      'x-report-authorized-professional':'Profesional Ficticia',
      'x-report-authorization-ref':'AUT-EVAL-BAHIA','x-report-authorized-at':new Date(Date.now()-60_000).toISOString(),
      'x-report-patient-confirmed':'true',
    })).json();
  // La búsqueda operativa usa folio, paciente y correo. La bandeja se
  // verifica con el folio que devuelve la creación de la orden.
  const queue = await (await ask(sofia,base+'/orders?status=report_attached&siteId='+sites[0].id+
    '&search='+encodeURIComponent(String(order.orderNumber)),200)).json();
  assert.ok(queue.orders.some(row=>row.id===order.id));
  await ask(sessions.operador_laboratorio,path+'/file',403);
  await ask(sessions.operador_laboratorio,path+'/publish',403,'POST',
    JSON.stringify({operatorReviewConfirmed:true}),json);
  await ask(sofia,path+'/file',200);
  await ask(sofia,path+'/publish',201,'POST',JSON.stringify({operatorReviewConfirmed:true}),json);
  const fetchReports = async (query, token=patient) =>
    (await ask(token,reportsPath+'?'+new URLSearchParams(query),200)).json();
  const first = await fetchReports({limit:10,facets:1});
  assert.ok(first.total>=55);
  assert.equal(first.reports.length,10);
  assert.equal(first.reports[0].id,report.id);
  assert.equal(first.filters.laboratories.length,2);
  assert.ok(first.filters.exams.some(exam=>exam.code==='hba1c'));
  const tail = await fetchReports({offset:50,limit:10});
  assert.equal(first.total,tail.total);
  assert.ok(tail.reports.length>0);
  assert.ok(tail.reports.every(row=>Date.parse(row.publishedAt)<=Date.parse(first.reports.at(-1).publishedAt)));
  const older = tail.reports.at(-1);
  // Recorrido real: las cifras de un informe publicado del paciente se leen
  // de su PDF y nunca de una respuesta inventada por el modelo.
  const values = await (await ask(patient,reportsPath+'/'+older.id+'/chat',200,
    'POST',JSON.stringify({question:'¿Qué datos tengo?'}),json)).json();
  assert.equal(values.response.source,'informe');
  assert.match(values.response.answer,/Glucosa:\s*\d+(?:[.,]\d+)?\s*mg\/dL/i);
  await ask(newPatient.token,reportsPath+'/'+older.id+'/chat',404,
    'POST',JSON.stringify({question:'¿Qué datos tengo?'}),json);
  const found = await fetchReports({search:older.orderNumber});
  assert.deepEqual(found.reports.map(row=>row.id),[older.id]);
  const combined = await fetchReports({period:'30d',exam:'glicemia',laboratory:lab.displayName});
  assert.deepEqual(combined.reports.map(row=>row.id),[report.id]);
  const bySite = await fetchReports({site:sites[0].name,laboratory:lab.displayName});
  assert.deepEqual(bySite.reports.map(row=>row.id),[report.id]);
  const profile = (await (await ask(patient,prefix+'/patient/profile',200)).json()).profile;
  assert.deepEqual(new Set(profile.associations.map(item=>item.laboratory)),
    new Set(first.filters.laboratories));
  assert.ok(profile.associations.every(item=>Number.isFinite(Date.parse(item.linkedAt))));
  const excluded = await fetchReports({period:'30d',exam:'hba1c',laboratory:lab.displayName});
  assert.equal(excluded.total,0);
  const pastEnd = await fetchReports({offset:100,limit:10});
  assert.equal(pastEnd.total,first.total);
  assert.deepEqual(pastEnd.reports,[]);
  const empty = await fetchReports({facets:1},newPatient.token);
  assert.equal(empty.total,0);
  assert.deepEqual(empty.filters,{laboratories:[],sites:[],exams:[]});
  await ask(newPatient.token,reportsPath+'/'+report.id+'/file',404);
  console.log('Evaluación 047: Sofía revisó y publicó en Bahía Arrayán. Historial del paciente: 55+ informes, dos laboratorios, filtros combinados, paginación y privacidad verificados.');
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
    await verifySeedLogins(root,credentials);
    const registered=await registerInEdge(browser,registrationEmail,nativeRoot);
    const published = await postanalyticalJourney(root,sessions,credentials,fixtures,registered);
    await require('./evaluation-047-native-journey.cjs').verifyAdministration(root, sessions, createdLab);
    await verifyReportHistory(root, sessions, credentials, fixtures, registered);
    if (!nativeRoot) console.log(JSON.stringify(published));
  } finally {
    await browser.close();
  }
}
if (require.main === module) {
  main().catch(error=>{console.error(error.message);process.exitCode=1;});
}
module.exports = {postanalyticalJourney,verifyReportHistory};
