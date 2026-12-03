const {createHash}=require('node:crypto');
const {renderGeneratedReport}=require('../dist/sil/main-generated-report');
const {readPdfText}=require('../dist/pdf/reader');
const {readDocumentMeasurements,readResultsMetadata}=require('../dist/sil/main-results-preview');
const {createSilMainService,SilMainConflict,SilMainAccessDenied,SilMainNotFound}=require('../dist/sil/main-service');
const date=new Date('2026-12-01T13:00:00.000Z');
const values=[
  {examCode:'glicemia',examName:'Glicemia',analyte:'Glucosa',unit:'mg/dL',numericValue:91.25},
  {examCode:'hba1c',examName:'Hemoglobina glicosilada (HbA1c)',analyte:'HbA1c',unit:'%',numericValue:5.4},
];
const metadata={laboratory:'Laboratorio Clínico Alto Canelo',site:'Sede Norte',address:'Avenida Central 100',
  folio:'VH-000104',reportId:'test-identifier',patientName:'Paciente Sintético Álvarez',
  birthDate:'1988-08-15',rut:null,authorizedProfessionalName:'Profesional de Prueba',
  authorizationReference:'AUT-12345',authorizedAt:date,approvedBy:'operator@example.invalid',
  approvedAt:date,generatedAt:date,values,reportFolio:'INF-VH-000104',generatedBy:'Operador de Prueba'};
const input={authorizedProfessionalName:metadata.authorizedProfessionalName,
  authorizationReference:metadata.authorizationReference,externallyAuthorizedAt:date.toISOString(),
  patientMatchConfirmed:true,resultsAuthorized:true};

test('PDF válido con texto extraíble, identidad, valores exactos y sin rangos ficticios',async()=>{
  const pdf=renderGeneratedReport(metadata);
  const result=await readPdfText(pdf);
  expect(result.status).toBe('text_ready');
  expect(result.text).toContain('Paciente Sintético Álvarez');
  expect(result.text).toContain('VH-000104');
  expect(result.text).toContain('Glucosa 91.25 mg/dL');
  expect(result.text).toContain('HbA1c 5.4 %');
  expect(result.text).toContain('Intervalos de referencia: no acreditados');
  expect(result.text).toContain('AUT-12345');
  expect(result.text).toContain('INF-VH-000104');
  expect(result.text).toContain('Operador responsable de emisión: Operador de Prueba');
  expect(readDocumentMeasurements(result.text,values).map(row=>row.suggestedValue)).toEqual([91.25,5.4]);
  expect(readResultsMetadata(result.text)).toMatchObject({
    reportFolio:'INF-VH-000104',authorizedBy:'Profesional de Prueba',authorizationDate:'2026-12-01',
  });
},25000);
test('PDF multipágina conserva todos los valores',async()=>{
  const many=Array.from({length:60},(_,i)=>({...values[0],analyte:'Analito '+i,numericValue:i+0.25}));
  const result=await readPdfText(renderGeneratedReport({...metadata,values:many}));
  expect(result.status).toBe('text_ready');
  expect(result.pageCount).toBeGreaterThan(1);
  expect(result.text).toContain('Analito 0 0.25 mg/dL');
  expect(result.text).toContain('Analito 59 59.25 mg/dL');
},25000);
test('rechaza caracteres no representables en lugar de cambiar la identidad',()=>{
  expect(()=>renderGeneratedReport({...metadata,patientName:'Paciente 漢'})).toThrow();
});
function mockDb({approved=true,permission=true,site=true,profile=true,status='registered',invalidValue=false,issuerName=metadata.generatedBy}={}){
  let storedIssuer=issuerName;
  const tx={release:jest.fn(),query:jest.fn(async(sql,args)=>{
    if(sql==='BEGIN'||sql==='COMMIT'||sql==='ROLLBACK')return {rows:[]};
    if(sql.includes('FOR SHARE OF s,l,r'))return {rows:permission?[{}]:[]};
    if(sql.includes('FOR SHARE OF o,s'))return {rows:site?[{}]:[]};
    if(sql.includes('FOR UPDATE OF o'))return {rows:[{patientId:'patient',status,
      displayName:metadata.laboratory,orderNumber:'104',site:metadata.site,address:metadata.address}]};
    if(sql.includes("values_json AS values")&&sql.includes("status='approved'"))
      return {rows:approved?[{values:values.map(({examName,...v})=>invalidValue?{...v,unit:'incorrecta'}:v)}]:[]};
    if(sql.includes('JOIN public.vitalia_sil_exam_analytes'))return {rows:values.map(({examCode,analyte,unit})=>({examCode,analyte,unit}))};
    if(sql.includes('JOIN public.vitalia_sil_exam_catalog c'))return {rows:values.map(v=>({code:v.examCode,name:v.examName}))};
    if(sql.includes("a.action='results_approved'"))return {rows:[{actor:metadata.approvedBy,approvedAt:date}]};
    if(sql.includes('FOR UPDATE OF p FOR SHARE OF r'))return {rows:[{email:'patient@example.invalid'}]};
    if(sql.includes('SELECT a.email,NULLIF(concat_ws')) {
      expect(args).toEqual(['operator']);
      return {rows:[{email:'operator@example.invalid',name:storedIssuer}]};
    }
    if(sql.includes('UPDATE public.vitalia_people p')) {
      expect(args[0]).toBe('operator');
      if(args[1]!==storedIssuer)return {rows:[],rowCount:0};
      storedIssuer=args[2]+' '+args[3];
      return {rows:[{id:'issuer'}],rowCount:1};
    }
    if(sql.includes('INSERT INTO public.vitalia_people')) {
      expect(args[1]).toBe('operator');
      storedIssuer=args[2]+' '+args[3];
      return {rows:[],rowCount:1};
    }
    if(sql.includes('pg_advisory_xact_lock'))return {rows:[]};
    if(sql.includes('FROM public.vitalia_people p LEFT JOIN'))return {rows:profile?[{
      firstName:'Paciente',firstSurname:'Sintético Álvarez',birthDate:metadata.birthDate,rutVerified:false,
    }]:[]};
    if(sql.includes('INSERT INTO public.vitalia_sil_main_reports')||
       sql.includes('UPDATE public.vitalia_sil_main_orders')||
       sql.includes('INSERT INTO public.vitalia_sil_main_audit'))return {rows:[]};
    throw Error('unexpected query: '+sql);
  })};
  return {tx,sil:createSilMainService({connect:async()=>tx,query:jest.fn()})};
}
test('genera desde el conjunto aprobado y adjunta en una transacción sin publicar',async()=>{
  const {sil,tx}=mockDb();
  const out=await sil.generateReport('lab','order','operator',input);
  expect(out.report.status).toBe('report_attached');
  expect(out.report.folio).toBe('INF-VH-000104');
  const inserted=tx.query.mock.calls.find(([sql])=>sql.includes('INSERT INTO public.vitalia_sil_main_reports'));
  expect(inserted[1][3]).toBe('patient');
  expect(inserted[1][5]).toBeInstanceOf(Buffer);
  expect(inserted[1][6]).toBe(createHash('sha256').update(inserted[1][5]).digest('hex'));
  const audit=tx.query.mock.calls.find(([sql])=>sql.includes('INSERT INTO public.vitalia_sil_main_audit'));
  expect(JSON.parse(audit[1][5])).toMatchObject({source:'generated_from_approved_results',resultCount:2});
  expect(tx.query.mock.calls.some(([sql])=>sql.includes("SET status='report_attached'"))).toBe(true);
  expect(tx.query.mock.calls.some(([sql])=>sql.includes("SET status='report_published'"))).toBe(false);
  expect(tx.query).toHaveBeenCalledWith('COMMIT');
});
test.each([
  [{approved:false},SilMainConflict],
  [{permission:false},SilMainAccessDenied],
  [{site:false},SilMainNotFound],
  [{profile:false},SilMainConflict],
  [{invalidValue:true},SilMainConflict],
  [{status:'report_attached'},SilMainConflict],
])('rechaza condiciones inválidas sin crear ni publicar informe (%j)',async(opts,error)=>{
  const {sil,tx}=mockDb(opts);
  await expect(sil.generateReport('lab','order','operator',input)).rejects.toBeInstanceOf(error);
  expect(tx.query.mock.calls.some(([sql])=>sql.includes('INSERT INTO public.vitalia_sil_main_reports'))).toBe(false);
  expect(tx.query).toHaveBeenCalledWith('ROLLBACK');
});
test('requiere confirmación profesional e identidad',async()=>{
  const {sil,tx}=mockDb();
  await expect(sil.generateReport('lab','order','operator',{...input,resultsAuthorized:false})).rejects.toBeInstanceOf(SilMainConflict);
  expect(tx.query).not.toHaveBeenCalled();
});

test('registra una sola vez el nombre declarado de la cuenta emisora',async()=>{
  const {sil,tx}=mockDb({issuerName:null});
  const result=await sil.generateReport('lab','order','operator',{...input,issuerIdentity:{
    firstName:'Nombre',firstSurname:'Operador',confirmed:true,
  }});
  expect(result.report.folio).toBe('INF-VH-000104');
  const inserted=tx.query.mock.calls.find(([sql])=>sql.includes('INSERT INTO public.vitalia_sil_main_reports'));
  const pdf=await readPdfText(inserted[1][5]);
  expect(pdf.text).toContain('Operador responsable de emisión: Nombre Operador');
  expect(pdf.text).toContain('Profesional que autorizó los resultados: Profesional de Prueba');
},25000);
test('no genera si falta identidad del emisor ni sobrescribe un nombre existente',async()=>{
  for(const [opts,body] of [
    [{issuerName:null},input],
    [{},{...input,issuerIdentity:{firstName:'Otro',firstSurname:'Nombre',confirmed:true}}],
  ]){
    const {sil,tx}=mockDb(opts);
    await expect(sil.generateReport('lab','order','operator',body)).rejects.toBeInstanceOf(SilMainConflict);
    expect(tx.query.mock.calls.some(([sql])=>sql.includes('INSERT INTO public.vitalia_sil_main_reports'))).toBe(false);
    expect(tx.query.mock.calls.some(([sql])=>sql.includes('INSERT INTO public.vitalia_people'))).toBe(false);
  }
});

test('corrige explícitamente el nombre propio y conserva la autorización profesional separada',async()=>{
  const {sil,tx}=mockDb();
  await sil.generateReport('lab','order','operator',{...input,issuerIdentity:{
    firstName:'Laura',firstSurname:'Soto',confirmed:true,previousName:metadata.generatedBy,
  }});
  const change=tx.query.mock.calls.find(([sql])=>sql.includes('UPDATE public.vitalia_people p'));
  expect(change[0]).toContain("verification_status='verified'");
  expect(change[0]).toContain("role_code<>'operador_laboratorio'");
  const inserted=tx.query.mock.calls.find(([sql])=>sql.includes('INSERT INTO public.vitalia_sil_main_reports'));
  const pdf=await readPdfText(inserted[1][5]);
  expect(pdf.text).toContain('Operador responsable de emisión: Laura Soto');
  expect(pdf.text).toContain('Profesional que autorizó los resultados: Profesional de Prueba');
  const audit=tx.query.mock.calls.find(([sql])=>sql.includes('INSERT INTO public.vitalia_sil_main_audit'));
  expect(JSON.parse(audit[1][5])).toMatchObject({issuerIdentityCorrected:true});
},25000);
test('rechaza corrección obsoleta del nombre',async()=>{
  const {sil,tx}=mockDb();
  await expect(sil.generateReport('lab','order','operator',{...input,issuerIdentity:{
    firstName:'Laura',firstSurname:'Soto',confirmed:true,previousName:'Nombre anterior',
  }})).rejects.toMatchObject({code:'ISSUER_NAME_CONFLICT'});
  expect(tx.query.mock.calls.some(([sql])=>sql.includes('UPDATE public.vitalia_people p'))).toBe(false);
});
