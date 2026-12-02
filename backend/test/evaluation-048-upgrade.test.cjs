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

const {verifyBackupEvidence048}=require('../dist/database/evaluation-048-upgrade');
const {mkdtemp,writeFile,rm}=require('node:fs/promises');
const {tmpdir}=require('node:os');
const {join}=require('node:path');
const {createHash}=require('node:crypto');
test('evidencia de respaldo requiere un archivo existente, cabecera y huella coincidentes',async()=>{
  const dir=await mkdtemp(join(tmpdir(),'vitalia-048-test-'));
  try{
    const path=join(dir,'synthetic.dump');
    const fixture=Buffer.from('PGDMP synthetic fixture, not a restorable dump');
    const digest=createHash('sha256').update(fixture).digest('hex');
    await expect(verifyBackupEvidence048(digest,path)).rejects.toThrow();
    await writeFile(path,fixture);
    await expect(verifyBackupEvidence048(digest,path)).resolves.toBeUndefined();
    await expect(verifyBackupEvidence048('a'.repeat(64),path)).rejects.toThrow(/huella/);
    const invalid=Buffer.from('not a PostgreSQL archive');
    await writeFile(path,invalid);
    await expect(verifyBackupEvidence048(createHash('sha256').update(invalid).digest('hex'),path)).rejects.toThrow(/formato custom/);
    await expect(verifyBackupEvidence048(digest,dir)).rejects.toThrow();
  }finally{await rm(dir,{recursive:true,force:true});}
});
