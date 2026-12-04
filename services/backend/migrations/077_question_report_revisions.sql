ALTER TABLE public.questions
    ADD COLUMN content_revision integer NOT NULL DEFAULT 1 CHECK (content_revision > 0);

ALTER TABLE public.question_reports
    ADD COLUMN report_language text CHECK (report_language IN ('en', 'hu')),
    ADD COLUMN question_revision integer CHECK (question_revision > 0),
    ADD COLUMN question_snapshot jsonb;

CREATE TABLE public.question_revisions (
    question_id integer NOT NULL REFERENCES public.questions(id) ON DELETE CASCADE,
    revision integer NOT NULL CHECK (revision > 0),
    snapshot jsonb NOT NULL,
    PRIMARY KEY (question_id, revision)
);

ALTER TABLE public.question_revisions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.question_revisions FROM PUBLIC;

DO $$
DECLARE
    runtime_role text;
BEGIN
    FOREACH runtime_role IN ARRAY ARRAY['med_buddy_app', 'service_role'] LOOP
        IF EXISTS (SELECT FROM pg_roles WHERE rolname = runtime_role) THEN
            EXECUTE format('GRANT SELECT, INSERT ON public.question_revisions TO %I', runtime_role);
            EXECUTE format('CREATE POLICY question_revision_%I ON public.question_revisions TO %I USING (true) WITH CHECK (true)',
                runtime_role, runtime_role);
        END IF;
    END LOOP;
END $$;

CREATE FUNCTION public.archive_question_revision()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.content_revision := OLD.content_revision;
    IF ROW(NEW.topic_id, NEW.type, NEW.question_type, NEW.question_text_en, NEW.question_text_hu,
        NEW.options, NEW.correct_answer, NEW.explanation_en, NEW.explanation_hu, NEW.content, NEW.bloom_level,
        NEW.metadata->'review_concept')
       IS DISTINCT FROM
       ROW(OLD.topic_id, OLD.type, OLD.question_type, OLD.question_text_en, OLD.question_text_hu,
        OLD.options, OLD.correct_answer, OLD.explanation_en, OLD.explanation_hu, OLD.content, OLD.bloom_level,
        OLD.metadata->'review_concept') THEN
        INSERT INTO public.question_revisions (question_id, revision, snapshot)
        VALUES (OLD.id, OLD.content_revision, to_jsonb(OLD));
        NEW.content_revision := OLD.content_revision + 1;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER archive_question_revision
    BEFORE UPDATE ON public.questions FOR EACH ROW
    EXECUTE FUNCTION public.archive_question_revision();
