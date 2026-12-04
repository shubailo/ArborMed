import 'dart:async';

import 'package:arbor_med/generated/l10n/app_localizations.dart';
import 'package:arbor_med/features/quiz/providers/topic_provider.dart';
import 'package:arbor_med/screens/admin/components/question_editor_dialog.dart';
import 'package:arbor_med/screens/admin/components/question_coverage_dialog.dart';
import 'package:arbor_med/screens/admin/components/report_question_preview.dart';
import 'package:arbor_med/screens/admin/components/reports_dialog.dart';
import 'package:arbor_med/services/admin_question_provider.dart';
import 'package:arbor_med/services/api_service.dart';
import 'package:arbor_med/services/auth_provider.dart';
import 'package:arbor_med/services/locale_provider.dart';
import 'package:arbor_med/services/theme_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Api extends Fake implements ApiService {
  late Future<dynamic> Function(String) read;
  late Future<dynamic> Function(String, Map<String, dynamic>) write;
  late Future<dynamic> Function(String, Map<String, dynamic>) edit;
  @override
  Future<dynamic> get(String endpoint) => read(endpoint);
  @override
  Future<dynamic> patch(String endpoint, Map<String, dynamic> data) =>
      write(endpoint, data);
  @override
  Future<dynamic> put(String endpoint, Map<String, dynamic> data) => edit(endpoint, data);
}

class _Auth extends Fake implements AuthProvider {
  @override
  final _Api apiService = _Api();
  @override
  int get sessionRevision => 0;
}

class _Topics extends ChangeNotifier implements TopicProvider {
  @override
  List<Map<String, dynamic>> get topics => const [
    {'id': 1, 'slug': 'cardiology', 'name_en': 'Cardiology', 'parent_id': null},
    {'id': 2, 'slug': 'conduction', 'name_en': 'Conduction', 'parent_id': 1},
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _report(int q, [String status = 'pending']) => {
      'id': q + 100,
      'question_id': q,
      'user_id': 3,
      'status': status,
      'reason_category': 'incorrect_answer',
      'description': 'Reported question $q',
      'created_at': '2026-06-01T12:00:00Z',
    };

void main() {
  late _Auth auth;
  late AdminQuestionProvider provider;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    auth = _Auth();
    provider = AdminQuestionProvider(auth);
  });

  test('only the most recent question or account can publish reports',
      () async {
    final first = Completer<List<dynamic>>();
    final afterLogout = Completer<List<dynamic>>();
    auth.apiService.read = (url) async {
      if (url == '/reports/question/2') return [_report(2)];
      if (url.endsWith('/3')) return afterLogout.future;
      return first.future;
    };
    final early = provider.fetchReports(1);
    final current = provider.fetchReports(2);
    first.complete([_report(1)]);
    await Future.wait([early, current]);
    expect(provider.questionReports.map((r) => r.questionId), [2]);
    final pending = provider.fetchReports(3);
    provider.updateAccount(99, 'student');
    afterLogout.complete([_report(3)]);
    await pending;
    expect(provider.questionReports, isEmpty);
  });

  testWidgets(
      'an interrupted read can be retried, then resolving sends one PATCH',
      (tester) async {
    final saved = Completer<Map<String, dynamic>>();
    final urls = <String>[];
    final writes = <String>[];
    auth.apiService.read = (url) async {
      urls.add(url);
      if (urls.length == 1) throw Exception('offline');
      return [_report(7)];
    };
    auth.apiService.write = (url, data) {
      writes.add(url);
      expect(data['status'], 'resolved');
      return saved.future;
    };
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 720);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: provider),
        ChangeNotifierProvider(create: (_) => ThemeService()),
      ],
      child: const MaterialApp(
        locale: Locale('hu'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: ReportsDialog(questionId: 7)),
      ),
    ));
    await tester.pumpAndSettle();
    expect(urls, ['/reports/question/7']);
    final labels =
        AppLocalizations.of(tester.element(find.byType(ReportsDialog)))!;
    await tester.tap(find.text(labels.retry));
    await tester.pumpAndSettle();
    expect(find.text('Reported question 7'), findsOneWidget);
    await tester.tap(find.text('Lezárás'));
    await tester.tap(find.text('Lezárás'));
    await tester.pump();
    expect(writes, ['/reports/107']);
    saved.complete(_report(7, 'resolved'));
    await tester.pumpAndSettle();
    expect(provider.questionReports.single.status, 'resolved');
    expect(find.text('Lezárás'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a Hungarian report opens the editor and compares the saved correction before resolution', (t) async {
    final oldQuestion = <String, dynamic>{
      'id': 7, 'topic_id': 2, 'bloom_level': 1, 'content_revision': 1,
      'question_type': 'single_choice', 'question_text_en': 'Which is correct?',
      'question_text_hu': 'Melyik a helyes??', 'correct_answer': 'First',
      'options': {'en': ['First', 'Second'], 'hu': ['Első', 'Második']},
      'explanation_en': 'The tracing supports the first answer.',
      'explanation_hu': 'A görbe az első választ támasztja alá.',
    };
    var current = oldQuestion;
    final report = {..._report(7), 'report_language': 'hu', 'question_revision': 1,
      'reason_category': 'translation', 'question_snapshot': oldQuestion};
    auth.apiService.read = (url) async {
      if (url == '/reports/question/7') return [report];
      expect(url, '/quiz/admin/questions/7');
      return current;
    };
    auth.apiService.edit = (url, data) async {
      expect(url, '/quiz/admin/questions/7');
      expect(data['question_text_hu'], 'Melyik a helyes?');
      current = {...oldQuestion, 'question_text_hu': data['question_text_hu'], 'content_revision': 2};
      return current;
    };
    auth.apiService.write = (url, data) async {
      expect(url, '/reports/107');
      expect(data['status'], 'resolved');
      return {...report, ...data};
    };
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1450, 1000);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: provider),
        ChangeNotifierProvider<TopicProvider>(create: (_) => _Topics()),
        ChangeNotifierProvider(create: (_) => ThemeService()),
        ChangeNotifierProvider(create: (_) => LocaleProvider()),
      ],
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: ReportsDialog(questionId: 7)),
      ),
    ));
    await t.pumpAndSettle();
    final labels = AppLocalizations.of(t.element(find.byType(ReportsDialog)))!;
    expect(find.text(labels.adminReportLanguage('Magyar')), findsOneWidget);
    expect(find.text(labels.quizReportTranslation), findsOneWidget);
    await t.tap(find.text(labels.adminReportEditQuestion));
    await t.pumpAndSettle();
    expect(find.byType(QuestionEditorDialog), findsOneWidget);
    final field = find.byWidgetPredicate((w) => w is EditableText && w.controller.text == 'Melyik a helyes??');
    await t.enterText(field, 'Melyik a helyes?');
    await t.tap(find.text(labels.adminSaveQuestion));
    await t.pumpAndSettle();
    expect(find.byType(ReportQuestionPreview), findsOneWidget);
    final preview = find.byType(ReportQuestionPreview);
    expect(find.descendant(of: preview, matching: find.text(labels.adminReportOriginalVersion(1))), findsOneWidget);
    expect(find.descendant(of: preview, matching: find.text(labels.adminReportCurrentVersion(2))), findsOneWidget);
    expect(find.text('Melyik a helyes??'), findsOneWidget);
    expect(find.text('Melyik a helyes?'), findsOneWidget);
    await t.tap(find.text('English'));
    await t.pumpAndSettle();
    expect(find.text('Which is correct?'), findsNWidgets(2));
    await t.tap(find.widgetWithText(TextButton, labels.close));
    await t.pumpAndSettle();
    await t.tap(find.text(labels.adminResolveReport));
    await t.pumpAndSettle();
    expect(provider.questionReports.single.status, 'resolved');
    expect(t.takeException(), isNull);
  });

  testWidgets('coverage distinguishes missing content from a low hit rate with multiple answers', (t) async {
    auth.apiService.read = (url) async {
      expect(url, '/quiz/admin/questions/coverage?topicId=2');
      return [{
        'topicId': 2, 'nameEn': 'Heart failure', 'nameHu': 'Szívelégtelenség',
        'levels': [{
          'level': 2, 'ready': 1, 'pendingReports': 1, 'missingTranslation': 1,
          'missingExplanation': 1, 'attempts': 3, 'correct': 1,
          'questions': [
            {'id': 8, 'titleEn': 'Ejection fraction', 'active': true, 'gradeable': true,
              'missingTranslation': <String>[], 'missingExplanation': <String>[],
              'attempts': 3, 'correct': 1, 'pendingReports': 0},
            {'id': 9, 'titleEn': 'Cardiac output', 'active': true, 'gradeable': true,
              'missingTranslation': ['hu'], 'missingExplanation': ['hu'],
              'attempts': 0, 'correct': 0, 'pendingReports': 1},
          ],
        }],
      }];
    };
    await t.pumpWidget(ChangeNotifierProvider.value(value: provider, child: const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: QuestionCoverageDialog(topicId: 2)),
    )));
    await t.pumpAndSettle();
    final labels = AppLocalizations.of(t.element(find.byType(QuestionCoverageDialog)))!;
    expect(find.text('Heart failure'), findsOneWidget);
    expect(find.text(labels.adminCoverageScore(33, 3)), findsOneWidget);
    expect(find.text(labels.adminCoverageReports(1)), findsOneWidget);
    await t.tap(find.text('${labels.adminLevel} 2'));
    await t.pumpAndSettle();
    final missing = find.ancestor(of: find.text('Cardiac output'), matching: find.byType(ListTile)).first;
    expect(find.descendant(of: missing, matching: find.text(labels.adminCoverageNoAnswers)), findsOneWidget);
    expect(find.descendant(of: missing, matching: find.text(labels.adminCoverageTranslationLanguages('Magyar'))), findsOneWidget);
    expect(find.descendant(of: missing, matching: find.text(labels.adminCoverageExplanationLanguages('Magyar'))), findsOneWidget);
  });
}
