const {createPublicationNoticeProcessor,classifyPublicationError,sendQueuedPublication}=require('../dist/sil/publication-worker');
const {createSilMainRouter}=require('../dist/sil/main-router');
const express=require('express');
const request=require('supertest');
const report='11111111-1111-4111-8111-111111111111',attempt='22222222-2222-4222-8222-222222222222';
const email='controlado@dominio-controlado.cl';
const env={VITALIA_RECOVERY_PROVIDER:'gmail',VITALIA_RECOVERY_SIGNING_KEY:'a'.repeat(64),
  VITALIA_RECOVERY_GMAIL_USER:'ensayo@gmail.com',VITALIA_RECOVERY_GMAIL_APP_PASSWORD:'a'.repeat(16)};
function dbFor(address=email){
  return {query:jest.fn(async(sql)=>{
    if(sql.includes('claim_notices'))return {rows:[{report_id:report,attempt_id:attempt,attempts:1}]};
    if(sql.includes('email_evidence'))return {rows:address?[{email:address}]:[]};
    if(sql.includes('settle_notice'))return {rows:[{}]};
    throw Error('SQL inesperado');
  })};
}
test('sin Gmail no consume intentos',async()=>{
  const db=dbFor(),send=jest.fn();
  expect(await createPublicationNoticeProcessor(db,{},send).tick()).toBe(false);
  expect(db.query).not.toHaveBeenCalled();expect(send).not.toHaveBeenCalled();
});
test.each(['accepted','retry','failed','uncertain'])('persiste resultado %s con intento exacto',async outcome=>{
  const db=dbFor(),send=jest.fn().mockResolvedValue(outcome);
  const processor=createPublicationNoticeProcessor(db,env,send);
  await Promise.all([processor.tick(),processor.tick()]);
  expect(send).toHaveBeenCalledTimes(1);
  expect(db.query.mock.calls[2][1]).toEqual([report,attempt,outcome]);
});
test.each([null,'persona@example.invalid','persona@example.com'])('omite destino no acreditado o reservado %s',async address=>{
  const db=dbFor(address),send=jest.fn();
  await createPublicationNoticeProcessor(db,env,send).tick();
  expect(send).not.toHaveBeenCalled();
  expect(db.query.mock.calls[2][1]).toEqual([report,attempt,'skipped']);
});
test('errores SMTP ambiguos nunca reintentan a ciegas',()=>{
  expect(classifyPublicationError({command:'DATA',code:'ETIMEDOUT'})).toBe('uncertain');
  expect(classifyPublicationError({command:'DATA',code:'ECONNRESET'})).toBe('uncertain');
  expect(classifyPublicationError({command:'RCPT TO',responseCode:451})).toBe('retry');
  expect(classifyPublicationError({command:'RCPT TO',responseCode:550})).toBe('failed');
  expect(classifyPublicationError({command:'CONN',code:'ECONNREFUSED'})).toBe('retry');
});
test('aviso genérico sin PDF, cifras ni identificador de informe en texto',async()=>{
  const sendMail=jest.fn().mockResolvedValue({accepted:[email]}),close=jest.fn();
  const transport=jest.fn().mockReturnValue({sendMail,close});
  const config={provider:'gmail',from:'ensayo@gmail.com',appPassword:'a'.repeat(16),signingKey:Buffer.alloc(32)};
  expect(await sendQueuedPublication(config,email,report,transport)).toBe('accepted');
  expect(await sendQueuedPublication(config,email,report,transport)).toBe('accepted');
  const message=sendMail.mock.calls[0][0];
  expect(message.messageId).toBe(sendMail.mock.calls[1][0].messageId);
  expect(message.text).not.toContain(report);
  expect(message).not.toHaveProperty('attachments');
  expect(close).toHaveBeenCalledTimes(2);
});
test('publicación encolada no dispara SMTP inmediato 047',async()=>{
  const notify=jest.fn();
  const app=express();
  app.use(express.json(),createSilMainRouter({find:async()=>({id:report,role:'operador_laboratorio'})},{
    publishReport:async()=>({publication:{orderId:attempt,reportId:report},notification:'pending'}),
  },notify));
  const response=await request(app).post('/labs/'+report+'/orders/'+attempt+'/report/publish')
    .set('Authorization','Bearer '+'a'.repeat(64)).send({operatorReviewConfirmed:true});
  expect(response.status).toBe(201);expect(response.body.notification).toBe('pending');
  expect(notify).not.toHaveBeenCalled();
});
