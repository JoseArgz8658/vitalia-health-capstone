const express=require('express');
const request=require('supertest');
const {createSilMainRouter}=require('../dist/sil/main-router');
const {SilMainConflict}=require('../dist/sil/main-service');
const {sendPublicationNotice}=require('../dist/sil/publication-notice');

const lab='11111111-1111-4111-8111-111111111111';
const order='22222222-2222-4222-8222-222222222222';
const report='33333333-3333-4333-8333-333333333333';
const email='ensayo@dominio-controlado.cl';

test('el aviso Gmail usa un texto fijo y limita destinatarios de evaluación',async()=>{
  const env={
    VITALIA_RECOVERY_PROVIDER:'gmail',VITALIA_RECOVERY_SIGNING_KEY:'a'.repeat(64),
    VITALIA_RECOVERY_GMAIL_USER:'notificaciones.ensayo@gmail.com',
    VITALIA_RECOVERY_GMAIL_APP_PASSWORD:'a'.repeat(16),
    VITALIA_EVALUATION_047:'YES',VITALIA_047_REGISTRATION_EMAIL_ALLOWLIST:email,
  };
  const send=jest.fn().mockResolvedValue(true);
  const recipient=jest.fn().mockResolvedValue(email);
  expect(await sendPublicationNotice(recipient,env,send)).toBe('accepted');
  const [config,address,subject,body]=send.mock.calls[0];
  expect(config.provider).toBe('gmail');
  expect(address).toBe(email);
  expect(subject).toBe('Nuevo documento disponible en Vitalia Health');
  expect(body).toBe('Hay un documento disponible en tu portal privado de Vitalia Health. Ingresa a tu cuenta por el canal habitual y abre Mis informes.');
  expect(await sendPublicationNotice(recipient,{...env,VITALIA_047_REGISTRATION_EMAIL_ALLOWLIST:''},send)).toBe('skipped');
  expect(send).toHaveBeenCalledTimes(1);
  send.mockResolvedValue(false);
  expect(await sendPublicationNotice(recipient,env,send)).toBe('failed');
});

test('dos peticiones de publicación disparan un aviso y el fallo SMTP no revierte el éxito', async()=>{
  const auth={find:async()=>({id:lab,role:'operador_laboratorio'})};
  const service={
    publishReport:jest.fn().mockResolvedValueOnce({publication:{orderId:order,reportId:report}})
      .mockRejectedValue(new SilMainConflict()),
    reportNotificationRecipient:jest.fn().mockResolvedValue(email),
  };
  const notify=jest.fn(async recipient=>{
    expect(await recipient()).toBe(email);
    throw new Error('SMTP falló');
  });
  const app=express();
  app.use(express.json(),createSilMainRouter(auth,service,notify));
  const submit=()=>request(app).post('/labs/'+lab+'/orders/'+order+'/report/publish')
    .set('Authorization','Bearer '+'a'.repeat(64)).send({operatorReviewConfirmed:true});
  const responses=await Promise.all([submit(),submit()]);
  expect(responses.map(result=>result.status).sort()).toEqual([201,409]);
  expect(responses.find(result=>result.status===201).body).toEqual({
    publication:{orderId:order,reportId:report},notification:'failed',
  });
  expect(notify).toHaveBeenCalledTimes(1);
});
