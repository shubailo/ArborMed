UPDATE questions q
SET metadata = COALESCE(q.metadata, '{}'::jsonb) || jsonb_build_object(
    'review_concept', jsonb_build_object('en', item.concept_en, 'hu', item.concept_hu)
)
FROM topics t
JOIN (VALUES
    ('cardiovascular-system-conduction', 'What happens to atrial impulses in complete atrioventricular block?',
        'AV dissociation in complete heart block', 'az AV-disszociációt teljes AV-blokkban'),
    ('cardiovascular-system-conduction', 'Which pattern fits first-degree AV block?',
        'the PR interval in first-degree AV block', 'a PR-intervallumot elsőfokú AV-blokkban'),
    ('cardiovascular-system-conduction', 'Which ECG finding shows that some atrial impulses fail to reach the ventricles?',
        'non-conducted P waves', 'a le nem vezetett P-hullámok felismerését'),
    ('cardiovascular-system-heart-failure', 'What does left ventricular ejection fraction measure?',
        'how stroke volume and end-diastolic volume determine ejection fraction',
        'a verőtérfogat, a végdiasztolés térfogat és az ejekciós frakció összefüggését'),
    ('cardiovascular-system-heart-failure', 'Can heart failure occur with a preserved left ventricular ejection fraction?',
        'heart failure with preserved ejection fraction', 'a megtartott ejekciós frakciójú szívelégtelenséget'),
    ('cardiovascular-system-heart-failure', 'What does cardiac output measure?',
        'how heart rate and stroke volume determine cardiac output', 'a szívfrekvencia, a verőtérfogat és a perctérfogat összefüggését')
) AS item(topic_slug, prompt, concept_en, concept_hu) ON item.topic_slug = t.slug
WHERE q.topic_id = t.id AND q.question_text_en = item.prompt;
