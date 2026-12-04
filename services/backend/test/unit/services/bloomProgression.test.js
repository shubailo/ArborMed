jest.mock('../../../src/config/db', () => ({}));

const { gradeProgress, bilingualQuestion } = require('../../../src/services/bloomProgression');

const state = (currentLevel, points, wrongStreak, highestLevel = currentLevel) => ({
  currentLevel, points, wrongStreak, highestLevel,
});

test.each([
  [state(1, 2, 1), false, true, state(1, 0, 2), null],
  [state(1, 1, 3), false, true, state(1, 0, 4), null],
  [state(2, 11, 2), true, true, state(2, 12, 0), null],
  [state(2, 5, 2), false, true, state(1, 0, 0, 2), 'DEMOTION'],
  [state(3, 19, 2), true, true, state(4, 0, 0), 'PROMOTION'],
  [state(3, 19, 0), true, false, state(3, 20, 0), null],
  [state(3, 20, 0), true, false, state(3, 21, 0), null],
  [state(4, 20, 0), true, true, state(4, 21, 0), null],
  [state(2, 19, 0, 4), true, true, state(3, 0, 0, 4), 'PROMOTION'],
])('scores the next eligible answer from %j', (progress, correct, hasHigherMaterial, result, event) => {
  expect(gradeProgress(progress, correct, hasHigherMaterial)).toEqual({ ...result, event });
});

test('requires a valid key and explicit bilingual prompts and choices', () => {
  const question = { question_type: 'single_choice', question_text_en: 'Colour?', question_text_hu: 'Melyik szín?',
    correct_answer: 'Red', options: { en: ['Red','Blue'], hu: ['Piros','Kék'] } };
  expect(bilingualQuestion(question)).not.toBeNull();
  expect(bilingualQuestion({ ...question, options: { en: ['Red', 'Blue'], hu: 'paint' } })).toBeNull();
  expect(bilingualQuestion({ ...question, options: { en: ['Red', 'Blue'], hu: ['Piros'] } })).toBeNull();
  expect(bilingualQuestion({ ...question, correct_answer: 'Missing' })).toBeNull();
  expect(bilingualQuestion({ ...question, question_text_hu: ' ' })).toBeNull();
  expect(bilingualQuestion({ ...question, active: false })).toBeNull();
});
