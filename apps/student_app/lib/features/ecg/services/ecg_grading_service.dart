import 'package:arbor_med/features/analytics/models/ecg_case.dart';

/// Immutable representation of user input for an ECG interpretation session.
class EcgSubmission {
  final String rhythmRegularity;
  final bool isSinus;
  final String conductionRatio;
  final String rate;
  final String prCategory;
  final String qrsCategory;
  final String qtCategory;
  final String avBlock;
  final String saBlock;
  final String axis;
  final String pWaveMorph;
  final String atrialEnlargement;
  final String hypertrophy;
  final String bbb;
  final String qWaves;
  final String ischemia;
  final String tWave;
  final int? selectedDiagnosisId;
  final List<int> selectedSecondaryDiagnoses;
  final String urgency;
  final String managementNotes;

  const EcgSubmission({
    this.rhythmRegularity = '',
    this.isSinus = false,
    this.conductionRatio = '',
    this.rate = '',
    this.prCategory = '',
    this.qrsCategory = '',
    this.qtCategory = '',
    this.avBlock = '',
    this.saBlock = '',
    this.axis = '',
    this.pWaveMorph = '',
    this.atrialEnlargement = '',
    this.hypertrophy = '',
    this.bbb = '',
    this.qWaves = '',
    this.ischemia = '',
    this.tWave = '',
    this.selectedDiagnosisId,
    this.selectedSecondaryDiagnoses = const [],
    this.urgency = 'Routine',
    this.managementNotes = '',
  });
}

/// Evaluated feedback result for an ECG session.
class EcgGradingResult {
  final int score;
  final int timeInSeconds;
  final bool isCorrect;
  final bool isPrimaryCorrect;
  final bool isSecondaryCorrect;
  final int? correctDiagnosisId;
  final Map<String, Map<String, dynamic>> detailedReport;

  const EcgGradingResult({
    required this.score,
    required this.timeInSeconds,
    required this.isCorrect,
    required this.isPrimaryCorrect,
    required this.isSecondaryCorrect,
    required this.correctDiagnosisId,
    required this.detailedReport,
  });

  Map<String, dynamic> toMap() {
    return {
      'score': score,
      'time': timeInSeconds,
      'isCorrect': isCorrect,
      'correctDiagnosisId': correctDiagnosisId,
      'secondaryDxCorrect': isSecondaryCorrect,
      'detailed': detailedReport,
      'primary_dx_correct': isPrimaryCorrect,
    };
  }
}

/// Pure grading service for evaluating ECG interpretation accuracy.
class EcgGradingService {
  const EcgGradingService._();

  /// Evaluates an [EcgSubmission] against canonical [ecgCase] findings.
  static EcgGradingResult grade({
    required EcgSubmission submission,
    required ECGCase ecgCase,
    required Duration duration,
    required Set<String> interactedSections,
  }) {
    final standard = ecgCase.findings;

    final bool isDxCorrect =
        submission.selectedDiagnosisId == ecgCase.diagnosisId;

    final expected = ecgCase.secondaryDiagnosesIds.toSet();
    final selected = submission.selectedSecondaryDiagnoses.toSet();
    final secondaryDxCorrect =
        expected.length == selected.length && expected.containsAll(selected);

    final int interpretationCount = interactedSections.length;
    final bool isLazy = interpretationCount < 4;

    int score = 1;
    if (isDxCorrect) {
      if (duration.inSeconds < 60) {
        score = 5;
      } else if (duration.inSeconds < 120) {
        score = 4;
      } else if (duration.inSeconds < 300) {
        score = 3;
      } else {
        score = 2;
      }

      if (isLazy && score > 2) {
        score = 2;
      }
      if (interpretationCount == 0 && score > 1) {
        score = 1;
      }
    }

    final reportData = <String, Map<String, dynamic>>{};

    void addReportItem(
      String key,
      String title,
      dynamic userVal,
      dynamic standardVal, {
      bool? isCorrect,
    }) {
      final user = userVal?.toString().trim() ?? '';
      final reference = standardVal?.toString().trim() ?? '';
      if (reference.isEmpty || user.isEmpty) return;

      reportData[key] = {
        'title': title,
        'user': user,
        'standard': reference,
        'isCorrect':
            isCorrect ?? (user.toLowerCase() == reference.toLowerCase()),
      };
    }

    addReportItem(
      'rhythm',
      'Rhythm',
      submission.rhythmRegularity,
      _getNested(standard, 'rhythm', 'regularity'),
    );
    final sinus = _getNested(standard, 'rhythm', 'sinus');
    addReportItem(
      'sinus',
      'Sinus Rhythm',
      submission.isSinus ? 'Yes' : 'No',
      sinus is bool ? (sinus ? 'Yes' : 'No') : null,
    );
    addReportItem(
      'conduction',
      'Conduction Ratio',
      submission.conductionRatio,
      _getNested(standard, 'rhythm', 'conduction_ratio') ??
          _getNested(standard, 'rhythm', 'p_qrs_relation'),
    );
    final rate = int.tryParse(submission.rate);
    final target = _number(_getNested(standard, 'rate', 'target'));
    final minRate = _number(_getNested(standard, 'rate', 'min'));
    final maxRate = _number(_getNested(standard, 'rate', 'max'));
    if (minRate != null && maxRate != null && minRate <= maxRate) {
      addReportItem('rate', 'Heart Rate', submission.rate, '$minRate–$maxRate',
          isCorrect:
              rate != null && rate >= minRate - 5 && rate <= maxRate + 5);
    } else if ((target ?? maxRate) case final int referenceRate) {
      addReportItem('rate', 'Heart Rate', submission.rate, referenceRate,
          isCorrect: rate != null && (rate - referenceRate).abs() <= 5);
    }

    addReportItem(
      'pr',
      'PR Interval',
      submission.prCategory,
      _getNested(standard, 'conduction', 'pr_category') ??
          _mapMsToCategory(
            _getNested(standard, 'conduction', 'pr_interval'),
            120,
            200,
          ),
    );
    addReportItem(
      'qrs',
      'QRS Duration',
      submission.qrsCategory,
      _getNested(standard, 'conduction', 'qrs_category') ??
          _mapMsToCategory(
            _getNested(standard, 'conduction', 'qrs_duration'),
            0,
            120,
          ),
    );
    addReportItem(
      'qt',
      'QT Interval',
      submission.qtCategory,
      _getNested(standard, 'conduction', 'qt_category') ??
          _mapMsToCategory(
            _getNested(standard, 'conduction', 'qt_interval'),
            0,
            440,
          ),
    );

    addReportItem(
      'av_block',
      'AV Block',
      submission.avBlock,
      _getNested(standard, 'conduction', 'av_block'),
    );
    addReportItem(
      'sa_block',
      'SA Block',
      submission.saBlock,
      _getNested(standard, 'conduction', 'sa_block') ??
          _getNested(standard, 'rhythm', 'sa_block'),
    );
    addReportItem(
      'axis',
      'Heart Axis',
      submission.axis,
      _getNested(standard, 'axis', 'quadrant') ??
          (standard['axis'] is String ? standard['axis'] : null),
    );
    addReportItem(
      'pmorph',
      'P-Wave',
      submission.pWaveMorph,
      _getNested(standard, 'p_wave', 'morphology'),
    );
    addReportItem(
      'atrial',
      'Atrial Enl.',
      submission.atrialEnlargement,
      _getNested(standard, 'p_wave', 'atrial_enlargement') ??
          _getNested(standard, 'p_wave', 'enlargement'),
    );
    addReportItem(
      'hypertrophy',
      'Hypertrophy',
      submission.hypertrophy,
      _getNested(standard, 'qrs_morph', 'hypertrophy') ??
          _getNested(standard, 'qrs', 'hypertrophy'),
    );
    addReportItem(
      'bbb',
      'Bundle Branch',
      submission.bbb,
      _getNested(standard, 'qrs_morph', 'bbb') ??
          _getNested(standard, 'qrs', 'bbb'),
    );
    addReportItem(
      'qwaves',
      'Pathological Q-Waves',
      submission.qWaves,
      _getNested(standard, 'qrs_morph', 'q_waves') ??
          _getNested(standard, 'qrs', 'q_waves'),
    );
    addReportItem(
      'st',
      'ST Segment',
      submission.ischemia,
      _getNested(standard, 'st_t', 'ischemia'),
    );
    addReportItem(
      'twave',
      'T-Wave',
      submission.tWave,
      _getNested(standard, 'st_t', 't_wave'),
    );
    addReportItem(
      'urgency',
      'Clinical Urgency',
      submission.urgency,
      _getNested(standard, 'management', 'urgency'),
    );

    return EcgGradingResult(
      score: score,
      timeInSeconds: duration.inSeconds,
      isCorrect: isDxCorrect && secondaryDxCorrect,
      isPrimaryCorrect: isDxCorrect,
      isSecondaryCorrect: secondaryDxCorrect,
      correctDiagnosisId: ecgCase.diagnosisId,
      detailedReport: reportData,
    );
  }

  static dynamic _getNested(dynamic map, String section, String key) {
    if (map is! Map) return null;
    final s = map[section];
    if (s is Map) return s[key];
    return null;
  }

  static int? _number(Object? value) => int.tryParse(value?.toString() ?? '');

  static String? _mapMsToCategory(Object? value, int min, int max) {
    final n = _number(value);
    if (n == null || n <= 0) return null;
    if (n > max) return 'Prolonged';
    if (min > 0 && n < min) return 'Short';
    return 'Normal';
  }
}
