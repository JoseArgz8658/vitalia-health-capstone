const {validateUpgradeIntent}=require('../dist/database/evaluation-048-upgrade');
const {evaluationSecrets}=require('../dist/database/evaluation-047-native');
const key='a'.repeat(64),{instance,derive}=evaluationSecrets(key);
const env={VITALIA_RUNTIME:'container',VITALIA_SIL_MAIN_MODE:'YES',PGHOST:'postgres',PGPORT:'5432',
  PGDATABASE:'vitalia_evaluacion_047',PGUSER:'vitalia_eval047',PGPASSWORD:derive('postgres'),
  VITALIA_047_KEY:key,VITALIA_047_INSTANCE:instance};
test('preflight candidato no exige aprobación de escritura',()=>{
  expect(validateUpgradeIntent('--status',env).instance).toBe(instance);
});
test('aplicar 048 requiere autorización, instancia exacta y protección existente',()=>{
  expect(()=>validateUpgradeIntent('--apply',env)).toThrow(/bloqueada/);
  const approved={...env,VITALIA_MAIN_SIL_APPLY:'CONFIRMED_AFTER_ISOLATED_TEST',
    VITALIA_MAIN_BACKUP_SHA256:'b'.repeat(64),VITALIA_048_UPGRADE_PROOF:'ACTUALIZAR_048_'+instance};
  expect(validateUpgradeIntent('--apply',approved).instance).toBe(instance);
  expect(()=>validateUpgradeIntent('--apply',{...approved,VITALIA_048_UPGRADE_PROOF:'incorrecta'})).toThrow();
  expect(()=>validateUpgradeIntent('--apply',{...approved,VITALIA_MAIN_BACKUP_SHA256:''})).toThrow();
  expect(()=>validateUpgradeIntent('--apply',{...approved,PGUSER:'postgres'})).toThrow();
  expect(()=>validateUpgradeIntent('--apply',{...approved,PGDATABASE:'vitalia'})).toThrow();
  expect(()=>validateUpgradeIntent('--apply',{...approved,PGPASSWORD:'wrong'})).toThrow();
});
