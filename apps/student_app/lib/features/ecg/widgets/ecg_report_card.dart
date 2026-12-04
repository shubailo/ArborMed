import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:arbor_med/features/analytics/models/ecg_case.dart';
import 'package:arbor_med/features/analytics/models/ecg_diagnosis.dart';
import '../../../generated/l10n/app_localizations.dart';
import '../../../services/admin_question_provider.dart';
import '../../../theme/cozy_theme.dart';
import 'ecg_labels.dart';

class ECGReportCard extends StatelessWidget {
  final Map<String, dynamic>? feedbackReport;
  final ECGCase? currentCase;
  final Set<String> interactedSections;
  final bool reviewRecommended;
  final VoidCallback onNextCase;

  const ECGReportCard({
    super.key,
    required this.feedbackReport,
    required this.currentCase,
    required this.interactedSections,
    this.reviewRecommended = false,
    required this.onNextCase,
  });

  Map<String, dynamic> _ensureMap(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    return {};
  }

  String _diagnosisLabel(ECGDiagnosis diagnosis, bool isHu) {
    final name = isHu && diagnosis.nameHu.isNotEmpty
        ? diagnosis.nameHu
        : diagnosis.nameEn;
    return '${diagnosis.code} - $name';
  }

  @override
  Widget build(BuildContext context) {
    if (currentCase == null) return const SizedBox.shrink();

    final isHu = Localizations.localeOf(context).languageCode == 'hu';
    final strings = AppLocalizations.of(context)!;
    final feedback = feedbackReport ?? {};
    final isCorrect = feedback['isCorrect'] == true;
    final score = int.tryParse(feedback['score']?.toString() ?? '1') ?? 1;
    final time = int.tryParse(feedback['time']?.toString() ?? '0') ?? 0;
    final correctDxId =
        int.tryParse(feedback['correctDiagnosisId']?.toString() ?? '0') ?? 0;
    final primaryCorrect = feedback['primary_dx_correct'] == true;
    final Map<String, dynamic> detailed = _ensureMap(feedback['detailed']);
    final findings = detailed.entries.where((entry) => entry.value is Map);
    final missed =
        findings.where((entry) => entry.value['isCorrect'] != true).toList();
    final secondaryCorrect = feedback['secondaryDxCorrect'] == true;
    final selectedSecondary =
        (feedback['selectedSecondaryDiagnoses'] as List? ?? const [])
            .whereType<int>()
            .toSet();
    final expectedSecondary = currentCase!.secondaryDiagnosesIds.toSet();

    final stats = Provider.of<AdminQuestionProvider>(context, listen: false);
    final diagnoses = {for (final item in stats.ecgDiagnoses) item.id: item};
    final selectedDiagnosis = diagnoses[feedback['selectedDiagnosisId']];

    String diagnosisLabel(int id) {
      final item = diagnoses[id];
      return item == null
          ? strings.ecgUnknownDiagnosis(id)
          : _diagnosisLabel(item, isHu);
    }

    final palette = CozyTheme.of(context);

    return Scaffold(
      backgroundColor: palette.background,
      appBar: AppBar(
        backgroundColor: palette.surface,
        elevation: 0,
        leading: IconButton(
          tooltip: strings.close,
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          isHu ? "Eset Értékelése" : "Case Review",
          style: TextStyle(
            color: palette.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        centerTitle: true,
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(24, 8, 24, 16),
        child: FilledButton.icon(
          style: FilledButton.styleFrom(
              backgroundColor: palette.primaryContainer,
              foregroundColor: palette.textPrimary),
          onPressed: onNextCase,
          icon: Icon(reviewRecommended ? Icons.replay : Icons.arrow_forward),
          label: Text(reviewRecommended
              ? strings.ecgRetryCase
              : strings.ecgStartNextCase),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: primaryCorrect
                  ? palette.success.withValues(alpha: 0.1)
                  : palette.error.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: primaryCorrect
                    ? palette.success.withValues(alpha: 0.3)
                    : palette.error.withValues(alpha: 0.3),
              ),
            ),
            child: Column(
              children: [
                Text(
                  primaryCorrect
                      ? (isHu
                          ? "Helyes elsődleges diagnózis"
                          : "Correct Primary Diagnosis")
                      : (isHu
                          ? "Helytelen elsődleges diagnózis"
                          : "Incorrect Primary Diagnosis"),
                  style: TextStyle(
                    fontSize: 12,
                    color: primaryCorrect ? palette.success : palette.error,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  primaryCorrect
                      ? diagnosisLabel(correctDxId)
                      : strings.ecgReferenceDiagnosis(diagnosisLabel(correctDxId)),
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: palette.textPrimary,
                  ),
                  textAlign: TextAlign.center,
                ),
                if (!primaryCorrect)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      selectedDiagnosis == null
                          ? strings.ecgDifferentDiagnosis
                          : strings.ecgSelectedDiagnosis(
                              _diagnosisLabel(selectedDiagnosis, isHu)),
                      style: TextStyle(color: palette.error, fontSize: 13),
                    ),
                  ),
              ],
            ),
          ),

          const SizedBox(height: 20),

          if (feedback['diagnosisImproved'] == true) ...[
            Text(strings.ecgDiagnosisImproved,
                style: TextStyle(
                    color: palette.textPrimary, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
          ],
          if (expectedSecondary.isNotEmpty || selectedSecondary.isNotEmpty) ...[
            Text(
              secondaryCorrect
                  ? strings.ecgSecondaryCorrect
                  : strings.ecgSecondaryIncorrect,
              style: TextStyle(
                  color: palette.textPrimary, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            if (secondaryCorrect)
              for (final id in expectedSecondary)
                Text(diagnosisLabel(id))
            else ...[
              for (final id in expectedSecondary.difference(selectedSecondary))
                Text(strings.ecgMissingSecondary(diagnosisLabel(id))),
              for (final id in selectedSecondary.difference(expectedSecondary))
                Text(strings.ecgExtraSecondary(diagnosisLabel(id))),
            ],
            const SizedBox(height: 16),
          ],
          if (findings.isNotEmpty)
            Text(
                strings.ecgFindingsCorrect(
                    findings.length - missed.length, findings.length),
                style: TextStyle(
                    color: palette.textPrimary, fontWeight: FontWeight.bold))
          else
            Text(strings.ecgNoFindingsComparison,
                style: TextStyle(color: palette.textPrimary)),
          if (missed.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(strings.ecgFindingsToReview,
                style: TextStyle(color: palette.textPrimary)),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                for (final item in missed)
                  Text('• ${ecgFindingLabel(item.key,
                      item.value['title']?.toString() ?? item.key, isHu)}'),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Text(
              reviewRecommended
                  ? strings.ecgReviewRecommended
                  : strings.ecgNextRecommended,
              style: TextStyle(color: palette.textPrimary)),
          const SizedBox(height: 32),

          // Detailed Comparison Table
          if (findings.isNotEmpty) ...[
            Text(
              isHu ? "Lépésről lépésre elemzés" : "Step-by-Step Analysis",
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: palette.textPrimary,
              ),
            ),
            const SizedBox(height: 16),
            Container(
              decoration: BoxDecoration(
                border: Border.all(
                  color: palette.textSecondary.withValues(alpha: 0.1),
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                children: [
                  // Table Header
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: palette.surface.withValues(alpha: 0.5),
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(12),
                        topRight: Radius.circular(12),
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: Text(
                            isHu ? "Értelmezési lépés" : "Interpretation Step",
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                              color: palette.textSecondary,
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(
                            isHu ? "A te válaszod" : "Your Input",
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                              color: palette.textSecondary,
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(
                            isHu ? "Szakértői lelet" : "Expert Findings",
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                              color: palette.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  // Comparison Rows
                  ...detailed.entries.map((e) {
                    final data = e.value;
                    if (data is! Map) return const SizedBox.shrink();

                    final isMatch = data['isCorrect'] == true;
                    final rawTitle = data['title']?.toString() ?? 'Unknown';
                    final rawUser = data['user']?.toString() ?? 'N/A';
                    final rawStandard = data['standard']?.toString() ?? 'N/A';

                    return Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 12,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: Text(
                                  ecgFindingLabel(e.key, rawTitle, isHu),
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                    color: palette.textPrimary,
                                  ),
                                ),
                              ),
                              Expanded(
                                flex: 2,
                                child: Text(
                                  ecgOptionLabel(rawUser, isHu),
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: isMatch
                                        ? palette.success
                                        : palette.error,
                                  ),
                                ),
                              ),
                              Expanded(
                                flex: 2,
                                child: Text(
                                  ecgOptionLabel(rawStandard, isHu),
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: palette.textSecondary,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Divider(height: 1),
                      ],
                    );
                  }),
                ],
              ),
            ),
            const SizedBox(height: 32),
          ],

          // Management (If correct)
          if (isCorrect &&
              currentCase?.findings != null &&
              currentCase!.findings['management'] != null) ...[
            Builder(
              builder: (context) {
                final management = currentCase!.findings['management'];
                if (management is! Map) return const SizedBox.shrink();

                final rawUrgency =
                    management['urgency']?.toString() ?? 'Routine';
                final urgencyDisplay = ecgOptionLabel(rawUrgency, isHu);

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isHu ? "Klinikai teendők" : "Clinical Management",
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: palette.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: palette.warning.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: palette.warning.withValues(alpha: 0.3),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.emergency,
                                color: palette.warning,
                                size: 20,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                isHu
                                    ? "Sürgősség: $urgencyDisplay"
                                    : "Urgency: $rawUrgency",
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: palette.textPrimary,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            management['notes']?.toString() ??
                                (isHu
                                    ? "Nincsenek megadva klinikai megjegyzések."
                                    : "No management notes provided."),
                            style: TextStyle(
                              fontSize: 14,
                              color: palette.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 32),
                  ],
                );
              },
            ),
          ],

          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(strings.ecgPracticeScore(score),
                  style: TextStyle(
                      color: palette.textPrimary, fontWeight: FontWeight.bold)),
              ExcludeSemantics(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var index = 0; index < 5; index++)
                      Icon(
                        index < score ? Icons.star : Icons.star_border,
                        color: palette.textSecondary,
                        size: 16,
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(strings.ecgPracticeScoreCriteria,
              style: TextStyle(color: palette.textSecondary)),
          Text(strings.ecgPracticeTime(time),
              style: TextStyle(color: palette.textSecondary)),
          if (interactedSections.length < 4)
            Text(strings.ecgStepsSkipped,
                style: TextStyle(color: palette.textSecondary)),
          const SizedBox(height: 48),
        ],
      ),
    );
  }
}
