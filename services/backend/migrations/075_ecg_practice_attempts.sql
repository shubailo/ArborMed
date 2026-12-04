CREATE TABLE public.ecg_practice_attempts (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id integer NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    case_id integer NOT NULL REFERENCES public.ecg_cases(id) ON DELETE CASCADE,
    submission_id uuid NOT NULL,
    input jsonb NOT NULL,
    receipt jsonb NOT NULL,
    diagnosis_correct boolean NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (user_id, submission_id)
);

CREATE INDEX ecg_practice_attempts_latest
    ON public.ecg_practice_attempts (user_id, case_id, id DESC);

ALTER TABLE public.ecg_practice_attempts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ecg_practice_attempts FROM PUBLIC;

DO $$
DECLARE
    target_role text;
BEGIN
    FOREACH target_role IN ARRAY ARRAY['anon', 'authenticated'] LOOP
        IF EXISTS (SELECT FROM pg_roles WHERE rolname = target_role) THEN
            EXECUTE format('REVOKE ALL ON public.ecg_practice_attempts FROM %I', target_role);
        END IF;
    END LOOP;
    FOREACH target_role IN ARRAY ARRAY['med_buddy_app', 'service_role'] LOOP
        IF EXISTS (SELECT FROM pg_roles WHERE rolname = target_role) THEN
            EXECUTE format('GRANT SELECT, INSERT ON public.ecg_practice_attempts TO %I', target_role);
            EXECUTE format('CREATE POLICY %I ON public.ecg_practice_attempts TO %I USING (true) WITH CHECK (true)',
                'record_ecg_attempts_' || target_role, target_role);
        END IF;
    END LOOP;
END $$;
