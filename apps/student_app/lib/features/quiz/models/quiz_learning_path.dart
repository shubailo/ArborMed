class QuizContinuation {
  final String nameEn;
  final String? nameHu;
  final List<int> questionIds;
  final int missedCount;
  final int? ecgCaseId;
  final String? progressTopicSlug;
  final QuizBloomProgress? bloomProgress;

  QuizContinuation.fromJson(Map<String, dynamic> json)
      : nameEn = json['nameEn'] as String,
        nameHu = json['nameHu'] as String?,
        questionIds = List<int>.unmodifiable(json['questionIds'] as List),
        missedCount = (json['missedCount'] as int?) ?? (json['questionIds'] as List).length,
        ecgCaseId = json['ecgCaseId'] as int?,
        progressTopicSlug = json['progressTopicSlug'] as String?,
        bloomProgress = switch (json['bloomProgress']) {
          final Map<String, dynamic> progress => QuizBloomProgress.fromJson(progress),
          _ => null,
        };

  String name(String language) =>
      language == 'hu' && nameHu?.trim().isNotEmpty == true ? nameHu! : nameEn;
}

class QuizBloomProgress {
  final int currentLevel;
  final String? transition;
  final bool exhausted;
  final bool waitingForHigher;
  final bool pendingPromotion;
  final bool targetedReview;
  final String? focusSlug;
  final String rootNameEn;
  final String? rootNameHu;
  final String nameEn;
  final String? nameHu;
  final List<int> reviewQuestionIds;

  QuizBloomProgress.fromJson(Map<String, dynamic> json)
      : currentLevel = json['currentLevel'] as int,
        transition = json['transition'] as String?,
        exhausted = json['exhausted'] == true,
        waitingForHigher = json['waitingForHigher'] == true,
        pendingPromotion = json['pendingPromotion'] == true,
        targetedReview = json['targetedReview'] == true,
        focusSlug = json['focusSlug'] as String?,
        rootNameEn = (json['rootNameEn'] ?? json['nameEn']) as String,
        rootNameHu = (json['rootNameHu'] ?? json['nameHu']) as String?,
        nameEn = json['nameEn'] as String,
        nameHu = json['nameHu'] as String?,
        reviewQuestionIds = List<int>.unmodifiable(json['reviewQuestionIds'] as List);

  bool get hasFoundation => targetedReview && reviewQuestionIds.isNotEmpty;

  String name(String language) =>
      language == 'hu' && nameHu?.trim().isNotEmpty == true ? nameHu! : nameEn;

  String rootName(String language) =>
      language == 'hu' && rootNameHu?.trim().isNotEmpty == true ? rootNameHu! : rootNameEn;
}

enum QuizAttemptResult { pending, correct, incorrect, rejected }

typedef QuizPracticeAttempt = ({
  Map<String, dynamic> question,
  int number,
  QuizAttemptResult result,
});
