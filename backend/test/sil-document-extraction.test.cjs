const {createHash}=require('node:crypto');
const {performance}=require('node:perf_hooks');
const {readReferral}=require('../dist/sil/main-referral-identity');
const {readDocumentMeasurements,suggestMainResults,readResultsMetadata}=require('../dist/sil/main-results-preview');
const {createSilPatientReportOverview}=require('../dist/sil/patient-report-overview');
const {approvedResultDigest,renderGeneratedReport}=require('../dist/sil/main-generated-report');
const {createSilMainService,documentIdentityIssues}=require('../dist/sil/main-service');
const reader=require('../dist/pdf/reader');

const catalog=[{code:'glicemia',name:'Glicemia'},{code:'hba1c',name:'Hemoglobina glicosilada'}];
const analytes=[{examCode:'glicemia',analyte:'Glucosa',unit:'mg/dL'},
  {examCode:'hba1c',analyte:'HbA1c',unit:'%'},{examCode:'otros',analyte:'Prueba Alfa',unit:'U/L'}];
const referral=[
  'Paciente | Ana María Pérez Soto','R.U.T.  12.345.678-5','F. nac.: 2.4.1990',
  'Email: ana@example.invalid  Tel: +56 9 1234 5678',
  'Profesional solicitante: Elisa Álvarez','Fecha de emisión: 10/11/2026',
  'Centro de origen: Consultorio Sintético','Prestaciones solicitadas: Glucosa basal, Hb A1c',
  'Motivo: Control periódico','Observaciones: Cita de control','Folio solicitud: SOL-1021',
].join('\n');

test('matriz sintética de derivaciones: rotulación, tablas, abreviaturas y contradicción',()=>{
  const start=performance.now();
  const complete=readReferral(referral,catalog);
  const expected={
    fullName:'Ana María Pérez Soto',identifier:'12.345.678-5',birthDate:'1990-04-02',
    email:'ana@example.invalid',phone:'+56 9 1234 5678',
  };
  for(const [key,value] of Object.entries(expected))expect(complete.suggestedPatient[key]).toBe(value);
  expect(complete).toMatchObject({suggestedPrescriberName:'Elisa Álvarez',suggestedRequestDate:'2026-11-10',
    suggestedOrigin:'Consultorio Sintético',suggestedReason:'Control periódico',
    suggestedObservations:'Cita de control',suggestedDocumentReference:'SOL-1021',
    suggestedExams:catalog});
  const incomplete=readReferral('Paciente: Ana Pérez\nMotivo: antecedente de glucosa\nFecha de emisión: 31/02/2024',catalog);
  expect(incomplete.suggestedPatient.fullName).toBe('Ana Pérez');
  expect(incomplete.suggestedExams).toEqual([]);
  expect(incomplete.suggestedRequestDate).toBeNull();
  const contradictory=readReferral(referral+'\nCorreo: otra@example.invalid\nRUT: 12.345.678-0',catalog);
  expect(contradictory.identityNeedsReview).toBe(true);
  expect(contradictory.suggestedPatient).toMatchObject({email:null,identifier:null});
  console.log('Derivaciones sintéticas: 12/12 campos esperados; cuatro casos de omisión o contradicción; '+(performance.now()-start).toFixed(1)+' ms de análisis');
});

test('matriz numérica: valores originales, unidad, referencias, cualitativos y rechazo ambiguo',()=>{
  const start=performance.now();
  const found=readDocumentMeasurements('Glucemia  |  91,25mg/dL  |  70–110\nHb A1c (%) 5.4\nPrueba Alfa No reactiva',analytes);
  expect(found).toMatchObject([
    {suggestedValue:91.25,documentValue:'91,25',documentUnit:'mg/dL',referenceInterval:'70–110'},
    {suggestedValue:5.4,documentValue:'5.4',documentUnit:'%'},
    {suggestedValue:null,qualitativeValue:'No reactiva'},
  ]);
  const invalid=['Glucosa 1.234 mg/dL','Glucosa 94 mmol/L','Glucosa 94',
    'Glucosa 94 mg/dL\nGlucosa 95 mg/dL','Glucosa 91 MG/DL','Glucosa 91 mg/dL instrucción no confiable'];
  for(const row of invalid)expect(readDocumentMeasurements(row,analytes)[0].suggestedValue).toBeNull();
  expect(suggestMainResults('Glucosa 90 mg/dL',['LAB-11111111-1111-4111-8111-111111111111'],analytes).items).toEqual([]);
  console.log('Resultados sintéticos: 2/2 cifras y 1/1 cualitativo correctos; 0/6 cifras ambiguas emitidas; '+(performance.now()-start).toFixed(1)+' ms de análisis');
});

test('la caché evita repetir el PDF y la búsqueda mantiene permisos y detecta un RUT y correo contradictorios',async()=>{
  const read=jest.spyOn(reader,'readPdfText').mockResolvedValue({status:'text_ready',text:referral});
  const patient={id:'matched',name:'Ana María Pérez Soto',email:'ana@example.invalid',
    rut:'12345678-5',birthDate:'1990-04-02',emailVerified:true};
  const db={query:jest.fn(async sql=>{
    if(sql.includes('sil_exam_catalog'))return {rows:catalog};
    if(sql.includes('AS "emailVerified"'))return {rows:[patient]};
    return {rows:[{}]};
  })};
  const service=createSilMainService(db,{allowPublicationOutbox:true});
  const pdf=Buffer.from('%PDF-1.4\n%%EOF');
  try{
    for(let i=0;i<2;i++){
      expect(await service.previewMedicalRequest('lab','operator','solicitud.pdf',pdf))
        .toMatchObject({patientMatch:{status:'candidate',via:'verified_rut',patient:{id:'matched'}}});
    }
    expect(read).toHaveBeenCalledTimes(1);
    db.query.mockImplementation(async sql=>sql.includes('AS "emailVerified"')
      ?{rows:[patient,{...patient,id:'other',name:'Ana María Pérez Suárez',rut:null}]}
      :{rows:[{}]});
    expect(await service.previewMedicalRequest('lab','operator','solicitud.pdf',pdf))
      .toMatchObject({patientMatch:{status:'conflict'}});
    expect(read).toHaveBeenCalledTimes(1);
    db.query.mockResolvedValueOnce({rows:[]});
    await expect(service.previewMedicalRequest('outside','operator','solicitud.pdf',pdf))
      .rejects.toThrow();
  }finally{read.mockRestore();}
});

test('informe interno usa valores aprobados con doble huella, sin releer el PDF',async()=>{
  const value={examCode:'glicemia',examName:'Glicemia',analyte:'Glucosa',unit:'mg/dL',numericValue:91.25};
  const date=new Date('2024-01-01T12:00:00Z');
  const pdf=renderGeneratedReport({
    laboratory:'Lab Sintético',site:null,address:null,folio:'VH-000001',reportId:'test-only',
    patientName:'Persona Ensayo',birthDate:'1990-01-01',rut:null,reportFolio:'INF-VH-000001',
    generatedBy:'Operador Ensayo',authorizedProfessionalName:'Profesional Ensayo',
    authorizationReference:'AUT-0123',authorizedAt:date,approvedBy:'operador@example.invalid',
    approvedAt:date,generatedAt:date,values:[value],
  });
  const sha=createHash('sha256').update(pdf).digest('hex');
  const row={id:'test-report',labId:'lab',orderNumber:'VH-000001',laboratory:'Lab Sintético',authorizedAt:date,
    pdf,sha,requestPdf:null,requestSha:null,reference:null,analytes:analytes.slice(0,1),
    approvedValues:[value],approvedResultSha:approvedResultDigest([value]),generatedReportSha:sha};
  const db={query:jest.fn().mockResolvedValue({rows:[row]})};
  const parser=jest.fn();
  const overview=createSilPatientReportOverview(db,parser,'main');
  expect((await overview('patient',[row.id])).reports[0]).toMatchObject({
    measurementSource:'approved_results',measurements:[{value:91.25}],
  });
  db.query.mockResolvedValueOnce({rows:[{...row,approvedValues:[{...value,numericValue:999}]}]});
  expect((await overview('patient',[row.id])).reports[0]).toMatchObject({measurementSource:'unavailable',measurements:[]});
  expect(parser).not.toHaveBeenCalled();
});

test('comparación separa métodos, laboratorios de publicación y emisores externos',async()=>{
  const rows=[['lab-a','Hexoquinasa','Emisor Uno'],['lab-a','Oxidasa','Emisor Uno'],
    ['lab-b','Hexoquinasa','Emisor Uno'],['lab-a','Hexoquinasa','Emisor Dos']].map(([labId,method,issuer],i)=>{
    const pdf=Buffer.from('Glucosa '+(90+i)+' mg/dL\nMétodo: '+method+'\nLaboratorio emisor: '+issuer);
    return {id:String(i),labId,pdf,sha:createHash('sha256').update(pdf).digest('hex'),
      laboratory:'Lab Sintético',analytes:analytes.slice(0,1)};
  });
  const read=async pdf=>({status:'text_ready',text:pdf.toString()});
  const result=await createSilPatientReportOverview({query:async()=>({rows})},read,'main')('patient',rows.map(r=>r.id));
  expect(result.reports.every(row=>row.measurements.length===1)).toBe(true);
  expect(result.statistics).toEqual([]);
});

test('OCR real de un informe escaneado conserva las cifras y admite el alias HbAlc solo en la lectura OCR',async()=>{
  const {pdf}=require('./sil-document-scan-fixture.json');
  const barcode='LAB-11111111-1111-4111-8111-111111111111';
  const start=performance.now();
  const service=createSilMainService({}, {allowRequestOcr:true});
  service.clinicalDetails=async()=>({status:'registered',containers:[{barcode}],analytes:analytes.slice(0,2)});
  const response=await service.previewAnalytes('lab','order','operator',Buffer.from(pdf,'base64'));
  expect(response).toMatchObject({state:'text_ready',method:'ocr',requiresReview:true});
  expect(response.items.map(item=>item.suggestedValue)).toEqual([91.25,5.4]);
  expect(readDocumentMeasurements('HbAlc 5,4 %',analytes)[1].suggestedValue).toBeNull();
  expect(readDocumentMeasurements('HbAlc S,4 %',analytes,true)[1].suggestedValue).toBeNull();
  console.log('OCR rasterizado: 2/2 cifras sugeridas, ambas pendientes de cotejo; '+(performance.now()-start).toFixed(1)+' ms');
},30000);

test('separa el folio del PDF y la referencia de autorización',()=>{
  const metadata=readResultsMetadata('Folio: INF-0123\nReferencia de autorización: AUT-2024-01\nAutorizado por: Laura Soto\nFecha de autorización: 01/02/2024');
  expect(metadata).toMatchObject({reportFolio:'INF-0123',authorizationReference:'AUT-2024-01',
    authorizedBy:'Laura Soto',authorizationDate:'2024-02-01'});
  expect(readResultsMetadata('Folio: INF-0123').authorizationReference).toBeNull();
  expect(readResultsMetadata('Folio de autorización: AUT-201\nReferencia de autorización: AUT-202').authorizationReference).toBeNull();
});
test('el RUT distinto es bloqueante en texto directo y exige cotejo en OCR',()=>{
  const text='Paciente: María Soto\nRUT: 12.345.678-5\nFecha de nacimiento: 01/01/1990';
  const profile={rut:'7654321-6',rutVerified:true,name:'Ana Valdés',birthDate:'1990-01-02'};
  const direct=documentIdentityIssues(text,profile,'pdf');
  expect(direct).toContainEqual({code:'DOCUMENT_PATIENT_MISMATCH',severity:'blocking',field:'identifier'});
  expect(direct).toContainEqual({code:'DOCUMENT_NAME_MISMATCH',severity:'warning',field:'fullName'});
  expect(direct).toContainEqual({code:'DOCUMENT_BIRTH_DATE_MISMATCH',severity:'warning',field:'birthDate'});
  expect(documentIdentityIssues(text,profile,'ocr').every(issue=>issue.severity==='warning')).toBe(true);
  expect(documentIdentityIssues(text,{...profile,rutVerified:false},'pdf').some(issue=>issue.severity==='blocking')).toBe(false);
});
