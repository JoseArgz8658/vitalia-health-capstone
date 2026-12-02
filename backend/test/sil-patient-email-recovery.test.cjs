'use strict';
const {issueEmailRecoveryCode,verifyEmailRecoveryCode,readEmailRecoveryConfig,
  sendEmailRecoveryCode,deliverableRecoveryAddress}=require('../dist/sil/patient-email-recovery');
const key=Buffer.alloc(32,7), address='paciente@laboratorio.cl';
const patient={id:'11111111-1111-4111-8111-111111111111',password_hash:'salted-hash'};
const now=Date.UTC(2026,11,2,12);

test('código temporal firmado se vincula a la cuenta, correo y credencial vigente',()=>{
  const code=issueEmailRecoveryCode(key,patient,address,now);
  expect(code).toHaveLength(70);
  expect(issueEmailRecoveryCode(key,patient,address,now)).not.toBe(code);
  expect(verifyEmailRecoveryCode(key,patient,address,code,now+899000)).toBe(true);
  expect(verifyEmailRecoveryCode(key,patient,address,code,now+900000)).toBe(false);
  expect(verifyEmailRecoveryCode(key,{...patient,password_hash:'new-hash'},address,code,now)).toBe(false);
  expect(verifyEmailRecoveryCode(key,{...patient,id:'another'},address,code,now)).toBe(false);
  expect(verifyEmailRecoveryCode(key,patient,'otra@laboratorio.cl',code,now)).toBe(false);
  expect(verifyEmailRecoveryCode(Buffer.alloc(32,9),patient,address,code,now)).toBe(false);
  const modified=(code[0]==='a'?'b':'a')+code.slice(1);
  expect(verifyEmailRecoveryCode(key,patient,address,modified,now)).toBe(false);
  expect(verifyEmailRecoveryCode(key,patient,address,'x',now)).toBe(false);
});

test('envío requiere configuración explícita y excluye dominios reservados',async()=>{
  expect(readEmailRecoveryConfig({})).toBeNull();
  expect(readEmailRecoveryConfig({VITALIA_RECOVERY_SIGNING_KEY:'short',
    VITALIA_RECOVERY_RESEND_API_KEY:'fake',VITALIA_RECOVERY_FROM:'correo@laboratorio.cl'})).toBeNull();
  const config=readEmailRecoveryConfig({
    VITALIA_RECOVERY_SIGNING_KEY:key.toString('hex'),
    VITALIA_RECOVERY_RESEND_API_KEY:'test-token-not-real',VITALIA_RECOVERY_FROM:'correo@laboratorio.cl',
  });
  const fetchMock=jest.fn().mockResolvedValue(new Response(null,{status:200}));
  for(const invalid of ['a@example.invalid','a@altocanelo.example','a@example.com','a@localhost']){
    expect(deliverableRecoveryAddress(invalid)).toBe(false);
    expect(await sendEmailRecoveryCode(config,invalid,'code',fetchMock)).toBe(false);
  }
  expect(fetchMock).not.toHaveBeenCalled();
  expect(await sendEmailRecoveryCode(config,address,'code',fetchMock)).toBe(true);
  const [url,options]=fetchMock.mock.calls[0];
  expect(url).toBe('https://api.resend.com/emails');
  expect(options.redirect).toBe('error');
  const body=JSON.parse(options.body);
  expect(body.to).toEqual([address]);
  expect(body.text).toContain('code');
  expect(body.text).not.toContain(patient.password_hash);
  expect(options.body).not.toContain(config.apiKey);
  fetchMock.mockResolvedValueOnce(new Response(null,{status:403}));
  expect(await sendEmailRecoveryCode(config,address,'code',fetchMock)).toBe(false);
  fetchMock.mockRejectedValueOnce(new Error('network'));
  expect(await sendEmailRecoveryCode(config,address,'code',fetchMock)).toBe(false);
});
