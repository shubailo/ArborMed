BEGIN;

UPDATE topics SET nexus_metadata = COALESCE(nexus_metadata, '{}'::jsonb) || '{"bloom_progression":true}'::jsonb
WHERE slug = 'renal-system';

INSERT INTO topics (name_en, name_hu, slug, parent_id)
SELECT item.name_en, item.name_hu, item.slug, root.id
FROM topics root
CROSS JOIN (VALUES
    ('Glomerular filtration', 'Glomeruláris filtráció', 'renal-system-filtration'),
    ('Tubular transport and water balance', 'Tubuláris transzport és vízháztartás', 'renal-system-transport'),
    ('Urine findings and kidney function', 'Vizeletlelet és vesefunkció', 'renal-system-findings')
) AS item(name_en, name_hu, slug)
WHERE root.slug = 'renal-system'
ON CONFLICT (slug) DO NOTHING;

-- Preserve IDs and student history when giving the original questions a subtopic.
UPDATE questions q SET topic_id = child.id
FROM topics root JOIN topics child ON child.parent_id = root.id
JOIN (VALUES
    ('filtration', 'What is the normal glomerular filtration rate (GFR) in a healthy adult?'),
    ('filtration', 'What is the normal filtration fraction (FF) of the kidney?'),
    ('transport', 'In which nephron segment and cell type does aldosterone exert its PRIMARY sodium-retaining effect?'),
    ('transport', 'Which receptor mediates ADH''s water-reabsorbing effect in the collecting duct, and what is its second messenger?'),
    ('findings', 'What is the maximum normal total urinary protein excretion in a healthy adult?'),
    ('findings', 'Which cast type in urinary sediment is pathognomonic for acute tubular necrosis (ATN)?'),
    ('findings', 'What is the correct formula for the Fractional Excretion of Sodium (FE-Na)?')
) AS item(subtopic, prompt) ON child.slug = 'renal-system-' || item.subtopic
WHERE root.slug = 'renal-system' AND q.topic_id = root.id AND q.question_text_en = item.prompt;

UPDATE questions q
SET question_text_en = 'Which urinary cast most strongly suggests acute tubular injury?',
    question_text_hu = 'Melyik vizeletcilinder utal leginkább akut tubuláris károsodásra?',
    explanation_en = 'Muddy brown granular casts support acute tubular injury. Interpret the sediment together with the clinical course.',
    explanation_hu = 'A sárosbarna granuláris cilinderek akut tubuláris károsodásra utalnak. Az üledéket a klinikai lefolyással együtt értékeld.'
FROM topics t WHERE q.topic_id = t.id AND t.slug = 'renal-system-findings'
AND q.question_text_en = 'Which cast type in urinary sediment is pathognomonic for acute tubular necrosis (ATN)?';

UPDATE questions q
SET explanation_en = 'Total urinary protein excretion is normally below 150 mg/day in adults. Total protein and albumin are different measurements.',
    explanation_hu = 'Felnőttben a vizelet összfehérje-ürítése normálisan 150 mg/nap alatti. Az összfehérje és az albumin két külön mérőszám.'
FROM topics t WHERE q.topic_id = t.id AND t.slug = 'renal-system-findings'
AND q.question_text_en = 'What is the maximum normal total urinary protein excretion in a healthy adult?';

UPDATE questions q
SET explanation_en = 'Divide sodium clearance by creatinine clearance and multiply by 100. Diuretics can change the result, so interpret it with the clinical and urine findings.',
    explanation_hu = 'Oszd el a nátriumclearance-t a kreatininclearance-szel, és szorozd százzal. A vízhajtók módosíthatják az eredményt, ezért a klinikai képpel és a vizeletlelettel együtt értékeld.'
FROM topics t WHERE q.topic_id = t.id AND t.slug = 'renal-system-findings'
AND q.question_text_en = 'What is the correct formula for the Fractional Excretion of Sodium (FE-Na)?';

COMMIT;
