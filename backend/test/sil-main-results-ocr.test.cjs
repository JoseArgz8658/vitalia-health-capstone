const {createSilMainService,SilMainConflict}=require('../dist/sil/main-service');
const reader=require('../dist/pdf/reader');
const ocr=require('../dist/ocr/reader');
const barcode='LAB-11111111-1111-4111-8111-111111111111';
const pdf=Buffer.from('%PDF-1.4\n%%EOF');
const text=barcode+'\nGlucosa 91 mg/dL\nHbA1c 5,4 %';
const details={status:'registered',containers:[{barcode}],analytes:[
  {examCode:'glicemia',analyte:'Glucosa',unit:'mg/dL'},
  {examCode:'hba1c',analyte:'HbA1c',unit:'%'},
],results:null};
function service(enabled=true){
  const db={query:jest.fn(),connect:jest.fn()};
  const sil=createSilMainService(db,{allowRequestOcr:enabled});
  jest.spyOn(sil,'clinicalDetails').mockResolvedValue(details);
  return {sil,db};
}
function scan(value=text,confidence=95,incidents=[]){
  return {status:'requires_review',source:'pdf',text:value,pages:[{page:1,text:value,confidence}],incidents,approved:false};
}
afterEach(()=>jest.restoreAllMocks());
test('OCR de resultados propone cifras y unidades exactas sin escribir ni aprobar',async()=>{
  jest.spyOn(reader,'readPdfText').mockResolvedValue({status:'needs_ocr',text:null});
  const scanPdf=jest.spyOn(ocr,'readOcr').mockResolvedValue(scan());
  const {sil,db}=service();
  const result=await sil.previewAnalytes('lab','order','operator',pdf);
  expect(result).toMatchObject({state:'text_ready',method:'ocr',requiresReview:true});
  expect(result.items.map(item=>item.suggestedValue)).toEqual([91,5.4]);
  expect(scanPdf).toHaveBeenCalledWith(pdf,'pdf',20000);
  expect(db.query).not.toHaveBeenCalled();
  expect(db.connect).not.toHaveBeenCalled();
});
test('OCR no propone cifras si no coincide la muestra, la confianza es baja o falta la unidad',async()=>{
  jest.spyOn(reader,'readPdfText').mockResolvedValue({status:'needs_ocr',text:null});
  const scanPdf=jest.spyOn(ocr,'readOcr')
    .mockResolvedValueOnce(scan(text.replace(barcode,'LAB-22222222-2222-4222-8222-222222222222')))
    .mockResolvedValueOnce(scan(text,65))
    .mockResolvedValueOnce(scan(text,95,[{code:'low_confidence'}]))
    .mockResolvedValueOnce(scan(text.replace('mg/dL','mmol/L')))
    .mockResolvedValueOnce({status:'rejected',text:null});
  const {sil}=service();
  const preview=()=>sil.previewAnalytes('lab','order','operator',pdf);
  expect(await preview()).toMatchObject({state:'sample_mismatch',items:[]});
  expect(await preview()).toMatchObject({state:'ocr_low_confidence',items:[]});
  expect(await preview()).toMatchObject({state:'ocr_low_confidence',items:[]});
  expect((await preview()).items.map(i=>i.suggestedValue)).toEqual([null,5.4]);
  expect(await preview()).toMatchObject({state:'needs_ocr',items:[]});
  expect(scanPdf).toHaveBeenCalledTimes(5);
});
test('se conserva texto directo, opción OCR deshabilitada y autorización previa',async()=>{
  const read=jest.spyOn(reader,'readPdfText')
    .mockResolvedValueOnce({status:'text_ready',text})
    .mockResolvedValueOnce({status:'needs_ocr',text:null});
  const scanPdf=jest.spyOn(ocr,'readOcr');
  const {sil}=service(false);
  const preview=()=>sil.previewAnalytes('lab','order','operator',pdf);
  expect(await preview()).toMatchObject({state:'text_ready',method:'pdf'});
  expect(await preview()).toMatchObject({state:'needs_ocr',items:[]});
  sil.clinicalDetails.mockRejectedValueOnce(new SilMainConflict());
  await expect(preview()).rejects.toBeInstanceOf(SilMainConflict);
  expect(read).toHaveBeenCalledTimes(2);
  expect(scanPdf).not.toHaveBeenCalled();
});
