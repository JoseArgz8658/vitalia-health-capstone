-- CANDIDATO 048. NO forma parte del plan de migraciones activo.
-- Solo ensayar en PostgreSQL sintético, en transacción. No cambia filas 047
-- ni añade avisos retroactivos. No concede privilegios al usuario de la API.

CREATE UNIQUE INDEX vitalia_sil_main_patient_invite_lab_key
 ON public.vitalia_sil_main_patient_invites(id,lab_id);

CREATE TABLE public.vitalia_sil_main_pending_admissions (
 id uuid PRIMARY KEY,
 lab_id uuid NOT NULL,
 invitation_id uuid NOT NULL UNIQUE,
 created_by uuid NOT NULL,
 identity_checked_by uuid NOT NULL,
 identity_checked_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
 first_name text,
 additional_names text,
 first_surname text,
 second_surname text,
 birth_date date,
 rut text,
 phone text,
 state text NOT NULL DEFAULT 'pending'
   CHECK(state IN ('pending','consumed','expired','cancelled')),
 consumed_account_id uuid REFERENCES public.vitalia_accounts(id),
 revision bigint NOT NULL DEFAULT 1 CHECK(revision>=1),
 created_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
 updated_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
 expires_at timestamptz NOT NULL,
 UNIQUE(id,lab_id),
 FOREIGN KEY(invitation_id,lab_id)
   REFERENCES public.vitalia_sil_main_patient_invites(id,lab_id),
 FOREIGN KEY(lab_id,created_by)
   REFERENCES public.vitalia_sil_main_staff(lab_id,account_id),
 FOREIGN KEY(lab_id,identity_checked_by)
   REFERENCES public.vitalia_sil_main_staff(lab_id,account_id),
 FOREIGN KEY(lab_id,consumed_account_id)
   REFERENCES public.vitalia_sil_main_patients(lab_id,patient_id),
 CHECK(expires_at>created_at AND updated_at>=created_at),
 CHECK(identity_checked_at>=created_at AND identity_checked_at<=updated_at),
 CHECK(first_name IS NULL OR length(btrim(first_name)) BETWEEN 1 AND 150),
 CHECK(first_surname IS NULL OR length(btrim(first_surname)) BETWEEN 1 AND 150),
 CHECK(additional_names IS NULL OR length(btrim(additional_names)) BETWEEN 1 AND 150),
 CHECK(second_surname IS NULL OR length(btrim(second_surname)) BETWEEN 1 AND 150),
 CHECK(birth_date IS NULL OR (isfinite(birth_date) AND birth_date<=CURRENT_DATE)),
 -- Formato solamente; el backend exige además módulo 11 y cotejo documental.
 CHECK(rut IS NULL OR rut ~ '^[1-9][0-9]{0,7}-[0-9K]$'),
 CHECK(phone IS NULL OR length(btrim(phone)) BETWEEN 1 AND 40),
 CHECK(
  (state='pending' AND first_name IS NOT NULL AND first_surname IS NOT NULL
    AND birth_date IS NOT NULL AND consumed_account_id IS NULL)
  OR
  (state<>'pending' AND first_name IS NULL AND additional_names IS NULL
    AND first_surname IS NULL AND second_surname IS NULL AND birth_date IS NULL
    AND rut IS NULL AND phone IS NULL
    AND ((state='consumed')=(consumed_account_id IS NOT NULL)))
 )
);
CREATE INDEX vitalia_sil_main_pending_admissions_lab_idx
 ON public.vitalia_sil_main_pending_admissions(lab_id,expires_at,id)
 WHERE state='pending';

CREATE FUNCTION public.vitalia_sil_main_admission_transition()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF OLD.state<>'pending' OR NEW.id<>OLD.id OR NEW.lab_id<>OLD.lab_id
    OR NEW.invitation_id<>OLD.invitation_id OR NEW.created_by<>OLD.created_by
    OR NEW.created_at<>OLD.created_at OR NEW.expires_at<>OLD.expires_at
    OR NEW.revision<>OLD.revision+1 THEN
   RAISE EXCEPTION 'Transición de preadmisión inválida' USING ERRCODE='23514';
 END IF;
 NEW.updated_at=clock_timestamp();
 RETURN NEW;
END;
$$;
CREATE TRIGGER vitalia_sil_main_admission_transition_guard
 BEFORE UPDATE ON public.vitalia_sil_main_pending_admissions
 FOR EACH ROW EXECUTE FUNCTION public.vitalia_sil_main_admission_transition();

CREATE TABLE public.vitalia_sil_main_admission_audit (
 id uuid PRIMARY KEY,
 lab_id uuid NOT NULL,
 admission_id uuid NOT NULL,
 actor_id uuid REFERENCES public.vitalia_accounts(id),
 action text NOT NULL CHECK(action IN ('created','reviewed','rectified','consumed','expired','cancelled')),
 reason text NOT NULL CHECK(reason IN ('initial_admission','document_review','identity_rectification','activation','expiration','operator_cancelled')),
 changed_fields text[] NOT NULL DEFAULT '{}'::text[],
 created_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
 FOREIGN KEY(admission_id,lab_id)
   REFERENCES public.vitalia_sil_main_pending_admissions(id,lab_id),
 -- Sin actor humano únicamente para el vencimiento automático.
 CHECK(actor_id IS NOT NULL OR (action='expired' AND reason='expiration')),
 CHECK(cardinality(changed_fields)<=8 AND array_position(changed_fields,NULL) IS NULL
    AND changed_fields <@ ARRAY['firstName','additionalNames','firstSurname','secondSurname','birthDate','rut','phone','identityVerification']::text[])
);
CREATE INDEX vitalia_sil_main_admission_audit_idx
 ON public.vitalia_sil_main_admission_audit(lab_id,admission_id,created_at DESC);
CREATE TRIGGER vitalia_sil_main_admission_audit_guard
 BEFORE UPDATE OR DELETE ON public.vitalia_sil_main_admission_audit
 FOR EACH ROW EXECUTE FUNCTION public.vitalia_sil_main_audit_immutable();

-- Evidencia de control del buzón. Nunca se infiere a partir de una cuenta,
-- del RUT o de la vinculación clínica. Sin backfill de cuentas antiguas.
CREATE TABLE public.vitalia_sil_main_email_evidence (
 account_id uuid NOT NULL REFERENCES public.vitalia_accounts(id),
 email text NOT NULL CHECK(email=lower(btrim(email)) AND length(email) BETWEEN 3 AND 254),
 method text NOT NULL CHECK(method IN ('registration_otp','invitation_otp','authenticated_otp')),
 verified_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
 revoked_at timestamptz,
 PRIMARY KEY(account_id,email),
 CHECK(revoked_at IS NULL OR revoked_at>=verified_at)
);

CREATE TABLE public.vitalia_sil_main_publication_notices (
 report_id uuid PRIMARY KEY REFERENCES public.vitalia_sil_main_reports(id),
 status text NOT NULL DEFAULT 'pending'
   CHECK(status IN ('pending','sending','accepted','retry','failed','skipped','uncertain')),
 attempts integer NOT NULL DEFAULT 0 CHECK(attempts BETWEEN 0 AND 5),
 next_attempt_at timestamptz DEFAULT CURRENT_TIMESTAMP,
 lease_until timestamptz,
 attempt_id uuid,
 error_code text CHECK(error_code IN ('provider_rejected','pre_acceptance_failure','not_eligible','smtp_ambiguous','lease_expired','attempt_limit')),
 accepted_at timestamptz,
 created_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
 updated_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
 CHECK(updated_at>=created_at),
 CHECK((status='sending')=(lease_until IS NOT NULL AND attempt_id IS NOT NULL)),
 CHECK(status='sending' OR (lease_until IS NULL AND attempt_id IS NULL)),
 CHECK((status IN ('pending','retry'))=(next_attempt_at IS NOT NULL)),
 CHECK((status='accepted')=(accepted_at IS NOT NULL)),
 CHECK(status<>'accepted' OR error_code IS NULL),
 CHECK(status<>'pending' OR attempts=0),
 CHECK(status<>'retry' OR attempts BETWEEN 1 AND 4),
 CHECK(status NOT IN ('sending','accepted','failed','uncertain') OR attempts>=1)
);
CREATE INDEX vitalia_sil_main_publication_notice_due_idx
 ON public.vitalia_sil_main_publication_notices(next_attempt_at,report_id)
 WHERE status IN ('pending','retry');
CREATE INDEX vitalia_sil_main_publication_notice_lease_idx
 ON public.vitalia_sil_main_publication_notices(lease_until,report_id)
 WHERE status='sending';

-- Invocar en la MISMA transacción que publica. No usar para informes previos.
-- El llamador de aplicación debe verificar autorización y que acaba de publicar.
CREATE FUNCTION public.vitalia_sil_main_enqueue_notice(p_report uuid)
RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE affected integer;
BEGIN
 INSERT INTO public.vitalia_sil_main_publication_notices(report_id)
 SELECT id FROM public.vitalia_sil_main_reports
 WHERE id=p_report AND published_at IS NOT NULL
 ON CONFLICT(report_id) DO NOTHING;
 GET DIAGNOSTICS affected=ROW_COUNT;
 RETURN affected=1;
END;
$$;

-- Worker futuro: tomar trabajo por lease, sin mantener conexión SMTP en TX.
-- Si vence un lease, el resultado SMTP es incierto, nunca reintentar a ciegas.
CREATE FUNCTION public.vitalia_sil_main_claim_notices(p_limit integer DEFAULT 10)
RETURNS TABLE(report_id uuid,attempt_id uuid,attempts integer)
LANGUAGE plpgsql AS $$
BEGIN
 WITH stale AS (
   SELECT n.report_id FROM public.vitalia_sil_main_publication_notices n
   WHERE n.status='sending' AND n.lease_until<=clock_timestamp()
   ORDER BY n.lease_until,n.report_id LIMIT 100 FOR UPDATE SKIP LOCKED
 )
 UPDATE public.vitalia_sil_main_publication_notices n
 SET status='uncertain',lease_until=NULL,attempt_id=NULL,error_code='lease_expired',
     updated_at=clock_timestamp()
 FROM stale s WHERE n.report_id=s.report_id;

 RETURN QUERY WITH due AS (
   SELECT n.report_id FROM public.vitalia_sil_main_publication_notices n
   WHERE n.status IN ('pending','retry') AND n.next_attempt_at<=clock_timestamp()
   ORDER BY n.next_attempt_at,n.report_id
   LIMIT LEAST(20,GREATEST(1,COALESCE(p_limit,10))) FOR UPDATE SKIP LOCKED
 )
 UPDATE public.vitalia_sil_main_publication_notices n
 SET status='sending',attempts=n.attempts+1,next_attempt_at=NULL,
     lease_until=clock_timestamp()+interval '60 seconds',attempt_id=gen_random_uuid(),
     error_code=NULL,updated_at=clock_timestamp()
 FROM due d WHERE n.report_id=d.report_id
 RETURNING n.report_id,n.attempt_id,n.attempts;
END;
$$;

-- El worker clasifica 'retry' solo ante fallo inequívoco antes de aceptación.
-- Timeouts ambiguos son uncertain. Un attempt_id viejo no puede cerrar otro.
CREATE FUNCTION public.vitalia_sil_main_settle_notice(
 p_report uuid,p_attempt uuid,p_outcome text)
RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE affected integer;
BEGIN
 IF p_outcome IS NULL OR p_outcome NOT IN ('accepted','retry','failed','skipped','uncertain') THEN
   RAISE EXCEPTION 'Resultado de aviso inválido' USING ERRCODE='23514';
 END IF;
 UPDATE public.vitalia_sil_main_publication_notices n
 SET status=CASE WHEN p_outcome='retry' AND n.attempts=5 THEN 'failed' ELSE p_outcome END,
     next_attempt_at=CASE WHEN p_outcome='retry' AND n.attempts<5
       THEN clock_timestamp()+make_interval(secs=>30*power(2,n.attempts-1)) ELSE NULL END,
     lease_until=NULL,attempt_id=NULL,
     accepted_at=CASE WHEN p_outcome='accepted' THEN clock_timestamp() ELSE NULL END,
     error_code=CASE p_outcome
       WHEN 'accepted' THEN NULL
       WHEN 'retry' THEN CASE WHEN n.attempts=5 THEN 'attempt_limit' ELSE 'pre_acceptance_failure' END
       WHEN 'failed' THEN 'provider_rejected'
       WHEN 'skipped' THEN 'not_eligible'
       ELSE 'smtp_ambiguous' END,
     updated_at=clock_timestamp()
 WHERE n.report_id=p_report AND n.status='sending' AND n.attempt_id=p_attempt
   AND n.lease_until>clock_timestamp();
 GET DIAGNOSTICS affected=ROW_COUNT;
 RETURN affected=1;
END;
$$;

REVOKE ALL ON public.vitalia_sil_main_pending_admissions,
 public.vitalia_sil_main_admission_audit,
 public.vitalia_sil_main_email_evidence,
 public.vitalia_sil_main_publication_notices FROM PUBLIC;
REVOKE ALL ON FUNCTION public.vitalia_sil_main_enqueue_notice(uuid),
 public.vitalia_sil_main_claim_notices(integer),
 public.vitalia_sil_main_settle_notice(uuid,uuid,text),
 public.vitalia_sil_main_admission_transition() FROM PUBLIC;

-- Trazabilidad de autoservicio del paciente: sin valores anteriores o nuevos.
-- No se atribuyen cambios históricos ni se exponen fichas a otros laboratorios.
CREATE TABLE public.vitalia_sil_main_patient_profile_audit (
 id uuid PRIMARY KEY,
 patient_id uuid NOT NULL REFERENCES public.vitalia_accounts(id),
 action text NOT NULL CHECK(action IN ('created','updated')),
 changed_fields text[] NOT NULL,
 created_at timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
 CHECK(cardinality(changed_fields) BETWEEN 1 AND 8 AND array_position(changed_fields,NULL) IS NULL
   AND changed_fields <@ ARRAY['firstName','additionalNames','firstSurname','secondSurname','birthDate','phone','rut','preferredCommuneCode']::text[])
);
CREATE INDEX vitalia_sil_main_patient_profile_audit_idx
 ON public.vitalia_sil_main_patient_profile_audit(patient_id,created_at DESC);
CREATE TRIGGER vitalia_sil_main_patient_profile_audit_guard
 BEFORE UPDATE OR DELETE ON public.vitalia_sil_main_patient_profile_audit
 FOR EACH ROW EXECUTE FUNCTION public.vitalia_sil_main_audit_immutable();
REVOKE ALL ON public.vitalia_sil_main_patient_profile_audit FROM PUBLIC;
