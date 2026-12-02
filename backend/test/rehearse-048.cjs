'use strict';
// Este script solo se ejecuta en el PostgreSQL descartable de GitHub Actions.
// No instala el candidato, no toca el historial de migraciones y siempre revierte.
const assert=require('node:assert/strict');
const {readFileSync}=require('node:fs');
const {resolve}=require('node:path');
const {randomUUID,createHash}=require('node:crypto');
const {Pool}=require('pg');
const candidateTables=[
  'vitalia_sil_main_pending_admissions','vitalia_sil_main_admission_audit',
  'vitalia_sil_main_email_evidence','vitalia_sil_main_publication_notices',
  'vitalia_sil_main_patient_profile_audit',
];
async function main(){
  if(process.env.GITHUB_ACTIONS!=='true'||process.env.VITALIA_ISOLATED_REHEARSAL!=='YES'||
     process.env.VITALIA_REHEARSE_048!=='YES'||process.env.PGHOST!=='127.0.0.1'||
     process.env.PGDATABASE!=='vitalia_restored'||process.env.PGUSER!=='vitalia_restore'){
    throw Error('Candidato 048: ensayo permitido solo en CI aislado.');
  }
  const db=new Pool();
  const tx=await db.connect();
  async function snapshot(){
    const rows=(await tx.query(`SELECT tablename FROM pg_tables
      WHERE schemaname='public' AND tablename LIKE 'vitalia_%' ORDER BY tablename`)).rows;
    const data={};
    for(const {tablename} of rows){
      assert.match(tablename,/^vitalia_[a-z_]+$/);
      const {rows:[row]}=await tx.query(`SELECT count(*)::text AS total,
        md5(coalesce(string_agg(md5(to_jsonb(t)::text),'' ORDER BY md5(to_jsonb(t)::text)),'')) AS digest
        FROM public."${tablename}" t`);
      data[tablename]=row;
    }
    return data;
  }
  async function rejected(query,params,code){
    await tx.query('SAVEPOINT candidate_rejection');
    try {
      await assert.rejects(tx.query(query,params),error=>error.code===code);
    } finally {
      await tx.query('ROLLBACK TO SAVEPOINT candidate_rejection');
      await tx.query('RELEASE SAVEPOINT candidate_rejection');
    }
  }
  try{
    const check=(await tx.query(`SELECT current_database() AS db,current_user AS actor,
      inet_server_addr()='127.0.0.1'::inet AS loopback,
      EXISTS(SELECT 1 FROM public.vitalia_schema_migrations WHERE version='047_sil_main_staff_sites') AS v47,
      NOT EXISTS(SELECT 1 FROM public.vitalia_schema_migrations WHERE version LIKE '048_%') AS no48`)).rows[0];
    assert.deepEqual(check,{db:'vitalia_restored',actor:'vitalia_restore',loopback:true,v47:true,no48:true});
    const before=await snapshot();
    assert.ok(candidateTables.every(name=>!(name in before)));
    await tx.query('BEGIN');
    try{
      await tx.query("SET LOCAL lock_timeout='5s'");
      await tx.query(readFileSync(resolve(__dirname,'../database/candidates/048_sil_admissions_notices.sql'),'utf8'));
      const after=await snapshot();
      for(const [table,value] of Object.entries(before))assert.deepEqual(after[table],value,'DDL alteró filas históricas: '+table);
      for(const table of candidateTables)assert.equal(after[table].total,'0');
      const {rows:[fixture]}=await tx.query(`SELECT r.id AS report,r.lab_id AS lab,r.patient_id AS patient,
        r.published_by AS operator,a.email
        FROM public.vitalia_sil_main_reports r
        JOIN public.vitalia_accounts a ON a.id=r.patient_id
        WHERE r.published_at IS NOT NULL ORDER BY r.id LIMIT 1`);
      assert.ok(fixture);
      const {rows:[other]}=await tx.query(`SELECT id FROM public.vitalia_sil_main_laboratories
        WHERE id<>$1 LIMIT 1`,[fixture.lab]);
      assert.ok(other);
      const invite=randomUUID(),admission=randomUUID(),audit=randomUUID();
      await tx.query(`INSERT INTO public.vitalia_sil_main_patient_invites
        (id,lab_id,issued_by,email,token_hash,identity_reference,expires_at)
        VALUES($1,$2,$3,'preadmission-048@example.invalid',$4,'COTEJO-CI-048',now()+interval '1 day')`,
        [invite,fixture.lab,fixture.operator,createHash('sha256').update(invite).digest('hex')]);
      const add=`INSERT INTO public.vitalia_sil_main_pending_admissions
        (id,lab_id,invitation_id,created_by,identity_checked_by,first_name,first_surname,birth_date,rut,expires_at)
        VALUES($1,$2,$3,$4,$4,'Persona','Ensayo','1990-01-01','99999999-9',now()+interval '1 day')`;
      await rejected(add,[admission,other.id,invite,fixture.operator],'23503');
      await tx.query(add,[admission,fixture.lab,invite,fixture.operator]);
      await rejected(add,[randomUUID(),fixture.lab,invite,fixture.operator],'23505');
      await tx.query(`INSERT INTO public.vitalia_sil_main_admission_audit
        (id,lab_id,admission_id,actor_id,action,reason,changed_fields)
        VALUES($1,$2,$3,$4,'created','initial_admission',ARRAY['firstName','rut'])`,
        [audit,fixture.lab,admission,fixture.operator]);
      await rejected(`UPDATE public.vitalia_sil_main_admission_audit SET changed_fields='{}' WHERE id=$1`,[audit],'P0001');
      await rejected(`UPDATE public.vitalia_sil_main_pending_admissions SET first_name='Otra' WHERE id=$1`,[admission],'23514');
      await rejected(`UPDATE public.vitalia_sil_main_pending_admissions
        SET state='cancelled',revision=revision+1 WHERE id=$1`,[admission],'23514');
      await tx.query(`UPDATE public.vitalia_sil_main_pending_admissions
        SET state='cancelled',first_name=NULL,first_surname=NULL,birth_date=NULL,rut=NULL,
        revision=revision+1 WHERE id=$1`,[admission]);
      const cancelled=(await tx.query(`SELECT state,first_name,rut,revision
        FROM public.vitalia_sil_main_pending_admissions WHERE id=$1`,[admission])).rows[0];
      assert.deepEqual(cancelled,{state:'cancelled',first_name:null,rut:null,revision:'2'});
      await rejected(`UPDATE public.vitalia_sil_main_pending_admissions
        SET state='pending',revision=revision+1 WHERE id=$1`,[admission],'23514');

      // No se inferirá evidencia de una cuenta ya presente. Simular un OTP explícito.
      await tx.query(`INSERT INTO public.vitalia_sil_main_email_evidence(account_id,email,method)
        VALUES($1,$2,'authenticated_otp')`,[fixture.patient,fixture.email]);
      await rejected(`INSERT INTO public.vitalia_sil_main_email_evidence(account_id,email,method)
        VALUES($1,$2,'clinical_link')`,[fixture.patient,'otro@example.invalid'],'23514');

      const enqueue=async id=>(await tx.query('SELECT public.vitalia_sil_main_enqueue_notice($1) AS ok',[id])).rows[0].ok;
      assert.equal(await enqueue(randomUUID()),false);
      assert.equal(await enqueue(fixture.report),true);
      assert.equal(await enqueue(fixture.report),false);
      const claim=async ()=>(await tx.query('SELECT * FROM public.vitalia_sil_main_claim_notices(1)')).rows;
      const settle=async (id,attempt,outcome)=>(await tx.query(
        'SELECT public.vitalia_sil_main_settle_notice($1,$2,$3) AS ok',[id,attempt,outcome])).rows[0].ok;
      const [first]=await claim();
      assert.equal(first.report_id,fixture.report);
      assert.equal(first.attempts,1);
      assert.deepEqual(await claim(),[]);
      assert.equal(await settle(fixture.report,randomUUID(),'accepted'),false);
      assert.equal(await settle(fixture.report,first.attempt_id,'retry'),true);
      assert.deepEqual(await claim(),[]);
      await tx.query(`UPDATE public.vitalia_sil_main_publication_notices
        SET next_attempt_at=clock_timestamp()-interval '1 second' WHERE report_id=$1`,[fixture.report]);
      const [second]=await claim();
      assert.equal(second.attempts,2);
      assert.notEqual(second.attempt_id,first.attempt_id);
      assert.equal(await settle(fixture.report,first.attempt_id,'accepted'),false);
      // Simular caída del worker con SMTP en estado desconocido.
      await tx.query(`UPDATE public.vitalia_sil_main_publication_notices
        SET lease_until=clock_timestamp()-interval '1 second' WHERE report_id=$1`,[fixture.report]);
      assert.deepEqual(await claim(),[]);
      assert.equal(await settle(fixture.report,second.attempt_id,'accepted'),false);
      const notice=(await tx.query(`SELECT status,error_code,attempts FROM public.vitalia_sil_main_publication_notices
        WHERE report_id=$1`,[fixture.report])).rows[0];
      assert.deepEqual(notice,{status:'uncertain',error_code:'lease_expired',attempts:2});
      const afterExercise=await snapshot();
      for(const [table,value] of Object.entries(before)){
        // Solo la invitación sintética de este ensayo ha sido insertada en una tabla previa.
        if(table==='vitalia_sil_main_patient_invites')continue;
        assert.deepEqual(afterExercise[table],value,'El ensayo alteró una tabla histórica: '+table);
      }
      // Roles descartables dentro de la misma transacción; no crear usuarios reales.
      const {grantEvaluation048Access,verifyEvaluation048Role}=require('../dist/database/evaluation-048-access');
      await tx.query('CREATE ROLE vitalia_eval048_api LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS');
      await tx.query('CREATE ROLE vitalia_eval048_worker LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS');
      await grantEvaluation048Access(tx);
      await tx.query('SET LOCAL ROLE vitalia_eval048_worker');
      await verifyEvaluation048Role(tx,'vitalia_eval048_worker');
      await tx.query('SELECT id,email FROM public.vitalia_accounts LIMIT 1');
      await rejected('SELECT password_hash FROM public.vitalia_accounts LIMIT 1',[],'42501');
      await rejected('SELECT pdf_data FROM public.vitalia_sil_main_reports LIMIT 1',[],'42501');
      await rejected('SELECT * FROM public.vitalia_sil_main_pending_admissions',[],'42501');
      assert.deepEqual((await tx.query('SELECT * FROM public.vitalia_sil_main_claim_notices(1)')).rows,[]);
      await tx.query('RESET ROLE');
      await tx.query('SET LOCAL ROLE vitalia_eval048_api');
      await verifyEvaluation048Role(tx,'vitalia_eval048_api');
      await tx.query('SELECT * FROM public.vitalia_sil_main_pending_admissions LIMIT 1');
      await rejected('DELETE FROM public.vitalia_sil_main_audit WHERE false',[],'42501');
      await rejected("UPDATE public.vitalia_schema_migrations SET checksum='no' WHERE false",[],'42501');
      await rejected('CREATE TABLE public.forbidden_048(id int)',[],'42501');
      await rejected('SELECT * FROM public.vitalia_sil_main_claim_notices(1)',[],'42501');
      await tx.query('RESET ROLE');
      // Ensayar el servicio real sobre las tablas candidatas dentro de la
      // transacción exterior. Cada transacción del servicio es un savepoint.
      const {createSilMainService,SilMainConflict,SilMainNotFound}=require('../dist/sil/main-service');
      const adapter={query:(...args)=>tx.query(...args),connect:async()=>({
        query:(sql,...args)=>{
          if(sql==='BEGIN')return tx.query('SAVEPOINT service_call');
          if(sql==='COMMIT')return tx.query('RELEASE SAVEPOINT service_call');
          if(sql==='ROLLBACK')return tx.query('ROLLBACK TO SAVEPOINT service_call').then(()=>tx.query('RELEASE SAVEPOINT service_call'));
          return tx.query(sql,...args);
        },release:()=>{},
      })};
      const service=createSilMainService(adapter,{allowPreadmission:true,allowLocalModel:false});
      const draft={firstName:'Persona',additionalNames:null,firstSurname:'Preadmisión',
        secondSurname:null,birthDate:'1990-02-03',rut:null,phone:null};
      const draftEmail='preadmission-service-048@example.invalid';
      await tx.query('SAVEPOINT service_rehearsal');
      try{
        const created=await service.createPreadmission(fixture.lab,fixture.operator,draftEmail,draft);
        assert.equal((await service.listPreadmissions(fixture.lab,fixture.operator)).admissions[0].id,created.id);
        const original=(await service.getPreadmission(fixture.lab,fixture.operator,created.id)).admission;
        assert.equal(original.revision,'1');
        assert.deepEqual(await service.updatePreadmission(fixture.lab,fixture.operator,created.id,'1',
          {...draft,phone:'+56000000000'}),{updated:true});
        const edited=(await service.getPreadmission(fixture.lab,fixture.operator,created.id)).admission;
        assert.equal(edited.revision,'2');assert.equal(edited.phone,'+56000000000');
        await assert.rejects(service.updatePreadmission(fixture.lab,fixture.operator,created.id,'1',draft),SilMainConflict);
        await assert.rejects(service.createPreadmission(fixture.lab,fixture.operator,draftEmail,draft),SilMainConflict);
        await assert.rejects(service.invitePatient(fixture.lab,fixture.operator,draftEmail,'REFERENCE-CI'),SilMainConflict);
        const disabled=createSilMainService(adapter,{allowPreadmission:false});
        await assert.rejects(disabled.activatePatient(draftEmail,created.code,'Password-CI-048!'),SilMainConflict);
        assert.deepEqual(await service.activatePatient(draftEmail,created.code,'Password-CI-048!'),{activated:true});
        const activated=(await tx.query(`SELECT p.first_name,a.email,ad.state,ad.first_name AS draft_name,
          e.method FROM public.vitalia_accounts a
          JOIN public.vitalia_people p ON p.account_id=a.id
          JOIN public.vitalia_sil_main_pending_admissions ad ON ad.consumed_account_id=a.id
          JOIN public.vitalia_sil_main_email_evidence e ON e.account_id=a.id AND e.email=a.email
          WHERE a.email=$1`,[draftEmail])).rows[0];
        assert.deepEqual(activated,{first_name:'Persona',email:draftEmail,state:'consumed',draft_name:null,method:'invitation_otp'});
        const {createPublicationNoticeProcessor}=require('../dist/sil/publication-worker');
        const {insertPatientAccount}=require('../dist/accounts/repository');
        const {hashPassword}=require('../dist/auth/password');
        const registered=await insertPatientAccount(tx,'registration-048@example.invalid',
          await hashPassword('Password-CI-048!'),true);
        assert.equal((await tx.query(`SELECT method FROM public.vitalia_sil_main_email_evidence
          WHERE account_id=$1`,[registered.id])).rows[0].method,'registration_otp');
        const oldAccount=await insertPatientAccount(tx,'existing-048@example.invalid',await hashPassword('Password-CI-048!'));
        const withEvidence=createSilMainService(adapter,{allowPublicationOutbox:true,allowLocalModel:false});
        const target=await withEvidence.patientEmailVerificationTarget(oldAccount.id);
        assert.equal(target.email,oldAccount.email);
        assert.equal((await withEvidence.patientProfile(oldAccount.id)).profile.emailVerified,false);
        await assert.rejects(withEvidence.confirmPatientEmail(oldAccount.id,()=>{throw Error('wrong code');}));
        assert.equal((await withEvidence.patientProfile(oldAccount.id)).profile.emailVerified,false);
        assert.deepEqual(await withEvidence.confirmPatientEmail(oldAccount.id,(email,binding)=>{
          assert.equal(email,target.email);assert.equal(binding,target.binding);
        }),{verified:true});
        assert.equal((await withEvidence.patientProfile(oldAccount.id)).profile.emailVerified,true);
        // Reutilizar el aviso de la prueba SQL, ya incierto; no debe volver a reclamarse.
        const mailEnv={VITALIA_RECOVERY_PROVIDER:'gmail',VITALIA_RECOVERY_SIGNING_KEY:'a'.repeat(64),
          VITALIA_RECOVERY_GMAIL_USER:'ensayo@gmail.com',VITALIA_RECOVERY_GMAIL_APP_PASSWORD:'a'.repeat(16)};
        // Recuperación de cuenta independiente con evidencia real en PostgreSQL.
        // Solo se construyen códigos firmados en CI; no se conecta a SMTP.
        const {createSilPatientRecoveryDemo,SilRecoveryRejected}=require('../dist/sil/patient-recovery-demo');
        const {issueEmailRecoveryCode}=require('../dist/sil/patient-email-recovery');
        const {verifyPassword}=require('../dist/auth/password');
        const recoveryEmail='recovery-ci@laboratorio-ci.cl';
        const originalPassword='Original-Password-CI-048!';
        const newPassword='Changed-Password-CI-048!';
        const independent=await insertPatientAccount(tx,recoveryEmail,await hashPassword(originalPassword),true);
        assert.equal((await tx.query('SELECT count(*)::int AS n FROM public.vitalia_sil_main_patients WHERE patient_id=$1',[independent.id])).rows[0].n,0);
        const savedEnv=Object.fromEntries(Object.keys(mailEnv).map(k=>[k,process.env[k]]));
        let recovery;
        try{
          Object.assign(process.env,mailEnv);
          recovery=createSilPatientRecoveryDemo(adapter,'main',{requireVerifiedEmail:true});
        }finally{
          for(const [k,v] of Object.entries(savedEnv)){
            if(v===undefined)delete process.env[k];else process.env[k]=v;
          }
        }
        const credentials=async()=>(await tx.query('SELECT id,password_hash FROM public.vitalia_accounts WHERE id=$1',[independent.id])).rows[0];
        const code=issueEmailRecoveryCode(Buffer.from(mailEnv.VITALIA_RECOVERY_SIGNING_KEY,'hex'),await credentials(),recoveryEmail);
        await tx.query('UPDATE public.vitalia_sil_main_email_evidence SET revoked_at=clock_timestamp() WHERE account_id=$1',[independent.id]);
        await assert.rejects(recovery.recover(recoveryEmail,code,newPassword),SilRecoveryRejected);
        assert.equal(await verifyPassword(originalPassword,(await credentials()).password_hash),true);
        await tx.query('UPDATE public.vitalia_sil_main_email_evidence SET revoked_at=NULL WHERE account_id=$1',[independent.id]);
        await tx.query('SET LOCAL ROLE vitalia_eval048_api');
        try{
          await recovery.recover(recoveryEmail,code,newPassword);
          await assert.rejects(recovery.recover(recoveryEmail,code,originalPassword),SilRecoveryRejected);
        }finally{await tx.query('RESET ROLE');}
        assert.equal(await verifyPassword(newPassword,(await credentials()).password_hash),true);
        assert.equal((await tx.query("SELECT count(*)::int AS n FROM public.vitalia_sil_main_patient_security_audit WHERE patient_id=$1 AND action='password_recovered'",[independent.id])).rows[0].n,1);
        assert.equal((await tx.query('SELECT count(*)::int AS n FROM public.vitalia_sil_main_patients WHERE patient_id=$1',[independent.id])).rows[0].n,0);
        let sent=0;
        const processor=createPublicationNoticeProcessor(adapter,mailEnv,async()=>{sent++;return 'accepted';});
        assert.equal(await processor.tick(),false);
        assert.equal(sent,0);
        const another=await service.createPreadmission(fixture.lab,fixture.operator,'cancel-service-048@example.invalid',draft);
        await service.cancelPreadmission(fixture.lab,fixture.operator,another.id);
        await assert.rejects(service.activatePatient(another.email,another.code,'Password-CI-048!'));
        assert.deepEqual((await service.listPreadmissions(fixture.lab,fixture.operator)).admissions,[]);
        const expiredInvite=randomUUID(),expiredAdmission=randomUUID();
        await tx.query(`INSERT INTO public.vitalia_sil_main_patient_invites
          (id,lab_id,issued_by,email,token_hash,identity_reference,expires_at)
          VALUES($1,$2,$3,'expired-048@example.invalid',$4,'PRE-PRESENCIAL-EXPIRED-CI',now()-interval '1 day')`,
          [expiredInvite,fixture.lab,fixture.operator,createHash('sha256').update(expiredInvite).digest('hex')]);
        await tx.query(`INSERT INTO public.vitalia_sil_main_pending_admissions
          (id,lab_id,invitation_id,created_by,identity_checked_by,first_name,first_surname,birth_date,
           created_at,updated_at,identity_checked_at,expires_at)
          VALUES($1,$2,$3,$4,$4,'Expirada','Ensayo','1990-01-01',now()-interval '2 days',
           now()-interval '2 days',now()-interval '2 days',now()-interval '1 day')`,
          [expiredAdmission,fixture.lab,expiredInvite,fixture.operator]);
        assert.equal(await service.sweepExpiredPreadmissions(),1);
        assert.equal(await service.sweepExpiredPreadmissions(),0);
        const expired=(await tx.query(`SELECT p.state,p.first_name,a.actor_id,a.action
          FROM public.vitalia_sil_main_pending_admissions p
          JOIN public.vitalia_sil_main_admission_audit a ON a.admission_id=p.id
          WHERE p.id=$1`,[expiredAdmission])).rows[0];
        assert.deepEqual(expired,{state:'expired',first_name:null,actor_id:null,action:'expired'});
      }finally{
        await tx.query('ROLLBACK TO SAVEPOINT service_rehearsal');
        await tx.query('RELEASE SAVEPOINT service_rehearsal');
      }
    } finally {
      await tx.query('ROLLBACK');
    }
    assert.deepEqual(await snapshot(),before,'El rollback no preservó el estado 047');
    // Ejercitar el mismo núcleo que el candidato de actualización. El entorno
    // legado sintético tiene otro historial 012, por eso no invocamos el CLI
    // de instalación Docker real. Mantener todo dentro de rollback.
    const {installCandidate048,readCandidate048}=require('../dist/database/evaluation-048-upgrade');
    await tx.query('BEGIN');
    try{
      await installCandidate048(tx,'a'.repeat(32),purpose=>createHash('sha256').update('ci-only:'+purpose).digest('hex'));
      const ledger=(await tx.query("SELECT checksum FROM public.vitalia_schema_migrations WHERE version='048_sil_admissions_notices'")).rows;
      assert.deepEqual(ledger,[{checksum:(await readCandidate048()).checksum}]);
      const installed=await snapshot();
      for(const [table,value] of Object.entries(before)){
        if(table!=='vitalia_schema_migrations')assert.deepEqual(installed[table],value,'Instalación alteró filas históricas: '+table);
      }
      await tx.query('SET LOCAL ROLE vitalia_eval048_api');
      assert.equal((await tx.query("SELECT count(*)::text AS total FROM public.vitalia_sil_main_pending_admissions")).rows[0].total,'0');
      await tx.query('RESET ROLE');
    }finally{await tx.query('ROLLBACK');}
    assert.deepEqual(await snapshot(),before,'El ensayo del actualizador alteró el estado 047');
    assert.equal((await tx.query("SELECT count(*)::text AS total FROM pg_roles WHERE rolname IN ('vitalia_eval048_api','vitalia_eval048_worker')")).rows[0].total,'0');
    console.log('048 candidato: DDL aditivo, aislamiento referencial, retención, auditoría inmutable, evidencia de buzón, aviso único, lease/reintento e incertidumbre probados; rollback preservó 047.');
  }finally{tx.release();await db.end();}
}
main().catch(error=>{console.error(error.message);process.exitCode=1;});
