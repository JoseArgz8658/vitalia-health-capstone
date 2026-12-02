const {createSilMainService}=require('../dist/sil/main-service');
const fixtures=require('./ocr-fixtures.json');

test('SIL lee escaneo sintético solo al habilitar OCR y nunca crea una orden desde la vista previa',async()=>{
  const db={query:jest.fn(async sql=>({
    rows:sql.includes('sil_exam_catalog')?[{code:'hemograma',name:'Hemograma'}]:[{}],
  }))};
  const input=Buffer.from(fixtures.pdf,'base64');
  const disabled=await createSilMainService(db).previewMedicalRequest('lab','actor','solicitud.pdf',input);
  expect(disabled.state).toBe('needs_ocr');
  const enabled=await createSilMainService(db,{allowRequestOcr:true})
    .previewMedicalRequest('lab','actor','solicitud.pdf',input);
  expect(enabled.state).toBe('text_ready');
  expect(enabled.method).toBe('ocr');
  expect(db.query.mock.calls.every(([sql])=>!/^\s*(INSERT|UPDATE|DELETE)/i.test(sql))).toBe(true);
},30000);
