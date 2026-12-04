import 'package:flutter/material.dart';

import '../../../core/models/admin_question.dart';
import '../../../features/analytics/models/report.dart';
import '../../../generated/l10n/app_localizations.dart';
import 'question_preview_card.dart';

class ReportQuestionPreview extends StatelessWidget {
  const ReportQuestionPreview({super.key, required this.report, required this.current});

  final Report report;
  final AdminQuestion current;

  @override
  Widget build(BuildContext context) {
    final labels = AppLocalizations.of(context)!;
    return DefaultTabController(
      length: 2,
      initialIndex: report.language == 'hu' ? 1 : 0,
      child: AlertDialog(
        title: Text(labels.adminReportCompare),
        content: SizedBox(
          width: 820,
          height: 530,
          child: Column(
            children: [
              const TabBar(tabs: [Tab(text: 'English'), Tab(text: 'Magyar')]),
              Expanded(
                child: TabBarView(children: [
                  for (final language in ['en', 'hu'])
                    _preview(language, labels),
                ]),
              ),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(labels.close))],
      ),
    );
  }

  Widget _preview(String language, AppLocalizations labels) {
    final reported = report.reportedQuestion;
    final savedRevision = current.contentRevision;
    return LayoutBuilder(builder: (context, constraints) {
      final cards = [
        if (reported != null && report.questionRevision != null)
          _card(labels.adminReportOriginalVersion(report.questionRevision!), reported, language)
        else
          Padding(padding: const EdgeInsets.all(12), child: Text(labels.adminReportVersionUnavailable)),
        _card(savedRevision == null ? labels.adminReportCurrentQuestion
            : labels.adminReportCurrentVersion(savedRevision), current, language),
      ];
      if (constraints.maxWidth >= 640) {
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final card in cards) Expanded(child: card),
        ]);
      }
      return ListView(children: cards);
    });
  }

  Widget _card(String title, AdminQuestion question, String language) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.fromLTRB(12, 12, 12, 0), child: Text(title)),
          SizedBox(
            height: 320,
            child: QuestionPreviewCard(question: question, language: language, showSolution: true),
          ),
        ],
      );
}
