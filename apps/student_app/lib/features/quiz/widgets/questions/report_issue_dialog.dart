import 'package:flutter/material.dart';

import '../../../../generated/l10n/app_localizations.dart';

typedef SubmitQuestionReport = Future<void> Function(
    String language, String reason, String description);

String questionReportReason(AppLocalizations labels, String reason) => switch (reason) {
      'translation' => labels.quizReportTranslation,
      'wrong_answer' || 'incorrect_answer' => labels.quizReportWrongAnswer,
      'missing_explanation' => labels.quizReportMissingExplanation,
      'confusing' => labels.quizReportConfusing,
      'typo' => labels.quizReportTypo,
      'technical' => labels.quizReportTechnical,
      'other' => labels.quizReportOther,
      _ => reason,
    };

Future<void> showQuestionReport(BuildContext context, SubmitQuestionReport onSubmit) async {
  final labels = AppLocalizations.of(context)!;
  final language = Localizations.localeOf(context).languageCode;
  final reported = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ReportIssueDialog(
      onSubmit: (reason, description) => onSubmit(language, reason, description),
    ),
  );
  if (reported == true && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(labels.quizReportSent)));
  }
}

class ReportIssueButton extends StatelessWidget {
  const ReportIssueButton({super.key, required this.onSubmit});

  final SubmitQuestionReport onSubmit;

  @override
  Widget build(BuildContext context) {
    final labels = AppLocalizations.of(context)!;
    return TextButton.icon(
      icon: const Icon(Icons.flag_outlined, size: 18),
      label: Text(labels.quizReportIssue),
      onPressed: () => showQuestionReport(context, onSubmit),
    );
  }
}

class ReportIssueDialog extends StatefulWidget {
  const ReportIssueDialog({super.key, required this.onSubmit});

  final Future<void> Function(String reason, String description) onSubmit;

  @override
  State<ReportIssueDialog> createState() => _ReportIssueDialogState();
}

class _ReportIssueDialogState extends State<ReportIssueDialog> {
  static const _reasons = [
    'translation', 'wrong_answer', 'missing_explanation', 'confusing',
    'typo', 'technical', 'other',
  ];

  final _description = TextEditingController();
  String? _reason;
  bool _submitting = false;
  bool _failed = false;

  @override
  void dispose() {
    _description.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final reason = _reason;
    if (reason == null || _submitting) return;
    setState(() {
      _submitting = true;
      _failed = false;
    });
    try {
      await widget.onSubmit(reason, _description.text.trim());
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = AppLocalizations.of(context)!;
    return PopScope(
      canPop: !_submitting,
      child: AlertDialog(
        title: Text(labels.quizReportIssue),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: _reason,
                isExpanded: true,
                decoration: InputDecoration(labelText: labels.quizReportReason),
                items: [
                  for (final reason in _reasons)
                    DropdownMenuItem(value: reason, child: Text(questionReportReason(labels, reason))),
                ],
                onChanged: _submitting ? null : (value) => setState(() => _reason = value),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _description,
                enabled: !_submitting,
                decoration: InputDecoration(labelText: labels.quizReportDescription),
                maxLines: 3,
              ),
              if (_failed) ...[
                const SizedBox(height: 12),
                Semantics(liveRegion: true, child: Text(labels.quizReportFailed)),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _submitting ? null : () => Navigator.pop(context),
            child: Text(labels.cancel),
          ),
          FilledButton(
            onPressed: _reason == null || _submitting ? null : _submit,
            child: _submitting
                ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(labels.quizReportSend),
          ),
        ],
      ),
    );
  }
}
