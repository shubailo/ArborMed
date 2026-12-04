import 'dart:async';

import 'package:arbor_med/features/analytics/models/ecg_case.dart';
import 'package:arbor_med/features/ecg/screens/ecg_practice_screen.dart';
import 'package:arbor_med/features/ecg/widgets/basic_interpretation_page.dart';
import 'package:arbor_med/features/ecg/widgets/diagnosis_management_page.dart';
import 'package:arbor_med/features/ecg/widgets/ecg_image_viewer.dart';
import 'package:arbor_med/features/ecg/widgets/ecg_report_card.dart';
import 'package:arbor_med/features/ecg/widgets/morphology_page.dart';
import 'package:arbor_med/generated/l10n/app_localizations.dart';
import 'package:arbor_med/screens/admin/ecg_editor_dialog.dart';
import 'package:arbor_med/services/admin_question_provider.dart';
import 'package:arbor_med/services/theme_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../services/admin_question_provider_test.dart' show MockAuthProvider, MockApiService;

void main() {
  late AdminQuestionProvider provider;
  late MockApiService api;
  Map<String, dynamic>? saved;
  const original = <String, dynamic>{
    'history': 'Initial vignette',
    'rate': {'target': 100, 'min': 95, 'max': 105},
    'conduction': {'pr_interval': 160, 'qrs_duration': 90, 'qt_interval': 400},
    'clinical_interpretation': 'Keep this explanation',
    'qrs': {'bbb': 'None', 'notes': 'Keep this field'},
    'axis': {'quadrant': 'Historical value'},
    'management': {'urgency': 'Routine', 'notes': 'Existing notes', 'extra': 6},
  };
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    final auth = MockAuthProvider();
    provider = AdminQuestionProvider(auth);
    api = auth.apiService as MockApiService;
    api.onGet = (_) async => [{'id': 1, 'code': 'D1', 'name_en': 'Diagnosis', 'name_hu': 'Diagnózis'}];
    saved = null;
    api.onPut = (_, data) async { saved = data; return {'id': 88, ...data}; };
  });

  Future<AppLocalizations> open(WidgetTester tester, {ECGCase? ecgCase}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 4000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ThemeService()),
        ChangeNotifierProvider.value(value: provider),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(builder: (context) => Scaffold(body: TextButton(
          onPressed: () => showDialog<void>(context: context, builder: (_) => ECGEditorDialog(
            ecgCase: ecgCase ?? ECGCase(id: 88, diagnosisId: 1, imageUrl: '/uploads/ecg/case_001.png',
              difficulty: 'intermediate', findings: original), onSaved: () {})),
          child: const Text('Open')))),
      ),
    ));
    await tester.tap(find.text('Open')); await tester.pumpAndSettle();
    return AppLocalizations.of(tester.element(find.byType(ECGEditorDialog)))!;
  }
  Finder field(String label) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == label);

  Future<void> interpret(
    WidgetTester tester,
    int diagnosis, {
    bool hungarian = false,
    List<int> secondary = const [],
  }) async {
    Future<void> nextStep() async {
      await tester.tap(find.text(hungarian ? 'KÖVETKEZŐ LÉPÉS' : 'NEXT STEP'));
      await tester.pumpAndSettle();
    }

    await nextStep();
    tester.widget<BasicInterpretationPage>(find.byType(BasicInterpretationPage))
      ..onRhythmRegularityChanged('Regular')
      ..onConductionRatioChanged('1:1')
      ..onPrCategoryChanged('Normal')
      ..onQrsCategoryChanged('Normal')
      ..onQtCategoryChanged('Normal')
      ..rateController.text = '100';
    await nextStep();
    tester.widget<MorphologyPage>(find.byType(MorphologyPage))
      ..onAxisChanged('Normal')
      ..onPWaveMorphChanged('Normal')
      ..onAtrialEnlargementChanged('None')
      ..onHypertrophyChanged('None')
      ..onBbbChanged('None')
      ..onQWavesChanged('None')
      ..onIschemiaChanged('None')
      ..onTWaveChanged('Normal');
    await nextStep();
    final diagnosticPage =
        tester.widget<DiagnosisManagementPage>(find.byType(DiagnosisManagementPage));
    diagnosticPage.onDiagnosisSelected(diagnosis);
    for (final id in secondary) {
      diagnosticPage.onSecondaryDiagnosisAdded(id);
    }
    await tester.pumpAndSettle();
    await tester.tap(find.text(hungarian ? 'ELEMZÉS BEKÜLDÉSE' : 'SUBMIT ANALYSIS'));
    await tester.pumpAndSettle();
  }

  testWidgets('an in-flight ECG save keeps its form and route locked until the response arrives', (tester) async {
    final reply = Completer<Map<String, dynamic>>();
    api.onPut = (_, data) => reply.future;
    final labels = await open(tester);
    await tester.tap(find.text(labels.adminEcgSaveCase));
    await tester.pump();
    expect(tester.widgetList<AbsorbPointer>(find.ancestor(of: field(labels.adminEcgSignalmentHistory), matching: find.byType(AbsorbPointer)))
        .any((guard) => guard.absorbing), isTrue);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(ECGEditorDialog), findsOneWidget);
    reply.complete({'id':88});
    await tester.pumpAndSettle();
    expect(find.byType(ECGEditorDialog), findsNothing);
  });

  testWidgets('editing only the history preserves explanations, measurements, range, and unrepresented fields', (tester) async {
    final labels = await open(tester);
    await tester.enterText(field(labels.adminEcgSignalmentHistory), 'Changed vignette');
    await tester.tap(find.text(labels.adminEcgSaveCase));
    await tester.pumpAndSettle();
    expect(saved?['findings_json'], {...original, 'history':'Changed vignette'});
    expect(saved?['difficulty'], 'intermediate');
  });

  testWidgets('localized histories can be added and cleared independently', (tester) async {
    final labels = await open(tester, ecgCase: ECGCase(
      id: 88,
      diagnosisId: 1,
      imageUrl: '/uploads/ecg/case_001.png',
      difficulty: 'beginner',
      findings: {...original, 'history_en': 'English vignette'},
    ));
    expect(tester.widget<TextField>(field(labels.adminEcgHistoryEn)).controller!.text,
        'English vignette');
    await tester.enterText(field(labels.adminEcgHistoryEn), '');
    await tester.enterText(field(labels.adminEcgHistoryHu), 'Magyar kórelőzmény');
    await tester.tap(find.text(labels.adminEcgSaveCase));
    await tester.pumpAndSettle();

    expect(saved?['findings_json'], {...original, 'history_hu': 'Magyar kórelőzmény'});
    final updatedCase = ECGCase.fromJson({'id': 88, ...saved!});
    expect(updatedCase.localizedHistory('en'), 'Initial vignette');
    expect(updatedCase.localizedHistory('hu'), 'Magyar kórelőzmény');
  });

  testWidgets('student practice uses the history, trace and diagnosis saved by an administrator', (tester) async {
    final student = MockAuthProvider();
    final studentApi = student.apiService as MockApiService;
    final studentContent = AdminQuestionProvider(student);
    addTearDown(studentContent.dispose);
    final originalCase = {
      'id': 88, 'image_url': '/uploads/ecg/old.png', 'difficulty': 'intermediate',
      'findings_json': {'history': 'Previously displayed history'},
    };
    const diagnoses = [
      {'id': 1, 'code': 'D1', 'name_en': 'Initial diagnosis', 'name_hu': 'Korábbi diagnózis'},
      {'id': 2, 'code': 'D2', 'name_en': 'Saved diagnosis', 'name_hu': 'Mentett diagnózis'},
    ];
    api.onGet = (_) async => diagnoses;
    var listed = true;
    var loadFails = false;
    studentApi.onGet = (endpoint) async {
      if (endpoint != '/ecg/cases') return diagnoses;
      if (loadFails) throw StateError('case service unavailable');
      if (!listed) return [];
      final current = saved;
      return [if (current == null) originalCase else {
        'id': 88, 'image_url': current['image_url'], 'difficulty': current['difficulty'],
        'findings_json': {'history': current['findings_json']['history']},
      }];
    };
    studentApi.onPost = (endpoint, answer) async {
      expect(endpoint, '/ecg/cases/88/interpretations');
      final current = saved!;
      return {
        'case': {'id': 88, ...current},
        'primaryCorrect': answer['diagnosisId'] == current['diagnosis_id'],
        'secondaryCorrect': (answer['secondaryDiagnosisIds'] as List).isEmpty,
      };
    };
    await studentContent.fetchECGCases();

    const updatedImage = '/uploads/ecg/saved.png';
    final labels = await open(tester, ecgCase: ECGCase(
      id: 88, diagnosisId: 1, imageUrl: updatedImage,
      difficulty: 'intermediate', findings: original,
    ));
    await tester.enterText(field(labels.adminEcgSignalmentHistory), 'Saved history');
    await tester.tap(find.byType(DropdownButton<int>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('D2 - Saved diagnosis').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(labels.adminEcgSaveCase));
    await tester.pumpAndSettle();
    expect(saved?['image_url'], updatedImage);
    expect(saved?['diagnosis_id'], 2);
    expect(studentContent.ecgCases.single.imageUrl, originalCase['image_url']);

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ThemeService()),
        ChangeNotifierProvider.value(value: studentContent),
      ],
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ECGPracticeScreen(),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Saved history'), findsOneWidget);
    expect(tester.widget<EcgImageViewer>(find.byType(EcgImageViewer)).imageUrl, updatedImage);

    await interpret(tester, 2);
    expect(find.text('Correct Primary Diagnosis'), findsOneWidget);
    expect(find.text('D2 - Saved diagnosis'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Based on the primary diagnosis, steps completed and time.'),
      120,
    );
    expect(find.text('Based on the primary diagnosis, steps completed and time.'),
        findsOneWidget);

    listed = false;
    loadFails = true;
    tester.widget<ECGReportCard>(find.byType(ECGReportCard)).onNextCase();
    await tester.pumpAndSettle();
    expect(find.text('Could not load ECG practice.'), findsOneWidget);
    loadFails = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('No ECG cases available.'), findsOneWidget);
  });

  testWidgets('a Hungarian learner resumes a saved EKG case, retries it and continues to another case', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const cases = [
      {'id': 87, 'image_url': '', 'findings_json': {'history': 'New ECG case', 'history_hu': 'Új EKG-eset'}},
      {'id': 88, 'image_url': '', 'secondary_diagnoses_ids': [3], 'findings_json': {
        'history': 'Previous ECG case', 'history_hu': 'Korábbi EKG-eset',
        'rhythm': {'regularity': 'Irregular'},
        'rate': {'target': 80},
        'axis': {'quadrant': 'Left Deviation'},
        'st_t': {'t_wave': 'Inverted'},
      }},
    ];
    api.onGet = (route) async => switch (route) {
      '/ecg/cases' => cases,
      '/ecg/continuation' => {'caseId': 88, 'review': true},
      _ => [
        {'id': 1, 'code': 'D1', 'name_en': 'First diagnosis', 'name_hu': 'Első diagnózis'},
        {'id': 2, 'code': 'D2', 'name_en': 'Second diagnosis', 'name_hu': 'Második diagnózis'},
        {'id': 3, 'code': 'D3', 'name_en': 'Expected secondary', 'name_hu': 'Elvárt másodlagos diagnózis'},
        {'id': 4, 'code': 'D4', 'name_en': 'Unexpected secondary', 'name_hu': 'Téves másodlagos diagnózis'},
      ],
    };
    final submissions = <String>[];
    api.onPost = (route, payload) async {
      expect(route, '/ecg/cases/88/interpretations');
      submissions.add(payload['submissionId'] as String);
      final primaryCorrect = payload['diagnosisId'] == 2;
      final secondaryIds = payload['secondaryDiagnosisIds'] as List;
      final secondaryCorrect = secondaryIds.length == 1 && secondaryIds.single == 3;
      final correct = primaryCorrect && secondaryCorrect;
      return {
        'case': {...cases.last, 'diagnosis_id': 2},
        'primaryCorrect': primaryCorrect,
        'secondaryCorrect': secondaryCorrect,
        'diagnosisImproved': correct,
        'continuation': {'caseId': correct ? 87 : 88, 'review': !correct},
      };
    };

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ThemeService()),
        ChangeNotifierProvider.value(value: provider),
      ],
      child: const MaterialApp(
        locale: Locale('hu'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ECGPracticeScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('EKG-eset ismétlése'), findsOneWidget);
    expect(find.text('Korábbi EKG-eset'), findsOneWidget);
    final strings = AppLocalizations.of(tester.element(find.byType(ECGPracticeScreen)))!;

    Future<void> follow(String button) async {
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
    }

    await interpret(tester, 1, hungarian: true, secondary: [4]);
    expect(find.text('Helytelen elsődleges diagnózis'), findsOneWidget);
    expect(find.text(strings.ecgReferenceDiagnosis('D2 - Második diagnózis')), findsOneWidget);
    expect(find.text(strings.ecgSelectedDiagnosis('D1 - Első diagnózis')), findsOneWidget);
    expect(find.text(strings.ecgMissingSecondary('D3 - Elvárt másodlagos diagnózis')), findsOneWidget);
    expect(find.text(strings.ecgExtraSecondary('D4 - Téves másodlagos diagnózis')), findsOneWidget);
    expect(find.text(strings.ecgFindingsToReview), findsOneWidget);
    expect(find.text('• T-hullám'), findsOneWidget);
    await follow(strings.ecgRetryCase);
    expect(find.text('Korábbi EKG-eset'), findsOneWidget);
    await interpret(tester, 2, hungarian: true, secondary: [3]);
    expect(find.text('Helyes elsődleges diagnózis'), findsOneWidget);
    expect(find.text(strings.ecgDiagnosisImproved), findsOneWidget);
    expect(find.text(strings.ecgSecondaryCorrect), findsOneWidget);
    expect(find.text('• T-hullám'), findsOneWidget);
    await follow(strings.ecgStartNextCase);
    expect(find.text('Új EKG-eset'), findsOneWidget);
    expect(submissions.toSet(), hasLength(2));
  });

  testWidgets('the editor displays the stored legacy dropdown value', (tester) async {
    await open(tester);
    expect(find.text('Historical value').hitTestable(), findsOneWidget);
  });
  testWidgets('a nonnumeric or nonpositive heart rate cannot be sent as another value', (tester) async {
    final labels = await open(tester);
    for (final value in ['wrong', '0', '-4']) {
      await tester.enterText(field(labels.adminEcgBpm), value);
      await tester.tap(find.text(labels.adminEcgSaveCase));
      await tester.pumpAndSettle();
      expect(saved, isNull, reason: value);
    }
    await tester.enterText(field(labels.adminEcgBpm), '77');
    await tester.tap(find.text(labels.adminEcgSaveCase));
    await tester.pumpAndSettle();
    expect(saved?['findings_json']['rate'], {'target':77, 'min':77, 'max':77});
  });
  testWidgets('omitting management removes that section only', (tester) async {
    final labels = await open(tester);
    await tester.tap(find.byType(SwitchListTile).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(labels.adminEcgSaveCase));
    await tester.pumpAndSettle();
    final expected = Map.of(original)..remove('management');
    expect(saved?['findings_json'], expected);
  });

  testWidgets('retrying the diagnosis library retains the draft', (tester) async {
    api.onGet = (_) async => throw StateError('diagnosis service unavailable');
    final labels = await open(tester);
    expect(find.text(labels.retry), findsOneWidget);
    await tester.enterText(field(labels.adminEcgSignalmentHistory), 'Draft');
    api.onGet = (_) async => [{'id':1,'code':'D1','name_en':'Diagnosis','name_hu':'Diagnózis'}];
    await tester.tap(find.text(labels.retry)); await tester.pumpAndSettle();
    expect(find.text(labels.retry), findsNothing);
    await tester.tap(find.text(labels.adminEcgSaveCase)); await tester.pumpAndSettle();
    expect(saved?['findings_json']['history'], 'Draft');
  });
}
