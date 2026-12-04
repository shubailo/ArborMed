import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../../../generated/l10n/app_localizations.dart';
import '../../../../theme/cozy_theme.dart';
import 'admin_timestamp.dart';
import '../../../services/admin_question_provider.dart';
import '../../../features/quiz/providers/topic_provider.dart';
import '../../../features/quiz/widgets/questions/report_issue_dialog.dart';
import 'package:arbor_med/features/analytics/models/report.dart';
import 'question_editor_dialog.dart';
import 'report_question_preview.dart';

class ReportsDialog extends StatefulWidget {
  final int questionId;
  final VoidCallback? onChanged;

  const ReportsDialog({super.key, required this.questionId, this.onChanged});

  @override
  State<ReportsDialog> createState() => _ReportsDialogState();
}

class _ReportsDialogState extends State<ReportsDialog> {
  final _saving = <int>{};
  bool _openingQuestion = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Provider.of<AdminQuestionProvider>(
        context,
        listen: false,
      ).fetchReports(widget.questionId);
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = CozyTheme.of(context);
    final labels = AppLocalizations.of(context)!;

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      backgroundColor: palette.surface,
      child: Container(
        width: 600,
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                    child: Text(
                  labels.adminQuestionReports,
                  style: GoogleFonts.quicksand(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    color: palette.textPrimary,
                  ),
                )),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: Icon(Icons.close, color: palette.textSecondary),
                  tooltip: labels.close,
                ),
              ],
            ),
            const SizedBox(height: 24),
            Flexible(child: Consumer<AdminQuestionProvider>(
              builder: (context, stats, child) {
                if (stats.reportsLoading ||
                    stats.reportsQuestionId != widget.questionId) {
                  return const Padding(
                      padding: EdgeInsets.all(16),
                      child: CircularProgressIndicator());
                }
                if (stats.reportsLoadFailed) {
                  return Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(labels.adminReportsLoadFailed),
                    TextButton(
                        onPressed: () => stats.fetchReports(widget.questionId),
                        child: Text(labels.retry)),
                  ]);
                }

                if (stats.questionReports.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32.0),
                      child: Text(
                        labels.adminReportsEmpty,
                        style: TextStyle(color: palette.textSecondary),
                      ),
                    ),
                  );
                }

                return ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 400),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: stats.questionReports.length,
                    separatorBuilder: (ctx, i) => Divider(
                      color: palette.textSecondary.withValues(alpha: 0.1),
                    ),
                    itemBuilder: (context, index) {
                      final report = stats.questionReports[index];
                      return _buildReportItem(report, palette);
                    },
                  ),
                );
              },
            )),
          ],
        ),
      ),
    );
  }

  Widget _buildReportItem(Report report, CozyPalette palette) {
    final labels = AppLocalizations.of(context)!;
    final isPending = report.status == 'pending';

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: _getStatusColor(report.status).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  report.status.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: _getStatusColor(report.status),
                  ),
                ),
              ),
              Text(
                questionReportReason(labels, report.reasonCategory),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: palette.textPrimary,
                ),
              ),
              Text(
                adminTimestamp(context, report.createdAt),
                style: TextStyle(fontSize: 11, color: palette.textSecondary),
              ),
              if (report.language case final language?)
                Text(labels.adminReportLanguage(language == 'hu' ? 'Magyar' : 'English')),
              if (report.questionRevision case final revision?)
                Text(labels.adminReportOriginalVersion(revision)),
            ],
          ),
          const SizedBox(height: 8),
          if (report.description.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: palette.background,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                report.description,
                style: TextStyle(color: palette.textPrimary, fontSize: 13),
              ),
            ),
          if (report.adminNotes != null && report.adminNotes!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                "Admin Note: ${report.adminNotes}",
                style: TextStyle(
                  color: palette.textSecondary,
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          Wrap(
            spacing: 8,
            children: [
              TextButton.icon(
                onPressed: _openingQuestion ? null : () => _openQuestion(report, edit: true),
                icon: const Icon(Icons.edit_outlined),
                label: Text(labels.adminReportEditQuestion),
              ),
              TextButton(
                onPressed: _openingQuestion ? null : () => _openQuestion(report, edit: false),
                child: Text(labels.adminReportCompare),
              ),
            ],
          ),
          if (isPending) ...[
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: _saving.contains(report.id)
                      ? null
                      : () => _updateStatus(report.id, 'ignored'),
                  style: TextButton.styleFrom(
                    foregroundColor: palette.textSecondary,
                    textStyle: const TextStyle(fontSize: 12),
                  ),
                  child: Text(AppLocalizations.of(context)!.adminIgnoreReport),
                ),
                ElevatedButton(
                  onPressed: _saving.contains(report.id)
                      ? null
                      : () => _updateStatus(report.id, 'resolved'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: palette.success,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    textStyle: const TextStyle(fontSize: 12),
                  ),
                  child: Text(AppLocalizations.of(context)!.adminResolveReport),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Color _getStatusColor(String status) {
    switch (status) {
      case 'pending':
        return Colors.orange;
      case 'resolved':
        return Colors.green;
      case 'ignored':
        return Colors.grey;
      default:
        return Colors.blue;
    }
  }

  Future<void> _openQuestion(Report report, {required bool edit}) async {
    if (_openingQuestion) return;
    final provider = context.read<AdminQuestionProvider>();
    final session = provider.actionSession;
    setState(() => _openingQuestion = true);
    try {
      var current = await provider.fetchQuestionForReport(report.questionId);
      if (!mounted || session != provider.actionSession) return;
      if (current == null) {
        _showQuestionLoadError();
        return;
      }
      if (edit && current.supportsEditing) {
        var saved = false;
        final question = current;
        final topics = context.read<TopicProvider?>()?.topics ?? const <Map<String, dynamic>>[];
        await showDialog<void>(
          context: context,
          builder: (_) => QuestionEditorDialog(
            question: question,
            topics: topics,
            initialLanguage: report.language,
            onSaved: () => saved = true,
          ),
        );
        if (!mounted || !saved || session != provider.actionSession) return;
        widget.onChanged?.call();
        current = await provider.fetchQuestionForReport(report.questionId);
        if (!mounted || session != provider.actionSession) return;
        if (current == null) {
          _showQuestionLoadError();
          return;
        }
      }
      final savedQuestion = current;
      await showDialog<void>(
        context: context,
        builder: (_) => ReportQuestionPreview(report: report, current: savedQuestion),
      );
    } finally {
      if (mounted) setState(() => _openingQuestion = false);
    }
  }

  void _showQuestionLoadError() {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(AppLocalizations.of(context)!.adminReportQuestionLoadFailed),
    ));
  }

  void _updateStatus(int reportId, String status) async {
    if (_saving.contains(reportId)) return;
    setState(() => _saving.add(reportId));
    final changed = widget.onChanged;
    final success = await Provider.of<AdminQuestionProvider>(
      context,
      listen: false,
    ).updateReportStatus(reportId, status);

    if (success) changed?.call();
    if (mounted) {
      setState(() => _saving.remove(reportId));
      final labels = AppLocalizations.of(context)!;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(success
              ? labels.adminReportUpdated
              : labels.adminReportUpdateFailed),
        ),
      );
    }
  }
}
