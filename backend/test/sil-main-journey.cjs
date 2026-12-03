'use strict';

const assert = require('node:assert/strict');
const {createHash, randomUUID} = require('node:crypto');
const {spawnSync} = require('node:child_process');
const {readFileSync, readdirSync, writeFileSync} = require('node:fs');
const {dirname,resolve} = require('node:path');
const {createInterface} = require('node:readline/promises');
const http = require('node:http');
const https = require('node:https');
const express = require('express');
const {Pool} = require('pg');
const {createApp} = require('../dist/app');
const {createCredentialAuthenticator} = require('../dist/auth/credentials');
const {hashPassword} = require('../dist/auth/password');
const {createPatientRegistrar} = require('../dist/auth/registration');
const {findSessionAccount, issueSession, revokeSession} = require('../dist/auth/sessions');
const {createSilMainService} = require('../dist/sil/main-service');
const {seed, inventoryForSeed} = require('../dist/database/seed-sil-demo');

const backendOrigin = 'http://127.0.0.1:3119';
const tlsDirectory = process.env.VITALIA_JOURNEY_TLS;
const webOrigin = tlsDirectory ? 'https://127.0.0.1:5173' : 'http://localhost:5173';
const origin = tlsDirectory ? webOrigin : backendOrigin;
const password = 'SoloPrueba-2026!';
const pdf = syntheticPdf([
  'Vitalia - informe ficticio','Profesional autorizante: Profesional Ficticio',
  'Referencia de autorizacion: AUT-OPERADOR-EDGE','Fecha de autorizacion: 2024-01-01',
]);
const browserRequestPdf = syntheticPdf([
  'Referencia: SOL-1004','Profesional solicitante: Persona Ficticia',
  'Fecha de solicitud: 2024-01-01','Glicemia',
]);

function syntheticPdf(lines=['Vitalia - informe ficticio']) {
  const stream = 'BT /F1 18 Tf 50 740 Td '+
    lines.map(line=>'('+line+') Tj').join(' 0 -28 Td ')+' ET';
  const objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    `<< /Length ${stream.length} >>\nstream\n${stream}\nendstream`,
  ];
  let content = '%PDF-1.4\n';
  const offsets = [];
  for (const [index, object] of objects.entries()) {
    offsets.push(content.length);
    content += `${index+1} 0 obj\n${object}\nendobj\n`;
  }
  const start = content.length;
  content += `xref\n0 ${offsets.length+1}\n0000000000 65535 f \n`;
  for (const offset of offsets) content += `${String(offset).padStart(10,'0')} 00000 n \n`;
  content += `trailer\n<< /Size ${offsets.length+1} /Root 1 0 R >>\nstartxref\n${start}\n%%EOF\n`;
  return Buffer.from(content,'ascii');
}
const migrations = resolve(__dirname, '../database/migrations');

async function prepare(db, container) {
  const target = await db.query(`SELECT current_database() AS db, current_user AS actor,
    NOT EXISTS (SELECT 1 FROM pg_tables WHERE schemaname='public') AS empty`);
  assert.deepEqual(target.rows[0], {db:'vitalia_restored', actor:'vitalia_restore', empty:true},
    'El ensayo exige una base temporal vacía.');
  const client = await db.connect();
  try {
    await client.query('BEGIN');
    await client.query(`CREATE TABLE public.vitalia_schema_migrations (
      version text PRIMARY KEY, checksum text NOT NULL,
      applied_at timestamptz NOT NULL DEFAULT now())`);
    const files = readdirSync(migrations).sort();
    for (const file of files.filter(name => /^0(?:0[1-9]|1[01])_/.test(name))) {
      const sql = readFileSync(resolve(migrations,file),'utf8');
      await client.query(sql);
      await client.query('INSERT INTO public.vitalia_schema_migrations VALUES ($1,$2)',
        [file.slice(0,-4),createHash('sha256').update(sql.replace(/\r\n/g,'\n')).digest('hex')]);
    }
    // Se recrea solo la forma del esquema legado para este ensayo sintético.
    await client.query(readFileSync(resolve(migrations,'025_preliminary_assistant.sql'),'utf8'));
    await client.query("INSERT INTO public.vitalia_schema_migrations VALUES ('012_preliminary_assistant',repeat('a',64))");
    await client.query('COMMIT');
  } catch (error) {
    await client.query('ROLLBACK');
    throw error;
  } finally {
    client.release();
  }
  const script = 'dist/database/migrate-main-sil.js';
  const verify046=!container && process.env.GITHUB_ACTIONS==='true'
    ? await exercise046(db,script) : undefined;
  const migrated = container
    ? spawnSync('docker',[
      'run','--rm','--pull=never','--network','container:'+container,
      '--mount','type=bind,source='+resolve(__dirname,'../dist')+',target=/app/dist,readonly',
      '--mount','type=bind,source='+resolve(__dirname,'../database')+',target=/app/database,readonly',
      '-e','PGHOST=127.0.0.1','-e','PGPORT=5432','-e','PGUSER=vitalia_restore',
      '-e','PGDATABASE=vitalia_restored','-e','PGPASSWORD','-e','VITALIA_ISOLATED_REHEARSAL=YES',
      '--workdir','/app','--entrypoint','node','vitalia-backend:local',script,'--rehearse',
    ],{stdio:'inherit',timeout:45000})
    : spawnSync(process.execPath,[resolve(__dirname,'../'+script),'--rehearse'],
      {stdio:'inherit',timeout:30000});
  if (migrated.error) throw migrated.error;
  assert.equal(migrated.status,0,'Falló el migrador del ensayo.');
  if(verify046)await verify046();
}

async function exercise046(db,script){
  const ran=spawnSync(process.execPath,[resolve(__dirname,'../'+script),'--rehearse-to-046'],
    {stdio:'inherit',timeout:30000});
  assert.equal(ran.status,0,'No se pudo preparar la base 046 sintética.');
  const actor=randomUUID();
  const lab=randomUUID();
  await db.query(`INSERT INTO public.vitalia_accounts(id,email,password_hash,role_code)
    VALUES ($1,'operador-historico@example.invalid',$2,'operador_laboratorio')`,
  [actor,await hashPassword(password)]);
  await db.query(`INSERT INTO public.vitalia_sil_main_laboratories(id,display_name,created_by)
    VALUES ($1,'Laboratorio histórico de ensayo',$2)`,[lab,actor]);
  await db.query(`INSERT INTO public.vitalia_sil_main_staff(lab_id,account_id,kind,granted_by)
    VALUES ($1,$2,'operator',$2)`,[lab,actor]);
  await db.query(`INSERT INTO public.vitalia_sil_main_operator_invites
    (id,lab_id,email,token_hash,issued_by,expires_at)
    VALUES ($1,$2,'invitacion-historica@example.invalid',repeat('b',64),$3,now()+interval '1 day')`,
  [randomUUID(),lab,actor]);
  const blocked=spawnSync(process.execPath,[resolve(__dirname,'../'+script),'--apply'],{
    env:{...process.env,PGDATABASE:'vitalia',VITALIA_MAIN_SIL_APPLY:'',VITALIA_MAIN_BACKUP_SHA256:''},
    encoding:'utf8',timeout:30000});
  assert.equal(blocked.status,1);
  assert.match(blocked.stderr,/exige respaldo verificable/);
  return async ()=>{
    const staff=(await db.query(`SELECT site_access_mode FROM public.vitalia_sil_main_staff
      WHERE lab_id=$1 AND account_id=$2`,[lab,actor])).rows;
    const invites=(await db.query(`SELECT site_access_mode,site_ids
      FROM public.vitalia_sil_main_operator_invites WHERE lab_id=$1`,[lab])).rows;
    assert.deepEqual(staff,[{site_access_mode:'all'}]);
    assert.deepEqual(invites,[{site_access_mode:'all',site_ids:[]}]);
    // These fixtures exist only in the empty, disposable CI PostgreSQL.
    await db.query('DELETE FROM public.vitalia_sil_main_operator_invites WHERE lab_id=$1',[lab]);
    await db.query('DELETE FROM public.vitalia_sil_main_staff WHERE lab_id=$1',[lab]);
    await db.query('DELETE FROM public.vitalia_sil_main_laboratories WHERE id=$1',[lab]);
    await db.query('DELETE FROM public.vitalia_account_roles WHERE account_id=$1',[actor]);
    await db.query('DELETE FROM public.vitalia_accounts WHERE id=$1',[actor]);
  };
}

async function verifySyntheticInventory(db,administrator,legitimateLab){
  const tx=await db.connect();
  try{
    await tx.query('BEGIN');
    await seed(tx,administrator,{operator:password,patient:password});
    const plan=await inventoryForSeed(tx);
    assert.equal(plan.originVerified,true);
    assert.equal(plan.deletionAllowed,false);
    assert.ok(plan.inventory.every(item=>item.expected===item.matched));
    assert.deepEqual(plan.dependencies,[]);
    const evaluationLab=(await tx.query(`SELECT lab_id FROM public.vitalia_sil_main_audit
      WHERE details @> '{"origin":"synthetic_seed"}' AND action='laboratory_created'
      ORDER BY lab_id LIMIT 1`)).rows[0].lab_id;
    await tx.query(`INSERT INTO public.vitalia_sil_main_sites(id,lab_id,name,address,commune,region)
      VALUES ($1,$2,'Sede ajena a la carga','Dirección de ensayo','Santiago','Metropolitana de Santiago')`,
    [randomUUID(),evaluationLab]);
    const linked=(await tx.query(`SELECT patient_id FROM public.vitalia_sil_main_patients
      WHERE lab_id=$1 AND identity_evidence_reference LIKE 'IDENTIDAD-FICTICIA-%' LIMIT 1`,
    [evaluationLab])).rows[0].patient_id;
    await tx.query(`INSERT INTO public.vitalia_sil_main_patients
      (lab_id,patient_id,verified_by,identity_evidence_reference,identity_checked_at)
      VALUES ($1,$2,$3,'VINCULO-FUERA-DE-CARGA',now())`,[legitimateLab,linked,administrator]);
    const mixed=await inventoryForSeed(tx);
    assert.ok(mixed.dependencies.some(item=>item.relation==='public.vitalia_sil_main_sites'));
    assert.ok(mixed.dependencies.some(item=>item.relation==='public.vitalia_sil_main_patients'
      && item.referenced==='vitalia_accounts'));
    assert.equal(mixed.deletionAllowed,false);
    console.log('Inventario sintético: origen y claves verificados, dependencias ajenas detectadas.');
  } finally {
    await tx.query('ROLLBACK');
    tx.release();
  }
}

async function startWeb(web) {
  const site = express();
  if (tlsDirectory) {
    site.use((request, response, next) => {
      if (!request.path.startsWith('/api/')) return next();
      const headers = {...request.headers};
      // Igual que Nginx, el salto interno recibe una solicitud del mismo origen.
      delete headers.origin;
      const upstream = http.request(backendOrigin + request.originalUrl,
        {method:request.method,headers}, incoming => {
          response.writeHead(incoming.statusCode,incoming.headers);
          incoming.pipe(response);
        });
      upstream.on('error', () => response.destroy());
      request.pipe(upstream);
    });
  }
  if (web) site.use(express.static(resolve(web)));
  const listener = tlsDirectory ? https.createServer({
    cert:readFileSync(resolve(tlsDirectory,'cert.pem')),
    key:readFileSync(resolve(tlsDirectory,'key.pem')),
  },site) : http.createServer(site);
  return new Promise((accept,reject) => {
    listener.once('error',reject);
    listener.listen(5173,'127.0.0.1',() => accept(listener));
  });
}

async function api(method, path, status, {token, json, bytes, headers={}} = {}) {
  const response = await fetch(origin+path,{
    method, signal:AbortSignal.timeout(8000),
    headers:{
      ...(token ? {Authorization:'Bearer '+token} : {}),
      ...(json ? {'Content-Type':'application/json'} : {}),
      ...headers,
    },
    body:json ? JSON.stringify(json) : bytes,
  });
  assert.equal(response.status,status,method+' '+path);
  return response;
}

async function signIn(page, account, route='') {
  await page.goto(webOrigin+'/'+route,{waitUntil:'domcontentloaded'});
  // Los campos de entrada deben estar disponibles en el árbol accesible desde el inicio.
  if(route==='' || route==='#/laboratorio' || route==='#/administracion'){
    const oldLink=page.getByRole('button',{name:'Cambiar a modo profesional',exact:true});
    assert.equal(await oldLink.count(),0);
    if(route===''){
      await page.getByRole('button',{name:'Acceso del personal de laboratorio',exact:true}).waitFor();
    }
    if(route==='#/laboratorio'){
      await page.getByRole('button',{name:'Acceso de administración',exact:true}).waitFor();
    }
  }
  const email=page.getByRole('textbox').first();
  const box=await email.boundingBox({timeout:10000});
  assert.ok(box,'Campo de correo visible');
  await page.mouse.click(box.x+box.width/2,box.y+box.height/2);
  const emailInput=page.locator('input:focus:not([type="password"])');
  await emailInput.fill(account+'@example.invalid',{timeout:10000});
  await page.keyboard.press('Tab');
  const passwordInput=page.locator('input[type="password"]:focus');
  await passwordInput.fill(password,{timeout:10000});
  const response=page.waitForResponse(r=>r.url().endsWith('/api/auth/login') && r.request().method()==='POST');
  const [login]=await Promise.all([
    response,page.getByRole('button',{name:'Iniciar sesión'}).click(),
  ]);
  if (tlsDirectory) assert.equal(new URL(login.url()).origin,webOrigin);
  assert.equal(login.status(),200,'Acceso desde Edge de '+account);
  console.log('Microsoft Edge: inició sesión '+account+'.');
}

async function reach(page, locator, description) {
  // Flutter desplaza su propia vista y crea nodos accesibles al entrar en pantalla.
  const viewport = page.viewportSize();
  await page.mouse.move(Math.min(455, viewport.width - 25), Math.min(550, viewport.height - 80));
  for(let attempt=0;attempt<14;attempt++){
    const rect=await locator.boundingBox({timeout:400}).catch(()=>null);
    if(rect && rect.y>=50 && rect.y+rect.height<=page.viewportSize().height-5)return locator;
    await page.mouse.wheel(0,rect && rect.y<50 ? -280 : 410);
    await page.waitForTimeout(170);
  }
  throw new Error('Control de operador fuera de alcance: '+description);
}

async function operatorJourney(browser, order, base, sampleOrder, samplePdf) {
  const name='VH-'+String(order.orderNumber).padStart(6,'0');
  const endpoint='/api/sil/main'+base+'/orders/'+order.id+'/report';
  const stage=async (account, task)=>{
    const page=await browser.newPage({ignoreHTTPSErrors:Boolean(tlsDirectory),viewport:{width:1440,height:1150}});
    try {
      await signIn(page,account,'#/laboratorio');
      await page.getByRole('button',{name:'Cerrar sesión'}).waitFor();
      page.on('response', response=>{
        const url=new URL(response.url());
        if(url.pathname.startsWith('/api/sil/main/')){
          console.log('Edge '+account+': '+response.request().method()+' '+url.pathname+' '+response.status());
        }
      });
      const id=value=>page.locator('[flt-semantics-identifier="'+value+'"]');
      const button=label=>page.getByRole('button',{name:label,exact:true});
      const checkbox=label=>page.getByRole('checkbox',{name:label,exact:true});
      const click=async (locator,label)=>(await reach(page,locator,label)).click();
      const confirm=async label=>{
        const control=checkbox(label);
        await reach(page,control,label);
        if(await control.getAttribute('aria-checked')==='true')return;
        const box=await control.boundingBox();
        // CheckboxListTile ubica la casilla al inicio de la fila.
        await page.mouse.click(box.x+Math.min(24,box.width/2),box.y+box.height/2);
        await control.and(page.locator('[aria-checked="true"]')).waitFor({timeout:5000});
        console.log('Microsoft Edge: confirmación marcada: '+label);
      };
      const select=async (control, orderName=name)=>{
        await click(id(control),control);
        await page.getByRole('menuitem',{name:new RegExp(orderName)}).click({timeout:7000});
      };
      try {
        return await task({page,id,button,click,select,confirm});
      } catch(error) {
        for(const message of [
          'Selecciona orden, PDF y confirma autorización y paciente.',
          'Indica una fecha válida de autorización externa.',
          'Comprueba el PDF (máximo 2 MiB) y su autorización.',
          'No fue posible conectar con el laboratorio.',
        ]){
          const seen=await page.getByText(message,{exact:true}).count();
          if(seen)console.log('Edge '+account+': '+message);
        }
        throw new Error('Estación de '+account+': '+error.message);
      }
    } finally {
      await page.close();
    }
  };

  return stage('uploader',async ({page,id,button,click,select,confirm})=>{
    const captures=process.env.VITALIA_JOURNEY_SCREENSHOTS;
    const operatorNav=page.getByRole('navigation',{name:'Navegación del operador'});
    const receive=operatorNav.getByRole('button',{name:'Recibir solicitud',exact:true});
    await receive.waitFor();
    const desktop=await receive.boundingBox();
    assert.ok(desktop && desktop.y>=0 && desktop.y+desktop.height<=140 && desktop.width>0,
      'Recibir solicitud debe estar en la navegación superior de escritorio.');
    if(captures)await page.screenshot({path:resolve(captures,'operador-escritorio.png')});
    await button('Mi perfil y permisos').click();
    await page.getByText('Revisión y publicación habilitadas',{exact:true}).waitFor();
    if(captures)await page.screenshot({path:resolve(captures,'operador-perfil.png')});
    await button('Cerrar').click();

    // Una sesión sirve para ambos tamaños y mantiene disponible el cupo
    // de autenticación de la cuenta paciente en el mismo proceso de prueba.
    await page.setViewportSize({width:390,height:844});
    await receive.click();
    const pdfPicker = button('Seleccionar solicitud PDF');
    await pdfPicker.waitFor();
    const pickerPosition = await pdfPicker.boundingBox();
    assert.ok(pickerPosition && pickerPosition.y >= 0 &&
      pickerPosition.y + pickerPosition.height <= page.viewportSize().height,
      'El selector de PDF debe quedar visible sin desplazarse en móvil.');
    const pdfReader=button('Extraer datos del PDF');
    assert.equal(await pdfReader.count(),0,'La lectura aparece al seleccionar un PDF');
    assert.equal(await button('Buscar paciente activado').count(),0);
    if(captures)await page.screenshot({path:resolve(captures,'recepcion-movil.png')});
    await button('Ver guía').click();
    await page.getByText('Guía postanalítica',{exact:true}).waitFor();
    await page.getByText(/Si el archivo está dañado/).waitFor();
    if(captures)await page.screenshot({path:resolve(captures,'guia-postanalitica-movil.png')});
    await button('Cerrar').click();
    await page.setViewportSize({width:1440,height:1150});
    const requestChooser = page.waitForEvent('filechooser');
    await click(pdfPicker, 'Seleccionar solicitud PDF');
    await (await requestChooser).setFiles({
      name: 'solicitud-ensayo.pdf', mimeType: 'application/pdf', buffer: samplePdf,
    });
    await pdfReader.waitFor();
    await button('Buscar paciente activado').waitFor();
    assert.equal(await button('Crear orden con solicitud').count(),0);
    if(captures)await page.screenshot({path:resolve(captures,'recepcion-escritorio.png')});
    console.log('Microsoft Edge: navegación y recepción verificadas a 390 y 1440 px.');
    await click(button('Órdenes'),'Órdenes');
    const sampleFolio='VH-'+String(sampleOrder.orderNumber).padStart(6,'0');
    await click(button('Abrir '+sampleFolio),'Abrir orden desde la lista');
    const clinical='/api/sil/main'+base+'/orders/'+sampleOrder.id+'/clinical/results';
    const chooseResults=page.waitForEvent('filechooser');
    const preview=page.waitForResponse(r=>r.url().endsWith(clinical+'/preview') && r.request().method()==='POST');
    await click(button('Leer PDF de resultados'),'Leer PDF de resultados');
    await (await chooseResults).setFiles({
      name:'resultados-ficticios.pdf',mimeType:'application/pdf',buffer:samplePdf,
    });
    assert.equal((await preview).status(),200);
    await page.getByText('Sugerencia del PDF: 91,2',{exact:true}).waitFor();
    await click(button('Cotejé el PDF. Completar campos vacíos'),'Completar sugerencias');
    const saved=page.waitForResponse(r=>r.url().endsWith(clinical) && r.request().method()==='POST');
    await click(button('Guardar resultados para revisión'),'Guardar resultados');
    const recorded=await saved;
    assert.equal(recorded.status(),201);
    assert.equal(recorded.request().postDataJSON().values[0].numericValue,91.2);
    console.log('Microsoft Edge: el operador cotejó y guardó la sugerencia del PDF.');
    const requestDownload=page.waitForEvent('download');
    await click(button('Descargar solicitud original'),'Descargar solicitud original');
    const requestFile=await requestDownload;
    assert.deepEqual(readFileSync(await requestFile.path()),browserRequestPdf);
    assert.equal(requestFile.suggestedFilename(),
      'solicitud-VH-'+String(sampleOrder.orderNumber).padStart(6,'0')+'.pdf');
    await click(button('Ver historial de la orden'),'Ver historial de la orden');
    const closeHistory=button('Cerrar historial');
    await closeHistory.waitFor();
    await page.getByText('Resultados registrados',{exact:true}).waitFor();
    await page.getByText('Solicitud descargada',{exact:true}).waitFor();
    await page.getByText(/uploader@example[.]invalid/).first().waitFor();
    await closeHistory.click();
    await closeHistory.waitFor({state:'hidden'});
    console.log('Microsoft Edge: el operador consultó el evento real de la orden.');
    await click(button('Órdenes'),'Órdenes');
    assert.equal(await id('sil-upload-order').count(),0);
    assert.equal(await page.getByText('Cargar informe para revisión',{exact:true}).count(),0);
    await click(page.getByRole('button',{name:/^Revisión y publicación/}),'Revisión y publicación');
    assert.equal(await id('sil-upload-order').count(),0);
    await click(page.getByText('Cargar informe para revisión',{exact:true}), 'Cargar informe para revisión');
    await select('sil-upload-order');
    const pickReport=async ()=>{
      const choose=page.waitForEvent('filechooser');
      const extracted=page.waitForResponse(response=>
        response.url().endsWith('/report/preview')&&response.request().method()==='POST');
      await click(button('Elegir archivo PDF (máx. 2 MiB)'),'Elegir archivo PDF');
      await (await choose).setFiles({name:'informe-operador.pdf',mimeType:'application/pdf',buffer:pdf});
      assert.equal((await extracted).status(),200,'La vista previa se inicia al seleccionar el PDF.');
      await button('informe-operador.pdf').waitFor({timeout:10000});
    };
    await pickReport();
    // Una búsqueda de otra orden debe descartar el documento del paciente anterior.
    const searchUpload=async folio=>{
      const input=id('sil-upload-order-search').locator('input[data-semantics-role="text-field"]');
      await reach(page,input,'Buscar orden de carga');
      await input.focus();
      const focused=input.and(page.locator(':focus'));
      await focused.waitFor({timeout:7000});
      await focused.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
      await focused.press('Control+a');
      await focused.pressSequentially(folio,{delay:18});
      assert.equal(await focused.inputValue(),folio);
      const [searched]=await Promise.all([
        page.waitForResponse(r=>{
          const url=new URL(r.url());
          return url.pathname===('/api/sil/main'+base+'/orders') &&
            url.searchParams.get('status')==='registered' &&
            url.searchParams.get('search')===folio && r.request().method()==='GET';
        }),
        click(button('Buscar órdenes disponibles'),'Buscar órdenes disponibles'),
      ]);
      assert.equal(searched.status(),200);
      const result=await searched.json();
      assert.deepEqual(result.orders.map(item=>'VH-'+String(item.orderNumber).padStart(6,'0')),[folio],
        'La búsqueda debe devolver exclusivamente la orden registrada indicada.');
      // El texto de conteo puede quedar fuera de la ventana semántica Flutter al
      // desplazarse. La selección y el estado del archivo se comprueban a continuación.
      await reach(page,id('sil-upload-order'),'Orden disponible tras búsqueda');
    };
    await searchUpload(sampleFolio);
    await button('informe-operador.pdf').waitFor({state:'hidden'});
    await select('sil-upload-order',sampleFolio);
    await reach(page,button('Elegir archivo PDF (máx. 2 MiB)'),'Selector de PDF de la nueva orden');
    assert.equal(await button('informe-operador.pdf').count(),0,'El PDF anterior debe desaparecer');
    assert.equal(await button('Adjuntar para revisión').count(),0,
      'Cambiar de orden no debe conservar el PDF ni habilitar la carga.');
    await searchUpload(name);
    await select('sil-upload-order');
    await pickReport();
    console.log('Microsoft Edge: cambiar de orden descartó el documento anterior.');
    console.log('Microsoft Edge: orden y archivo seleccionados.');
    for(const [key,value] of [
      ['sil-report-professional','Profesional Ficticio'],
      ['sil-report-reference','AUT-OPERADOR-EDGE'],
    ]){
      const input=id(key).locator('input[data-semantics-role="text-field"]');
      await reach(page,input,key);
      await input.focus();
      const focused=input.and(page.locator(':focus'));
      await focused.waitFor({timeout:7000});
      // Leer el valor precargado cuando Flutter habilita el editor real.
      await focused.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
      assert.equal(await focused.inputValue(),value,key);
    }
    await click(button('Elegir fecha de autorización'),'Elegir fecha de autorización');
    await page.getByText(/enero de 2024/i).first().waitFor();
    await button('Usar fecha').click();
    await confirm('El informe ya fue autorizado fuera de Vitalia');
    await confirm('Confirmé que el PDF corresponde al paciente de la orden');
    console.log('Microsoft Edge: datos de autorización y paciente comprobados.');
    const response=page.waitForResponse(r=>r.url().endsWith(endpoint) && r.request().method()==='POST');
    const refresh=page.waitForResponse(r=>{
      const url=new URL(r.url());
      return url.pathname===('/api/sil/main'+base+'/orders') &&
        url.searchParams.get('status')==='report_attached' &&
        url.searchParams.get('search')===name && r.request().method()==='GET';
    });
    const [uploaded,filtered]=await Promise.all([
      response,refresh,click(button('Adjuntar para revisión'),'Adjuntar para revisión'),
    ]);
    assert.equal(uploaded.status(),201,'Carga del PDF desde la estación');
    const reportId=(await uploaded.json()).report.id;
    console.log('Microsoft Edge: se adjuntó el PDF desde la estación del operador.');

    assert.equal(filtered.status(),200,'Se abrió la bandeja filtrada por el folio adjuntado.');
    assert.deepEqual((await filtered.json()).orders.map(item=>item.id),[order.id]);
    const reviewDownload=button('Descargar PDF para revisión');
    await reach(page,reviewDownload,'Descargar PDF de la revisión abierta automáticamente');
    const publication=button('Publicar informe');
    assert.equal(await publication.count(),0,'Se exige revisar antes de publicar');
    const download=page.waitForEvent('download');
    const reviewResponse=page.waitForResponse(r=>r.url().endsWith(endpoint+'/file') && r.request().method()==='GET');
    await click(reviewDownload,'Descargar para revisión');
    assert.equal((await reviewResponse).status(),200);
    assert.deepEqual(readFileSync(await (await download).path()),pdf);
    await publication.waitFor();
    assert.equal(await publication.isEnabled(),false,'Se exige confirmar el cotejo');
    await confirm('Confirmo que revisé el PDF y su autorización externa');
    const posted=page.waitForResponse(r=>r.url().endsWith(endpoint+'/publish') && r.request().method()==='POST');
    await click(publication,'Publicar informe');
    assert.equal((await posted).status(),201);
    console.log('Microsoft Edge: el mismo operador descargó, revisó y publicó el PDF.');
    return reportId;
  });
}

// La interfaz administrativa se comprueba con sesión real, no con mocks.
// Solo se leen los datos sintéticos y las acciones ya autorizadas; no
// se revocan permisos necesarios para el resto del recorrido.
async function adminJourney(browser, base) {
  const page=await browser.newPage({ignoreHTTPSErrors:Boolean(tlsDirectory),viewport:{width:1440,height:1050}});
  try {
    const responseLabs=page.waitForResponse(r=>
      new URL(r.url()).pathname==='/api/sil/main/labs' &&
      r.request().method()==='GET',{timeout:15000});
    await signIn(page,'admin','#/administracion');
    const labsHttp=await responseLabs;
    const labData=await labsHttp.json();
    console.log('Edge admin: GET /labs HTTP '+labsHttp.status()+
      ' cantidad='+String(labData.laboratories?.length ?? 'invalida'));
    assert.equal(labsHttp.status(),200);
    assert.ok(Array.isArray(labData.laboratories) &&
      labData.laboratories.length>=2,
      'La sesión de administración debe recibir ambos laboratorios de ensayo.');
    await page.getByText('Administración de laboratorios',{exact:true})
      .waitFor({timeout:15000});
    const nav=label=>page.getByRole('button',{name:label,exact:true});
    await nav('Laboratorios').waitFor();
    await nav('Operadores y permisos').waitFor();
    await nav('Actividad').waitFor();
    assert.equal(await nav('Recibir solicitud').count(),0,
      'Administración no debe presentar acciones clínicas de operador.');
    assert.equal(await nav('Publicar informe').count(),0,
      'El administrador no puede publicar informes desde su estación.');
    // Los resúmenes de la columna secundaria pueden estar fuera del
    // viewport; comprobamos controles operativos de la administración.
    await nav('Registrar laboratorio').waitFor({timeout:10000});
    if(process.env.VITALIA_JOURNEY_SCREENSHOTS){
      await page.screenshot({path:resolve(
        process.env.VITALIA_JOURNEY_SCREENSHOTS, 'administrador-laboratorios.png')});
    }

    const siteDirectory=page.waitForResponse(response=>
      new URL(response.url()).pathname==='/api/sil/main'+base+'/sites' &&
      response.request().method()==='GET');
    await nav('Sedes').click();
    assert.equal((await siteDirectory).status(),200);
    await nav('Nueva sede').waitFor();
    await nav('Nueva sede').click();
    await nav('Guardar sede').waitFor();
    await nav('Cancelar').click();
    if(process.env.VITALIA_JOURNEY_SCREENSHOTS){
      await page.screenshot({path:resolve(
        process.env.VITALIA_JOURNEY_SCREENSHOTS,'administrador-sedes.png')});
    }
    await nav('Operadores y permisos').click();
    // Flutter Canvas muestra los textos en pantalla, pero no todos son
    // localizadores HTML. Comprobar controles accesibles y la respuesta real.
    const refreshStaff=nav('Actualizar operadores');
    await refreshStaff.waitFor({timeout:10000});
    const staffResponse=page.waitForResponse(r=>
      new URL(r.url()).pathname==='/api/sil/main'+base+'/staff' &&
      r.request().method()==='GET');
    await refreshStaff.click();
    const staffHttp=await staffResponse;
    assert.equal(staffHttp.status(),200);
    const staffBody=await staffHttp.json();
    const entries=staffBody.staff ?? [];
    assert.equal(entries.length,2,'La administración debe listar ambos operadores.');
    assert.deepEqual(entries.map(m=>m.email).sort(),
      ['reviewer@example.invalid','uploader@example.invalid']);
    assert.ok(entries.every(m=>m.active && m.canReviewReports),
      'Ambos operadores tienen revisión autorizada inicialmente.');
    await nav('Retirar permiso de revisión').first().waitFor();
    if(process.env.VITALIA_JOURNEY_SCREENSHOTS){
      await page.screenshot({
        path:resolve(process.env.VITALIA_JOURNEY_SCREENSHOTS,
          'administrador-operadores.png'),
      });
      await page.setViewportSize({width:390,height:844});
      await nav('Agregar operador').waitFor();
      await page.screenshot({path:resolve(
        process.env.VITALIA_JOURNEY_SCREENSHOTS, 'administrador-movil.png')});
      await page.setViewportSize({width:1440,height:1050});
    }
    // En esta copia sintética ambos operadores tienen permiso concedido.
    // Probar el ciclo de revocación y restitución, dejando el estado original
    // para que el recorrido del operador continúe sin cambios.
    const permissionPath='/api/sil/main'+base+'/staff/review-permission';
    const permissionResponse=()=>page.waitForResponse(r=>
      new URL(r.url()).pathname===permissionPath &&
      r.request().method()==='POST');
    const confirmPermission=()=>Promise.all([
      permissionResponse(),
      nav('Confirmar permiso').click(),
    ]).then(([response])=>response);
    const revoke=nav('Retirar permiso de revisión').first();
    await (await reach(page,revoke,'Revocar revisión')).click();
    const revokedResult=await confirmPermission();
    assert.equal(revokedResult.status(),200);
    const revokedInput=revokedResult.request().postDataJSON();
    assert.equal(revokedInput.enabled,false);
    const grant=nav('Autorizar revisión');
    await (await reach(page,grant,'Restituir revisión')).waitFor();
    await grant.click();
    const grantedResult=await confirmPermission();
    assert.equal(grantedResult.status(),200);
    assert.deepEqual(grantedResult.request().postDataJSON(),{
      accountId:revokedInput.accountId,enabled:true,
    },'Solo se restituye el permiso que se revocó en el ensayo.');

    await nav('Actividad').click();
    await nav('Actualizar estado administrativo').waitFor({timeout:10000});
    assert.equal(await nav('Descargar solicitud original').count(),0,
      'La actividad administrativa no muestra documentos de órdenes.');
    assert.equal(await nav('Descargar PDF').count(),0,
      'El administrador no debe ver el portal privado del paciente.');
    if(process.env.VITALIA_JOURNEY_SCREENSHOTS){
      await page.screenshot({
        path:resolve(process.env.VITALIA_JOURNEY_SCREENSHOTS,
          'administrador-escritorio.png'),
      });
    }
    console.log('Microsoft Edge: administración, laboratorios, permisos y actividad verificados.');
  } finally {
    await page.close();
  }
}

async function browserOperatorInvitation(browser, base, site) {
  const viewport={width:1440,height:1050};
  const newPage=()=>browser.newPage({viewport,ignoreHTTPSErrors:Boolean(tlsDirectory)});
  const administration=await newPage();
  const recipient=await newPage();
  administration.setDefaultTimeout(12000);
  recipient.setDefaultTimeout(12000);
  const address='operador-edge-invitado@example.invalid';
  let stage='abrir administración';
  const button=(page,name)=>page.getByRole('button',{name,exact:true});
  const clickVisible=async (page,locator,label)=>{
    const control=await reach(page,locator,label);
    const rect=await control.boundingBox();
    assert.ok(rect,label);
    await page.mouse.click(rect.x+rect.width/2,rect.y+rect.height/2);
  };
  const request=(page,path)=>page.waitForResponse(response=>
    new URL(response.url()).pathname===path && response.request().method()==='POST',
    {timeout:15000});
  try {
    await administration.bringToFront();
    await signIn(administration,'admin','#/administracion');
    await button(administration,'Operadores y permisos').click();
    await clickVisible(administration,button(administration,'Agregar operador'),'Agregar operador');
    stage='completar correo del diálogo administrativo';
    const email=administration.locator('[flt-semantics-identifier="sil-admin-invite-email"]');
    await clickVisible(administration,email,'Correo del operador');
    await administration.locator('input:focus').pressSequentially(address);
    stage='seleccionar sede en el diálogo administrativo';
    const checkbox=administration.getByRole('checkbox',{name:new RegExp(site.name)});
    const check=await checkbox.boundingBox({timeout:5000});
    assert.ok(check,'Sede visible');
    await administration.mouse.click(check.x+24,check.y+check.height/2);
    stage='emitir invitación desde Flutter';
    const [emitted]=await Promise.all([
      request(administration,'/api/sil/main'+base+'/operator-invitations'),
      clickVisible(administration,button(administration,'Continuar'),'Continuar'),
    ]);
    assert.equal(emitted.status(),201);
    assert.deepEqual(emitted.request().postDataJSON(),{
      email:address,siteAccess:{mode:'selected',siteIds:[site.id]},
    });
    stage='abrir el cuadro de invitación emitida';
    const invite=(await emitted.json()).invitation;
    await button(administration,'He guardado el código').waitFor();
    await administration.context().grantPermissions(['clipboard-read','clipboard-write'],{origin:webOrigin});
    stage='copiar el enlace de invitación';
    await clickVisible(administration,button(administration,'Copiar enlace'),'Copiar enlace');
    const activationUrl=webOrigin+'/#/activar-operador';
    await administration.waitForFunction(
      async expected=>await navigator.clipboard.readText()===expected,activationUrl);
    stage='copiar el código de invitación';
    await clickVisible(administration,button(administration,'Copiar código'),'Copiar código');
    await administration.waitForFunction(
      async expected=>await navigator.clipboard.readText()===expected,invite.code);
    const code=await administration.evaluate(()=>navigator.clipboard.readText());
    await clickVisible(administration,button(administration,'He guardado el código'),'He guardado el código');

    stage='completar formulario de activación';
    await recipient.bringToFront();
    await recipient.goto(activationUrl,{waitUntil:'domcontentloaded'});
    await button(recipient,'Activar acceso').waitFor();
    const fields=['email','code','password','confirm'];
    for(const [index,value] of [address,code,password,password].entries()){
      const field=recipient.locator('[flt-semantics-identifier="sil-invite-'+fields[index]+'"]');
      await clickVisible(recipient,field,'Campo '+fields[index]);
      const input=recipient.locator('input:focus');
      await input.pressSequentially(value,{delay:10});
      if(await input.inputValue()!==value){
        // Al activarse un campo Flutter puede reemplazar el input del motor.
        // Reenfocarlo y pegar el valor evita seguir con una entrada parcial.
        await clickVisible(recipient,field,'Campo '+fields[index]);
        await recipient.locator('input:focus').press('Control+a');
        await recipient.keyboard.insertText(value);
        await recipient.waitForFunction(expected=>{
          let active=document.activeElement;
          while(active?.shadowRoot?.activeElement)active=active.shadowRoot.activeElement;
          return active?.value===expected;
        },value,{timeout:4000});
      }
      assert.ok(await recipient.locator('input:focus').inputValue()===value,
        'Texto introducido en '+fields[index]);
    }
    stage='enviar desde la confirmación de clave';
    const [activated]=await Promise.all([
      request(recipient,'/api/sil/main/operators/activate'),
      recipient.keyboard.press('Enter'),
    ]);
    assert.equal(activated.status(),201);
    assert.equal(new URL(activated.url()).origin,webOrigin);
    stage='iniciar sesión con la cuenta activada';
    await clickVisible(recipient,button(recipient,'Ir al inicio de sesión'),'Ir al inicio de sesión');
    await button(recipient,'Acceso de administración').waitFor();
    const loginEmail=recipient.getByRole('textbox').first();
    await clickVisible(recipient,loginEmail,'Correo del acceso de laboratorio');
    await recipient.keyboard.press('Tab');
    await recipient.locator('input[type="password"]:focus').pressSequentially(password);
    const [login]=await Promise.all([
      request(recipient,'/api/auth/login'),
      clickVisible(recipient,button(recipient,'Iniciar sesión'),'Iniciar sesión'),
    ]);
    assert.equal(login.status(),200);
    assert.equal(login.request().postDataJSON().email,address);
    assert.equal((await login.json()).user.role,'operador_laboratorio');
    await button(recipient,'Cerrar sesión').waitFor();
    console.log('Microsoft Edge: invitación administrativa, activación e ingreso de operador verificados.');
  } catch (error) {
    // No registrar el contenido del formulario, el código ni la contraseña.
    const alerts=await recipient.getByText(
      /Las contraseñas no coinciden|Utiliza una contraseña|Revisa correo|No fue posible|Escribe tu contraseña/
    ).allTextContents();
    const detail=error.message.startsWith('Control de operador fuera de alcance:')
      ? error.message : error.name;
    throw new Error('Edge invitación: '+stage+' ('+detail+'). '+alerts.join(' '));
  } finally {
    await administration.close();
    await recipient.close();
  }
}

async function browserJourney(order, base, sampleOrder, samplePdf, site) {
  const {chromium}=require(process.env.VITALIA_JOURNEY_PLAYWRIGHT);
  const browser=await chromium.launch({channel:'msedge'});
  try {
    await adminJourney(browser,base);
    const publishedId=await operatorJourney(browser,order,base,sampleOrder,samplePdf);
    const page=await browser.newPage({ignoreHTTPSErrors:Boolean(tlsDirectory),viewport:{width:390,height:844}});
    try {
      await signIn(page,'patient');
      const patientNav=page.getByRole('navigation',{name:'Navegación del paciente'});
      await patientNav.getByRole('button',
        {name:'Mis informes',exact:true}).waitFor();
      assert.equal(await page.getByRole('button',
        {name:'Recibir solicitud',exact:true}).count(),0,
        'El paciente no debe ver la estación interna del operador.');

      const help=patientNav.getByRole('button',{name:'Ayuda',exact:true});
      // La barra solo muestra flechas si realmente hay desbordamiento.
      // No reservar espacio para una flecha inexistente: con menos pestañas
      // el botón Ayuda puede caber íntegro a 390 px.
      const forward=page.getByRole('button',
        {name:'Mostrar más secciones',exact:true});
      for(let attempt=0;attempt<4;attempt++){
        const box=await help.boundingBox({timeout:500}).catch(()=>null);
        const arrowsVisible=await forward.count()>0;
        const rightEdge=page.viewportSize().width-(arrowsVisible?48:0);
        if(box && box.x>=0 && box.x+box.width<=rightEdge){
          break;
        }
        assert.ok(arrowsVisible && await forward.isEnabled(),
          'La ayuda debe ser alcanzable desde la navegación móvil.');
        await forward.click();
      }
      await help.click();
      // La presencia del botón del diálogo verifica que abrió Ayuda.
      const understood=page.getByRole('button',{name:'Entendido',exact:true});
      await understood.waitFor({timeout:10000});
      await understood.click();

      await page.getByRole('button',{name:'Mi cuenta'}).click();
      await page.getByRole('menuitem',{name:'Mi perfil'}).click();
      // El diálogo Mi perfil expone un control de cierre accesible. El
      // contenido se valida en el API real y en los tests de widgets.
      const closeProfile=page.getByRole('button',{name:'Cerrar',exact:true});
      await closeProfile.waitFor({timeout:10000});
      await closeProfile.click();
      await closeProfile.waitFor({state:'hidden'});

      const historyHeading = page.getByText('Historial de informes',{exact:true});
      assert.equal(await historyHeading.count(),0,'Inicio no muestra las herramientas del historial.');
      await patientNav.getByRole('button',{name:'Mis informes',exact:true}).click();
      await historyHeading.waitFor();
      const downloadButton=page.getByRole('button',{name:'Descargar PDF',exact:true}).first();
      await page.getByText('Último informe',{exact:true}).waitFor({timeout:20000});
      await downloadButton.waitFor({timeout:20000});
      if(process.env.VITALIA_JOURNEY_SCREENSHOTS){
        await page.setViewportSize({width:1440,height:1050});
        await downloadButton.waitFor();
        await page.screenshot({path:resolve(
          process.env.VITALIA_JOURNEY_SCREENSHOTS, 'paciente-escritorio.png')});
        await page.setViewportSize({width:390,height:844});
      }
      const downloaded=page.waitForEvent('download');
      const response=page.waitForResponse(r=>r.url().endsWith(
        '/patient/reports/'+publishedId+'/file'));
      await downloadButton.click();
      assert.equal((await response).status(),200);
      const file=await downloaded;
      assert.deepEqual(readFileSync(await file.path()),pdf);
      if(process.env.VITALIA_JOURNEY_SCREENSHOTS){
        await page.screenshot({
          path:resolve(process.env.VITALIA_JOURNEY_SCREENSHOTS,
            'paciente-movil.png'),
        });
      }
      const education = page.getByRole('button',{name:'Entender mis resultados',exact:true}).first();
      await education.click();
      await page.getByText('Entiende tus exámenes',{exact:true}).waitFor();
      const reference = page.locator('[flt-semantics-identifier="sil-education-reference"]');
      await (await reach(page,reference,'pregunta sobre rango de referencia')).click();
      const askEducation = page.getByRole('button',{name:'Consultar',exact:true});
      await reach(page,askEducation,'enviar pregunta educativa');
      const chatReply = page.waitForResponse(reply=>reply.request().method()==='POST' &&
        reply.url().endsWith('/patient/reports/'+publishedId+'/chat'));
      await askEducation.click();
      const chatHttp = await chatReply;
      assert.equal(chatHttp.status(),200);
      const {response: answer} = await chatHttp.json();
      assert.equal(answer.approved,false);
      assert.ok(answer.answer.length>0);
      if(process.env.VITALIA_JOURNEY_SCREENSHOTS)
        await page.screenshot({path:resolve(process.env.VITALIA_JOURNEY_SCREENSHOTS,
          'paciente-orientacion-movil.png')});
      console.log('Microsoft Edge: paciente consultó ayuda, perfil, orientación educativa y descargó informe publicado.');
    } finally {
      await page.close();
    }
    if(process.env.VITALIA_JOURNEY_OPERATOR_UI==='YES'){
      await browserOperatorInvitation(browser,base,site);
    }
  } finally {
    await browser.close();
  }
}

function demoAccounts(manual) {
  const raw=process.env.VITALIA_JOURNEY_DEMO_PASSWORDS;
  delete process.env.VITALIA_JOURNEY_DEMO_PASSWORDS;
  if(raw===undefined)return {};
  if(!manual)throw new Error('Los accesos del DEMO requieren el modo manual.');
  const emails={
    admin:'admin.sil@example.invalid',
    uploader:'operador.sil@example.invalid',
    patient:'paciente.sil@example.invalid',
  };
  let passwords;
  try {
    passwords=JSON.parse(raw);
  } catch {
    throw new Error('No se pudieron leer las contraseñas del ensayo.');
  }
  return Object.fromEntries(Object.entries(emails).map(([key,email])=>{
    const value=passwords?.[key];
    if(typeof value!=='string'||value.length===0||Buffer.byteLength(value,'utf8')>1024){
      throw new Error('Ingresa una contraseña válida para '+email+'.');
    }
    return [key,{email,password:value}];
  }));
}

async function main() {
  if(process.env.VITALIA_ISOLATED_REHEARSAL!=='YES' ||
    process.env.PGHOST!=='127.0.0.1' ||
    process.env.PGUSER!=='vitalia_restore' ||
    process.env.PGDATABASE!=='vitalia_restored') {
    throw new Error('Se requiere PostgreSQL aislado, vacío y accesible por loopback.');
  }
  const container=process.env.VITALIA_JOURNEY_DB_CONTAINER;
  if(container && (!/^vitalia-edge-qa-[a-f0-9]{12}$/.test(container) || process.env.PGPORT!=='55439')){
    throw new Error('El contenedor local debe pertenecer al ensayo de Edge.');
  }
  const manual=process.env.VITALIA_JOURNEY_MANUAL==='YES';
  const demo=demoAccounts(manual);
  const fixture=process.env.VITALIA_JOURNEY_FIXTURE;
  if(manual && (!process.env.VITALIA_JOURNEY_WEB || !fixture)){
    throw new Error('El ensayo manual requiere una compilación web y una ruta para el PDF ficticio.');
  }
  const db=new Pool({connectionTimeoutMillis:5000});
  let server, webServer;
  try {
    await prepare(db,container);
    const roles={
      admin:'administrador', uploader:'operador_laboratorio',
      reviewer:'operador_laboratorio', patient:'paciente', other:'paciente',
    };
    const ids={};
    const credentials=Object.fromEntries(Object.keys(roles).map(name=>[
      name,demo[name]??{email:name+'@example.invalid',password},
    ]));
    const passwordHash=await hashPassword(password);
    for(const [name,role] of Object.entries(roles)){
      ids[name]=randomUUID();
      await db.query('INSERT INTO public.vitalia_accounts(id,email,password_hash,role_code) VALUES($1,$2,$3,$4)',
        [ids[name],credentials[name].email,demo[name]?await hashPassword(credentials[name].password):passwordHash,role]);
    }

    process.env.VITALIA_SIL_MAIN_MODE='YES';
    const host=express();
    const web=process.env.VITALIA_JOURNEY_WEB;
    host.use(createApp({
      authenticate:await createCredentialAuthenticator(db,{guardPatientSession:process.env.VITALIA_SIL_MAIN_MODE==='YES'}),
      issue:(id,mode,hash)=>issueSession(db,id,mode,hash),
      find:token=>findSessionAccount(db,token),
      revoke:token=>revokeSession(db,token),
    },createPatientRegistrar(db,{demoOnly:true}),...Array(17).fill(undefined),createSilMainService(db)));
    server=await new Promise((accept,reject)=>{
      const listener=host.listen(3119,'127.0.0.1',()=>accept(listener));
      listener.once('error',reject);
    });

    if (tlsDirectory) {
      webServer=await startWeb(web);
    }

    const tokens={};
    for(const [name,mode] of Object.entries(roles)){
      const login=await api('POST','/api/auth/login',200,{
        json:{mode,...credentials[name]},
      });
      const {token}=await login.json();
      tokens[name]=token;
      const me=await api('GET','/api/auth/me',200,{token});
      assert.equal((await me.json()).user.role,mode);
    }
    const call=(actor,method,path,status,data)=>api(method,'/api/sil/main'+path,status,
      {token:tokens[actor],...data});
    const admin=(path,status,json)=>call('admin','POST',path,status,{json});
    const lab=async name=>(await (await admin('/labs',201,{displayName:name})).json()).laboratory.id;
    const base='/labs/'+await lab('Laboratorio sintético Norte');
    const otherLab='/labs/'+await lab('Laboratorio sintético Sur');
    await admin(base+'/staff',201,{accountId:ids.uploader});
    await admin(base+'/staff',201,{accountId:ids.reviewer});
    await admin(otherLab+'/staff',201,{email:credentials.reviewer.email.toUpperCase()});
    await admin(otherLab+'/staff/review-permission',200,{accountId:ids.reviewer,enabled:true});
    const northStaff = await (await call('admin', 'GET', base+'/staff', 200)).json();
    const southStaff = await (await call('admin', 'GET', otherLab+'/staff', 200)).json();
    assert.deepEqual(northStaff.staff.map(({email}) => email).sort(),
      [credentials.reviewer.email, credentials.uploader.email].sort());
    assert.deepEqual(southStaff.staff.map(({email}) => email), [credentials.reviewer.email]);
    assert.equal(northStaff.staff.find(({accountId}) => accountId === ids.reviewer)
      .canReviewReports, false, 'El permiso concedido en Sur no se aplica en Norte.');
    assert.equal(southStaff.staff[0].canReviewReports, true);
    await call('uploader', 'GET', base+'/staff', 403);
    await call('patient', 'GET', base+'/staff', 403);
    await call('admin', 'GET', base+'/medical-requests/pending', 403);
    const invitationPath=base+'/operator-invitations';
    const invitationEmail='operador-seguimiento@example.invalid';
    await admin(invitationPath,201,{email:invitationEmail});
    await admin(invitationPath,201,{email:invitationEmail});
    const invitations=await (await call('admin','GET',invitationPath,200)).json();
    assert.deepEqual(invitations.invitations.map(({status})=>status).sort(),['pending','revoked']);
    assert.ok(invitations.invitations.every(entry=>entry.email===invitationEmail &&
      !Object.hasOwn(entry,'code') && !Object.hasOwn(entry,'token_hash')));
    const otherInvitations=await (await call('admin','GET',otherLab+'/operator-invitations',200)).json();
    assert.deepEqual(otherInvitations.invitations,[]);
    const firstPage=await (await call('admin','GET',invitationPath+'?limit=1',200)).json();
    assert.equal(firstPage.invitations.length,1);
    assert.equal(firstPage.hasMore,true);
    await call('admin','GET',invitationPath+'?limit=51',400);
    await call('uploader','GET',invitationPath,403);
    const pendingInvitation=invitations.invitations.find(entry=>entry.status==='pending');
    const revokePath=invitationPath+'/revoke';
    const revoke={invitationId:pendingInvitation.id};
    await call('uploader','POST',revokePath,403,{json:revoke});
    await admin(otherLab+'/operator-invitations/revoke',404,revoke);
    await admin(revokePath,200,revoke);
    await admin(revokePath,404,revoke);
    const afterRevocation=await (await call('admin','GET',invitationPath,200)).json();
    assert.ok(afterRevocation.invitations.every(entry=>entry.status==='revoked'));
    const auditPath=base+'/administrative-audit';
    const northAudit=await (await call('admin','GET',auditPath,200)).json();
    assert.equal(northAudit.events.filter(event=>event.action==='operator_invited').length,2);
    assert.equal(northAudit.events.filter(event=>event.action==='operator_invitation_revoked').length,1);
    assert.ok(northAudit.events.every(event=>Object.keys(event).sort().join(',')===
      'action,actorEmail,createdAt,id,reviewEnabled,targetKind,targetLabel'));
    const filtered=await (await call('admin','GET',auditPath+
      '?action=operator_invited&actor='+encodeURIComponent(credentials.admin.email)+'&days=30&limit=1',200)).json();
    assert.equal(filtered.events.length,1);
    assert.equal(filtered.hasMore,true);
    assert.equal(filtered.events[0].action,'operator_invited');
    assert.equal(filtered.events[0].actorEmail,credentials.admin.email);
    assert.equal(filtered.events[0].targetKind,'operator');
    assert.ok(filtered.events[0].targetLabel.includes('@'));
    const absent=await (await call('admin','GET',auditPath+'?actor=no-such-auditor',200)).json();
    assert.deepEqual(absent.events,[]);
    await call('admin','GET',auditPath+'?action=patient_activated',400);
    await call('admin','GET',auditPath+'?days=999',400);
    const southAudit=await (await call('admin','GET',otherLab+'/administrative-audit',200)).json();
    assert.ok(southAudit.events.every(event=>event.action!=='operator_invited'));
    await call('patient','GET',auditPath,403);
    console.log('API: personal y permisos administrativos aislados por laboratorio.');
    await call('uploader','POST',base+'/patients',201,{json:{
      patientId:ids.patient,identityEvidenceReference:'verificacion-ficticia',identityVerified:true,
    }});
    const directory=await call('uploader','GET',base+'/patients?search='+encodeURIComponent(credentials.patient.email.toUpperCase())+'&limit=1',200);
    const linked=await directory.json();
    assert.deepEqual(linked.patients.map(patient=>patient.id),[ids.patient]);
    assert.equal(linked.hasMore,false);
    const otherDirectory=await call('reviewer','GET',otherLab+'/patients',200);
    assert.deepEqual((await otherDirectory.json()).patients,[]);
    await call('uploader','GET',otherLab+'/patients',403);
    const selfRegistered={email:'camino-b@example.invalid',password};
    await api('POST','/api/auth/register',202,{json:selfRegistered});
    const selfLogin=await api('POST','/api/auth/login',200,{
      json:{mode:'paciente',...selfRegistered},
    });
    const {token:selfToken}=await selfLogin.json();
    const patientCode='/api/sil/main/patient/link-code';
    const requestCode=async ()=>(await (await api('POST',patientCode,201,
      {token:selfToken,json:{}})).json()).code;
    const ownRecords='/api/sil/main/patient/reports';
    assert.deepEqual((await (await api('GET',ownRecords,200,{token:selfToken})).json()).reports,[]);
    const firstCode=await requestCode();
    const validCode=await requestCode();
    const linkPath=otherLab+'/patient-link-code';
    const verify={identityConfirmed:true,identityReference:'IDENTIDAD-FICTICIA-B'};
    await call('reviewer','POST',linkPath,404,{json:{...verify,code:firstCode}});
    await call('reviewer','POST',linkPath,400,{json:{...verify,code:validCode,identityConfirmed:false}});
    await call('uploader','POST',linkPath,403,{json:{...verify,code:validCode}});
    await call('admin','POST',linkPath,403,{json:{...verify,code:validCode}});
    const autoLink=await (await call('reviewer','POST',linkPath,200,{json:{
      code:validCode,identityMethod:'in_person_document',identityConfirmed:true,
    }})).json();
    assert.match(autoLink.identityReference,/^VIN-PRESENCIAL-[a-f0-9-]{36}$/);
    const linkEvidence=await db.query(
      'SELECT identity_evidence_reference FROM public.vitalia_sil_main_patients WHERE lab_id=$1 AND patient_id=(SELECT id FROM public.vitalia_accounts WHERE email=$2)',
      [otherLab.slice(6),selfRegistered.email]);
    assert.equal(linkEvidence.rows[0].identity_evidence_reference,autoLink.identityReference);
    await call('reviewer','POST',base+'/patient-link-code',404,{json:{...verify,code:validCode}});
    const selfDirectory=await (await call('reviewer','GET',
      otherLab+'/patients?search='+encodeURIComponent(selfRegistered.email),200)).json();
    assert.deepEqual(selfDirectory.patients.map(p=>p.email),[selfRegistered.email]);
    const unlinkedDirectory=await (await call('uploader','GET',
      base+'/patients?search='+encodeURIComponent(selfRegistered.email),200)).json();
    assert.deepEqual(unlinkedDirectory.patients,[]);
    const profileId=selfDirectory.patients[0].id;
    const profilePath=otherLab+'/patients/'+profileId+'/profile';
    const missing=await (await call('reviewer','GET',profilePath,200)).json();
    assert.equal(missing.profile,null);
    await call('uploader','GET',profilePath,403);
    await call('uploader','GET',base+'/patients/'+profileId+'/profile',404);
    await call('admin','GET',profilePath,403);
    const identity={revision:null,firstName:'Persona',additionalNames:null,
      firstSurname:'Ensayo',secondSurname:null,birthDate:'1990-01-01',phone:null,rut:'99999999-9'};
    const admission={profile:identity,reason:'initial_admission',identityConfirmed:true};
    await call('reviewer','POST',profilePath,400,{json:{...admission,identityConfirmed:false}});
    const completedAdmission=await (await call('reviewer','POST',profilePath,200,{json:admission})).json();
    assert.equal(completedAdmission.profile.rutVerified,true);
    assert.equal(completedAdmission.history[0].reason,'initial_admission');
    assert.ok(completedAdmission.history[0].changedFields.includes('rutVerification'));
    await call('reviewer','POST',profilePath,409,{json:admission});
    const corrected={...identity,revision:completedAdmission.profile.revision,firstName:'Persona Rectificada'};
    await call('reviewer','POST',profilePath,409,{json:{profile:corrected,reason:'document_review',identityConfirmed:true}});
    const finalProfile=await (await call('reviewer','POST',profilePath,200,{json:{
      profile:corrected,reason:'identity_rectification',identityConfirmed:true,
    }})).json();
    assert.equal(finalProfile.profile.firstName,'Persona Rectificada');
    await call('reviewer','POST',profilePath,409,{json:{
      profile:{...corrected,revision:finalProfile.profile.revision,rut:'11111111-1'},
      reason:'identity_rectification',identityConfirmed:true,
    }});
    assert.equal(finalProfile.history[0].reason,'identity_rectification');
    assert.deepEqual(finalProfile.history[0].changedFields,['firstName']);
    assert.ok(!JSON.stringify(finalProfile.history).includes(identity.rut));
    assert.ok(!JSON.stringify(finalProfile.history).includes(corrected.firstName));
    const expiringCode=await requestCode();
    await api('POST',patientCode,409,{token:selfToken,json:{}});
    await db.query(`UPDATE public.vitalia_sil_main_patient_link_codes
                    SET created_at=CURRENT_TIMESTAMP-INTERVAL '16 minutes',
                        expires_at=CURRENT_TIMESTAMP-INTERVAL '1 minute'
                    WHERE token_hash=$1`,
      [createHash('sha256').update(expiringCode).digest('hex')]);
    await call('reviewer','POST',base+'/patient-link-code',404,{json:{...verify,code:expiringCode}});
    const linkAudit=await db.query(
      `SELECT count(*)::int AS total FROM public.vitalia_sil_main_audit
       WHERE lab_id=$1 AND action='patient_identity_linked' AND details ? 'linkCodeId'`,
      [otherLab.split('/').at(-1)]);
    assert.equal(linkAudit.rows[0].total,1);
    const overviewPath='/administration-overview';
    await call('uploader','GET',overviewPath,403);
    const overview=await (await call('admin','GET',overviewPath,200)).json();
    assert.deepEqual(overview.laboratories.map(lab=>lab.id).sort(),
      [base.slice(6),otherLab.slice(6)].sort());
    await admin(base+'/staff',404,{email:'cuenta-inexistente@example.invalid'});
    await admin(base+'/staff',409,{email:credentials.uploader.email.toUpperCase()});
    const siteInput={name:'Sede Norte ficticia',address:'Avenida de Ensayo 10',
      commune:'Santiago',region:'Metropolitana de Santiago',email:'sede@example.invalid'};
    const northSites=base+'/sites';
    const southSites=otherLab+'/sites';
    await call('uploader','POST',northSites,403,{json:siteInput});
    await call('patient','GET',northSites,403);
    await call('uploader','GET',southSites,403);
    const siteCatalog=await (await call('admin','GET','/site-territories',200)).json();
    assert.equal(siteCatalog.regions.length,16);
    await call('uploader','GET','/site-territories',403);
    await admin(northSites,400,{...siteInput,commune:'Ancud'});
    const northSite=(await (await admin(northSites,201,siteInput)).json()).site;
    const southSite=(await (await admin(southSites,201,{...siteInput,name:'Sede Sur ficticia'})).json()).site;
    await admin(northSites,409,{...siteInput,name:siteInput.name.toUpperCase()});
    await admin(southSites,404,{...siteInput,siteId:northSite.id});
    const editedSite=(await (await admin(northSites,200,{
      ...siteInput,siteId:northSite.id,address:'Avenida de Ensayo 20',
    })).json()).site;
    assert.equal(editedSite.address,'Avenida de Ensayo 20');
    const visibleSites=(await (await call('patient','GET','/patient/sites',200)).json()).sites;
    assert.deepEqual(visibleSites.map(site=>site.id),[northSite.id]);
    assert.equal(visibleSites[0].email,'sede@example.invalid');
    assert.ok(!Object.hasOwn(visibleSites[0],'active'));
    await call('uploader','POST',base+'/orders',409,{json:{
      patientId:ids.patient,examCodes:['glicemia'],siteId:southSite.id,
    }});
    const requestPdf=syntheticPdf([
      'Referencia: SOL-1002','Profesional solicitante: Persona Ficticia',
      'Fecha de solicitud: 2024-01-01','Correo: '+credentials.patient.email,'Glicemia',
    ]);
    const intake=base+'/medical-requests';
    const requestFile={bytes:requestPdf,headers:{
      'Content-Type':'application/pdf','x-request-filename':'solicitud.pdf',
    }};
    await call('uploader','POST',otherLab+'/medical-requests/preview',403,requestFile);
    const preview=await (await call('uploader','POST',intake+'/preview',200,requestFile)).json();
    assert.equal(preview.state,'text_ready');
    assert.equal(preview.suggestedDocumentReference,'SOL-1002');
    assert.equal(preview.patientMatch.status,'candidate');
    assert.equal(preview.patientMatch.patient.id,ids.patient);
    const wrongIdentity=syntheticPdf(['Paciente: Persona Distinta','Correo: '+credentials.other.email]);
    const notLinked=(await (await call('uploader','POST',intake+'/preview',200,
      {...requestFile,bytes:wrongIdentity})).json()).patientMatch;
    assert.equal(notLinked.status,'not_found');
    assert.equal(notLinked.patient,undefined);
    assert.equal(preview.suggestedPrescriberName,'Persona Ficticia');
    assert.equal(preview.suggestedRequestDate,'2024-01-01');
    assert.ok(preview.suggestedExams.some(exam=>exam.code==='glicemia'));
    assert.equal((await (await call('uploader','GET',base+'/orders',200)).json()).orders.length,0);
    const confirmation={bytes:requestPdf,headers:{
      ...requestFile.headers,
      'x-request-patient-id':ids.patient,'x-request-exam-codes':'glicemia',
      'x-request-reference':'SOL-1002','x-request-prescriber':'Persona Ficticia',
      'x-request-date':'2024-01-01','x-request-identity-confirmed':'true',
      'x-request-reviewed':'true',
    }};
    await call('uploader','POST',intake,400,{...confirmation,headers:{
      ...confirmation.headers,'x-request-reviewed':'false',
    }});
    await call('uploader','POST',intake,404,{...confirmation,headers:{
      ...confirmation.headers,'x-request-patient-id':ids.other,
    }});
    const created=await call('uploader','POST',intake,201,confirmation);
    const registered=await created.json();
    const orderId=registered.order.id;
    assert.equal(registered.order.siteId,northSite.id);
    const adminOrders = await (await call('admin', 'GET', base+'/orders', 200)).json();
    assert.equal(adminOrders.orders.find(order=>order.id===orderId)?.siteName,northSite.name);
    await call('admin', 'GET', base+'/orders?patientId='+ids.patient, 403);
    await call('admin', 'GET', base+'/orders/'+orderId+'/medical-request/file', 403);
    assert.match(registered.request.documentReference,
      /^SOL-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/);
    assert.equal(registered.request.documentReference, 'SOL-'+registered.request.id);
    assert.notEqual(registered.request.documentReference,'SOL-1002',
      'El backend debe generar una referencia interna, no aceptar la del cliente.');
    const storedRequestReference=await db.query(
      'SELECT document_reference FROM public.vitalia_sil_main_medical_requests WHERE id=$1',
      [registered.request.id]);
    assert.equal(storedRequestReference.rows[0].document_reference,
      registered.request.documentReference);
    await call('uploader','POST',intake,409,confirmation);
    assert.equal((await (await call('uploader','GET',base+'/orders',200)).json()).orders.length,1);
    const summaryPath=base+'/summary';
    const summary=(await (await call('uploader','GET',summaryPath,200)).json()).summary;
    assert.deepEqual(summary,{
      ordersTotal:1,registered:1,inReview:0,published:0,pendingRequests:0,
    },'El resumen debe contar la tabla completa del laboratorio.');
    await call('patient','GET',summaryPath,403);
    await call('admin','GET',summaryPath,403);
    await call('uploader','GET',otherLab+'/summary',403);
    const requestPath='/orders/'+orderId+'/medical-request/file';
    await call('patient','GET',base+requestPath,403);
    await call('uploader','GET',otherLab+requestPath,403);
    await call('reviewer','GET',otherLab+requestPath,404);
    const original=await call('uploader','GET',base+requestPath,200);
    assert.deepEqual(Buffer.from(await original.arrayBuffer()),requestPdf);
    console.log('API: lectura, confirmación y registro atómico de solicitud verificados.');
    const clinical=base+'/orders/'+orderId+'/clinical';
    assert.equal((await (await call('uploader','GET',clinical,200)).json()).hasMedicalRequest,true);
    const sample=code=>({json:{containerCode:code}});
    const values={json:{values:[{examCode:'glicemia',analyte:'Glucosa',numericValue:91.2}]}};
    await call('uploader','GET',otherLab+'/orders/'+orderId+'/clinical',403);
    await call('reviewer','GET',otherLab+'/orders/'+orderId+'/clinical',404);
    await call('uploader','POST',clinical+'/results',409,values);
    await call('uploader','POST',clinical+'/samples',409,sample('edta'));
    const resultsPreview=clinical+'/results/preview';
    const resultsPdf=(barcode,...lines)=>({bytes:syntheticPdf([
      'Vitalia - resultados ficticios','Muestra: '+barcode,...lines,
    ]),headers:{'Content-Type':'application/pdf'}});
    const wrongBarcode='LAB-'+randomUUID().toUpperCase();
    await call('uploader','POST',resultsPreview,409,resultsPdf(wrongBarcode,'Glucosa 91,2 mg/dL'));
    const {barcode}=await (await call('uploader','POST',clinical+'/samples',201,sample('fluoride'))).json();
    const matching=resultsPdf(barcode,'Glucosa 91,2 mg/dL');
    await call('patient','POST',resultsPreview,403,matching);
    await call('uploader','POST',otherLab+'/orders/'+orderId+'/clinical/results/preview',403,matching);
    await call('reviewer','POST',otherLab+'/orders/'+orderId+'/clinical/results/preview',404,matching);
    const resultPreview=async file=>(await call('uploader','POST',resultsPreview,200,file)).json();
    const readResult=await resultPreview(matching);
    assert.equal(readResult.state,'text_ready');
    assert.equal(readResult.method,'pdf');
    assert.equal(readResult.requiresReview,true);
    assert.equal(readResult.items[0].suggestedValue,91.2);
    assert.equal(readResult.items[0].documentValue,'91,2');
    const ranged=await resultPreview(resultsPdf(barcode,'Glucosa 90 mg/dL 70-110'));
    assert.equal(ranged.items[0].suggestedValue,90);
    assert.equal(ranged.items[0].referenceInterval,'70-110');
    for(const file of [
      resultsPdf(wrongBarcode,'Glucosa 91,2 mg/dL'),
      resultsPdf(barcode,'Muestra: '+wrongBarcode,'Glucosa 91,2 mg/dL'),
    ]){
      assert.deepEqual(await resultPreview(file),{
        state:'sample_mismatch',items:[],method:'pdf',requiresReview:true,
      });
    }
    for(const lines of [
      ['Glucosa 5 mmol/L'],
      ['Glucosa 90 mg/dL','Glucosa 91 mg/dL'],
      ['Glucosa 1.234 mg/dL'],
    ]){
      assert.equal((await resultPreview(resultsPdf(barcode,...lines))).items[0].suggestedValue,null);
    }
    assert.equal((await (await call('uploader','GET',clinical,200)).json()).results,null);
    console.log('API: vista previa de resultados sin persistencia, con muestras y unidades cotejadas.');
    await call('uploader','POST',clinical+'/samples',409,sample('fluoride'));
    await call('uploader','POST',clinical+'/results',201,values);
    await call('uploader','POST',resultsPreview,409,matching);
    await call('uploader','POST',clinical+'/review',403,{json:{decision:'approved'}});
    await admin(base+'/staff/review-permission',200,{accountId:ids.uploader,enabled:true});
    await call('uploader','POST',clinical+'/review',200,{json:{decision:'returned',reason:'Revisar valor transcrito'}});
    await call('uploader','POST',clinical+'/results',201,{json:{values:[
      {examCode:'glicemia',analyte:'Glucosa',numericValue:93.1},
    ]}});
    await call('uploader','POST',clinical+'/review',200,{json:{decision:'approved'}});
    const recorded=await (await call('uploader','GET',clinical,200)).json();
    assert.equal(recorded.results.status,'approved');
    assert.equal(recorded.results.values[0].numericValue,93.1);
    console.log('API: muestras, resultados por analito, devolución, corrección y aprobación verificados.');
    const path=base+'/orders/'+orderId+'/report';
    const externalPDF={bytes:syntheticPdf(['Profesional autorizante: Persona Ficticia',
      'Fecha de autorización: 2024-01-01','Folio: INF-SINT-101','Referencia de autorizacion: AUT-SINT-2024']),headers:{'Content-Type':'application/pdf'}};
    await call('patient','POST',path+'/preview',403,externalPDF);
    await call('uploader','POST',otherLab+'/orders/'+orderId+'/report/preview',403,externalPDF);
    const extracted=(await (await call('uploader','POST',path+'/preview',200,externalPDF)).json()).metadata;
    assert.equal(extracted.authorizedBy,'Persona Ficticia');
    assert.equal(extracted.reportFolio,'INF-SINT-101');
    assert.equal(extracted.authorizationReference,'AUT-SINT-2024');
    const attached=await call('uploader','POST',path,201,{bytes:pdf,headers:{
      'Content-Type':'application/pdf','X-Report-Filename':'informe-sintetico.pdf',
      'X-Report-Authorized-Professional':'Profesional Ficticio',
      'X-Report-Authorization-Ref':'AUT-FICTICIA',
      'X-Report-Authorized-At':'2024-01-01T12:00:00Z','X-Report-Patient-Confirmed':'true',
    }});
    const reportId=(await attached.json()).report.id;
    const patientFile='/patient/reports/'+reportId+'/file';
    await call('patient','GET',patientFile,404);
    await call('reviewer','GET',path+'/file',403);
    await call('reviewer','GET',otherLab+'/orders/'+orderId+'/report/file',404);
    await admin(base+'/staff/review-permission',200,{accountId:ids.uploader,enabled:true});
    const publish=(actor,status)=>call(actor,'POST',path+'/publish',status,{json:{operatorReviewConfirmed:true}});
    await publish('uploader',409);
    await admin(base+'/staff/review-permission',200,{accountId:ids.reviewer,enabled:true});
    await publish('reviewer',409);
    await call('reviewer','GET',path+'/file',200);
    await publish('uploader',409); // La revisión de otra cuenta no habilita esta publicación.
    const pending=await call('uploader','GET',path+'/file',200);
    assert.deepEqual(Buffer.from(await pending.arrayBuffer()),pdf);
    await admin(base+'/staff/review-permission',200,{accountId:ids.uploader,enabled:false});
    await publish('uploader',403);
    await admin(base+'/staff/review-permission',200,{accountId:ids.uploader,enabled:true});
    await publish('uploader',201);
    await publish('uploader',409);
    await call('other','GET',patientFile,404);
    const patient=await call('patient','GET',patientFile,200);
    assert.deepEqual(Buffer.from(await patient.arrayBuffer()),pdf);
    const historyPath=clinical+'/audit';
    await api('GET','/api/sil/main'+historyPath,401);
    await call('patient','GET',historyPath,403);
    await call('uploader','GET',otherLab+'/orders/'+orderId+'/clinical/audit',403);
    await call('reviewer','GET',otherLab+'/orders/'+orderId+'/clinical/audit',404);
    const historyResponse=await call('uploader','GET',historyPath,200);
    assert.equal(historyResponse.headers.get('cache-control'),'private, no-store');
    const {events,hasOlder}=await historyResponse.json();
    assert.equal(hasOlder,false);
    assert.ok(events.length>1);
    assert.ok(events.every((event,index)=>index===0||event.createdAt<=events[index-1].createdAt));
    assert.ok(events.some(event=>event.action==='results_recorded'&&event.staffEmail===credentials.uploader.email));
    assert.ok(events.some(event=>event.action==='report_downloaded'&&event.staffEmail===null));
    assert.ok(events.every(event=>Object.keys(event).sort().join(',')==='action,createdAt,staffEmail'));
    console.log('API: historial de la orden verificado con aislamiento por laboratorio y datos mínimos.');
    const audit=await db.query(`SELECT action,actor_id FROM public.vitalia_sil_main_audit
      WHERE order_id=$1 ORDER BY created_at,id`,[orderId]);
    for(const [action,actor] of [
      ['report_attached','uploader'],['report_review_accessed','uploader'],
      ['report_published','uploader'],['report_downloaded','patient'],
    ]){
      assert.ok(audit.rows.some(row=>row.action===action && row.actor_id===ids[actor]),action);
    }
    await api('POST','/api/auth/logout',204,{token:tokens.patient});
    await call('patient','GET',patientFile,401);
    // El operador recibe una derivación y la guarda SIN una cuenta paciente.
    const pendingEmail='patient-invited@example.invalid';
    const pendingPdf=syntheticPdf([
      'Paciente: Ana María Pérez Soto','RUT: 12.345.678-5',
      'Fecha de nacimiento: 12/04/1990',
      'Correo electrónico: patient-invited@example.invalid',
      'Teléfono: +56 9 1234 5678',
      'Sexo: Femenino',
      'Referencia: SOL-PEND-0042',
      'Profesional solicitante: Persona Ficticia',
      'Fecha de solicitud: 2024-01-01','Glicemia',
    ]);
    const pendingPath=base+'/medical-requests/pending';
    const pendingUpload={bytes:pendingPdf,headers:{
      'Content-Type':'application/pdf',
      'x-request-filename':'derivacion-pendiente.pdf',
      'x-request-patient-email':pendingEmail,
    }};
    // La sesión del paciente fue revocada arriba: debe recibir 401, no 403.
    await call('patient','POST',pendingPath,401,pendingUpload);
    await call('uploader','POST',otherLab+'/medical-requests/pending',403,pendingUpload);
    const savedPending=await (await call('uploader','POST',pendingPath,201,pendingUpload)).json();
    const pendingId=savedPending.pending.id;
    assert.equal(savedPending.pending.siteId,northSite.id);
    assert.equal(savedPending.pending.status,'pending');
    assert.equal(savedPending.pending.patientEmail,pendingEmail);
    assert.ok(Object.hasOwn(savedPending.pending.suggestions,'suggestedPatient'));
    await call('uploader','POST',pendingPath,409,pendingUpload);
    const savedList=await (await call('uploader','GET',pendingPath,200)).json();
    assert.ok(savedList.pending.some(item=>item.id===pendingId));
    const beforeComplete=(await (await call('uploader','GET',summaryPath,200)).json()).summary;
    assert.equal(beforeComplete.pendingRequests,1,
      'Una derivación guardada debe sumar en el total del laboratorio.');
    await call('patient','GET',pendingPath,401);
    await call('reviewer','GET',otherLab+'/medical-requests/pending/'+pendingId+'/file',404);
    const savedPdf=await call('uploader','GET',
      pendingPath+'/'+pendingId+'/file',200);
    assert.deepEqual(Buffer.from(await savedPdf.arrayBuffer()),pendingPdf);
    const pendingBeforeActivation=await db.query(
      'SELECT status,order_id FROM public.vitalia_sil_main_pending_requests WHERE id=$1',
      [pendingId]);
    assert.equal(pendingBeforeActivation.rows[0].status,'pending');
    assert.equal(pendingBeforeActivation.rows[0].order_id,null);
    const pendingOrdersBefore=await db.query(
      'SELECT count(*)::int AS total FROM public.vitalia_sil_main_orders WHERE lab_id=$1',[base.slice(6)]);
    assert.ok(pendingOrdersBefore.rows[0].total>=1);
    console.log('API: derivación con identidad sugerida guardada sin cuenta ni orden.');


    const inviteEmail='patient-invited@example.invalid';
    const inviteInput={email:inviteEmail,identityReference:'verificacion-ficticia-invitacion',identityConfirmed:true};
    const statusPath=base+'/patient-invitations/status?email='+encodeURIComponent(inviteEmail);
    assert.equal((await (await call('uploader','GET',statusPath,200)).json()).status,'not_found');
    await call('admin','GET',statusPath,403);
    const oldInvite=await (await call('uploader','POST',base+'/patient-invitations',201,{json:{
      email:inviteEmail,identityMethod:'in_person_document',identityConfirmed:true,
    }})).json();
    assert.match(oldInvite.identityReference,/^ADM-PRESENCIAL-[a-f0-9-]{36}$/);
    assert.equal(oldInvite.delivery,'manual');
    assert.equal((await (await call('uploader','GET',statusPath,200)).json()).status,'pending');
    const evidence=await db.query(
      'SELECT identity_reference FROM public.vitalia_sil_main_patient_invites WHERE lab_id=$1 AND email=$2',
      [base.slice(6),inviteEmail]);
    assert.equal(evidence.rows[0].identity_reference,oldInvite.identityReference);
    const invite=await (await call('uploader','POST',base+'/patient-invitations',201,{json:inviteInput})).json();
    await api('POST','/api/sil/main/patients/activate',403,{json:{email:inviteEmail,code:oldInvite.code,password}});
    const activation={email:inviteEmail,code:invite.code,password};
    await api('POST','/api/sil/main/patients/activate',201,{json:activation});
    assert.equal((await (await call('uploader','GET',statusPath,200)).json()).status,'active');
    await call('uploader','POST',base+'/patient-invitations',409,{json:inviteInput});
    await api('POST','/api/sil/main/patients/activate',403,{json:activation});
    const invited=await (await api('POST','/api/auth/login',200,{json:{
      mode:'paciente',email:inviteEmail,password,
    }})).json();
    const recovery=await (await api('POST','/api/sil/main/patient/recovery/key',201,{
      token:invited.token,json:{currentPassword:password},
    })).json();
    const recovered={email:inviteEmail,recoveryKey:recovery.recoveryKey,password:'ClaveNueva-SoloPrueba-2026!'};
    await api('POST','/api/sil/main/patient/recovery/complete',204,{json:recovered});
    await api('POST','/api/sil/main/patient/recovery/complete',422,{json:recovered});
    await api('GET','/api/auth/me',401,{token:invited.token});
    // Mantener el límite real de 10 intentos/IP. El ensayo ya autentica
    // cinco cuentas iniciales, una invitada y tres roles en Edge. Verificar
    // la clave anterior/nueva con el mismo servicio de credenciales evita
    // agotar la cuota por una comprobación redundante de HTTP.
    const verifyRecovered=await createCredentialAuthenticator(db,{
      guardPatientSession:true,
    });
    assert.equal(await verifyRecovered({
      mode:'paciente',email:inviteEmail,password,
    }),null,'La contraseña anterior no debe autenticar después de la recuperación.');
    const newCredential=await verifyRecovered({
      mode:'paciente',email:inviteEmail,password:recovered.password,
    });
    assert.equal(newCredential?.email,inviteEmail);
    assert.equal(newCredential?.role,'paciente');
    const pendingPatient=(await db.query(
      'SELECT id FROM public.vitalia_accounts WHERE email=$1',[pendingEmail])).rows[0];
    assert.ok(pendingPatient?.id,'La activación debe crear cuenta paciente.');
    const pendingComplete=pendingPath+'/'+pendingId+'/complete';
    const pendingData={
      patientId:pendingPatient.id,patientEmail:pendingEmail,
      examCodes:['glicemia'],
      // Sin documentReference: el servidor asigna una ID única.
      prescriberName:'Persona Ficticia',
      requestDate:'2024-01-01',
      patientIdentityConfirmed:true,humanReviewConfirmed:true,
    };
    await call('uploader','POST',pendingComplete,400,{json:{
      ...pendingData,patientIdentityConfirmed:false,
    }});
    // Bloquear reutilización de la derivación para otro correo,
    // antes incluso de comprobar si existe la cuenta del paciente.
    await call('uploader','POST',pendingComplete,409,{json:{
      ...pendingData,patientEmail:'equivocado@example.invalid',
    }});
    await call('reviewer','POST',otherLab+'/medical-requests/pending/'+pendingId+'/complete',404,{
      json:pendingData,
    });
    const completed=await (await call('uploader','POST',pendingComplete,201,{
      json:pendingData,
    })).json();
    assert.equal(completed.pending.status,'completed');
    assert.equal(completed.order.patientId,pendingPatient.id);
    assert.equal(completed.request.documentReference,'SOL-'+completed.request.id);
    assert.notEqual(completed.request.documentReference,registered.request.documentReference);
    await call('uploader','POST',pendingComplete,404,{json:pendingData});
    const pendingAfter=await (await call('uploader','GET',pendingPath,200)).json();
    assert.ok(!pendingAfter.pending.some(item=>item.id===pendingId));
    const afterComplete=(await (await call('uploader','GET',summaryPath,200)).json()).summary;
    assert.equal(afterComplete.pendingRequests,0);
    assert.ok(afterComplete.ordersTotal>=2);
    const pendingSaved=await db.query(
      'SELECT status,order_id FROM public.vitalia_sil_main_pending_requests WHERE id=$1',
      [pendingId]);
    assert.equal(pendingSaved.rows[0].status,'completed');
    assert.equal(pendingSaved.rows[0].order_id,completed.order.id);
    const completedPdf=await call('uploader','GET',
      base+'/orders/'+completed.order.id+'/medical-request/file',200);
    assert.deepEqual(Buffer.from(await completedPdf.arrayBuffer()),pendingPdf);
    const pendingAudit=await db.query(
      "SELECT action FROM public.vitalia_sil_main_audit WHERE lab_id=$1 AND action LIKE 'pending_request_%'",
      [base.slice(6)]);
    assert.ok(pendingAudit.rows.some(row=>row.action==='pending_request_saved'));
    assert.ok(pendingAudit.rows.some(row=>row.action==='pending_request_downloaded'));
    assert.ok(pendingAudit.rows.some(row=>row.action==='pending_request_completed'));
    // Cierre de una derivación distinta, sin activar paciente ni crear orden.
    const rejectedPdf=syntheticPdf([
      'Solicitud administrativa ficticia SOL-PEND-CLOSE-01',
      'Paciente: Caso Sintético Vitalia',
      'Profesional: Persona de prueba',
      'Documento ilegible en verificación administrativa',
    ]);
    const rejectedUpload={bytes:rejectedPdf,headers:{
      'Content-Type':'application/pdf',
      'x-request-filename':'solicitud-para-cerrar.pdf',
    }};
    const rejected=(await (await call('uploader','POST',pendingPath,201,
      rejectedUpload)).json()).pending;
    const closePath=pendingPath+'/'+rejected.id+'/cancel';
    const closure={reason:'unreadable_document'};
    const beforeClosureOrders=(await db.query(
      'SELECT count(*)::int AS total FROM public.vitalia_sil_main_orders WHERE lab_id=$1',
      [base.slice(6)])).rows[0].total;
    await call('admin','POST',closePath,403,{json:closure});
    await call('reviewer','POST',
      otherLab+'/medical-requests/pending/'+rejected.id+'/cancel',404,
      {json:closure});
    await call('uploader','POST',closePath,400,{json:{
      ...closure,patientEmail:'no-enviar@example.invalid',
    }});
    const closed=(await (await call('uploader','POST',closePath,200,
      {json:closure})).json()).pending;
    assert.equal(closed.status,'cancelled');
    assert.equal(closed.reason,'unreadable_document');
    await call('uploader','POST',closePath,409,{json:closure});
    await call('uploader','POST',
      pendingPath+'/'+rejected.id+'/complete',404,{json:pendingData});
    await call('uploader','GET',pendingPath+'/'+rejected.id+'/file',404);
    const afterClosureOrders=(await db.query(
      'SELECT count(*)::int AS total FROM public.vitalia_sil_main_orders WHERE lab_id=$1',
      [base.slice(6)])).rows[0].total;
    assert.equal(afterClosureOrders,beforeClosureOrders,
      'Cerrar una derivación no debe generar órdenes.');
    const closedRow=(await db.query(
      `SELECT status,order_id,closure_reason,closed_by,closed_at
       FROM public.vitalia_sil_main_pending_requests WHERE id=$1`,
      [rejected.id])).rows[0];
    assert.equal(closedRow.status,'cancelled');
    assert.equal(closedRow.order_id,null);
    assert.equal(closedRow.closure_reason,'unreadable_document');
    assert.ok(closedRow.closed_by && closedRow.closed_at);
    const closedAudit=(await db.query(
      `SELECT details FROM public.vitalia_sil_main_audit
       WHERE action='pending_request_cancelled' AND lab_id=$1
         AND details->>'pendingId'=$2`,
      [base.slice(6),rejected.id])).rows;
    assert.equal(closedAudit.length,1);
    assert.equal(closedAudit[0].details.reason,'unreadable_document');
    const outstanding=(await (await call('uploader','GET',
      pendingPath,200)).json()).pending;
    assert.ok(!outstanding.some(p=>p.id===rejected.id));
    console.log('API: cierre pendiente transaccional y auditado sin crear orden.');

    console.log('API: derivación pendiente recuperada, activación y orden atómica aprobadas.');

    console.log('API: activación y recuperación del paciente de un solo uso verificadas.');
    console.log('API y PostgreSQL: recorrido con credenciales y sesiones reales aprobado.');
    if(web){
      webServer ??= await startWeb(web);
      const browserOrder=await call('uploader','POST',base+'/orders',201,{json:{
        patientId:ids.patient,examCodes:['glicemia'],
      }});
      const {order:ready}=await browserOrder.json();
      const {order:sampleOrder}=await (await call('uploader','POST',base+'/orders',201,{json:{
        patientId:ids.patient,examCodes:['glicemia'],
      }})).json();
      const queryOrders=async (actor,labPath,query,status=200)=>(await call(actor,'GET',
        labPath+'/orders?'+new URLSearchParams(query),status)).json();
      const page1=await queryOrders('uploader',base,{limit:1});
      const page2=await queryOrders('uploader',base,{limit:1,offset:1});
      assert.equal(page1.hasMore,true);
      assert.notEqual(page1.orders[0].id,page2.orders[0].id);
      const folio='VH-'+String(sampleOrder.orderNumber).padStart(6,'0');
      const found=await queryOrders('uploader',base,{
        search:folio.toLowerCase(),status:'registered',patientId:ids.patient,
      });
      assert.deepEqual(found.orders.map(order=>order.id),[sampleOrder.id]);
      const email=await queryOrders('uploader',base,{search:credentials.patient.email.toUpperCase()});
      assert.ok(email.orders.some(order=>order.id===sampleOrder.id));
      assert.deepEqual((await queryOrders('uploader',base,{search:folio,status:'report_published'})).orders,[]);
      assert.deepEqual((await queryOrders('uploader',base,{patientId:ids.other})).orders,[]);
      assert.deepEqual((await queryOrders('reviewer',otherLab,{search:folio})).orders,[]);
      await queryOrders('uploader',otherLab,{search:folio},403);
      await queryOrders('admin',base,{search:credentials.patient.email},403);
      const bySite=await queryOrders('uploader',base,{siteId:northSite.id});
      assert.ok(bySite.orders.length>0,'La sede propia tiene órdenes registradas.');
      assert.ok(bySite.orders.every(order=>order.siteId===northSite.id));
      assert.deepEqual((await queryOrders('uploader',base,{siteId:southSite.id})).orders,[]);
      await queryOrders('uploader',base,{siteId:'invalid'},400);
      await queryOrders('uploader',base,{status:'missing'},400);
      console.log('API: búsqueda, filtros y paginación de órdenes verificados.');
      const samplePath=base+'/orders/'+sampleOrder.id;
      assert.equal((await (await call('uploader','GET',samplePath+'/clinical',200)).json()).hasMedicalRequest,false);
      await call('uploader','POST',samplePath+'/medical-request',201,{
        bytes:browserRequestPdf,headers:{
          ...requestFile.headers,'x-request-reference':'SOL-1004',
          'x-request-prescriber':'Persona Ficticia','x-request-date':'2024-01-01',
          'x-request-identity-confirmed':'true','x-request-reviewed':'true',
        },
      });
      const {barcode:sampleCode}=await (await call('uploader','POST',
        base+'/orders/'+sampleOrder.id+'/clinical/samples',201,sample('fluoride'))).json();
      const samplePdf=resultsPdf(sampleCode,'Glucosa 91,2 mg/dL').bytes;
      if(manual){
        writeFileSync(fixture,pdf,{flag:'wx'});
        const newRequest=resolve(dirname(fixture),'solicitud-ficticia.pdf');
        writeFileSync(newRequest,syntheticPdf([
          'Referencia: SOL-1003','Profesional solicitante: Persona Ficticia',
          'Fecha de solicitud: 2024-01-01','Glicemia',
        ]),{flag:'wx'});
        const resultsFixture=resolve(dirname(fixture),'resultados-ficticios.pdf');
        writeFileSync(resultsFixture,samplePdf,{flag:'wx'});
        console.log('PDF para crear una orden desde Recibir solicitud: '+newRequest);
        console.log('Orden para probar la lectura de resultados: VH-'+String(sampleOrder.orderNumber).padStart(6,'0'));
        console.log('PDF para Muestras y resultados > Leer PDF de resultados: '+resultsFixture);
        console.log('\nSIL temporal listo en http://localhost:5173/#/laboratorio');
        console.log('Orden disponible: VH-'+String(ready.orderNumber).padStart(6,'0'));
        console.log('Adjunta el PDF con '+credentials.uploader.email+'.');
        console.log('Con esa misma cuenta, descarga el PDF de revisión, confirma y publica.');
        console.log('Consulta el informe con '+credentials.patient.email+' en http://localhost:5173/.');
        if(demo.admin){
          console.log('Acceso de administración de prueba: '+credentials.admin.email+'.');
          console.log('Usa las contraseñas del DEMO que ingresaste en PowerShell.');
        } else {
          console.log('Contraseña de estas cuentas ficticias: '+password);
        }
        console.log('PDF para adjuntar: '+fixture);
        const input=createInterface({input:process.stdin,output:process.stdout});
        try {
          await input.question('Pulsa Enter para cerrar el ensayo.\n');
        } finally {
          input.close();
        }
      } else {
        await browserJourney(ready,base,sampleOrder,samplePdf,northSite);
      }
    }
    if(!manual) {
      const operatorEmail='operador-activado@example.invalid';
      const operatorInvite=(await (await admin(invitationPath,201,{
        email:operatorEmail,siteAccess:{mode:'selected',siteIds:[northSite.id]},
      })).json()).invitation;
      const activateOperator='/api/sil/main/operators/activate';
      const activationInput={email:operatorEmail,code:operatorInvite.code,password};
      await api('POST',activateOperator,403,{
        json:{...activationInput,email:'otra-cuenta@example.invalid'},
      });
      await api('POST',activateOperator,201,{json:activationInput});
      await api('POST',activateOperator,403,{json:activationInput});
      const staff=(await (await call('admin','GET',base+'/staff',200)).json()).staff;
      const activatedOperator=staff.find(member=>member.email===operatorEmail);
      assert.ok(activatedOperator?.active);
      assert.deepEqual(activatedOperator.siteIds,[northSite.id]);
      assert.equal(activatedOperator.canReviewReports,false);
      await admin(otherLab+'/staff',201,{
        email:operatorEmail,siteAccess:{mode:'selected',siteIds:[southSite.id]},
      });
      const linkedOperators=(await (await call('admin','GET',otherLab+'/staff',200)).json()).staff;
      assert.deepEqual(linkedOperators.find(member=>member.accountId===activatedOperator.accountId)
        .siteIds,[southSite.id]);
      const operatorAudit=(await (await call('admin','GET',auditPath,200)).json()).events;
      assert.ok(operatorAudit.some(event=>event.action==='operator_activated' &&
        event.actorEmail===operatorEmail));
      console.log('API: invitación, activación de un solo uso y vinculación por sede verificadas.');

      // Ensayo real de suspensión por laboratorio, después del recorrido Edge.
      const membership=base+'/staff/membership';
      await call('uploader','POST',membership,403,{json:{
        accountId:ids.uploader,active:false,
      }});
      await call('admin','POST',membership,400,{json:{
        accountId:ids.uploader,active:'false',
      }});
      const suspended=(await (await call('admin','POST',membership,200,{json:{
        accountId:ids.uploader,active:false,
      }})).json()).membership;
      assert.equal(suspended.active,false);
      assert.equal(suspended.canReviewReports,false);
      await call('uploader','GET',base+'/summary',403);
      await call('admin','POST',membership,409,{json:{
        accountId:ids.uploader,active:false,
      }});
      const restored=(await (await call('admin','POST',membership,200,{json:{
        accountId:ids.uploader,active:true,
      }})).json()).membership;
      assert.equal(restored.active,true);
      assert.equal(restored.canReviewReports,false,
        'Reactivar no debe recuperar permisos de revisión.');
      await call('uploader','GET',base+'/summary',200);
      const history=(await db.query(
        `SELECT action,details FROM public.vitalia_sil_main_audit
         WHERE lab_id=$1 AND action IN
         ('operator_membership_disabled','operator_membership_enabled')
         ORDER BY created_at`,[base.slice(6)])).rows;
      assert.deepEqual(history.map(x=>x.action),
        ['operator_membership_disabled','operator_membership_enabled']);
      assert.ok(history.every(x=>x.details.accountId===ids.uploader));
      const second=(await (await admin(northSites,201,{
        ...siteInput,name:'Segunda sede ficticia',
      })).json()).site;
      const manualOrder={patientId:ids.patient,examCodes:['glicemia']};
      await call('uploader','POST',base+'/orders',409,{json:manualOrder});
      const selected=(await (await call('uploader','POST',base+'/orders',201,
        {json:{...manualOrder,siteId:second.id}})).json()).order;
      assert.equal(selected.siteId,second.id);
      const assignPath=base+'/staff/sites';
      await call('uploader','POST',assignPath,403,{json:{
        accountId:ids.uploader,siteAccess:{mode:'selected',siteIds:[second.id]},
      }});
      await admin(assignPath,400,{accountId:ids.uploader,
        siteAccess:{mode:'selected',siteIds:[]}});
      await admin(assignPath,409,{accountId:ids.uploader,
        siteAccess:{mode:'selected',siteIds:[southSite.id]}});
      const limited=(await (await admin(assignPath,200,{
        accountId:ids.uploader,siteAccess:{mode:'selected',siteIds:[second.id]},
      })).json()).membership;
      assert.deepEqual(limited.siteIds,[second.id]);
      const assignedStaff=(await (await call('admin','GET',base+'/staff',200)).json()).staff
        .find(member=>member.accountId===ids.uploader);
      assert.equal(assignedStaff.siteAccessMode,'selected');
      assert.deepEqual(assignedStaff.siteIds,[second.id]);
      const allowedSites=(await (await call('uploader','GET',base+'/sites',200)).json()).sites;
      assert.deepEqual(allowedSites.map(site=>site.id),[second.id]);
      const accessible=(await (await call('uploader','GET',base+'/orders?limit=50&offset=0',200)).json()).orders;
      assert.deepEqual(accessible.map(row=>row.id),[selected.id]);
      const summary=(await (await call('uploader','GET',base+'/summary',200)).json()).summary;
      assert.equal(summary.ordersTotal,1);
      await call('uploader','GET',base+'/orders/'+orderId+'/clinical/audit',404);
      await call('uploader','GET',base+'/orders/'+selected.id+'/clinical/audit',200);
      await call('uploader','POST',base+'/orders',409,{json:{
        ...manualOrder,siteId:northSite.id,
      }});
      await admin(assignPath,200,{accountId:ids.uploader,
        siteAccess:{mode:'all',siteIds:[]}});
      await call('uploader','GET',base+'/orders/'+orderId+'/clinical/audit',200);
      await admin(northSites+'/state',200,{siteId:northSite.id,active:false});
      await call('uploader','POST',base+'/orders',409,{json:{...manualOrder,siteId:northSite.id}});
      const historicalToken=(await issueSession(db,ids.patient,'paciente',passwordHash)).token;
      const ownSites={token:historicalToken};
      const historical=(await (await api('GET','/api/sil/main/patient/reports',200,ownSites)).json())
        .reports.find(report=>report.id===reportId);
      const matchingReports=(await (await api('GET',
        '/api/sil/main/patient/reports?offset=0&search='+historical.orderNumber,
        200,ownSites)).json()).reports;
      assert.deepEqual(matchingReports.map(report=>report.id),[reportId]);
      const nonMatching=(await (await api('GET',
        '/api/sil/main/patient/reports?offset=50',200,ownSites)).json()).reports;
      assert.deepEqual(nonMatching,[]);
      assert.equal(historical.siteName,northSite.name);
      assert.equal(historical.siteAddress,'Avenida de Ensayo 20');
      const patientSites=(await (await api('GET','/api/sil/main/patient/sites',200,ownSites)).json()).sites;
      assert.deepEqual(patientSites.map(site=>site.id),[second.id]);
      const audits=(await (await call('admin','GET',base+'/administrative-audit?limit=50',200)).json()).events;
      for(const action of ['site_created','site_updated','site_deactivated'])
        assert.ok(audits.some(event=>event.action===action));
      await admin(northSites+'/state',200,{siteId:northSite.id,active:true});
      const updatedOverview=await (await call('admin','GET',overviewPath,200)).json();
      const north=updatedOverview.laboratories.find(lab=>lab.id===base.slice(6));
      assert.equal(north.sites.find(site=>site.id===second.id).orders,1);
      assert.ok(north.sites.find(site=>site.id===northSite.id).published>=1);
      console.log('API: sedes segregadas, selección obligatoria y conservación histórica aprobadas.');
      console.log('API: suspensión y reactivación por laboratorio auditadas.');
    }
    if(!manual){
      await admin(base+'/staff/review-permission',200,{accountId:ids.uploader,enabled:true});
      const identityPath=base+'/patients/'+ids.patient+'/profile';
      const {profile}=await (await call('uploader','GET',identityPath,200)).json();
      if(!profile)await call('uploader','POST',identityPath,200,{json:{
        profile:{firstName:'Paciente',additionalNames:null,firstSurname:'Ensayo',secondSurname:null,
          birthDate:'1990-01-15',phone:null,rut:null,revision:null},
        reason:'initial_admission',identityConfirmed:true,
      }});
      const generatedOrder=(await (await call('uploader','POST',base+'/orders',201,{json:{
        patientId:ids.patient,examCodes:['glicemia'],siteId:northSite.id,
      }})).json()).order;
      const generatedPath=base+'/orders/'+generatedOrder.id;
      const generatedSample=(await (await call('uploader','POST',generatedPath+'/clinical/samples',201,sample('fluoride'))).json()).barcode;
      const preview=(await (await call('uploader','POST',generatedPath+'/clinical/results/preview',200,
        resultsPdf(generatedSample,'Glucosa 91,2 mg/dL','Profesional autorizante: Profesional Sintetico',
          'Referencia de autorizacion: AUT-EVAL-123','Fecha de autorizacion: 01/01/2024'))).json());
      assert.ok(preview.evidenceToken,'Vista previa con autorización y todas las cifras coincidentes');
      const saved=(await (await call('uploader','POST',generatedPath+'/clinical/results',201,{json:{
        ...values.json,evidenceToken:preview.evidenceToken,
      }})).json());
      assert.equal(saved.authorizationEvidenceStored,true);
      await call('uploader','POST',generatedPath+'/clinical/review',200,{json:{decision:'approved'}});
      const detail=(await (await call('uploader','GET',generatedPath+'/clinical',200)).json());
      assert.equal(detail.reportAuthorization.authorizedBy,'Profesional Sintetico');
      assert.equal(detail.reportAuthorization.authorizationReference,'AUT-EVAL-123');
      assert.equal(detail.reportAuthorization.authorizationDate,'2024-01-01');
      const existingIssuer=(await db.query('SELECT 1 FROM public.vitalia_people WHERE account_id=$1',[ids.uploader])).rows.length;
      const createdReport=(await (await call('uploader','POST',generatedPath+'/clinical/report',201,{json:{
        authorizedProfessionalName:'Profesional Sintético',authorizationReference:'AUT-EVAL-123',
        externallyAuthorizedAt:'2024-01-01T12:00:00Z',patientMatchConfirmed:true,resultsAuthorized:true,
        ...(!existingIssuer?{issuerIdentity:{firstName:'Operador',firstSurname:'Ensayo',confirmed:true}}:{}),
      }})).json()).report;
      const overviewOptions={token:(await issueSession(db,ids.patient,'paciente',passwordHash)).token,
        json:{reportIds:[createdReport.id]}};
      const readingsPath='/api/sil/main/patient/reports/overview';
      await api('POST',readingsPath,404,overviewOptions);
      await call('uploader','GET',generatedPath+'/report/file',200);
      await call('uploader','POST',generatedPath+'/report/publish',201,{json:{operatorReviewConfirmed:true}});
      await call('other','POST','/patient/reports/overview',404,{json:overviewOptions.json});
      const {reports:[data]}=await (await api('POST',readingsPath,200,overviewOptions)).json();
      assert.equal(data.measurementSource,'approved_results');
      assert.deepEqual(data.measurements.map(item=>item.value),[91.2]);
      console.log('API: informe interno vinculado a cifras aprobadas y PDF publicado, sin extracción repetida.');
    }
    if(!manual)await verifySyntheticInventory(db,ids.admin,base.slice(6));
  } finally {
    if(webServer)await new Promise(done=>webServer.close(done));
    if(server)await new Promise(done=>server.close(done));
    await db.end();
  }
}

main().catch(error=>{console.error(error.message);process.exitCode=1;});
