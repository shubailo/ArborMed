import 'package:flutter/material.dart';

import '../../../generated/l10n/app_localizations.dart';
import '../../../theme/cozy_theme.dart';
import '../../../widgets/cozy/cozy_panel.dart';
import '../models/quiz_learning_path.dart';
import 'questions/question_renderer_registry.dart';
import 'questions/report_issue_dialog.dart';

class QuizPracticeSummary extends StatelessWidget {
  const QuizPracticeSummary({
    super.key,
    required this.topic,
    required this.attempts,
    required this.isReview,
    required this.recommendationLoading,
    required this.recommendation,
    required this.confirmedLevel,
    required this.onContinue,
    required this.onClose,
    required this.onEcg,
    required this.onReport,
  });

  final String topic;
  final Iterable<QuizPracticeAttempt> attempts;
  final bool isReview;
  final bool recommendationLoading;
  final QuizContinuation? recommendation;
  final int? confirmedLevel;
  final ValueChanged<List<int>> onContinue;
  final VoidCallback onClose;
  final ValueChanged<int> onEcg;
  final Future<void> Function(Map<String, dynamic> question, String language,
      String reason, String description) onReport;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final counts = <QuizAttemptResult, int>{};
    final latest = <int, QuizPracticeAttempt>{};
    for (final attempt in attempts) {
      counts.update(attempt.result, (value) => value + 1, ifAbsent: () => 1);
      if (attempt.result == QuizAttemptResult.correct ||
          attempt.result == QuizAttemptResult.incorrect) {
        latest[attempt.question['id'] as int] = attempt;
      }
    }
    final correct = counts[QuizAttemptResult.correct] ?? 0;
    final incorrect = counts[QuizAttemptResult.incorrect] ?? 0;
    final pending = counts[QuizAttemptResult.pending] ?? 0;
    final rejected = counts[QuizAttemptResult.rejected] ?? 0;
    final missed = latest.entries
        .where((entry) => entry.value.result == QuizAttemptResult.incorrect)
        .toList();
    final missedIds = missed.map((entry) => entry.key).toSet();
    final bloom = recommendation?.bloomProgress;
    final bloomLevel = bloom?.currentLevel ?? confirmedLevel;
    final reviewIds = bloom?.reviewQuestionIds ?? const <int>[];
    final resume = isReview && bloom?.focusSlug != null &&
        bloom?.exhausted == false && bloom?.waitingForHigher == false && bloom?.pendingPromotion == false;
    final recommendedIds = recommendation?.questionIds ?? missedIds.toList();
    final levelChanged = bloom?.transition == 'PROMOTION' || bloom?.transition == 'DEMOTION';
    final useMissedQuestions = bloom == null || (!resume && !isReview && !levelChanged && reviewIds.isEmpty);
    final nextIds = useMissedQuestions ? recommendedIds : resume ? const <int>[] : reviewIds;
    final language = Localizations.localeOf(context).languageCode;
    final recommendedName = recommendation?.name(language);
    final recommendedCount = recommendation?.missedCount ?? 0;
    final ecgCaseId = recommendation?.ecgCaseId;
    final theme = Theme.of(context);
    final palette = CozyTheme.of(context);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(20),
          children: [
            CozyPanel(
              title: strings.quizPracticeResults,
              variant: CozyPanelVariant.cream,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(bloom?.rootName(language) ?? topic, style: theme.textTheme.titleLarge),
                  if (bloomLevel != null) ...[
                    const SizedBox(height: 8),
                    Text(strings.quizBloomCurrentLevel(bloomLevel)),
                  ],
                  const SizedBox(height: 12),
                  Semantics(
                    liveRegion: true,
                    child: Wrap(
                      spacing: 16,
                      runSpacing: 4,
                      children: [
                        Text(isReview
                            ? strings.quizReviewPracticeCorrect(correct)
                            : strings.quizPracticeCorrect(correct)),
                        Text(strings.quizPracticeIncorrect(incorrect)),
                        if (pending > 0)
                          Text(strings.quizPracticePending(pending)),
                        if (rejected > 0)
                          Text(strings.quizPracticeRejected(rejected)),
                      ],
                    ),
                  ),
                  if (missed.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    Text(
                        missedIds.every(nextIds.contains)
                            ? strings.quizQuestionsToReview
                            : strings.quizPracticeMissedThisRound,
                        style: theme.textTheme.titleMedium),
                    for (final entry in missed)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(_prompt(context, entry.value, strings)),
                      ),
                  ],
                  if (useMissedQuestions && nextIds.any((id) => !missedIds.contains(id))) ...[
                    const SizedBox(height: 12),
                    Text(strings.quizEarlierQuestionsToReview),
                  ],
                  if (useMissedQuestions && recommendedName != null && recommendedCount > 0) ...[
                    const SizedBox(height: 12),
                    Text(strings.quizRecommendationReason(
                        recommendedName, recommendedCount)),
                  ],
                  if (bloom != null) ...[
                    const SizedBox(height: 12),
                    if (bloom.transition == 'PROMOTION') Text(strings.quizBloomPromoted),
                    if (bloom.transition == 'DEMOTION') Text(strings.quizBloomDemoted),
                    if (bloom.focusSlug != null) Text(strings.quizBloomFoundationReason(bloom.name(language))),
                    if (bloom.focusSlug != null && !bloom.hasFoundation) Text(strings.quizBloomFoundationUnavailable),
                    if (bloom.pendingPromotion) Text(strings.quizBloomHigherReady)
                    else if (bloom.waitingForHigher) Text(strings.quizBloomHigherUnavailable)
                    else if (bloom.exhausted) Text(strings.quizBloomExhausted),
                  ],
                  if (ecgCaseId != null && recommendedName != null) ...[
                    const SizedBox(height: 16),
                    Text(strings.quizRelatedEcgReason(recommendedName)),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      onPressed: () => onEcg(ecgCaseId),
                      icon: const Icon(Icons.monitor_heart_outlined),
                      label: Text(strings.quizStartRelatedEcg),
                    ),
                  ],
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: palette.primaryContainer,
                      foregroundColor: palette.textPrimary,
                    ),
                    onPressed: recommendationLoading
                        ? null
                        : () => onContinue(nextIds),
                    icon: Icon(
                        nextIds.isEmpty ? Icons.arrow_forward : Icons.replay),
                    label: Text(recommendationLoading
                        ? strings.quizCheckingRecommendation
                        : useMissedQuestions && nextIds.isNotEmpty
                            ? strings.quizRetryMissedQuestions
                        : bloom != null && nextIds.isEmpty
                            ? strings.quizBloomResumeAssessment
                        : bloom?.hasFoundation == true
                            ? strings.quizBloomStartFoundation
                        : bloom != null
                            ? strings.quizBloomStartReview
                        : nextIds.isEmpty
                            ? strings.quizContinueTopicPractice
                            : strings.quizRetryMissedQuestions),
                  ),
                  if (resume && reviewIds.isNotEmpty)
                    TextButton(
                      onPressed: () => onContinue(reviewIds),
                      child: Text(bloom?.hasFoundation == true ? strings.quizBloomStartFoundation : strings.quizBloomStartReview),
                    ),
                  if (latest.isNotEmpty)
                    TextButton.icon(
                      onPressed: () => _reportFromSummary(context, latest.values, strings),
                      icon: const Icon(Icons.flag_outlined, size: 18),
                      label: Text(strings.quizReportIssue),
                    ),
                  TextButton(
                      style: TextButton.styleFrom(
                          foregroundColor: palette.textPrimary),
                      onPressed: onClose,
                      child: Text(strings.quizReturnToRoom)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _reportFromSummary(BuildContext context,
      Iterable<QuizPracticeAttempt> answered, AppLocalizations strings) async {
    final selected = answered.length == 1 ? answered.single : await showDialog<QuizPracticeAttempt>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(strings.quizReportIssue),
        children: [
          for (final attempt in answered)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, attempt),
              child: Text(_prompt(context, attempt, strings)),
            ),
        ],
      ),
    );
    if (selected == null || !context.mounted) return;
    await showQuestionReport(context, (language, reason, description) =>
      onReport(selected.question, language, reason, description));
  }

  String _prompt(BuildContext context, QuizPracticeAttempt attempt,
      AppLocalizations strings) {
    final renderer = QuestionRendererRegistry.getRenderer(
      attempt.question['question_type'] ?? 'single_choice',
    );
    final prompt = renderer?.getLocalizedText(context, attempt.question);
    return prompt == null || prompt.isEmpty
        ? strings.quizPracticeQuestionNumber(attempt.number)
        : prompt;
  }
}
