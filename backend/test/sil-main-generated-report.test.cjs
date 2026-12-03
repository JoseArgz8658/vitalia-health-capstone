const {createHash}=require('node:crypto');
const {renderGeneratedReport}=require('../dist/sil/main-generated-report');
const {readPdfText}=require('../dist/pdf/reader');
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
  approvedAt:date,generatedAt:date,values};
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
function mockDb({approved=true,permission=true,site=true,profile=true,status='registered',invalidValue=false}={}){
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
