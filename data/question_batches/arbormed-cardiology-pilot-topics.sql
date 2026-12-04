INSERT INTO topics (name_en, name_hu, slug, parent_id, nexus_metadata)
SELECT item.name_en, item.name_hu, item.slug, parent.id, item.metadata::jsonb
FROM topics parent
CROSS JOIN (VALUES
    ('Cardiac conduction', 'A szív ingerületvezetése', 'cardiovascular-system-conduction',
        '{"practice_ecg_code":"AVB_3"}'),
    ('Heart failure', 'Szívelégtelenség', 'cardiovascular-system-heart-failure', '{}')
) AS item(name_en, name_hu, slug, metadata)
WHERE parent.slug = 'cardiovascular-system'
ON CONFLICT (slug) DO UPDATE
SET nexus_metadata = COALESCE(topics.nexus_metadata, '{}'::jsonb) || EXCLUDED.nexus_metadata
WHERE topics.parent_id = EXCLUDED.parent_id;
