-- Store participant-relative scores only when the game settlement closes the wager.
ALTER TABLE duel_wagers ADD COLUMN final_scores jsonb;

ALTER TABLE duel_wagers ADD CONSTRAINT duel_wagers_final_scores_shape CHECK (
    final_scores IS NULL OR (
        closed_at IS NOT NULL AND match_id IS NOT NULL
        AND jsonb_typeof(final_scores) = 'object'
        AND final_scores ?& ARRAY['myScore', 'opScore']
        AND final_scores - 'myScore' - 'opScore' = '{}'::jsonb
        AND jsonb_typeof(final_scores -> 'myScore') = 'number'
        AND jsonb_typeof(final_scores -> 'opScore') = 'number'
        AND final_scores ->> 'myScore' ~ '^(0|[1-9][0-9]*)$'
        AND final_scores ->> 'opScore' ~ '^(0|[1-9][0-9]*)$'
    )
) NOT VALID;
