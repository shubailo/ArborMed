import 'dart:async';

import 'package:arbor_med/core/api_exceptions.dart';
import 'package:arbor_med/core/models/user.dart';
import 'package:arbor_med/database/database.dart';
import 'package:arbor_med/features/ecg/screens/ecg_practice_screen.dart';
import 'package:arbor_med/features/quiz/providers/question_cache_service.dart';
import 'package:arbor_med/features/quiz/providers/quiz_controller.dart';
import 'package:arbor_med/features/quiz/providers/submission_queue.dart';
import 'package:arbor_med/features/quiz/screens/quiz_session_screen.dart';
import 'package:arbor_med/features/quiz/widgets/questions/single_choice_renderer.dart';
import 'package:arbor_med/features/quiz/widgets/questions/true_false_renderer.dart';
import 'package:arbor_med/features/quiz/widgets/quiz_practice_summary.dart';
import 'package:arbor_med/features/room/screens/room_screen.dart';
import 'package:arbor_med/features/room/widgets/room_camera.dart';
import 'package:arbor_med/generated/l10n/app_localizations.dart';
import 'package:arbor_med/services/api_service.dart';
import 'package:arbor_med/services/admin_question_provider.dart';
import 'package:arbor_med/services/audio_provider.dart';
import 'package:arbor_med/services/auth_provider.dart';
import 'package:arbor_med/services/locale_provider.dart';
import 'package:arbor_med/services/theme_service.dart';
import 'package:arbor_med/widgets/cozy/coin_particle.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/mockito.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/quiz_controller_test.mocks.dart';

class _Auth extends ChangeNotifier implements AuthProvider {
  @override
  final ApiService apiService;
  @override
  User? user;
  @override
  int sessionRevision = 0;
  int refreshes = 0;
  _Auth(this.apiService);
  void switchTo(int? id) {
    sessionRevision++;
    user = id == null ? null : User.fromJson({'id': id});
    notifyListeners();
  }

  @override
  Future<void> refreshUser() async {
    refreshes++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio extends ChangeNotifier implements AudioProvider {
  @override
  Future<void> playSfx(String name) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const quizLearningPathTopic = 'renal-system';
const cardiovascularLearningPathTopic = 'cardiovascular-system';

void main() {
  late MockApiService api;
  late _Auth auth;
  late AppDatabase db;
  late SubmissionQueue queue;
  late QuestionCacheService cache;
  final question = <String, dynamic>{
    'id': 7,
    'question_text_en': 'Visible quiz question',
    'content': {
      'question_text': {'en': 'Content-only prompt'}
    },
    'correct_answer': 'True',
    'choice_options': [
      {'id': 'opt_first', 'en': 'Igaz', 'hu': 'Első'},
      {'id': 'opt_second', 'en': 'True', 'hu': 'Második'},
    ],
  };

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = MockApiService();
    auth = _Auth(api)..switchTo(1);
    when(api.userId).thenAnswer((_) => auth.user?.id);
    when(api.get(any)).thenAnswer((_) async => {...question, 'id': 8});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    queue = SubmissionQueue(db, api);
    cache = QuestionCacheService(api);
  });

  tearDown(() async {
    await queue.dispose();
    await db.close();
    auth.dispose();
  });

  Widget app(Widget home, {String lang = 'en'}) => MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(value: auth),
          ChangeNotifierProvider(create: (_) => AdminQuestionProvider(auth)),
          ChangeNotifierProvider<AudioProvider>(create: (_) => _Audio()),
          ChangeNotifierProvider<ThemeService>(create: (_) => ThemeService()),
          ChangeNotifierProvider<LocaleProvider>(
              create: (_) => LocaleProvider()),
          Provider.value(value: queue),
          Provider.value(value: cache),
        ],
        child: MaterialApp(
          home: home,
          locale: Locale(lang),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      );
  Widget quiz() => QuizSessionScreen(
      systemName: 'Renal', systemSlug: 'renal', initialData: question);

  testWidgets(
      'switching or losing the account ends the original quiz and drops its question',
      (t) async {
    await t.pumpWidget(app(quiz()));
    expect(find.text('Visible quiz question'), findsOneWidget);
    auth.switchTo(2);
    await t.pump();
    expect(find.text('Visible quiz question'), findsNothing);
    expect(find.text('This quiz session has ended.'), findsOneWidget);
    auth.switchTo(1);
    await t.pump();
    expect(find.text('Visible quiz question'), findsNothing);
    await t.pumpWidget(const SizedBox());
    auth.switchTo(null);
    await t.pumpWidget(app(quiz()));
    expect(find.text('This quiz session has ended.'), findsOneWidget);
  });

  testWidgets('a new login to the same account closes the old quiz', (t) async {
    await t.pumpWidget(app(quiz()));
    expect(find.text('Visible quiz question'), findsOneWidget);
    auth.switchTo(1);
    await t.pump();
    expect(find.text('Visible quiz question'), findsNothing);
    expect(find.text('This quiz session has ended.'), findsOneWidget);
  });

  test(
      'ordinary option labels do not acquire the aliases of true/false questions',
      () {
    final renderer = SingleChoiceRenderer();
    expect(
        renderer.validateAnswer('Igaz', 'True', {
          'options': ['Igaz', 'True']
        }),
        isFalse);
    expect(TrueFalseRenderer().validateAnswer('Igaz', 'True', {}), isTrue);
    expect(renderer.validateAnswer('opt_second', 'True', question), isTrue);
    expect(renderer.validateAnswer('opt_first', 'True', question), isFalse);
    expect(renderer.validateAnswer('opt_first', 'Első', question), isTrue);
  });

  testWidgets(
      'content-only prompts render and a blank localized column falls back to English',
      (t) async {
    for (final entry in [
      (
        {
          'content': {
            'question_text': {'en': 'Content prompt'}
          }
        },
        'Content prompt'
      ),
      (
        {'question_text_en': '  ', 'content': {}, 'text': 'Fallback prompt'},
        'Fallback prompt'
      ),
    ]) {
      await t.pumpWidget(app(QuizSessionScreen(
        key: ValueKey(entry.$2),
        systemName: 'Renal',
        systemSlug: 'renal',
        initialData: {...question, 'question_text_en': null, ...entry.$1},
      )));
      expect(find.text(entry.$2), findsOneWidget);
    }
  });

  testWidgets(
      'invalid optional image metadata cannot prevent answering a content-only question',
      (t) async {
    await t.pumpWidget(app(QuizSessionScreen(
        systemName: 'Renal',
        systemSlug: 'renal',
        initialData: {
          ...question,
          'question_text_en': null,
          'content': {'question_text': 'Visible prompt', 'image_url': 17},
        })));
    expect(t.takeException(), isNull);
    expect(find.text('Visible prompt'), findsOneWidget);
    expect(find.text('Igaz'), findsOneWidget);
  });

  testWidgets('holding Space submits once and leaving the quiz preserves the queued answer', (t) async {
    await t.runAsync(db.ensureSubmissionStorage);
    final posted = Completer<String>();
    final response = Completer<Map<String, dynamic>>();
    addTearDown(() {
      if (!response.isCompleted) response.complete({});
    });
    when(api.post('/quiz/answer', any)).thenAnswer((call) {
      posted.complete(call.positionalArguments[1]['submissionId'] as String);
      return response.future;
    });
    await t.pumpWidget(app(quiz()));
    await t.pump();
    final controller = t.element(find.text('Visible quiz question')).read<QuizController>();
    controller.selectAnswer('opt_second');
    await t.runAsync(() async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.space);
    });
    for (var i = 0; i < 20 && !posted.isCompleted; i++) {
      await t.pump();
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(posted.isCompleted, true);
    expect(controller.state.isAnswerChecked, true);
    await t.sendKeyRepeatEvent(LogicalKeyboardKey.space);
    await t.sendKeyUpEvent(LogicalKeyboardKey.space);
    expect(controller.state.questionIndex, 0);
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() async {
      response.complete({'submissionId': await posted.future, 'isCorrect': true});
      await queue.flush();
      expect(await db.customSelect('SELECT * FROM pending_submissions').get(), isEmpty);
    });
    verify(api.post('/quiz/answer', any)).called(1);
    expect(t.takeException(), isNull);
  });

  testWidgets('an offline answer shows pending sync until the server receipt arrives', (t) async {
    when(api.post('/quiz/answer', any)).thenThrow(const NetworkException());
    await t.pumpWidget(app(quiz()));
    final controller = t.element(find.text('Visible quiz question')).read<QuizController>();
    controller.selectAnswer('opt_second');
    await t.runAsync(controller.submitAnswer);
    await t.pump();
    expect(find.text('Answer saved on this device. Waiting to sync.'), findsOneWidget);
    expect(find.text('CONTINUE'), findsOneWidget);
    when(api.post('/quiz/answer', any)).thenAnswer((call) async => {
      'submissionId': call.positionalArguments[1]['submissionId'],
      'isCorrect': true,
    });
    await t.runAsync(queue.flush);
    await t.pump();
    expect(find.text('Answer saved on this device. Waiting to sync.'), findsNothing);
    expect(find.text('CONTINUE'), findsOneWidget);
  });

  for (final language in ['hu', 'en']) {
    testWidgets('cardiology feedback explains the answer and reports the shown revision in $language', (t) async {
      const topic = '$cardiovascularLearningPathTopic-conduction';
      final item = {...question, 'topic_slug': topic, 'content_revision': 4,
        'metadata': {'review_concept': {'en': 'AV dissociation', 'hu': 'az AV-disszociációt'}},
      };
      when(api.post('/quiz/answer', any)).thenAnswer((call) async => {
        'submissionId': call.positionalArguments[1]['submissionId'],
        'isCorrect': false, 'topicSlug': topic, 'correctAnswer': 'True',
        'explanation': 'The atria and ventricles beat independently.',
        'explanation_hu': 'A pitvarok és a kamrák egymástól függetlenül működnek.',
      });
      when(api.post('/reports', any)).thenAnswer((_) async => {'reportId': 28});
      when(api.get('/quiz/continuation/$cardiovascularLearningPathTopic')).thenAnswer((_) async => {
        'nameEn': 'Cardiac conduction', 'nameHu': 'A szív ingerületvezetése',
        'questionIds': [7], 'missedCount': 1,
      });
      await t.pumpWidget(app(QuizSessionScreen(systemName: 'Cardiology',
          systemSlug: topic, initialData: item), lang: language));
      final prompt = find.text('Visible quiz question');
      final labels = AppLocalizations.of(t.element(prompt))!;
      final controller = t.element(prompt).read<QuizController>();
      Future<void> render() async {
        await t.pump();
        await t.pump(const Duration(milliseconds: 350));
      }
      controller.selectAnswer('opt_first');
      await t.runAsync(controller.submitAnswer);
      await render();
      expect(find.text(labels.quizFeedbackReviewConcept(language == 'hu' ? 'az AV-disszociációt' : 'AV dissociation')), findsOneWidget);
      expect(find.text(labels.quizFeedbackCorrectAnswer(language == 'hu' ? 'Második' : 'True')), findsOneWidget);
      expect(find.text(language == 'hu' ? 'A pitvarok és a kamrák egymástól függetlenül működnek.'
          : 'The atria and ventricles beat independently.'), findsOneWidget);
      await t.ensureVisible(find.text(labels.quizReportIssue));
      await t.pump();
      await t.tap(find.text(labels.quizReportIssue));
      await render();
      await t.tap(find.byType(DropdownButtonFormField<String>));
      await render();
      await t.tap(find.text(labels.quizReportTranslation).last);
      await render();
      await t.enterText(find.byType(TextField), 'Example report');
      await t.tap(find.text(labels.quizReportSend));
      await render();
      verify(api.post('/reports', {
        'questionId': 7, 'questionRevision': 4, 'language': language,
        'reasonCategory': 'translation', 'description': 'Example report',
      })).called(1);
      expect(find.text(labels.quizReportSent), findsOneWidget);
      await t.ensureVisible(find.text(labels.quizFinishPractice));
      await t.pump();
      await t.tap(find.text(labels.quizFinishPractice));
      await render();
      expect(find.byType(QuizPracticeSummary), findsOneWidget);
      expect(find.text(labels.quizReportIssue), findsOneWidget);
    });
  }

  for (final (language, size) in [('en', const Size(1024, 800)), ('hu', const Size(360, 640))]) {
    testWidgets('Bloom demotion opens the right foundation and restores level practice in $language', (t) async {
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));
      const topic = '$quizLearningPathTopic-filtration';
      const nameEn = 'Glomerular filtration';
      const nameHu = 'Glomeruláris filtráció';
      final start = {...question, 'topic_slug': topic, 'progressTopicSlug': quizLearningPathTopic,
        'progressResponseId': '7', 'currentBloom': 2, 'bloomAssessmentToken': 'current-visit'};
      final foundation = {...start, 'id': 8, 'bloom_level': 1, 'currentBloom': 1, 'progressResponseId': '8',
        'bloomAssessmentToken': null, 'question_text_en': 'Foundation question'};
      when(api.get(any)).thenAnswer((_) async => {...start, 'id': 9, 'currentBloom': 1,
        'progressResponseId': '9', 'question_text_en': 'First assessment at level one'});
      when(api.get('/quiz/questions/8')).thenAnswer((_) async => foundation);
      when(api.get('/quiz/continuation/renal-system')).thenAnswer((_) async => {
        'topicSlug': topic, 'progressTopicSlug': quizLearningPathTopic,
        'nameEn': nameEn, 'nameHu': nameHu, 'questionIds': [7],
        'bloomProgress': {'currentLevel': 1, 'transition': 'DEMOTION', 'focusSlug': topic,
          'targetedReview': true, 'nameEn': nameEn, 'nameHu': nameHu, 'reviewQuestionIds': [8],
          'rootNameEn': 'Renal system', 'rootNameHu': 'A veseműködés kórélettana'},
      });
      when(api.post('/quiz/start', any)).thenAnswer((_) async => {'id': 42});
      when(api.post('/quiz/answer', any)).thenAnswer((call) async {
        final payload = call.positionalArguments[1] as Map;
        final review = payload['questionId'] == 8;
        expect(payload['bloomAssessmentToken'], review ? null : 'current-visit');
        return {'submissionId': payload['submissionId'], 'topicSlug': quizLearningPathTopic,
          'responseId': review ? '9' : '8', 'isCorrect': review, 'currentBloom': 1,
          'streakProgress': 0.0, if (!review) 'event': 'DEMOTION'};
      });
      await t.pumpWidget(app(QuizSessionScreen(systemName: 'Renal', systemSlug: topic, initialData: start), lang: language));
      final label = find.text('Visible quiz question');
      final strings = AppLocalizations.of(t.element(label))!;
      Future<void> tapLabel(String text) async {
        final button = find.text(text);
        await t.ensureVisible(button);
        await t.pump();
        if (t.getCenter(button).dy >= size.height) {
          final scrollable = find.ancestor(of: button, matching: find.byType(Scrollable));
          await t.drag(scrollable.first, const Offset(0, -180));
          await t.pump(const Duration(milliseconds: 400));
        }
        await t.tap(button.hitTestable());
        await t.pump();
        await t.pump();
      }
      Future<void> submit(Finder prompt, String option) async {
        final controller = t.element(prompt).read<QuizController>();
        controller.selectAnswer(option);
        await t.runAsync(controller.submitAnswer);
        await t.pump();
      }

      await submit(label, 'opt_first');
      await tapLabel(strings.quizFinishPractice);
      expect(find.text(language == 'hu' ? 'A veseműködés kórélettana' : 'Renal system'), findsOneWidget);
      expect(find.text(strings.quizBloomCurrentLevel(1)), findsOneWidget);
      expect(find.text(strings.quizBloomDemoted), findsOneWidget);
      expect(find.text(strings.quizBloomFoundationReason(language == 'hu' ? nameHu : nameEn)), findsOneWidget);
      await tapLabel(strings.quizBloomStartFoundation);
      verify(api.get('/quiz/questions/8')).called(1);
      await submit(find.text('Foundation question'), 'opt_second');
      await tapLabel(language == 'hu' ? 'FOLYTATÁS' : 'CONTINUE');
      await tapLabel(strings.quizBloomResumeAssessment);
      await t.pump();
      expect(find.text('First assessment at level one'), findsOneWidget);
      verify(api.get('/quiz/next?topic=renal-system')).called(1);
    });
  }

  for (final (language, size) in [('en', const Size(1024, 800)), ('hu', const Size(360, 640))]) {
    testWidgets('pilot can finish and retry the missed question in $language', (t) async {
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));
      final pilotQuestion = {...question,
        'topic_slug': quizLearningPathTopic,
        'question_text_hu': 'Látható kvízkérdés',
      };
      when(api.get(any)).thenAnswer((_) async => pilotQuestion);
      var toReview = <int>[];
      when(api.get('/quiz/continuation/renal-system')).thenAnswer((_) async => {
        'nameEn': 'Renal system', 'questionIds': toReview,
      });
      when(api.post('/quiz/start', any)).thenAnswer((_) async => {'id': 42});
      when(api.post('/quiz/answer', any)).thenAnswer((call) async {
        final payload = call.positionalArguments[1] as Map;
        final correct = payload['userAnswer'] == 'opt_second';
        toReview = correct ? [] : [7];
        return {'submissionId': payload['submissionId'],
          'isCorrect': correct,
          'topicSlug': quizLearningPathTopic, 'correctAnswer': 'True'};
      });
      late BuildContext home;
      await t.pumpWidget(app(Builder(builder: (context) {
        home = context;
        return const Scaffold(body: Text('Room'));
      }), lang: language));
      final strings = AppLocalizations.of(home)!;
      final prompt = language == 'hu' ? 'Látható kvízkérdés' : 'Visible quiz question';
      final topic = language == 'hu' ? 'A veseműködés kórélettana' : 'Renal system';
      final started = openRoomQuiz(home, topic, quizLearningPathTopic, 1);
      for (var i = 0; i < 7; i++) {
        await t.pump(const Duration(milliseconds: 500));
      }
      final label = find.text(prompt);
      Future<void> tapLabel(String text) async {
        final button = find.text(text);
        await t.ensureVisible(button);
        await t.tap(button);
        await t.pump();
        await t.pump();
      }
      Future<void> submit(String option, String feedback) async {
        final controller = t.element(label).read<QuizController>();
        await t.runAsync(() async {
          controller.selectAnswer(option);
          await controller.submitAnswer();
        });
        await t.pump();
        expect(controller.state.isAwaitingReceipt, false);
        expect(find.text(feedback), findsOneWidget);
      }

      await submit('opt_first', language == 'hu' ? 'HELYTELEN!' : 'INCORRECT');
      await tapLabel(strings.quizFinishPractice);
      expect(find.text(topic), findsOneWidget);
      expect(find.text(strings.quizPracticeIncorrect(1)), findsOneWidget);
      expect(find.text(strings.quizQuestionsToReview), findsOneWidget);
      expect(label, findsOneWidget);

      await tapLabel(strings.quizRetryMissedQuestions);
      verify(api.get('/quiz/questions/7')).called(1);
      await t.pump();
      expect(label, findsOneWidget);
      await submit('opt_second', language == 'hu' ? 'HELYES!' : 'CORRECT!');
      await tapLabel(language == 'hu' ? 'FOLYTATÁS' : 'CONTINUE');
      expect(find.text(strings.quizReviewPracticeCorrect(1)), findsOneWidget);
      expect(find.text(strings.quizQuestionsToReview), findsNothing);
      expect(find.text(strings.quizReportIssue), findsOneWidget);
      expect(find.text(strings.quizContinueTopicPractice), findsOneWidget);
      await tapLabel(strings.quizReturnToRoom);
      await t.pump(const Duration(milliseconds: 500));
      expect(await started, true);
      expect(find.text('Room'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  for (final language in ['hu', 'en']) {
    for (final offersEcg in [true, false]) {
      testWidgets('cardiology explains and opens its recommendation in $language (ECG: $offersEcg)', (t) async {
        final child = offersEcg ? 'conduction' : 'heart-failure';
        final nameEn = offersEcg ? 'Cardiac conduction' : 'Heart failure';
        final nameHu = offersEcg ? 'A szív ingerületvezetése' : 'Szívelégtelenség';
        final localizedName = language == 'hu' ? nameHu : nameEn;
        final topic = '$cardiovascularLearningPathTopic-$child';
        when(api.get('/quiz/continuation/$topic')).thenAnswer((_) async => {
          'topicSlug': topic, 'nameEn': nameEn, 'nameHu': nameHu,
          'missedCount': 2, 'questionIds': [8, 7],
          if (offersEcg) 'ecgCaseId': 12,
        });
        when(api.get('/quiz/questions/8')).thenAnswer((_) async =>
            {...question, 'id': 8, 'topic_slug': topic, 'question_text_en': 'Targeted quiz question'});
        when(api.get('/ecg/cases')).thenAnswer((_) async => [
          {'id': 12, 'findings_json': {'history_en': 'Selected case', 'history_hu': 'Kiválasztott eset'}},
        ]);
        when(api.get('/ecg/diagnoses')).thenAnswer((_) async => []);
        when(api.post('/quiz/start', any)).thenAnswer((_) async => {'id': 42});
        when(api.post('/quiz/answer', any)).thenAnswer((call) async => {
          'submissionId': call.positionalArguments[1]['submissionId'],
          'topicSlug': topic,
          'isCorrect': false,
        });
        await t.pumpWidget(app(QuizSessionScreen(
          systemName: 'Cardiology', systemSlug: topic,
          initialData: {...question, 'topic_slug': topic},
        ), lang: language));
        final label = find.text('Visible quiz question');
        final strings = AppLocalizations.of(t.element(label))!;
        final controller = t.element(label).read<QuizController>();
        await t.runAsync(() async {
          controller.selectAnswer('opt_first');
          await controller.submitAnswer();
        });
        await t.pump();
        await t.tap(find.text(strings.quizFinishPractice));
        await t.pump();
        await t.pump();
        expect(find.text(strings.quizRecommendationReason(localizedName, 2)), findsOneWidget);
        if (offersEcg) {
          expect(find.text(strings.quizRelatedEcgReason(localizedName)), findsOneWidget);
          await t.tap(find.text(strings.quizStartRelatedEcg));
          await t.pump();
          await t.pump(const Duration(milliseconds: 400));
          final screen = find.byType(ECGPracticeScreen);
          expect(t.widget<ECGPracticeScreen>(screen).initialContinuation?.caseId, 12);
          expect(find.text(language == 'hu' ? 'Kiválasztott eset' : 'Selected case'), findsOneWidget);
        } else {
          expect(find.text(strings.quizStartRelatedEcg), findsNothing);
          await t.tap(find.text(strings.quizRetryMissedQuestions));
          await t.pump();
          await t.pump();
          expect(find.text('Targeted quiz question'), findsOneWidget);
          verify(api.get('/quiz/questions/8')).called(1);
        }
      });
    }
  }

  testWidgets('pilot results replace pending answers with their server grade', (t) async {
    final staleRecommendation = Completer<dynamic>();
    var recommendationReads = 0;
    when(api.get('/quiz/continuation/renal-system')).thenAnswer((_) async {
      recommendationReads++;
      if (recommendationReads == 1) return staleRecommendation.future;
      return {'nameEn': 'Renal', 'questionIds': [7]};
    });
    when(api.post('/quiz/answer', any)).thenThrow(const NetworkException());
    await t.pumpWidget(app(QuizSessionScreen(
      systemName: 'Renal', systemSlug: quizLearningPathTopic, initialData: question,
    )));
    final controller = t.element(find.text('Visible quiz question')).read<QuizController>();
    await t.runAsync(() async {
      controller.selectAnswer('opt_first');
      await controller.submitAnswer();
    });
    await t.pump();
    await t.tap(find.text('Finish and see results'));
    await t.pump();
    expect(find.text('One answer is waiting to sync.'), findsOneWidget);
    expect(find.text('Checking what to review…'), findsOneWidget);
    when(api.post('/quiz/answer', any)).thenAnswer((call) async => {
      'submissionId': call.positionalArguments[1]['submissionId'],
      'isCorrect': false,
    });
    await t.runAsync(queue.flush);
    await t.pump();
    await t.pump();
    staleRecommendation.complete({'nameEn': 'Renal', 'questionIds': []});
    await t.pump();
    expect(recommendationReads, 2);
    expect(find.text('One answer is waiting to sync.'), findsNothing);
    expect(find.text('1 incorrect'), findsOneWidget);
    expect(find.text('Retry missed questions'), findsOneWidget);
  });

  testWidgets('a correct round offers earlier unresolved questions before new practice', (t) async {
    final recommendation = Completer<dynamic>();
    when(api.get('/quiz/continuation/renal-system')).thenAnswer((_) => recommendation.future);
    when(api.get('/quiz/questions/8')).thenAnswer((_) async => {
      ...question, 'id': 8, 'question_text_en': 'Previously missed question',
      'topic_slug': quizLearningPathTopic,
    });
    when(api.post('/quiz/start', any)).thenAnswer((_) async => {'id': 42});
    when(api.post('/quiz/answer', any)).thenAnswer((call) async => {
      'submissionId': call.positionalArguments[1]['submissionId'],
      'isCorrect': true,
    });
    await t.pumpWidget(app(QuizSessionScreen(
      systemName: 'Renal', systemSlug: quizLearningPathTopic, initialData: question,
    )));
    final controller = t.element(find.text('Visible quiz question')).read<QuizController>();
    await t.runAsync(() async {
      controller.selectAnswer('opt_second');
      await controller.submitAnswer();
    });
    await t.pump();
    await t.tap(find.text('Finish and see results'));
    await t.pump();
    expect(find.text('1 correct'), findsOneWidget);
    expect(find.text('Keep practicing this topic'), findsNothing);

    recommendation.complete({'nameEn': 'Renal', 'questionIds': [8]});
    await t.pump();
    expect(find.text('There are missed questions from earlier practice to review.'), findsOneWidget);
    await t.tap(find.text('Retry missed questions'));
    await t.pump();
    await t.pump();
    expect(find.text('Previously missed question'), findsOneWidget);
    verify(api.get('/quiz/questions/8')).called(1);
  });

  testWidgets('a stalled recommendation does not prevent reviewing a confirmed local mistake', (t) async {
    final stalled = Completer<dynamic>();
    when(api.get('/quiz/continuation/renal-system')).thenAnswer((_) => stalled.future);
    when(api.post('/quiz/answer', any)).thenAnswer((call) async => {
      'submissionId': call.positionalArguments[1]['submissionId'],
      'isCorrect': false,
    });
    await t.pumpWidget(app(QuizSessionScreen(
      systemName: 'Renal', systemSlug: quizLearningPathTopic, initialData: question,
    )));
    final controller = t.element(find.text('Visible quiz question')).read<QuizController>();
    await t.runAsync(() async {
      controller.selectAnswer('opt_first');
      await controller.submitAnswer();
    });
    await t.pump();
    await t.tap(find.text('Finish and see results'));
    await t.pump();
    expect(find.text('Checking what to review…'), findsOneWidget);

    await t.pump(const Duration(seconds: 4));
    await t.pump();
    expect(find.text('Retry missed questions').hitTestable(), findsOneWidget);
    expect(find.text('Visible quiz question'), findsOneWidget);
    stalled.complete(null);
    await t.pump();
  });

  testWidgets('the coin effect removes its completed overlay', (t) async {
    when(api.post('/quiz/answer', any)).thenAnswer((call) async => {
          'submissionId': call.positionalArguments[1]['submissionId'],
          'isCorrect': true,
          'correctAnswer': 'True',
          'topicSlug': 'renal',
          'coinsEarned': 1,
        });
    await t.pumpWidget(app(quiz()));
    final controller = Provider.of<QuizController>(
        t.element(find.text('Visible quiz question')),
        listen: false);
    await t.runAsync(() async {
      controller.selectAnswer('opt_second');
      await controller.submitAnswer();
      await Future<void>.delayed(Duration.zero);
    });
    await t.pump();
    expect(find.byType(CoinParticle), findsOneWidget);
    await t.pump(const Duration(seconds: 2));
    await t.pump();
    expect(find.byType(CoinParticle), findsNothing);
    expect(auth.refreshes, 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'finishing a covered quiz loader preserves the dialog and the route underneath it',
      (t) async {
    final handshake = Completer<dynamic>();
    when(api.post('/quiz/start', any)).thenAnswer((_) => handshake.future);
    late BuildContext home;
    bool? finished;
    await t.pumpWidget(app(Builder(builder: (context) {
      home = context;
      return const Scaffold(body: Text('Room'));
    })));
    openRoomQuiz(home, 'Renal', 'renal', 1).then((value) => finished = value);
    await t.pump();
    expect(await openRoomQuiz(home, 'Another section', 'other', 1), isFalse);
    await t.pump(const Duration(seconds: 1));
    final navigator = Navigator.of(home);
    final dialog = showDialog<void>(
        context: home,
        builder: (_) => const AlertDialog(title: Text('Unrelated dialog')));
    await t.pump();
    handshake.complete({'id': 10});
    for (var i = 0; i < 7; i++) {
      await t.pump(const Duration(milliseconds: 500));
    }
    expect(find.text('Unrelated dialog'), findsOneWidget);
    navigator.pop();
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await dialog;
    expect(find.text('Visible quiz question'), findsOneWidget);
    navigator.pop();
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(finished, true);
    expect(find.text('Room'), findsOneWidget);
  });

  testWidgets(
      'a second room camera motion replaces the first and disposal cancels an active ticker',
      (t) async {
    final transform = TransformationController();
    final camera = RoomCamera(transform, t);
    camera.animateTo(
        Matrix4.translationValues(80, 0, 0), const Duration(seconds: 2));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    camera.animateTo(
        Matrix4.translationValues(5, 0, 0), const Duration(milliseconds: 100));
    await t.pump();
    await t.pump(const Duration(milliseconds: 150));
    expect(transform.value.getTranslation().x, closeTo(5, 0.001));
    await t.pump(const Duration(seconds: 2));
    expect(transform.value.getTranslation().x, closeTo(5, 0.001));
    camera.animateTo(Matrix4.identity(), const Duration(seconds: 2));
    camera.dispose();
    transform.dispose();
    await t.pump(const Duration(seconds: 3));
    expect(t.takeException(), isNull);
  });
}
