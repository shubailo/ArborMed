ALTER TABLE user_topic_progress
    ADD COLUMN bloom_visit integer CHECK (bloom_visit >= 0),
    ADD COLUMN bloom_transition text CHECK (bloom_transition IN ('PROMOTION', 'DEMOTION')),
    ADD COLUMN bloom_focus_slug text;

ALTER TABLE responses
    ADD COLUMN bloom_visit integer CHECK (bloom_visit >= 0),
    ADD COLUMN bloom_topic_slug text,
    ADD CONSTRAINT responses_bloom_scope CHECK ((bloom_visit IS NULL) = (bloom_topic_slug IS NULL));

-- Historical and review responses remain outside the progression ledger.
CREATE UNIQUE INDEX responses_bloom_evidence
    ON responses (user_id, bloom_topic_slug, bloom_visit, question_id)
    WHERE bloom_visit IS NOT NULL;
