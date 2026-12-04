class EcgContinuation {
  const EcgContinuation({required this.caseId, required this.review});

  final int caseId;
  final bool review;

  static EcgContinuation? fromJson(Object? value) {
    if (value is! Map || value['caseId'] is! int || value['review'] is! bool) {
      return null;
    }
    final id = value['caseId'] as int;
    return id > 0
        ? EcgContinuation(caseId: id, review: value['review'] as bool)
        : null;
  }
}
