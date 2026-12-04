import 'dart:convert';

import 'package:flutter/material.dart';
import '../feedback_bottom_sheet.dart';
import 'package:arbor_med/features/quiz/providers/quiz_controller.dart';
import 'package:provider/provider.dart';

class QuizFeedbackOverlay extends StatelessWidget {
  const QuizFeedbackOverlay({super.key, this.onFinish});

  final VoidCallback? onFinish;

  @override
  Widget build(BuildContext context) {
    return Consumer<QuizController>(
      builder: (context, controller, child) {
        final state = controller.state;
        final question = state.currentQuestion;
        if (!state.isAnswerChecked || question == null) return const SizedBox.shrink();
        final language = Localizations.localeOf(context).languageCode;
        final isHu = language == 'hu';

        return Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height - MediaQuery.paddingOf(context).top,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (state.isAwaitingReceipt)
                    Material(
                      child: Semantics(
                        liveRegion: true,
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            isHu
                                ? 'A válasz ezen az eszközön elmentve. Szinkronizálásra vár.'
                                : 'Answer saved on this device. Waiting to sync.',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ),
                  FeedbackBottomSheet(
                    isCorrect: state.isCorrect,
                    explanation: state.explanation,
                    correctAnswerLabel: _answerLabel(question, state.correctAnswer, language),
                    reviewConcept: state.isCorrect ? null : _reviewConcept(question, language, controller.systemName),
                    onContinue: () {
                      if (identical(question, controller.state.currentQuestion) &&
                          controller.state.isAnswerChecked) {
                        controller.loadNextQuestion();
                      }
                    },
                    onFinish: onFinish,
                    onReport: (language, reason, description) =>
                        controller.reportQuestion(question, language, reason, description),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  String _reviewConcept(Map<String, dynamic> question, String language, String topic) {
    final metadata = question['metadata'];
    final concept = metadata is Map ? metadata['review_concept'] : null;
    for (final name in [
      if (concept is Map) concept[language],
      question['topic_name_$language'],
      topic,
    ]) {
      if (name is String && name.trim().isNotEmpty) return name.trim();
    }
    return topic;
  }

  String? _answerLabel(Map<String, dynamic> question, Object? key, String language) {
    final rawChoices = question['choice_options'];
    if (rawChoices is! List || key == null) return null;
    Object? answer = key;
    if (key is String && key.trimLeft().startsWith('[')) {
      try { answer = jsonDecode(key); } on FormatException { /* A literal label. */ }
    }
    final selected = answer is List ? answer : [answer];
    final labels = <String>[];
    for (final item in selected) {
      final normalized = item.toString().trim().toLowerCase();
      final matching = rawChoices.whereType<Map>().where((row) =>
          [row['id'], row['en'], row['hu']].any((value) =>
            value is String && value.trim().toLowerCase() == normalized));
      if (matching.length != 1) return null;
      final label = matching.single[language] ?? matching.single['en'];
      if (label is! String || label.isEmpty) return null;
      labels.add(label);
    }
    return labels.isEmpty ? null : labels.join(', ');
  }
}
