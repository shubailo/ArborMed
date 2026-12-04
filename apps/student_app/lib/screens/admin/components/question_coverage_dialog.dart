import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../generated/l10n/app_localizations.dart';
import '../../../services/admin_question_provider.dart';

class QuestionCoverageDialog extends StatefulWidget {
  const QuestionCoverageDialog({super.key, this.topicId});

  final int? topicId;

  @override
  State<QuestionCoverageDialog> createState() => _QuestionCoverageDialogState();
}

class _QuestionCoverageDialogState extends State<QuestionCoverageDialog> {
  late Future<List<Map<String, dynamic>>> _sections;
  late final (int, int) _session;

  @override
  void initState() {
    super.initState();
    final provider = context.read<AdminQuestionProvider>();
    _session = provider.actionSession;
    _sections = provider.fetchQuestionCoverage(widget.topicId);
  }

  @override
  Widget build(BuildContext context) {
    final labels = AppLocalizations.of(context)!;
    final active = context.select((AdminQuestionProvider provider) => provider.actionSession) == _session;
    final language = Localizations.localeOf(context).languageCode;
    return AlertDialog(
      title: Text(labels.adminQuestionCoverage),
      content: SizedBox(
        width: 800,
        height: 560,
        child: !active ? const SizedBox.shrink() : FutureBuilder<List<Map<String, dynamic>>>(
          future: _sections,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(labels.adminCoverageLoadFailed),
                TextButton(onPressed: () => setState(() {
                  _sections = context.read<AdminQuestionProvider>().fetchQuestionCoverage(widget.topicId);
                }), child: Text(labels.retry)),
              ]));
            }
            final sections = snapshot.data ?? const [];
            if (sections.isEmpty) return Center(child: Text(labels.adminCoverageEmpty));
            return ListView.builder(
              itemCount: sections.length,
              itemBuilder: (_, index) {
                final section = sections[index];
                final levels = List<Map<String, dynamic>>.from(section['levels'] as List);
                return ExpansionTile(
                  key: ValueKey(section['topicId']),
                  initiallyExpanded: sections.length == 1,
                  title: Text(_localized(section['nameEn'], section['nameHu'], language) ?? labels.adminSubjectFallback),
                  children: [for (final level in levels) _levelRow(level, labels, language)],
                );
              },
            );
          },
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(labels.close))],
    );
  }

  Widget _levelRow(Map<String, dynamic> level, AppLocalizations labels, String language) {
    final questions = List<Map<String, dynamic>>.from(level['questions'] as List);
    final numbers = Wrap(spacing: 12, runSpacing: 4, children: [
      Text(labels.adminCoverageReady(level['ready'] as int)),
      Text(labels.adminCoverageReports(level['pendingReports'] as int)),
      Text(labels.adminCoverageTranslations(level['missingTranslation'] as int)),
      Text(labels.adminCoverageExplanations(level['missingExplanation'] as int)),
      Text(_score(level, labels)),
    ]);
    final title = Text('${labels.adminLevel} ${level['level']}');
    if (questions.isEmpty) return ListTile(title: title, subtitle: numbers);
    return ExpansionTile(
      title: title,
      subtitle: numbers,
      children: [for (final question in questions) _questionRow(question, labels, language)],
    );
  }

  Widget _questionRow(Map<String, dynamic> question, AppLocalizations labels, String language) {
    final id = question['id'] as int;
    final translation = List<String>.from(question['missingTranslation'] as List);
    final explanation = List<String>.from(question['missingExplanation'] as List);
    final reports = question['pendingReports'] as int;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 24),
      title: Text(_localized(question['titleEn'], question['titleHu'], language) ?? labels.quizPracticeQuestionNumber(id)),
      subtitle: Wrap(spacing: 12, runSpacing: 4, children: [
        Text(_score(question, labels)),
        if (reports > 0) Text(labels.adminCoverageReports(reports)),
        if (question['active'] != true) Text(labels.adminCoverageInactive),
        if (question['gradeable'] != true) Text(labels.adminCoverageUnscorable),
        if (translation.isNotEmpty) Text(labels.adminCoverageTranslationLanguages(_languages(translation))),
        if (explanation.isNotEmpty) Text(labels.adminCoverageExplanationLanguages(_languages(explanation))),
      ]),
    );
  }

  String _score(Map<String, dynamic> row, AppLocalizations labels) {
    final attempts = row['attempts'] as int;
    final correct = row['correct'] as int;
    return attempts == 0 ? labels.adminCoverageNoAnswers
        : labels.adminCoverageScore((100 * correct / attempts).round(), attempts);
  }

  String _languages(List<String> codes) => codes.map((code) => code == 'hu' ? 'Magyar' : 'English').join(', ');

  String? _localized(Object? english, Object? hungarian, String language) {
    for (final name in language == 'hu' ? [hungarian, english] : [english, hungarian]) {
      if (name is String && name.trim().isNotEmpty) return name;
    }
    return null;
  }
}
