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
        final isHu = Localizations.localeOf(context).languageCode == 'hu';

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
                    onContinue: () {
                      if (identical(question, controller.state.currentQuestion) &&
                          controller.state.isAnswerChecked) {
                        controller.loadNextQuestion();
                      }
                    },
                    onFinish: onFinish,
                    questionId: question['id'],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
