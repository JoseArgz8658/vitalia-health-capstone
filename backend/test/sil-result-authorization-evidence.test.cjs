const {createAuthorizationEvidenceCache,matchingAuthorizationEvidence}=require('../dist/sil/result-authorization-evidence');
const {suggestMainResults}=require('../dist/sil/main-results-preview');
const scope={labId:'lab',orderId:'order',operatorId:'operator'};
const barcode='LAB-11111111-1111-4111-8111-111111111111';
const analytes=[{examCode:'glicemia',analyte:'Glucosa',unit:'mg/dL'}];
const values=[{...analytes[0],numericValue:104}];
const text=barcode+'\nGlucosa 104 mg/dL\nProfesional autorizante: Laura Soto\nReferencia de autorización: AUT-12345\nFecha de autorización: 01/01/2024';
const doc=Buffer.from(text);
test('authorization requires complete sample, numbers, units and explicit labeled metadata',()=>{
  const cache=createAuthorizationEvidenceCache();
  const preview=(value)=>suggestMainResults(value,[barcode],analytes);
  for(const modified of [text.replace(barcode,'other'),text.replace('mg/dL','mmol/L'),text.replace('AUT-12345','x'),text.replace('01/01/2024','01/01/2099'),text+'\nGlucosa 100 mg/dL']){
    expect(cache.issue(scope,preview(modified),doc)).toBeNull();
  }
  const token=cache.issue(scope,preview(text),doc);
  expect(token).toBeTruthy();
  expect(cache.consume({...scope,operatorId:'other'},token,values)).toBeNull();
  expect(cache.consume({...scope,labId:'other'},token,values)).toBeNull();
  expect(cache.consume({...scope,orderId:'other'},token,values)).toBeNull();
  const evidence=cache.consume(scope,token,values);
  expect(evidence).toMatchObject({authorizedBy:'Laura Soto',authorizationReference:'AUT-12345',authorizationDate:'2024-01-01',source:'pdf'});
  expect(matchingAuthorizationEvidence(evidence,values)).toEqual(evidence);
  expect(matchingAuthorizationEvidence(evidence,[{...values[0],numericValue:103}])).toBeNull();
  expect(cache.consume(scope,token,values)).toBeNull();
});
test('expiry, newer preview and edited results discard old evidence',()=>{
  let now=Date.now();
  const cache=createAuthorizationEvidenceCache(()=>now);
  const issue=()=>cache.issue(scope,suggestMainResults(text,[barcode],analytes),doc);
  const expired=issue();now+=16*60*1000;
  expect(cache.consume(scope,expired,values)).toBeNull();
  const old=issue();const latest=issue();
  expect(cache.consume(scope,old,values)).toBeNull();
  expect(cache.consume(scope,latest,[{...values[0],numericValue:105}])).toBeNull();
  const removed=issue();cache.discard(scope);
  expect(cache.consume(scope,removed,values)).toBeNull();
});
