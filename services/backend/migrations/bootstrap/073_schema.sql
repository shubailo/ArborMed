-- ArborMed public schema at migration 073, exported from the verified PostgreSQL 17 database.
-- Ownership stays with the bootstrap connection. Managed Supabase default grants are omitted.
DO $roles$
DECLARE role_name text;
BEGIN
    FOREACH role_name IN ARRAY ARRAY['anon', 'authenticated', 'service_role', 'med_buddy_app'] LOOP
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = role_name) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN', role_name);
        END IF;
    END LOOP;
END $roles$;

CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA extensions;
CREATE SCHEMA IF NOT EXISTS auth;

-- Standalone PostgreSQL needs the claim reader used by the restored RLS policies.
DO $auth$
BEGIN
    IF to_regprocedure('auth.uid()') IS NULL THEN
        EXECUTE $definition$
            CREATE FUNCTION auth.uid() RETURNS uuid
            LANGUAGE sql STABLE SET search_path = pg_catalog AS $body$
                SELECT COALESCE(
                    NULLIF(current_setting('request.jwt.claim.sub', true), ''),
                    NULLIF(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'
                )::uuid
            $body$
        $definition$;
    END IF;
END $auth$;
GRANT USAGE ON SCHEMA auth TO authenticated;
GRANT USAGE ON SCHEMA public, extensions TO med_buddy_app;

SET LOCAL search_path TO '';
SET LOCAL check_function_bodies TO false;

-- Name: check_password_reset_rate_limit(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_password_reset_rate_limit(p_email text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    v_count INTEGER;
BEGIN
    SELECT pg_catalog.count(*) INTO v_count
    FROM public.password_resets
    WHERE email = p_email
      AND created_at > (pg_catalog.now() - pg_catalog.interval '1 hour');

    RETURN v_count < 5;
END;
$$;


--
-- Name: check_password_reset_rate_limit(character varying); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_password_reset_rate_limit(p_email character varying) RETURNS TABLE(allowed boolean, resets_in_last_hour integer, message text)
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_catalog'
    AS $$
DECLARE
    v_count INT;
    v_remaining INT;
BEGIN
    -- Count active resets in last hour
    SELECT COUNT(*) INTO v_count FROM public.password_resets
    WHERE email = p_email
    AND created_at > pg_catalog.now() - INTERVAL '1 hour'
    AND expires_at > pg_catalog.now();

    IF v_count >= 3 THEN
        v_remaining := 0;
    ELSE
        v_remaining := 3 - v_count;
    END IF;

    RETURN QUERY SELECT
        (v_count < 3)::BOOLEAN as allowed,
        v_count as resets_in_last_hour,
        CASE
            WHEN v_count = 0 THEN 'OK - ' || v_remaining || ' resets available'
            WHEN v_count >= 3 THEN 'Rate limited - try again after ' || to_char(pg_catalog.now() + INTERVAL '1 hour', 'HH24:MI')
            ELSE 'OK - ' || v_remaining || ' resets remaining'
        END as message;
END;
$$;


--
-- Name: unplace_room_inventory(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.unplace_room_inventory() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    UPDATE user_items SET is_placed = false, placed_at_room_id = NULL, placed_at_slot = NULL, uses_grid = false
    WHERE placed_at_room_id = OLD.id;
    RETURN OLD;
END $$;


--
-- Name: validate_and_reset_password(text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.validate_and_reset_password(p_email text, p_otp text, p_new_password_hash text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
    -- Use schema-qualified table names to prevent search path hijacking
    WITH consumed AS (
        DELETE FROM public.password_resets
        WHERE email = p_email
          AND otp = p_otp
          AND expires_at > pg_catalog.now()
        RETURNING email
    )
    UPDATE public.users u
    SET password_hash = p_new_password_hash
    FROM consumed c
    WHERE u.email = c.email;

    -- Check if a row was actually updated
    IF FOUND THEN
        DELETE FROM public.password_resets WHERE email = p_email;
        RETURN TRUE;
    END IF;
    RETURN FALSE;
END;$$;


SET LOCAL default_tablespace = '';

SET LOCAL default_table_access_method = heap;

--
-- Name: admin_audit_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.admin_audit_log (
    id integer NOT NULL,
    admin_id integer,
    action character varying(100) NOT NULL,
    target_user_id integer,
    details jsonb,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: admin_audit_log_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.admin_audit_log_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: admin_audit_log_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.admin_audit_log_id_seq OWNED BY public.admin_audit_log.id;


--
-- Name: questions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.questions (
    id integer NOT NULL,
    topic_id integer,
    question_text_en text NOT NULL,
    type character varying(50) NOT NULL,
    options jsonb NOT NULL,
    correct_answer text NOT NULL,
    explanation_en text,
    bloom_level integer NOT NULL,
    difficulty integer NOT NULL,
    active boolean DEFAULT true,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    question_type character varying(50) DEFAULT 'single_choice'::character varying,
    content jsonb,
    metadata jsonb DEFAULT '{}'::jsonb,
    question_text_hu text,
    explanation_hu text,
    created_by integer,
    CONSTRAINT questions_bloom_level_check CHECK (((bloom_level >= 1) AND (bloom_level <= 6))),
    CONSTRAINT questions_difficulty_check CHECK (((difficulty >= 1) AND (difficulty <= 5)))
);


--
-- Name: topics; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.topics (
    id integer NOT NULL,
    name_en character varying(100) NOT NULL,
    slug character varying(100) NOT NULL,
    parent_id integer,
    name_hu character varying(100) DEFAULT ''::character varying,
    description text
);


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    id integer NOT NULL,
    email character varying(255) NOT NULL,
    password_hash character varying(255) NOT NULL,
    role character varying(50) DEFAULT 'student'::character varying,
    coins integer DEFAULT 0,
    xp integer DEFAULT 0,
    level integer DEFAULT 1,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    streak_count integer DEFAULT 0,
    last_active_date timestamp with time zone,
    username character varying(255),
    display_name character varying(255),
    avatar_id integer DEFAULT 0,
    longest_streak integer DEFAULT 0,
    assigned_subject_id integer,
    is_email_verified boolean DEFAULT false,
    avatar_config jsonb,
    has_received_founders_pack boolean DEFAULT false,
    daily_coins_earned integer DEFAULT 0,
    daily_coins_softcap_progress integer DEFAULT 0,
    last_coin_reset_date date DEFAULT CURRENT_DATE,
    last_activity_at timestamp with time zone,
    rank character varying(50) DEFAULT 'unmatched'::character varying,
    malpractice_strikes integer DEFAULT 0,
    last_rounds_date date,
    email_session_version uuid,
    CONSTRAINT check_rank_values CHECK (((rank)::text = ANY ((ARRAY['unmatched'::character varying, 'intern'::character varying, 'resident'::character varying, 'attending'::character varying, 'chief'::character varying])::text[])))
);


--
-- Name: admin_question_stats; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.admin_question_stats WITH (security_invoker='true') AS
 SELECT u.id AS admin_id,
    u.email,
    u.assigned_subject_id,
    t.name_en AS assigned_subject_name,
    count(q.id) AS total_questions_created,
    count(
        CASE
            WHEN (q.active = true) THEN 1
            ELSE NULL::integer
        END) AS active_questions
   FROM ((public.users u
     LEFT JOIN public.questions q ON ((q.created_by = u.id)))
     LEFT JOIN public.topics t ON ((t.id = u.assigned_subject_id)))
  WHERE ((u.role)::text = 'admin'::text)
  GROUP BY u.id, u.email, u.assigned_subject_id, t.name_en;


--
-- Name: analytics_snapshots; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.analytics_snapshots (
    id integer NOT NULL,
    user_id integer,
    snapshot_date date NOT NULL,
    readiness_score double precision DEFAULT 0,
    retention_avg double precision DEFAULT 0,
    weakest_topic_slug character varying(255),
    strongest_topic_slug character varying(255),
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: analytics_snapshots_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.analytics_snapshots_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: analytics_snapshots_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.analytics_snapshots_id_seq OWNED BY public.analytics_snapshots.id;


--
-- Name: arbormed_schema_migrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.arbormed_schema_migrations (
    filename text NOT NULL,
    checksum text NOT NULL,
    applied_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: auth_challenges; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.auth_challenges (
    email character varying(255) NOT NULL,
    purpose text NOT NULL,
    registration_id uuid,
    user_id integer,
    username character varying(255),
    display_name character varying(255),
    password_hash text,
    otp_digest bytea NOT NULL,
    attempts_left smallint DEFAULT 5 NOT NULL,
    issued_at timestamp with time zone DEFAULT now() NOT NULL,
    expires_at timestamp with time zone DEFAULT (now() + '00:10:00'::interval) NOT NULL,
    CONSTRAINT auth_challenges_attempts_left_check CHECK (((attempts_left >= 0) AND (attempts_left <= 5))),
    CONSTRAINT auth_challenges_check CHECK (
CASE
    WHEN (purpose = 'registration'::text) THEN ((registration_id IS NOT NULL) AND (user_id IS NULL) AND (password_hash IS NOT NULL) AND (username IS NOT NULL))
    WHEN (purpose = 'email-verification'::text) THEN ((registration_id IS NOT NULL) AND (user_id IS NOT NULL) AND (password_hash IS NOT NULL))
    ELSE ((registration_id IS NULL) AND (user_id IS NOT NULL) AND (password_hash IS NULL))
END),
    CONSTRAINT auth_challenges_purpose_check CHECK ((purpose = ANY (ARRAY['registration'::text, 'password-reset'::text, 'email-verification'::text])))
);


--
-- Name: avatar_err_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.avatar_err_logs (
    id integer NOT NULL,
    user_id integer,
    missing_id character varying(255),
    logged_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: avatar_err_logs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.avatar_err_logs_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: avatar_err_logs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.avatar_err_logs_id_seq OWNED BY public.avatar_err_logs.id;


--
-- Name: cohort_members; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cohort_members (
    id integer NOT NULL,
    cohort_id integer,
    student_id integer,
    joined_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: cohort_members_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.cohort_members_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: cohort_members_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.cohort_members_id_seq OWNED BY public.cohort_members.id;


--
-- Name: cohorts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cohorts (
    id integer NOT NULL,
    name character varying(255) NOT NULL,
    teacher_id integer,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: cohorts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.cohorts_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: cohorts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.cohorts_id_seq OWNED BY public.cohorts.id;


--
-- Name: consultation_notes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.consultation_notes (
    id integer NOT NULL,
    author_id integer,
    target_user_id integer,
    note text NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: consultation_notes_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.consultation_notes_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: consultation_notes_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.consultation_notes_id_seq OWNED BY public.consultation_notes.id;


--
-- Name: crate_purchases; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.crate_purchases (
    user_id integer NOT NULL,
    purchase_id character varying(128) NOT NULL,
    crate_id text NOT NULL,
    result jsonb NOT NULL
);


--
-- Name: duel_wagers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.duel_wagers (
    id uuid NOT NULL,
    user_id integer NOT NULL,
    amount integer NOT NULL,
    match_id uuid,
    expires_at timestamp with time zone NOT NULL,
    payout integer,
    closed_at timestamp with time zone,
    final_scores jsonb,
    CONSTRAINT duel_wagers_amount_check CHECK ((amount = ANY (ARRAY[5, 10, 25, 50, 100]))),
    CONSTRAINT duel_wagers_check CHECK ((((payout = 0) OR (payout = amount)) OR (payout = (amount * 2)))),
    CONSTRAINT duel_wagers_check1 CHECK (((payout IS NULL) = (closed_at IS NULL)))
);


--
-- Name: ecg_cases; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ecg_cases (
    id integer NOT NULL,
    image_url text NOT NULL,
    diagnosis_id integer,
    difficulty character varying(50) DEFAULT 1,
    findings_json jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    secondary_diagnoses_ids integer[] DEFAULT '{}'::integer[]
);


--
-- Name: ecg_cases_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.ecg_cases_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ecg_cases_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.ecg_cases_id_seq OWNED BY public.ecg_cases.id;


--
-- Name: ecg_diagnoses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ecg_diagnoses (
    id integer NOT NULL,
    code character varying(50) NOT NULL,
    name_en character varying(255) NOT NULL,
    name_hu character varying(255) NOT NULL,
    description_en text,
    description_hu text,
    severity_level character varying(20) DEFAULT 'Warning'::character varying,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    standard_findings_json jsonb
);


--
-- Name: ecg_diagnoses_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.ecg_diagnoses_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ecg_diagnoses_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.ecg_diagnoses_id_seq OWNED BY public.ecg_diagnoses.id;


--
-- Name: friendships; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.friendships (
    id integer NOT NULL,
    requester_id integer,
    receiver_id integer,
    status character varying(20) DEFAULT 'pending'::character varying,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT no_self_friendship CHECK ((requester_id <> receiver_id))
);


--
-- Name: friendships_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.friendships_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: friendships_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.friendships_id_seq OWNED BY public.friendships.id;


--
-- Name: items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.items (
    id integer NOT NULL,
    name character varying(255) NOT NULL,
    type character varying(50) NOT NULL,
    slot_type character varying(50) NOT NULL,
    price integer DEFAULT 0 NOT NULL,
    asset_path character varying(255) NOT NULL,
    description text,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    theme character varying(50),
    unlock_req jsonb,
    set_id integer,
    is_free boolean DEFAULT false
);


--
-- Name: items_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.items_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: items_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.items_id_seq OWNED BY public.items.id;


--
-- Name: notifications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notifications (
    id integer NOT NULL,
    user_id integer NOT NULL,
    sender_id integer,
    message text NOT NULL,
    type character varying(50) DEFAULT 'admin_alert'::character varying,
    is_read boolean DEFAULT false,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: notifications_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.notifications_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: notifications_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.notifications_id_seq OWNED BY public.notifications.id;


--
-- Name: password_resets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.password_resets (
    id integer NOT NULL,
    email character varying(255) NOT NULL,
    otp character varying(6) NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    user_id integer,
    ip_address inet,
    user_agent text,
    verified boolean DEFAULT false
);


--
-- Name: password_reset_activity; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.password_reset_activity WITH (security_invoker='true') AS
 SELECT email,
    created_at,
    expires_at,
    (expires_at > now()) AS is_valid
   FROM public.password_resets;


--
-- Name: password_resets_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.password_resets_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: password_resets_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.password_resets_id_seq OWNED BY public.password_resets.id;


--
-- Name: pending_registrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pending_registrations (
    email character varying(255) NOT NULL,
    username character varying(255) NOT NULL,
    password_hash character varying(255) NOT NULL,
    display_name character varying(255),
    otp character varying(6) NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: question_performance; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.question_performance (
    question_id integer NOT NULL,
    total_attempts integer DEFAULT 0,
    correct_count integer DEFAULT 0,
    success_rate double precision DEFAULT 0,
    last_updated timestamp with time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: question_reports; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.question_reports (
    id integer NOT NULL,
    question_id integer NOT NULL,
    user_id integer NOT NULL,
    reason_category character varying(100) NOT NULL,
    description text,
    status character varying(20) DEFAULT 'pending'::character varying,
    admin_notes text,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT question_reports_status_check CHECK (((status)::text = ANY ((ARRAY['pending'::character varying, 'resolved'::character varying, 'ignored'::character varying])::text[])))
);


--
-- Name: question_reports_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.question_reports_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: question_reports_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.question_reports_id_seq OWNED BY public.question_reports.id;


--
-- Name: questions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.questions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: questions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.questions_id_seq OWNED BY public.questions.id;


--
-- Name: quiz_sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.quiz_sessions (
    id integer NOT NULL,
    user_id integer,
    started_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    completed_at timestamp with time zone,
    score integer DEFAULT 0,
    coins_earned integer DEFAULT 0
);


--
-- Name: quiz_sessions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.quiz_sessions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: quiz_sessions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.quiz_sessions_id_seq OWNED BY public.quiz_sessions.id;


--
-- Name: quotes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.quotes (
    id integer NOT NULL,
    text_en text NOT NULL,
    author character varying(255),
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    text_hu text DEFAULT ''::text,
    title_en character varying(100) DEFAULT 'Study Break'::character varying,
    title_hu character varying(100) DEFAULT 'Tanulás'::character varying,
    icon_name character varying(50) DEFAULT 'menu_book_rounded'::character varying,
    custom_icon_url text
);


--
-- Name: quotes_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.quotes_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: quotes_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.quotes_id_seq OWNED BY public.quotes.id;


--
-- Name: refresh_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.refresh_tokens (
    id integer NOT NULL,
    user_id integer,
    token_hash character varying(255) NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    revoked boolean DEFAULT false,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: refresh_tokens_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.refresh_tokens_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: refresh_tokens_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.refresh_tokens_id_seq OWNED BY public.refresh_tokens.id;


--
-- Name: responses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.responses (
    id integer NOT NULL,
    session_id integer,
    question_id integer,
    user_answer text,
    is_correct boolean,
    response_time_ms integer,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    quality integer,
    easiness_factor numeric,
    interval_days integer,
    selection_reason text,
    user_id integer,
    submission_id uuid,
    submission_input jsonb,
    submission_result jsonb,
    reward_day date,
    submission_scope text
);


--
-- Name: responses_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.responses_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: responses_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.responses_id_seq OWNED BY public.responses.id;


--
-- Name: room_likes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.room_likes (
    id integer NOT NULL,
    liker_id integer,
    receiver_id integer,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: room_likes_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.room_likes_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: room_likes_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.room_likes_id_seq OWNED BY public.room_likes.id;


--
-- Name: security_audits; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.security_audits (
    id integer NOT NULL,
    user_id integer,
    admin_id integer,
    action_type text NOT NULL,
    severity text DEFAULT 'INFO'::text,
    metadata jsonb,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT security_audits_severity_check CHECK ((severity = ANY (ARRAY['INFO'::text, 'WARNING'::text, 'CRITICAL'::text])))
);


--
-- Name: security_audits_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.security_audits_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: security_audits_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.security_audits_id_seq OWNED BY public.security_audits.id;


--
-- Name: topics_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.topics_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: topics_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.topics_id_seq OWNED BY public.topics.id;


--
-- Name: user_activity; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_activity (
    id integer NOT NULL,
    user_id integer,
    action character varying(255) NOT NULL,
    metadata jsonb,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: user_activity_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.user_activity_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: user_activity_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.user_activity_id_seq OWNED BY public.user_activity.id;


--
-- Name: user_claimed_quests; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_claimed_quests (
    id integer NOT NULL,
    user_id integer,
    quest_id character varying(255) NOT NULL,
    claimed_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: user_claimed_quests_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.user_claimed_quests_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: user_claimed_quests_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.user_claimed_quests_id_seq OWNED BY public.user_claimed_quests.id;


--
-- Name: user_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_items (
    id integer NOT NULL,
    user_id integer,
    item_id integer,
    is_placed boolean DEFAULT false,
    placed_at_room_id integer,
    placed_at_slot character varying(50),
    purchased_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    x_pos integer DEFAULT 0,
    y_pos integer DEFAULT 0,
    uses_grid boolean DEFAULT false NOT NULL
);


--
-- Name: user_items_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.user_items_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: user_items_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.user_items_id_seq OWNED BY public.user_items.id;


--
-- Name: user_mastery; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_mastery (
    id integer NOT NULL,
    user_id integer,
    subject character varying(100) NOT NULL,
    proficiency integer DEFAULT 0,
    level integer DEFAULT 1,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: user_mastery_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.user_mastery_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: user_mastery_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.user_mastery_id_seq OWNED BY public.user_mastery.id;


--
-- Name: user_question_progress; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_question_progress (
    id integer NOT NULL,
    user_id integer,
    question_id integer,
    box integer DEFAULT 0,
    consecutive_correct integer DEFAULT 0,
    mastered boolean DEFAULT false,
    next_review_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    last_answered_at timestamp with time zone DEFAULT now(),
    easiness_factor numeric DEFAULT 2.5,
    interval_days integer DEFAULT 0,
    repetition_count integer DEFAULT 0
);


--
-- Name: user_question_progress_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.user_question_progress_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: user_question_progress_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.user_question_progress_id_seq OWNED BY public.user_question_progress.id;


--
-- Name: user_rooms; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_rooms (
    id integer NOT NULL,
    user_id integer,
    room_type character varying(50) NOT NULL,
    is_active boolean DEFAULT false,
    unlocked_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: user_rooms_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.user_rooms_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: user_rooms_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.user_rooms_id_seq OWNED BY public.user_rooms.id;


--
-- Name: user_topic_progress; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_topic_progress (
    id integer NOT NULL,
    user_id integer,
    topic_slug character varying(100) NOT NULL,
    current_bloom_level integer DEFAULT 1,
    current_streak integer DEFAULT 0,
    consecutive_wrong integer DEFAULT 0,
    total_answered integer DEFAULT 0,
    correct_answered integer DEFAULT 0,
    mastery_score integer DEFAULT 0,
    sessions_completed integer DEFAULT 0,
    last_studied_at timestamp with time zone DEFAULT now(),
    unlocked_bloom_level integer DEFAULT 1,
    questions_mastered integer DEFAULT 0,
    retention_score double precision DEFAULT 0,
    stability double precision DEFAULT 0,
    last_reviewed_at timestamp with time zone,
    ef_modifier numeric DEFAULT 1.0,
    level_correct_count integer DEFAULT 0
);


--
-- Name: user_topic_progress_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.user_topic_progress_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: user_topic_progress_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.user_topic_progress_id_seq OWNED BY public.user_topic_progress.id;


--
-- Name: users_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.users_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: users_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.users_id_seq OWNED BY public.users.id;


--
-- Name: admin_audit_log id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.admin_audit_log ALTER COLUMN id SET DEFAULT nextval('public.admin_audit_log_id_seq'::regclass);


--
-- Name: analytics_snapshots id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.analytics_snapshots ALTER COLUMN id SET DEFAULT nextval('public.analytics_snapshots_id_seq'::regclass);


--
-- Name: avatar_err_logs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.avatar_err_logs ALTER COLUMN id SET DEFAULT nextval('public.avatar_err_logs_id_seq'::regclass);


--
-- Name: cohort_members id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cohort_members ALTER COLUMN id SET DEFAULT nextval('public.cohort_members_id_seq'::regclass);


--
-- Name: cohorts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cohorts ALTER COLUMN id SET DEFAULT nextval('public.cohorts_id_seq'::regclass);


--
-- Name: consultation_notes id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.consultation_notes ALTER COLUMN id SET DEFAULT nextval('public.consultation_notes_id_seq'::regclass);


--
-- Name: ecg_cases id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ecg_cases ALTER COLUMN id SET DEFAULT nextval('public.ecg_cases_id_seq'::regclass);


--
-- Name: ecg_diagnoses id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ecg_diagnoses ALTER COLUMN id SET DEFAULT nextval('public.ecg_diagnoses_id_seq'::regclass);


--
-- Name: friendships id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.friendships ALTER COLUMN id SET DEFAULT nextval('public.friendships_id_seq'::regclass);


--
-- Name: items id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.items ALTER COLUMN id SET DEFAULT nextval('public.items_id_seq'::regclass);


--
-- Name: notifications id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications ALTER COLUMN id SET DEFAULT nextval('public.notifications_id_seq'::regclass);


--
-- Name: password_resets id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.password_resets ALTER COLUMN id SET DEFAULT nextval('public.password_resets_id_seq'::regclass);


--
-- Name: question_reports id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.question_reports ALTER COLUMN id SET DEFAULT nextval('public.question_reports_id_seq'::regclass);


--
-- Name: questions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questions ALTER COLUMN id SET DEFAULT nextval('public.questions_id_seq'::regclass);


--
-- Name: quiz_sessions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quiz_sessions ALTER COLUMN id SET DEFAULT nextval('public.quiz_sessions_id_seq'::regclass);


--
-- Name: quotes id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quotes ALTER COLUMN id SET DEFAULT nextval('public.quotes_id_seq'::regclass);


--
-- Name: refresh_tokens id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.refresh_tokens ALTER COLUMN id SET DEFAULT nextval('public.refresh_tokens_id_seq'::regclass);


--
-- Name: responses id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.responses ALTER COLUMN id SET DEFAULT nextval('public.responses_id_seq'::regclass);


--
-- Name: room_likes id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.room_likes ALTER COLUMN id SET DEFAULT nextval('public.room_likes_id_seq'::regclass);


--
-- Name: security_audits id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_audits ALTER COLUMN id SET DEFAULT nextval('public.security_audits_id_seq'::regclass);


--
-- Name: topics id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.topics ALTER COLUMN id SET DEFAULT nextval('public.topics_id_seq'::regclass);


--
-- Name: user_activity id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_activity ALTER COLUMN id SET DEFAULT nextval('public.user_activity_id_seq'::regclass);


--
-- Name: user_claimed_quests id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_claimed_quests ALTER COLUMN id SET DEFAULT nextval('public.user_claimed_quests_id_seq'::regclass);


--
-- Name: user_items id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_items ALTER COLUMN id SET DEFAULT nextval('public.user_items_id_seq'::regclass);


--
-- Name: user_mastery id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_mastery ALTER COLUMN id SET DEFAULT nextval('public.user_mastery_id_seq'::regclass);


--
-- Name: user_question_progress id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_question_progress ALTER COLUMN id SET DEFAULT nextval('public.user_question_progress_id_seq'::regclass);


--
-- Name: user_rooms id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_rooms ALTER COLUMN id SET DEFAULT nextval('public.user_rooms_id_seq'::regclass);


--
-- Name: user_topic_progress id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_topic_progress ALTER COLUMN id SET DEFAULT nextval('public.user_topic_progress_id_seq'::regclass);


--
-- Name: users id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users ALTER COLUMN id SET DEFAULT nextval('public.users_id_seq'::regclass);


--
-- Name: admin_audit_log admin_audit_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.admin_audit_log
    ADD CONSTRAINT admin_audit_log_pkey PRIMARY KEY (id);


--
-- Name: analytics_snapshots analytics_snapshots_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.analytics_snapshots
    ADD CONSTRAINT analytics_snapshots_pkey PRIMARY KEY (id);


--
-- Name: analytics_snapshots analytics_snapshots_user_id_snapshot_date_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.analytics_snapshots
    ADD CONSTRAINT analytics_snapshots_user_id_snapshot_date_key UNIQUE (user_id, snapshot_date);


--
-- Name: arbormed_schema_migrations arbormed_schema_migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.arbormed_schema_migrations
    ADD CONSTRAINT arbormed_schema_migrations_pkey PRIMARY KEY (filename);


--
-- Name: auth_challenges auth_challenges_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.auth_challenges
    ADD CONSTRAINT auth_challenges_pkey PRIMARY KEY (email, purpose);


--
-- Name: avatar_err_logs avatar_err_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.avatar_err_logs
    ADD CONSTRAINT avatar_err_logs_pkey PRIMARY KEY (id);


--
-- Name: cohort_members cohort_members_cohort_id_student_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cohort_members
    ADD CONSTRAINT cohort_members_cohort_id_student_id_key UNIQUE (cohort_id, student_id);


--
-- Name: cohort_members cohort_members_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cohort_members
    ADD CONSTRAINT cohort_members_pkey PRIMARY KEY (id);


--
-- Name: cohorts cohorts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cohorts
    ADD CONSTRAINT cohorts_pkey PRIMARY KEY (id);


--
-- Name: consultation_notes consultation_notes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.consultation_notes
    ADD CONSTRAINT consultation_notes_pkey PRIMARY KEY (id);


--
-- Name: crate_purchases crate_purchases_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crate_purchases
    ADD CONSTRAINT crate_purchases_pkey PRIMARY KEY (user_id, purchase_id);


--
-- Name: duel_wagers duel_wagers_final_scores_shape; Type: CHECK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE public.duel_wagers
    ADD CONSTRAINT duel_wagers_final_scores_shape CHECK (((final_scores IS NULL) OR ((closed_at IS NOT NULL) AND (match_id IS NOT NULL) AND (jsonb_typeof(final_scores) = 'object'::text) AND (final_scores ?& ARRAY['myScore'::text, 'opScore'::text]) AND (((final_scores - 'myScore'::text) - 'opScore'::text) = '{}'::jsonb) AND (jsonb_typeof((final_scores -> 'myScore'::text)) = 'number'::text) AND (jsonb_typeof((final_scores -> 'opScore'::text)) = 'number'::text) AND ((final_scores ->> 'myScore'::text) ~ '^(0|[1-9][0-9]*)$'::text) AND ((final_scores ->> 'opScore'::text) ~ '^(0|[1-9][0-9]*)$'::text)))) NOT VALID;


--
-- Name: duel_wagers duel_wagers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.duel_wagers
    ADD CONSTRAINT duel_wagers_pkey PRIMARY KEY (id);


--
-- Name: duel_wagers duel_wagers_unmatched_refund; Type: CHECK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE public.duel_wagers
    ADD CONSTRAINT duel_wagers_unmatched_refund CHECK (((match_id IS NOT NULL) OR (payout IS NULL) OR (payout = amount))) NOT VALID;


--
-- Name: ecg_cases ecg_cases_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ecg_cases
    ADD CONSTRAINT ecg_cases_pkey PRIMARY KEY (id);


--
-- Name: ecg_diagnoses ecg_diagnoses_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ecg_diagnoses
    ADD CONSTRAINT ecg_diagnoses_code_key UNIQUE (code);


--
-- Name: ecg_diagnoses ecg_diagnoses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ecg_diagnoses
    ADD CONSTRAINT ecg_diagnoses_pkey PRIMARY KEY (id);


--
-- Name: friendships friendships_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.friendships
    ADD CONSTRAINT friendships_pkey PRIMARY KEY (id);


--
-- Name: friendships friendships_requester_id_receiver_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.friendships
    ADD CONSTRAINT friendships_requester_id_receiver_id_key UNIQUE (requester_id, receiver_id);


--
-- Name: items items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.items
    ADD CONSTRAINT items_pkey PRIMARY KEY (id);


--
-- Name: notifications notifications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_pkey PRIMARY KEY (id);


--
-- Name: password_resets password_resets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.password_resets
    ADD CONSTRAINT password_resets_pkey PRIMARY KEY (id);


--
-- Name: pending_registrations pending_registrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pending_registrations
    ADD CONSTRAINT pending_registrations_pkey PRIMARY KEY (email);


--
-- Name: question_performance question_performance_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.question_performance
    ADD CONSTRAINT question_performance_pkey PRIMARY KEY (question_id);


--
-- Name: question_reports question_reports_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.question_reports
    ADD CONSTRAINT question_reports_pkey PRIMARY KEY (id);


--
-- Name: questions questions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questions
    ADD CONSTRAINT questions_pkey PRIMARY KEY (id);


--
-- Name: quiz_sessions quiz_sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quiz_sessions
    ADD CONSTRAINT quiz_sessions_pkey PRIMARY KEY (id);


--
-- Name: quotes quotes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quotes
    ADD CONSTRAINT quotes_pkey PRIMARY KEY (id);


--
-- Name: refresh_tokens refresh_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.refresh_tokens
    ADD CONSTRAINT refresh_tokens_pkey PRIMARY KEY (id);


--
-- Name: responses responses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.responses
    ADD CONSTRAINT responses_pkey PRIMARY KEY (id);


--
-- Name: responses responses_submission_owner; Type: CHECK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE public.responses
    ADD CONSTRAINT responses_submission_owner CHECK (((submission_id IS NULL) OR (user_id IS NOT NULL))) NOT VALID;


--
-- Name: responses responses_submission_scope_shape; Type: CHECK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE public.responses
    ADD CONSTRAINT responses_submission_scope_shape CHECK (((submission_scope IS NULL) OR ((submission_id IS NOT NULL) AND (session_id IS NULL) AND (char_length(submission_scope) <= 128)))) NOT VALID;


--
-- Name: room_likes room_likes_liker_id_receiver_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.room_likes
    ADD CONSTRAINT room_likes_liker_id_receiver_id_key UNIQUE (liker_id, receiver_id);


--
-- Name: room_likes room_likes_participants; Type: CHECK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE public.room_likes
    ADD CONSTRAINT room_likes_participants CHECK (((liker_id IS NOT NULL) AND (receiver_id IS NOT NULL) AND (liker_id <> receiver_id))) NOT VALID;


--
-- Name: room_likes room_likes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.room_likes
    ADD CONSTRAINT room_likes_pkey PRIMARY KEY (id);


--
-- Name: security_audits security_audits_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_audits
    ADD CONSTRAINT security_audits_pkey PRIMARY KEY (id);


--
-- Name: topics topics_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.topics
    ADD CONSTRAINT topics_pkey PRIMARY KEY (id);


--
-- Name: topics topics_slug_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.topics
    ADD CONSTRAINT topics_slug_key UNIQUE (slug);


--
-- Name: user_activity user_activity_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_activity
    ADD CONSTRAINT user_activity_pkey PRIMARY KEY (id);


--
-- Name: user_claimed_quests user_claimed_quests_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_claimed_quests
    ADD CONSTRAINT user_claimed_quests_pkey PRIMARY KEY (id);


--
-- Name: user_claimed_quests user_claimed_quests_user_id_quest_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_claimed_quests
    ADD CONSTRAINT user_claimed_quests_user_id_quest_id_key UNIQUE (user_id, quest_id);


--
-- Name: user_items user_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_items
    ADD CONSTRAINT user_items_pkey PRIMARY KEY (id);


--
-- Name: user_items user_items_placed_requires_location; Type: CHECK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE public.user_items
    ADD CONSTRAINT user_items_placed_requires_location CHECK (((is_placed IS NOT TRUE) OR ((placed_at_room_id IS NOT NULL) AND (placed_at_slot IS NOT NULL) AND (btrim((placed_at_slot)::text) <> ''::text) AND ((NOT uses_grid) OR ((x_pos IS NOT NULL) AND (y_pos IS NOT NULL)))))) NOT VALID;


--
-- Name: user_mastery user_mastery_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_mastery
    ADD CONSTRAINT user_mastery_pkey PRIMARY KEY (id);


--
-- Name: user_mastery user_mastery_user_id_subject_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_mastery
    ADD CONSTRAINT user_mastery_user_id_subject_key UNIQUE (user_id, subject);


--
-- Name: user_question_progress user_question_progress_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_question_progress
    ADD CONSTRAINT user_question_progress_pkey PRIMARY KEY (id);


--
-- Name: user_question_progress user_question_progress_user_id_question_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_question_progress
    ADD CONSTRAINT user_question_progress_user_id_question_id_key UNIQUE (user_id, question_id);


--
-- Name: user_rooms user_rooms_owner_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_rooms
    ADD CONSTRAINT user_rooms_owner_key UNIQUE (id, user_id);


--
-- Name: user_rooms user_rooms_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_rooms
    ADD CONSTRAINT user_rooms_pkey PRIMARY KEY (id);


--
-- Name: user_rooms user_rooms_user_id_room_type_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_rooms
    ADD CONSTRAINT user_rooms_user_id_room_type_key UNIQUE (user_id, room_type);


--
-- Name: user_topic_progress user_topic_progress_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_topic_progress
    ADD CONSTRAINT user_topic_progress_pkey PRIMARY KEY (id);


--
-- Name: user_topic_progress user_topic_progress_user_id_topic_slug_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_topic_progress
    ADD CONSTRAINT user_topic_progress_user_id_topic_slug_key UNIQUE (user_id, topic_slug);


--
-- Name: users users_coins_nonnegative; Type: CHECK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE public.users
    ADD CONSTRAINT users_coins_nonnegative CHECK ((coins >= 0)) NOT VALID;


--
-- Name: users users_email_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_email_key UNIQUE (email);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: users users_username_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_username_key UNIQUE (username);


--
-- Name: duel_wagers_matches; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX duel_wagers_matches ON public.duel_wagers USING btree (match_id) WHERE (match_id IS NOT NULL);


--
-- Name: duel_wagers_one_open_per_user; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX duel_wagers_one_open_per_user ON public.duel_wagers USING btree (user_id) WHERE (closed_at IS NULL);


--
-- Name: duel_wagers_open_expiry; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX duel_wagers_open_expiry ON public.duel_wagers USING btree (expires_at) WHERE (closed_at IS NULL);


--
-- Name: idx_admin_audit_log_admin_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_admin_audit_log_admin_id ON public.admin_audit_log USING btree (admin_id);


--
-- Name: idx_analytics_snapshots_user_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_analytics_snapshots_user_date ON public.analytics_snapshots USING btree (user_id, snapshot_date);


--
-- Name: idx_cohort_members_student_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cohort_members_student_id ON public.cohort_members USING btree (student_id);


--
-- Name: idx_cohorts_teacher_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cohorts_teacher_id ON public.cohorts USING btree (teacher_id);


--
-- Name: idx_consultation_notes_author_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_consultation_notes_author_id ON public.consultation_notes USING btree (author_id);


--
-- Name: idx_consultation_target; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_consultation_target ON public.consultation_notes USING btree (target_user_id);


--
-- Name: idx_ecg_cases_diagnosis_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ecg_cases_diagnosis_id ON public.ecg_cases USING btree (diagnosis_id);


--
-- Name: idx_friendships_receiver; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_friendships_receiver ON public.friendships USING btree (receiver_id);


--
-- Name: idx_friendships_requester; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_friendships_requester ON public.friendships USING btree (requester_id);


--
-- Name: idx_friendships_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_friendships_status ON public.friendships USING btree (status);


--
-- Name: idx_notifications_is_read; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_notifications_is_read ON public.notifications USING btree (is_read);


--
-- Name: idx_notifications_sender_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_notifications_sender_id ON public.notifications USING btree (sender_id);


--
-- Name: idx_notifications_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_notifications_user_id ON public.notifications USING btree (user_id);


--
-- Name: idx_password_resets_email; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_password_resets_email ON public.password_resets USING btree (email);


--
-- Name: idx_password_resets_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_password_resets_user_id ON public.password_resets USING btree (user_id);


--
-- Name: idx_question_reports_question_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_question_reports_question_id ON public.question_reports USING btree (question_id);


--
-- Name: idx_question_reports_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_question_reports_status ON public.question_reports USING btree (status);


--
-- Name: idx_question_reports_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_question_reports_user_id ON public.question_reports USING btree (user_id);


--
-- Name: idx_questions_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_questions_active ON public.questions USING btree (active);


--
-- Name: idx_questions_content; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_questions_content ON public.questions USING gin (content);


--
-- Name: idx_questions_created_by; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_questions_created_by ON public.questions USING btree (created_by);


--
-- Name: idx_questions_difficulty; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_questions_difficulty ON public.questions USING btree (difficulty);


--
-- Name: idx_questions_metadata; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_questions_metadata ON public.questions USING gin (metadata);


--
-- Name: idx_questions_text_en; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_questions_text_en ON public.questions USING btree (question_text_en);


--
-- Name: idx_questions_text_en_trgm; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_questions_text_en_trgm ON public.questions USING gin (question_text_en extensions.gin_trgm_ops);


--
-- Name: idx_questions_text_hu; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_questions_text_hu ON public.questions USING btree (question_text_hu);


--
-- Name: idx_questions_topic_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_questions_topic_id ON public.questions USING btree (topic_id);


--
-- Name: idx_questions_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_questions_type ON public.questions USING btree (question_type);


--
-- Name: idx_quiz_sessions_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_quiz_sessions_user_id ON public.quiz_sessions USING btree (user_id);


--
-- Name: idx_refresh_tokens_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_refresh_tokens_user_id ON public.refresh_tokens USING btree (user_id);


--
-- Name: idx_responses_question_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_responses_question_id ON public.responses USING btree (question_id);


--
-- Name: idx_responses_session_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_responses_session_id ON public.responses USING btree (session_id);


--
-- Name: idx_responses_user_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_responses_user_created ON public.responses USING btree (user_id, created_at DESC);


--
-- Name: idx_responses_user_question; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_responses_user_question ON public.responses USING btree (user_id, question_id);


--
-- Name: idx_room_likes_receiver; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_room_likes_receiver ON public.room_likes USING btree (receiver_id);


--
-- Name: idx_security_audits_action; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_security_audits_action ON public.security_audits USING btree (action_type);


--
-- Name: idx_security_audits_admin_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_security_audits_admin_id ON public.security_audits USING btree (admin_id);


--
-- Name: idx_security_audits_time; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_security_audits_time ON public.security_audits USING btree (created_at);


--
-- Name: idx_security_audits_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_security_audits_user ON public.security_audits USING btree (user_id);


--
-- Name: idx_topics_name_en_trgm; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_topics_name_en_trgm ON public.topics USING gin (name_en extensions.gin_trgm_ops);


--
-- Name: idx_topics_parent_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_topics_parent_id ON public.topics USING btree (parent_id);


--
-- Name: idx_uqp_next_review; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_uqp_next_review ON public.user_question_progress USING btree (user_id, next_review_at);


--
-- Name: idx_user_activity_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_activity_user ON public.user_activity USING btree (user_id);


--
-- Name: idx_user_claimed_quests_user_quest; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_claimed_quests_user_quest ON public.user_claimed_quests USING btree (user_id, quest_id);


--
-- Name: idx_user_items_item_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_items_item_id ON public.user_items USING btree (item_id);


--
-- Name: idx_user_items_placed_at_room_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_items_placed_at_room_id ON public.user_items USING btree (placed_at_room_id);


--
-- Name: idx_user_items_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_items_user_id ON public.user_items USING btree (user_id);


--
-- Name: idx_user_question_progress_question_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_question_progress_question_id ON public.user_question_progress USING btree (question_id);


--
-- Name: idx_users_assigned_subject_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_users_assigned_subject_id ON public.users USING btree (assigned_subject_id);


--
-- Name: idx_users_email_trgm; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_users_email_trgm ON public.users USING gin (email extensions.gin_trgm_ops);


--
-- Name: idx_users_rank; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_users_rank ON public.users USING btree (rank);


--
-- Name: responses_daily_question_reward; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX responses_daily_question_reward ON public.responses USING btree (user_id, question_id, reward_day) WHERE (reward_day IS NOT NULL);


--
-- Name: responses_user_submission_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX responses_user_submission_id ON public.responses USING btree (user_id, submission_id) WHERE (submission_id IS NOT NULL);


--
-- Name: user_items_fixed_slot; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX user_items_fixed_slot ON public.user_items USING btree (placed_at_room_id, placed_at_slot) WHERE (is_placed AND (NOT uses_grid));


--
-- Name: user_items_grid_cell; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX user_items_grid_cell ON public.user_items USING btree (placed_at_room_id, x_pos, y_pos) WHERE (is_placed AND uses_grid);


--
-- Name: user_rooms unplace_before_room_delete; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER unplace_before_room_delete BEFORE DELETE ON public.user_rooms FOR EACH ROW EXECUTE FUNCTION public.unplace_room_inventory();


--
-- Name: admin_audit_log admin_audit_log_admin_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.admin_audit_log
    ADD CONSTRAINT admin_audit_log_admin_id_fkey FOREIGN KEY (admin_id) REFERENCES public.users(id);


--
-- Name: analytics_snapshots analytics_snapshots_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.analytics_snapshots
    ADD CONSTRAINT analytics_snapshots_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: auth_challenges auth_challenges_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.auth_challenges
    ADD CONSTRAINT auth_challenges_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: avatar_err_logs avatar_err_logs_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.avatar_err_logs
    ADD CONSTRAINT avatar_err_logs_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: cohort_members cohort_members_cohort_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cohort_members
    ADD CONSTRAINT cohort_members_cohort_id_fkey FOREIGN KEY (cohort_id) REFERENCES public.cohorts(id) ON DELETE CASCADE;


--
-- Name: cohort_members cohort_members_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cohort_members
    ADD CONSTRAINT cohort_members_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: cohorts cohorts_teacher_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cohorts
    ADD CONSTRAINT cohorts_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: consultation_notes consultation_notes_author_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.consultation_notes
    ADD CONSTRAINT consultation_notes_author_id_fkey FOREIGN KEY (author_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: consultation_notes consultation_notes_target_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.consultation_notes
    ADD CONSTRAINT consultation_notes_target_user_id_fkey FOREIGN KEY (target_user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: crate_purchases crate_purchases_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crate_purchases
    ADD CONSTRAINT crate_purchases_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: duel_wagers duel_wagers_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.duel_wagers
    ADD CONSTRAINT duel_wagers_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: ecg_cases ecg_cases_diagnosis_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ecg_cases
    ADD CONSTRAINT ecg_cases_diagnosis_id_fkey FOREIGN KEY (diagnosis_id) REFERENCES public.ecg_diagnoses(id) ON DELETE SET NULL;


--
-- Name: friendships friendships_receiver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.friendships
    ADD CONSTRAINT friendships_receiver_id_fkey FOREIGN KEY (receiver_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: friendships friendships_requester_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.friendships
    ADD CONSTRAINT friendships_requester_id_fkey FOREIGN KEY (requester_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: notifications notifications_sender_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_sender_id_fkey FOREIGN KEY (sender_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: notifications notifications_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: password_resets password_resets_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.password_resets
    ADD CONSTRAINT password_resets_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: question_performance question_performance_question_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.question_performance
    ADD CONSTRAINT question_performance_question_id_fkey FOREIGN KEY (question_id) REFERENCES public.questions(id) ON DELETE CASCADE;


--
-- Name: question_reports question_reports_question_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.question_reports
    ADD CONSTRAINT question_reports_question_id_fkey FOREIGN KEY (question_id) REFERENCES public.questions(id) ON DELETE CASCADE;


--
-- Name: question_reports question_reports_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.question_reports
    ADD CONSTRAINT question_reports_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: questions questions_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questions
    ADD CONSTRAINT questions_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: questions questions_topic_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questions
    ADD CONSTRAINT questions_topic_id_fkey FOREIGN KEY (topic_id) REFERENCES public.topics(id);


--
-- Name: quiz_sessions quiz_sessions_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quiz_sessions
    ADD CONSTRAINT quiz_sessions_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: refresh_tokens refresh_tokens_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.refresh_tokens
    ADD CONSTRAINT refresh_tokens_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: responses responses_question_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.responses
    ADD CONSTRAINT responses_question_id_fkey FOREIGN KEY (question_id) REFERENCES public.questions(id);


--
-- Name: responses responses_session_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.responses
    ADD CONSTRAINT responses_session_id_fkey FOREIGN KEY (session_id) REFERENCES public.quiz_sessions(id);


--
-- Name: responses responses_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.responses
    ADD CONSTRAINT responses_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: room_likes room_likes_liker_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.room_likes
    ADD CONSTRAINT room_likes_liker_fk FOREIGN KEY (liker_id) REFERENCES public.users(id) ON DELETE CASCADE NOT VALID;


--
-- Name: room_likes room_likes_liker_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.room_likes
    ADD CONSTRAINT room_likes_liker_id_fkey FOREIGN KEY (liker_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: room_likes room_likes_receiver_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.room_likes
    ADD CONSTRAINT room_likes_receiver_fk FOREIGN KEY (receiver_id) REFERENCES public.users(id) ON DELETE CASCADE NOT VALID;


--
-- Name: room_likes room_likes_receiver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.room_likes
    ADD CONSTRAINT room_likes_receiver_id_fkey FOREIGN KEY (receiver_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: security_audits security_audits_admin_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_audits
    ADD CONSTRAINT security_audits_admin_id_fkey FOREIGN KEY (admin_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: security_audits security_audits_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_audits
    ADD CONSTRAINT security_audits_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: topics topics_parent_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.topics
    ADD CONSTRAINT topics_parent_id_fkey FOREIGN KEY (parent_id) REFERENCES public.topics(id);


--
-- Name: user_activity user_activity_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_activity
    ADD CONSTRAINT user_activity_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: user_claimed_quests user_claimed_quests_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_claimed_quests
    ADD CONSTRAINT user_claimed_quests_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_items user_items_item_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_items
    ADD CONSTRAINT user_items_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.items(id) ON DELETE CASCADE;


--
-- Name: user_items user_items_room_owner_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_items
    ADD CONSTRAINT user_items_room_owner_fkey FOREIGN KEY (placed_at_room_id, user_id) REFERENCES public.user_rooms(id, user_id);


--
-- Name: user_items user_items_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_items
    ADD CONSTRAINT user_items_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_mastery user_mastery_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_mastery
    ADD CONSTRAINT user_mastery_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_question_progress user_question_progress_question_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_question_progress
    ADD CONSTRAINT user_question_progress_question_id_fkey FOREIGN KEY (question_id) REFERENCES public.questions(id) ON DELETE CASCADE;


--
-- Name: user_question_progress user_question_progress_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_question_progress
    ADD CONSTRAINT user_question_progress_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_rooms user_rooms_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_rooms
    ADD CONSTRAINT user_rooms_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_topic_progress user_topic_progress_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_topic_progress
    ADD CONSTRAINT user_topic_progress_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: users users_assigned_subject_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_assigned_subject_id_fkey FOREIGN KEY (assigned_subject_id) REFERENCES public.topics(id);


--
-- Name: admin_audit_log Admin Own Logs Access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Admin Own Logs Access" ON public.admin_audit_log FOR SELECT TO authenticated USING (((admin_id)::text = (( SELECT auth.uid() AS uid))::text));


--
-- Name: analytics_snapshots Admins View All Snapshots; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Admins View All Snapshots" ON public.analytics_snapshots FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = 'admin'::text)))));


--
-- Name: question_reports Allow all actions for service_role; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Allow all actions for service_role" ON public.question_reports TO service_role USING (true) WITH CHECK (true);


--
-- Name: question_reports Allow service_role full access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Allow service_role full access" ON public.question_reports TO service_role USING (true) WITH CHECK (true);


--
-- Name: pending_registrations Deny all public access to pending registrations; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Deny all public access to pending registrations" ON public.pending_registrations TO authenticated, anon USING (false);


--
-- Name: ecg_diagnoses Public Read Access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Public Read Access" ON public.ecg_diagnoses FOR SELECT USING (true);


--
-- Name: items Public Read Access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Public Read Access" ON public.items FOR SELECT USING (true);


--
-- Name: quotes Public Read Access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Public Read Access" ON public.quotes FOR SELECT USING (true);


--
-- Name: topics Public Read Access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Public Read Access" ON public.topics FOR SELECT USING (true);


--
-- Name: question_performance Public Read Question Performance; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Public Read Question Performance" ON public.question_performance FOR SELECT TO authenticated USING (true);


--
-- Name: responses Response Access Policy; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Response Access Policy" ON public.responses FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.quiz_sessions
  WHERE ((quiz_sessions.id = responses.session_id) AND ((quiz_sessions.user_id)::text = (( SELECT auth.uid() AS uid))::text)))));


--
-- Name: quiz_sessions Student Own Sessions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Student Own Sessions" ON public.quiz_sessions FOR SELECT TO authenticated USING (((user_id)::text = (( SELECT auth.uid() AS uid))::text));


--
-- Name: quiz_sessions Teacher Access Student Sessions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Teacher Access Student Sessions" ON public.quiz_sessions FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = 'admin'::text)))));


--
-- Name: cohorts Teacher Own Cohorts Access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Teacher Own Cohorts Access" ON public.cohorts FOR SELECT TO authenticated USING (((teacher_id)::text = (( SELECT auth.uid() AS uid))::text));


--
-- Name: users User Own Data Access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "User Own Data Access" ON public.users TO authenticated USING (((( SELECT auth.uid() AS uid))::text = (id)::text));


--
-- Name: user_items User Own Items Access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "User Own Items Access" ON public.user_items FOR SELECT TO authenticated USING (((user_id)::text = (( SELECT auth.uid() AS uid))::text));


--
-- Name: refresh_tokens User Own Refresh Tokens Access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "User Own Refresh Tokens Access" ON public.refresh_tokens FOR SELECT TO authenticated USING (((user_id)::text = (( SELECT auth.uid() AS uid))::text));


--
-- Name: user_rooms User Own Rooms Access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "User Own Rooms Access" ON public.user_rooms FOR SELECT TO authenticated USING (((user_id)::text = (( SELECT auth.uid() AS uid))::text));


--
-- Name: analytics_snapshots Users Own Snapshots Access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users Own Snapshots Access" ON public.analytics_snapshots FOR SELECT TO authenticated USING (((user_id)::text = (( SELECT auth.uid() AS uid))::text));


--
-- Name: user_claimed_quests Users can insert their own claimed quests; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can insert their own claimed quests" ON public.user_claimed_quests FOR INSERT TO authenticated WITH CHECK (((( SELECT auth.uid() AS uid))::text = (user_id)::text));


--
-- Name: room_likes Users can like rooms; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can like rooms" ON public.room_likes FOR INSERT TO authenticated WITH CHECK (((( SELECT auth.uid() AS uid))::text = (liker_id)::text));


--
-- Name: room_likes Users can see all likes; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can see all likes" ON public.room_likes FOR SELECT TO authenticated USING (true);


--
-- Name: user_claimed_quests Users can view their own claimed quests; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can view their own claimed quests" ON public.user_claimed_quests FOR SELECT TO authenticated USING (((( SELECT auth.uid() AS uid))::text = (user_id)::text));


--
-- Name: security_audits admin_audit_access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY admin_audit_access ON public.security_audits FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = ANY ((ARRAY['admin'::character varying, 'superuser'::character varying])::text[]))))));


--
-- Name: admin_audit_log; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.admin_audit_log ENABLE ROW LEVEL SECURITY;

--
-- Name: analytics_snapshots; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.analytics_snapshots ENABLE ROW LEVEL SECURITY;

--
-- Name: analytics_snapshots analytics_snapshots_select_policy; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY analytics_snapshots_select_policy ON public.analytics_snapshots FOR SELECT TO authenticated USING ((((user_id)::text = (( SELECT auth.uid() AS uid))::text) OR (EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = 'admin'::text))))));


--
-- Name: arbormed_schema_migrations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.arbormed_schema_migrations ENABLE ROW LEVEL SECURITY;

--
-- Name: auth_challenges; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.auth_challenges ENABLE ROW LEVEL SECURITY;

--
-- Name: auth_challenges auth_challenges_backend; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY auth_challenges_backend ON public.auth_challenges TO med_buddy_app USING (true) WITH CHECK (true);


--
-- Name: quiz_sessions authenticated_select_quiz_sessions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY authenticated_select_quiz_sessions ON public.quiz_sessions FOR SELECT TO authenticated USING ((((user_id)::text = (( SELECT auth.uid() AS uid))::text) OR (EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = 'admin'::text))))));


--
-- Name: avatar_err_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.avatar_err_logs ENABLE ROW LEVEL SECURITY;

--
-- Name: crate_purchases backend_crate_purchases; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY backend_crate_purchases ON public.crate_purchases TO med_buddy_app USING (true) WITH CHECK (true);


--
-- Name: duel_wagers backend_duel_wagers; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY backend_duel_wagers ON public.duel_wagers TO med_buddy_app USING (true) WITH CHECK (true);


--
-- Name: ecg_cases backend_ecg_cases; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY backend_ecg_cases ON public.ecg_cases TO med_buddy_app USING (true) WITH CHECK (true);


--
-- Name: questions backend_questions_med_buddy_app; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY backend_questions_med_buddy_app ON public.questions TO med_buddy_app USING (true) WITH CHECK (true);


--
-- Name: questions backend_questions_service_role; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY backend_questions_service_role ON public.questions TO service_role USING (true) WITH CHECK (true);


--
-- Name: cohort_members; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cohort_members ENABLE ROW LEVEL SECURITY;

--
-- Name: cohorts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cohorts ENABLE ROW LEVEL SECURITY;

--
-- Name: consultation_notes; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.consultation_notes ENABLE ROW LEVEL SECURITY;

--
-- Name: crate_purchases; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.crate_purchases ENABLE ROW LEVEL SECURITY;

--
-- Name: duel_wagers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.duel_wagers ENABLE ROW LEVEL SECURITY;

--
-- Name: ecg_cases; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.ecg_cases ENABLE ROW LEVEL SECURITY;

--
-- Name: ecg_diagnoses; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.ecg_diagnoses ENABLE ROW LEVEL SECURITY;

--
-- Name: friendships; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.friendships ENABLE ROW LEVEL SECURITY;

--
-- Name: items; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.items ENABLE ROW LEVEL SECURITY;

--
-- Name: notifications; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;

--
-- Name: password_resets; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.password_resets ENABLE ROW LEVEL SECURITY;

--
-- Name: pending_registrations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.pending_registrations ENABLE ROW LEVEL SECURITY;

--
-- Name: question_performance; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.question_performance ENABLE ROW LEVEL SECURITY;

--
-- Name: question_reports; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.question_reports ENABLE ROW LEVEL SECURITY;

--
-- Name: question_reports question_reports_delete_policy; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY question_reports_delete_policy ON public.question_reports FOR DELETE TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = 'admin'::text)))));


--
-- Name: question_reports question_reports_insert_policy; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY question_reports_insert_policy ON public.question_reports FOR INSERT TO authenticated WITH CHECK ((((user_id)::text = (( SELECT auth.uid() AS uid))::text) OR (EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = 'admin'::text))))));


--
-- Name: question_reports question_reports_select_policy; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY question_reports_select_policy ON public.question_reports FOR SELECT TO authenticated USING ((((user_id)::text = (( SELECT auth.uid() AS uid))::text) OR (EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = 'admin'::text))))));


--
-- Name: question_reports question_reports_update_policy; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY question_reports_update_policy ON public.question_reports FOR UPDATE TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = 'admin'::text))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = 'admin'::text)))));


--
-- Name: questions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.questions ENABLE ROW LEVEL SECURITY;

--
-- Name: quiz_sessions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.quiz_sessions ENABLE ROW LEVEL SECURITY;

--
-- Name: quotes; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.quotes ENABLE ROW LEVEL SECURITY;

--
-- Name: arbormed_schema_migrations read_applied_migrations_med_buddy_app; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY read_applied_migrations_med_buddy_app ON public.arbormed_schema_migrations FOR SELECT TO med_buddy_app USING (true);


--
-- Name: arbormed_schema_migrations read_applied_migrations_service_role; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY read_applied_migrations_service_role ON public.arbormed_schema_migrations FOR SELECT TO service_role USING (true);


--
-- Name: responses record_answers_med_buddy_app; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY record_answers_med_buddy_app ON public.responses TO med_buddy_app USING (true) WITH CHECK (true);


--
-- Name: responses record_answers_service_role; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY record_answers_service_role ON public.responses TO service_role USING (true) WITH CHECK (true);


--
-- Name: refresh_tokens; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.refresh_tokens ENABLE ROW LEVEL SECURITY;

--
-- Name: responses; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.responses ENABLE ROW LEVEL SECURITY;

--
-- Name: room_likes; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.room_likes ENABLE ROW LEVEL SECURITY;

--
-- Name: security_audits; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.security_audits ENABLE ROW LEVEL SECURITY;

--
-- Name: cohort_members select_own_cohort_membership; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY select_own_cohort_membership ON public.cohort_members FOR SELECT TO authenticated USING (((student_id)::text = (( SELECT auth.uid() AS uid))::text));


--
-- Name: consultation_notes select_own_consultation_notes; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY select_own_consultation_notes ON public.consultation_notes FOR SELECT TO authenticated USING ((((author_id)::text = (( SELECT auth.uid() AS uid))::text) OR ((target_user_id)::text = (( SELECT auth.uid() AS uid))::text)));


--
-- Name: friendships select_own_friendships; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY select_own_friendships ON public.friendships FOR SELECT TO authenticated USING ((((requester_id)::text = (( SELECT auth.uid() AS uid))::text) OR ((receiver_id)::text = (( SELECT auth.uid() AS uid))::text)));


--
-- Name: user_mastery select_own_mastery; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY select_own_mastery ON public.user_mastery FOR SELECT TO authenticated USING (((user_id)::text = (( SELECT auth.uid() AS uid))::text));


--
-- Name: notifications select_own_notifications; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY select_own_notifications ON public.notifications FOR SELECT TO authenticated USING (((user_id)::text = (( SELECT auth.uid() AS uid))::text));


--
-- Name: user_question_progress select_own_question_progress; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY select_own_question_progress ON public.user_question_progress FOR SELECT TO authenticated USING (((user_id)::text = (( SELECT auth.uid() AS uid))::text));


--
-- Name: user_topic_progress select_own_topic_progress; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY select_own_topic_progress ON public.user_topic_progress FOR SELECT TO authenticated USING (((user_id)::text = (( SELECT auth.uid() AS uid))::text));


--
-- Name: topics; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.topics ENABLE ROW LEVEL SECURITY;

--
-- Name: user_activity; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_activity ENABLE ROW LEVEL SECURITY;

--
-- Name: user_activity user_activity_delete_policy; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY user_activity_delete_policy ON public.user_activity FOR DELETE TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = ANY ((ARRAY['admin'::character varying, 'superuser'::character varying])::text[]))))));


--
-- Name: user_activity user_activity_insert_policy; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY user_activity_insert_policy ON public.user_activity FOR INSERT TO authenticated WITH CHECK ((((user_id)::text = (( SELECT auth.uid() AS uid))::text) OR (EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = ANY ((ARRAY['admin'::character varying, 'superuser'::character varying])::text[])))))));


--
-- Name: user_activity user_activity_select_policy; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY user_activity_select_policy ON public.user_activity FOR SELECT TO authenticated USING ((((user_id)::text = (( SELECT auth.uid() AS uid))::text) OR (EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = ANY ((ARRAY['admin'::character varying, 'superuser'::character varying])::text[])))))));


--
-- Name: user_activity user_activity_update_policy; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY user_activity_update_policy ON public.user_activity FOR UPDATE TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = ANY ((ARRAY['admin'::character varying, 'superuser'::character varying])::text[])))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM public.users
  WHERE (((users.id)::text = (( SELECT auth.uid() AS uid))::text) AND ((users.role)::text = ANY ((ARRAY['admin'::character varying, 'superuser'::character varying])::text[]))))));


--
-- Name: user_claimed_quests; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_claimed_quests ENABLE ROW LEVEL SECURITY;

--
-- Name: user_items; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_items ENABLE ROW LEVEL SECURITY;

--
-- Name: user_mastery; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_mastery ENABLE ROW LEVEL SECURITY;

--
-- Name: user_question_progress; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_question_progress ENABLE ROW LEVEL SECURITY;

--
-- Name: user_rooms; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_rooms ENABLE ROW LEVEL SECURITY;

--
-- Name: user_topic_progress; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_topic_progress ENABLE ROW LEVEL SECURITY;

--
-- Name: users; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.users ENABLE ROW LEVEL SECURITY;

--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: -
--

GRANT USAGE ON SCHEMA public TO anon;
GRANT USAGE ON SCHEMA public TO authenticated;
GRANT USAGE ON SCHEMA public TO service_role;
GRANT USAGE ON SCHEMA public TO med_buddy_app;


--
-- Name: FUNCTION check_password_reset_rate_limit(p_email text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.check_password_reset_rate_limit(p_email text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.check_password_reset_rate_limit(p_email text) TO service_role;
GRANT ALL ON FUNCTION public.check_password_reset_rate_limit(p_email text) TO med_buddy_app;


--
-- Name: FUNCTION check_password_reset_rate_limit(p_email character varying); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.check_password_reset_rate_limit(p_email character varying) FROM PUBLIC;
GRANT ALL ON FUNCTION public.check_password_reset_rate_limit(p_email character varying) TO service_role;
GRANT ALL ON FUNCTION public.check_password_reset_rate_limit(p_email character varying) TO med_buddy_app;


--
-- Name: FUNCTION unplace_room_inventory(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.unplace_room_inventory() TO anon;
GRANT ALL ON FUNCTION public.unplace_room_inventory() TO authenticated;
GRANT ALL ON FUNCTION public.unplace_room_inventory() TO service_role;


--
-- Name: FUNCTION validate_and_reset_password(p_email text, p_otp text, p_new_password_hash text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.validate_and_reset_password(p_email text, p_otp text, p_new_password_hash text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.validate_and_reset_password(p_email text, p_otp text, p_new_password_hash text) TO service_role;
GRANT ALL ON FUNCTION public.validate_and_reset_password(p_email text, p_otp text, p_new_password_hash text) TO med_buddy_app;


--
-- Name: TABLE admin_audit_log; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.admin_audit_log TO anon;
GRANT ALL ON TABLE public.admin_audit_log TO authenticated;
GRANT ALL ON TABLE public.admin_audit_log TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.admin_audit_log TO med_buddy_app;


--
-- Name: SEQUENCE admin_audit_log_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.admin_audit_log_id_seq TO anon;
GRANT ALL ON SEQUENCE public.admin_audit_log_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.admin_audit_log_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.admin_audit_log_id_seq TO med_buddy_app;


--
-- Name: TABLE questions; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.questions TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.questions TO med_buddy_app;


--
-- Name: TABLE topics; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.topics TO anon;
GRANT ALL ON TABLE public.topics TO authenticated;
GRANT ALL ON TABLE public.topics TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.topics TO med_buddy_app;


--
-- Name: TABLE users; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,REFERENCES,TRIGGER,MAINTAIN ON TABLE public.users TO anon;
GRANT SELECT,REFERENCES,TRIGGER,MAINTAIN ON TABLE public.users TO authenticated;
GRANT ALL ON TABLE public.users TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.users TO med_buddy_app;


--
-- Name: TABLE admin_question_stats; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.admin_question_stats TO anon;
GRANT ALL ON TABLE public.admin_question_stats TO authenticated;
GRANT ALL ON TABLE public.admin_question_stats TO service_role;
GRANT SELECT ON TABLE public.admin_question_stats TO med_buddy_app;


--
-- Name: TABLE analytics_snapshots; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.analytics_snapshots TO anon;
GRANT ALL ON TABLE public.analytics_snapshots TO authenticated;
GRANT ALL ON TABLE public.analytics_snapshots TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.analytics_snapshots TO med_buddy_app;


--
-- Name: SEQUENCE analytics_snapshots_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.analytics_snapshots_id_seq TO anon;
GRANT ALL ON SEQUENCE public.analytics_snapshots_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.analytics_snapshots_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.analytics_snapshots_id_seq TO med_buddy_app;


--
-- Name: TABLE arbormed_schema_migrations; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.arbormed_schema_migrations TO service_role;


--
-- Name: COLUMN arbormed_schema_migrations.filename; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT(filename) ON TABLE public.arbormed_schema_migrations TO med_buddy_app;
GRANT SELECT(filename) ON TABLE public.arbormed_schema_migrations TO service_role;


--
-- Name: COLUMN arbormed_schema_migrations.checksum; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT(checksum) ON TABLE public.arbormed_schema_migrations TO med_buddy_app;
GRANT SELECT(checksum) ON TABLE public.arbormed_schema_migrations TO service_role;


--
-- Name: TABLE auth_challenges; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.auth_challenges TO service_role;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.auth_challenges TO med_buddy_app;


--
-- Name: TABLE avatar_err_logs; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.avatar_err_logs TO anon;
GRANT ALL ON TABLE public.avatar_err_logs TO authenticated;
GRANT ALL ON TABLE public.avatar_err_logs TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.avatar_err_logs TO med_buddy_app;


--
-- Name: SEQUENCE avatar_err_logs_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.avatar_err_logs_id_seq TO anon;
GRANT ALL ON SEQUENCE public.avatar_err_logs_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.avatar_err_logs_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.avatar_err_logs_id_seq TO med_buddy_app;


--
-- Name: TABLE cohort_members; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.cohort_members TO anon;
GRANT ALL ON TABLE public.cohort_members TO authenticated;
GRANT ALL ON TABLE public.cohort_members TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.cohort_members TO med_buddy_app;


--
-- Name: SEQUENCE cohort_members_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.cohort_members_id_seq TO anon;
GRANT ALL ON SEQUENCE public.cohort_members_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.cohort_members_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.cohort_members_id_seq TO med_buddy_app;


--
-- Name: TABLE cohorts; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.cohorts TO anon;
GRANT ALL ON TABLE public.cohorts TO authenticated;
GRANT ALL ON TABLE public.cohorts TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.cohorts TO med_buddy_app;


--
-- Name: SEQUENCE cohorts_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.cohorts_id_seq TO anon;
GRANT ALL ON SEQUENCE public.cohorts_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.cohorts_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.cohorts_id_seq TO med_buddy_app;


--
-- Name: TABLE consultation_notes; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.consultation_notes TO anon;
GRANT ALL ON TABLE public.consultation_notes TO authenticated;
GRANT ALL ON TABLE public.consultation_notes TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.consultation_notes TO med_buddy_app;


--
-- Name: SEQUENCE consultation_notes_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.consultation_notes_id_seq TO anon;
GRANT ALL ON SEQUENCE public.consultation_notes_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.consultation_notes_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.consultation_notes_id_seq TO med_buddy_app;


--
-- Name: TABLE crate_purchases; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.crate_purchases TO service_role;
GRANT SELECT,INSERT ON TABLE public.crate_purchases TO med_buddy_app;


--
-- Name: TABLE duel_wagers; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.duel_wagers TO service_role;
GRANT SELECT,INSERT,UPDATE ON TABLE public.duel_wagers TO med_buddy_app;


--
-- Name: TABLE ecg_cases; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.ecg_cases TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.ecg_cases TO med_buddy_app;


--
-- Name: SEQUENCE ecg_cases_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.ecg_cases_id_seq TO anon;
GRANT ALL ON SEQUENCE public.ecg_cases_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.ecg_cases_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.ecg_cases_id_seq TO med_buddy_app;


--
-- Name: TABLE ecg_diagnoses; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.ecg_diagnoses TO anon;
GRANT ALL ON TABLE public.ecg_diagnoses TO authenticated;
GRANT ALL ON TABLE public.ecg_diagnoses TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.ecg_diagnoses TO med_buddy_app;


--
-- Name: SEQUENCE ecg_diagnoses_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.ecg_diagnoses_id_seq TO anon;
GRANT ALL ON SEQUENCE public.ecg_diagnoses_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.ecg_diagnoses_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.ecg_diagnoses_id_seq TO med_buddy_app;


--
-- Name: TABLE friendships; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.friendships TO anon;
GRANT ALL ON TABLE public.friendships TO authenticated;
GRANT ALL ON TABLE public.friendships TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.friendships TO med_buddy_app;


--
-- Name: SEQUENCE friendships_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.friendships_id_seq TO anon;
GRANT ALL ON SEQUENCE public.friendships_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.friendships_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.friendships_id_seq TO med_buddy_app;


--
-- Name: TABLE items; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,REFERENCES,TRIGGER,MAINTAIN ON TABLE public.items TO anon;
GRANT SELECT,REFERENCES,TRIGGER,MAINTAIN ON TABLE public.items TO authenticated;
GRANT ALL ON TABLE public.items TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.items TO med_buddy_app;


--
-- Name: SEQUENCE items_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.items_id_seq TO anon;
GRANT ALL ON SEQUENCE public.items_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.items_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.items_id_seq TO med_buddy_app;


--
-- Name: TABLE notifications; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.notifications TO anon;
GRANT ALL ON TABLE public.notifications TO authenticated;
GRANT ALL ON TABLE public.notifications TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.notifications TO med_buddy_app;


--
-- Name: SEQUENCE notifications_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.notifications_id_seq TO anon;
GRANT ALL ON SEQUENCE public.notifications_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.notifications_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.notifications_id_seq TO med_buddy_app;


--
-- Name: TABLE password_resets; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.password_resets TO anon;
GRANT ALL ON TABLE public.password_resets TO authenticated;
GRANT ALL ON TABLE public.password_resets TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.password_resets TO med_buddy_app;


--
-- Name: TABLE password_reset_activity; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.password_reset_activity TO anon;
GRANT ALL ON TABLE public.password_reset_activity TO authenticated;
GRANT ALL ON TABLE public.password_reset_activity TO service_role;
GRANT SELECT ON TABLE public.password_reset_activity TO med_buddy_app;


--
-- Name: SEQUENCE password_resets_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.password_resets_id_seq TO anon;
GRANT ALL ON SEQUENCE public.password_resets_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.password_resets_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.password_resets_id_seq TO med_buddy_app;


--
-- Name: TABLE pending_registrations; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.pending_registrations TO anon;
GRANT ALL ON TABLE public.pending_registrations TO authenticated;
GRANT ALL ON TABLE public.pending_registrations TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.pending_registrations TO med_buddy_app;


--
-- Name: TABLE question_performance; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.question_performance TO anon;
GRANT ALL ON TABLE public.question_performance TO authenticated;
GRANT ALL ON TABLE public.question_performance TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.question_performance TO med_buddy_app;


--
-- Name: TABLE question_reports; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.question_reports TO anon;
GRANT ALL ON TABLE public.question_reports TO authenticated;
GRANT ALL ON TABLE public.question_reports TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.question_reports TO med_buddy_app;


--
-- Name: SEQUENCE question_reports_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.question_reports_id_seq TO anon;
GRANT ALL ON SEQUENCE public.question_reports_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.question_reports_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.question_reports_id_seq TO med_buddy_app;


--
-- Name: SEQUENCE questions_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.questions_id_seq TO anon;
GRANT ALL ON SEQUENCE public.questions_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.questions_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.questions_id_seq TO med_buddy_app;


--
-- Name: TABLE quiz_sessions; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.quiz_sessions TO anon;
GRANT ALL ON TABLE public.quiz_sessions TO authenticated;
GRANT ALL ON TABLE public.quiz_sessions TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.quiz_sessions TO med_buddy_app;


--
-- Name: SEQUENCE quiz_sessions_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.quiz_sessions_id_seq TO anon;
GRANT ALL ON SEQUENCE public.quiz_sessions_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.quiz_sessions_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.quiz_sessions_id_seq TO med_buddy_app;


--
-- Name: TABLE quotes; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.quotes TO anon;
GRANT ALL ON TABLE public.quotes TO authenticated;
GRANT ALL ON TABLE public.quotes TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.quotes TO med_buddy_app;


--
-- Name: SEQUENCE quotes_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.quotes_id_seq TO anon;
GRANT ALL ON SEQUENCE public.quotes_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.quotes_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.quotes_id_seq TO med_buddy_app;


--
-- Name: TABLE refresh_tokens; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.refresh_tokens TO anon;
GRANT ALL ON TABLE public.refresh_tokens TO authenticated;
GRANT ALL ON TABLE public.refresh_tokens TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.refresh_tokens TO med_buddy_app;


--
-- Name: SEQUENCE refresh_tokens_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.refresh_tokens_id_seq TO anon;
GRANT ALL ON SEQUENCE public.refresh_tokens_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.refresh_tokens_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.refresh_tokens_id_seq TO med_buddy_app;


--
-- Name: TABLE responses; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.responses TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.responses TO med_buddy_app;


--
-- Name: SEQUENCE responses_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.responses_id_seq TO anon;
GRANT ALL ON SEQUENCE public.responses_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.responses_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.responses_id_seq TO med_buddy_app;


--
-- Name: TABLE room_likes; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,REFERENCES,TRIGGER,MAINTAIN ON TABLE public.room_likes TO anon;
GRANT SELECT,REFERENCES,TRIGGER,MAINTAIN ON TABLE public.room_likes TO authenticated;
GRANT ALL ON TABLE public.room_likes TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.room_likes TO med_buddy_app;


--
-- Name: SEQUENCE room_likes_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.room_likes_id_seq TO anon;
GRANT ALL ON SEQUENCE public.room_likes_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.room_likes_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.room_likes_id_seq TO med_buddy_app;


--
-- Name: TABLE security_audits; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.security_audits TO anon;
GRANT ALL ON TABLE public.security_audits TO authenticated;
GRANT ALL ON TABLE public.security_audits TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.security_audits TO med_buddy_app;


--
-- Name: SEQUENCE security_audits_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.security_audits_id_seq TO anon;
GRANT ALL ON SEQUENCE public.security_audits_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.security_audits_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.security_audits_id_seq TO med_buddy_app;


--
-- Name: SEQUENCE topics_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.topics_id_seq TO anon;
GRANT ALL ON SEQUENCE public.topics_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.topics_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.topics_id_seq TO med_buddy_app;


--
-- Name: TABLE user_activity; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.user_activity TO anon;
GRANT ALL ON TABLE public.user_activity TO authenticated;
GRANT ALL ON TABLE public.user_activity TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.user_activity TO med_buddy_app;


--
-- Name: SEQUENCE user_activity_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.user_activity_id_seq TO anon;
GRANT ALL ON SEQUENCE public.user_activity_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.user_activity_id_seq TO service_role;
GRANT SELECT,USAGE ON SEQUENCE public.user_activity_id_seq TO med_buddy_app;


--
-- Name: TABLE user_claimed_quests; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,REFERENCES,TRIGGER,MAINTAIN ON TABLE public.user_claimed_quests TO anon;
GRANT SELECT,REFERENCES,TRIGGER,MAINTAIN ON TABLE public.user_claimed_quests TO authenticated;
GRANT ALL ON TABLE public.user_claimed_quests TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.user_claimed_quests TO med_buddy_app;


--
-- Name: SEQUENCE user_claimed_quests_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.user_claimed_quests_id_seq TO anon;
GRANT ALL ON SEQUENCE public.user_claimed_quests_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.user_claimed_quests_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.user_claimed_quests_id_seq TO med_buddy_app;


--
-- Name: TABLE user_items; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,REFERENCES,TRIGGER,MAINTAIN ON TABLE public.user_items TO anon;
GRANT SELECT,REFERENCES,TRIGGER,MAINTAIN ON TABLE public.user_items TO authenticated;
GRANT ALL ON TABLE public.user_items TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.user_items TO med_buddy_app;


--
-- Name: SEQUENCE user_items_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.user_items_id_seq TO anon;
GRANT ALL ON SEQUENCE public.user_items_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.user_items_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.user_items_id_seq TO med_buddy_app;


--
-- Name: TABLE user_mastery; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.user_mastery TO anon;
GRANT ALL ON TABLE public.user_mastery TO authenticated;
GRANT ALL ON TABLE public.user_mastery TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.user_mastery TO med_buddy_app;


--
-- Name: SEQUENCE user_mastery_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.user_mastery_id_seq TO anon;
GRANT ALL ON SEQUENCE public.user_mastery_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.user_mastery_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.user_mastery_id_seq TO med_buddy_app;


--
-- Name: TABLE user_question_progress; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.user_question_progress TO anon;
GRANT ALL ON TABLE public.user_question_progress TO authenticated;
GRANT ALL ON TABLE public.user_question_progress TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.user_question_progress TO med_buddy_app;


--
-- Name: SEQUENCE user_question_progress_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.user_question_progress_id_seq TO anon;
GRANT ALL ON SEQUENCE public.user_question_progress_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.user_question_progress_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.user_question_progress_id_seq TO med_buddy_app;


--
-- Name: TABLE user_rooms; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.user_rooms TO anon;
GRANT ALL ON TABLE public.user_rooms TO authenticated;
GRANT ALL ON TABLE public.user_rooms TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.user_rooms TO med_buddy_app;


--
-- Name: SEQUENCE user_rooms_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.user_rooms_id_seq TO anon;
GRANT ALL ON SEQUENCE public.user_rooms_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.user_rooms_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.user_rooms_id_seq TO med_buddy_app;


--
-- Name: TABLE user_topic_progress; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.user_topic_progress TO anon;
GRANT ALL ON TABLE public.user_topic_progress TO authenticated;
GRANT ALL ON TABLE public.user_topic_progress TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.user_topic_progress TO med_buddy_app;


--
-- Name: SEQUENCE user_topic_progress_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.user_topic_progress_id_seq TO anon;
GRANT ALL ON SEQUENCE public.user_topic_progress_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.user_topic_progress_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.user_topic_progress_id_seq TO med_buddy_app;


--
-- Name: SEQUENCE users_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.users_id_seq TO anon;
GRANT ALL ON SEQUENCE public.users_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.users_id_seq TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.users_id_seq TO med_buddy_app;

-- The portable backend role uses explicit data policies and requires no BYPASSRLS.
-- The migration ledger retains the separate SELECT policy and column grants above.
CREATE POLICY arbormed_backend_data ON public.admin_audit_log TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.analytics_snapshots TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.avatar_err_logs TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.cohort_members TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.cohorts TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.consultation_notes TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.ecg_diagnoses TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.friendships TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.items TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.notifications TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.password_resets TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.pending_registrations TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.question_performance TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.question_reports TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.quiz_sessions TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.quotes TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.refresh_tokens TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.room_likes TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.security_audits TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.topics TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.user_activity TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.user_claimed_quests TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.user_items TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.user_mastery TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.user_question_progress TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.user_rooms TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.user_topic_progress TO med_buddy_app USING (true) WITH CHECK (true);
CREATE POLICY arbormed_backend_data ON public.users TO med_buddy_app USING (true) WITH CHECK (true);

SET LOCAL search_path TO public, pg_catalog;
