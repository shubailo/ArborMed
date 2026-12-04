const gradeableQuestion = require('./gradeableQuestion');
const { optionSource } = require('./choiceOptions');
const { decodeStoredAnswer } = require('./storedAnswer');
const splitPair = require('./splitPair');

const languages = ['en', 'hu'];
const hasText = value => typeof value === 'string' && value.trim().length > 0;
const localized = (value, language) => typeof value === 'string'
    ? language === 'en' && hasText(value)
    : hasText(value?.[language]);

function includesLanguage(question, type, language) {
    const content = decodeStoredAnswer(question.content) ?? {};
    const prompt = lang => hasText(question[`question_text_${lang}`]) ||
        localized(content.question_text, lang) || localized(question.text, lang);
    if (type === 'relation_analysis') {
        const first = content.statement1 ?? content.statement_1;
        const second = content.statement2 ?? content.statement_2;
        return languages.some(lang => localized(first, lang) || localized(second, lang))
            ? localized(first, language) && localized(second, language)
            : prompt(language);
    }
    if (type === 'matching') {
        if (languages.some(prompt) && !prompt(language)) return false;
        if (Array.isArray(content.pairs) && content.pairs.length) {
            return content.pairs.every(pair => ['left', 'right'].every(side => localized(pair?.[side], language)));
        }
        const options = decodeStoredAnswer(question.options);
        if (language === 'hu' && options?.hu?.length !== options?.en?.length) return false;
        const rows = Array.isArray(options) && language === 'en' ? options : options?.[language];
        return Array.isArray(rows) && rows.length >= 2 && rows.every(row => splitPair(row) != null);
    }
    if (!prompt(language)) return false;
    if (type === 'true_false') return true;
    if (!['single_choice', 'multiple_choice'].includes(type)) return false;
    const source = optionSource(question);
    const rows = Array.isArray(source) ? source : source?.[language];
    const other = source?.[language === 'en' ? 'hu' : 'en'];
    if (Array.isArray(rows) && Array.isArray(other) && rows.length < other.length) return false;
    return Array.isArray(rows) && rows.length >= 2 && rows.every(row => Array.isArray(source)
        ? localized(row, language)
        : hasText(typeof row === 'string' ? row : row?.[language] ?? row?.label ?? row?.text));
}

function questionContentCoverage(question) {
    const gradeable = gradeableQuestion({ ...question, active: true });
    const declared = gradeable?.question_type ?? question.question_type ?? question.type ?? 'single_choice';
    const type = declared === 'case_study' ? 'single_choice'
        : declared === 'relational_analysis' ? 'relation_analysis' : declared;
    return {
        gradeable: Boolean(gradeable),
        missingTranslation: languages.filter(lang => !includesLanguage(question, type, lang)),
        missingExplanation: languages.filter(lang => !hasText(question[`explanation_${lang}`])),
    };
}

module.exports = questionContentCoverage;
