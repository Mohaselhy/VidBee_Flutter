import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vidbee_flutter/core/models/models.dart';
import 'package:vidbee_flutter/core/database/download_history_dao.dart';
import 'package:vidbee_flutter/features/history/history_page.dart';
import 'package:vidbee_flutter/core/providers/service_providers.dart';
import 'package:vidbee_flutter/core/services/services.dart';
import 'package:vidbee_flutter/core/services/background_download_service.dart';
import 'package:vidbee_flutter/features/download/add_url_dialog.dart';
import 'package:vidbee_flutter/main.dart';

const _shareChannel = MethodChannel('com.vidbee.share');
const _quickActionChannel = MethodChannel('com.vidbee.quick_action');
const _shareReturnChannel = MethodChannel('com.vidbee.share_return');
const _downloadPath = '/tmp/vidbee-share-test';
const _format = VideoFormat(
  formatId: 'test',
  ext: 'mp4',
  width: 640,
  height: 360,
);
const _videoInfo = VideoInfo(
  id: 'video',
  title: 'Shared video',
  formats: [_format],
);

Finder get _advancedDialog => find.byWidgetPredicate(
  (widget) => widget is AddUrlDialog && !widget.inline,
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late List<String> pendingShares;
  late List<String> pendingQuickActions;
  late _FakeDownloads downloads;
  late _FakeExtractor extractor;
  late List<String> returnedShares;
  late _NotificationHistoryDao historyDao;
  late HistoryService history;

  setUp(() {
    pendingShares = [];
    pendingQuickActions = [];
    downloads = _FakeDownloads();
    extractor = _FakeExtractor();
    returnedShares = [];
    historyDao = _NotificationHistoryDao();
    history = HistoryService(historyDao);
    NotificationService().takePendingTaps();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _shareReturnChannel, (call) async {
        expect(call.method, 'returnToSource');
        returnedShares.add(call.method);
        return true;
      },
    );
    SharedPreferences.setMockInitialValues({
      'download_path': _downloadPath,
      'language': 'en',
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_shareChannel, (
      call,
    ) async {
      expect(call.method, 'takeSharedTexts');
      final texts = List.of(pendingShares);
      pendingShares.clear();
      return texts;
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _quickActionChannel, (call) async {
        expect(call.method, 'takePasteDownloads');
        final texts = List.of(pendingQuickActions);
        pendingQuickActions.clear();
        return texts;
      },
    );
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _shareChannel,
      null,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_quickActionChannel, null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_shareReturnChannel, null);
  });

  Future<void> pumpApp(WidgetTester tester, {BackgroundDownloadService? background}) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadServiceProvider.overrideWithValue(downloads),
          ytDlpServiceProvider.overrideWithValue(extractor),
          downloadHistoryDaoProvider.overrideWithValue(historyDao),
          historyServiceProvider.overrideWithValue(history),
          if (background != null)
            backgroundDownloadServiceProvider.overrideWithValue(background),
        ],
        child: const VidBeeApp(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> notifyShare(Iterable<String> texts) async {
    pendingShares.addAll(texts);
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      _shareChannel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('shareReceived'),
      ),
      (_) {},
    );
  }

  testWidgets(
    'cold share prefills the dialog and uses the normal download flow',
    (tester) async {
      const url = 'https://youtu.be/123';
      pendingShares.add('Shared video: $url');
      await pumpApp(tester);

      expect(_advancedDialog, findsOneWidget);
      expect(
        tester.widget<TextField>(find.descendant(of: _advancedDialog, matching: find.byType(TextField))).autofocus,
        isFalse,
      );
      expect(find.text(url), findsOneWidget);
      expect(extractor.requests, isEmpty);
      expect(downloads.tasks, isEmpty);

      await tester.tap(find.widgetWithText(FilledButton, 'Parse'));
      await tester.pumpAndSettle();
      expect(extractor.requests, [url]);
      expect(find.text(_videoInfo.title), findsOneWidget);
      expect(downloads.tasks, isEmpty);

      await tester.tap(find.descendant(of: _advancedDialog, matching: find.widgetWithText(FilledButton, 'Download')));
      await tester.pumpAndSettle();
      expect(_advancedDialog, findsNothing);
      final task = downloads.tasks.single;
      expect(task.url, url);
      expect(task.downloadPath, _downloadPath);
      expect(task.selectedFormat, _format);
    },
  );

  testWidgets('warm shares wait for an open dialog and import in order', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpApp(tester);
    await tester.tap(find.byTooltip('Add URL'));
    await tester.pumpAndSettle();
    await tester.enterText(find.descendant(of: _advancedDialog, matching: find.byType(TextField)), 'manual draft');

    const first = 'https://b23.tv/first';
    const second = 'https://example.com/second';
    await notifyShare(['标题 $first。', second]);
    await tester.pumpAndSettle();
    expect(_advancedDialog, findsOneWidget);
    expect(find.text('manual draft'), findsOneWidget);

    for (final url in [first, second]) {
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(_advancedDialog, findsOneWidget);
      expect(find.text(url), findsOneWidget);
    }

    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    await notifyShare([]);
    await tester.pumpAndSettle();
    expect(_advancedDialog, findsNothing);
  });

  testWidgets('quick download parses and enqueues with one tap', (tester) async {
    const url = 'https://example.com/video';
    await pumpApp(tester);
    final field = find.byKey(const ValueKey('quick-download-url'));
    final button = find.byKey(const ValueKey('quick-download-button'));
    expect(field, findsOneWidget);
    expect(button, findsOneWidget);
    await tester.enterText(field, url);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(extractor.requests, [url]);
    expect(downloads.tasks.single.url, url);
    expect(downloads.tasks.single.selectedFormat, _format);
    expect(downloads.tasks.single.downloadPath, _downloadPath);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(_advancedDialog, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping empty quick field fills copied URL without overwriting a draft', (tester) async {
    const url = 'https://example.com/copied';
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) => SynchronousFuture<Object?>(
        call.method == 'Clipboard.getData'
            ? <String, dynamic>{'text': 'Shared video: $url'}
            : call.method == 'Clipboard.hasStrings'
                ? <String, dynamic>{'value': true}
                : null,
      ),
    );
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform, null,
    ));
    await pumpApp(tester);
    final field = find.byKey(const ValueKey('quick-download-url'));
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, url);
    await tester.enterText(field, 'https://example.com/draft');
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, 'https://example.com/draft');
    expect(tester.takeException(), isNull);
  });

  testWidgets('foreground lease starts before slow parsing and lasts until enqueue', (tester) async {
    const channel = MethodChannel('com.vidbee.background_download');
    final calls = <String>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      channel.setMethodCallHandler(null);
    });
    final background = BackgroundDownloadService(isAndroid: true);
    final gate = Completer<VideoInfo?>();
    extractor.gate = gate;
    await pumpApp(tester, background: background);
    const url = 'https://example.com/slow';
    await tester.enterText(find.byKey(const ValueKey('quick-download-url')), url);
    await tester.tap(find.byKey(const ValueKey('quick-download-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(calls, ['start']);
    expect(extractor.requests, [url]);
    expect(downloads.tasks, isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    gate.complete(_videoInfo);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(downloads.tasks.single.url, url);
    expect(calls, ['start', 'stop']);
    expect(tester.takeException(), isNull);
  });

  Future<void> notifyQuickAction(String text) async {
    pendingQuickActions.add(text);
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      _quickActionChannel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('pasteDownloadReceived'),
      ),
      (_) {},
    );
  }

  testWidgets('cold launcher shortcut starts exactly one download', (tester) async {
    const url = 'https://example.com/shortcut';
    pendingQuickActions.add('Copied video: $url');
    await pumpApp(tester);
    await tester.pumpAndSettle();
    expect(extractor.requests, [url]);
    expect(downloads.tasks.single.url, url);
    expect(_advancedDialog, findsNothing);
    expect(returnedShares, isEmpty);
  });

  testWidgets('warm launcher shortcut replaces old draft and ignores invalid clipboard', (tester) async {
    await pumpApp(tester);
    final field = find.byKey(const ValueKey('quick-download-url'));
    await tester.enterText(field, 'https://example.com/old');
    await notifyQuickAction('Not a link');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(extractor.requests, isEmpty);
    await tester.enterText(field, 'https://example.com/old');
    const url = 'https://example.com/new';
    await notifyQuickAction('Copied video: $url');
    await tester.pumpAndSettle();
    expect(extractor.requests, [url]);
    expect(downloads.tasks.single.url, url);
    expect(_advancedDialog, findsNothing);
  });

  testWidgets('Facebook cold share downloads once and automatically returns', (tester) async {
    const url = 'https://www.facebook.com/share/r/example/';
    pendingShares.add('Video: $url');
    await pumpApp(tester);
    await tester.pumpAndSettle();
    expect(extractor.requests, [url]);
    expect(downloads.tasks.single.url, url);
    expect(returnedShares, ['returnToSource']);
    expect(_advancedDialog, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Facebook warm share returns after foreground startup and before parsing completes', (tester) async {
    const channel = MethodChannel('com.vidbee.background_download');
    final calls = <String>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_shareReturnChannel, (call) async {
      expect(call.method, 'returnToSource');
      expect(calls, ['start']);
      expect(downloads.tasks, isEmpty);
      expect(extractor.requests, isEmpty);
      returnedShares.add(call.method);
      return true;
    });
    addTearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      channel.setMethodCallHandler(null);
    });
    final background = BackgroundDownloadService(isAndroid: true);
    final gate = Completer<VideoInfo?>();
    extractor.gate = gate;
    await pumpApp(tester, background: background);
    final field = find.byKey(const ValueKey('quick-download-url'));
    await tester.enterText(field, 'https://example.com/old');
    const url = 'https://fb.watch/example/';
    await notifyShare([url]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(returnedShares, ['returnToSource']);
    expect(extractor.requests, [url]);
    expect(downloads.tasks, isEmpty);
    expect(tester.widget<TextField>(field).controller!.text, url);
    gate.complete(_videoInfo);
    await tester.pumpAndSettle();
    expect(downloads.tasks.single.url, url);
    expect(calls, ['start', 'stop']);
    expect(_advancedDialog, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ordinary Facebook post and lookalike host retain review dialog', (tester) async {
    await pumpApp(tester);
    const urls = [
      'https://www.facebook.com/person/posts/123',
      'https://facebook.com.example.org/reel/123',
    ];
    for (final url in urls) {
      await notifyShare([url]);
      await tester.pumpAndSettle();
      expect(_advancedDialog, findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
    }
    expect(returnedShares, isEmpty);
    expect(extractor.requests, isEmpty);
  });

  testWidgets('cold completion notification opens the exact saved file', (tester) async {
    const channel = MethodChannel('com.vidbee.file_opener');
    final opened = <String>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'openFile');
      expect(call.arguments['preferDefault'], isTrue);
      opened.add(call.arguments['filePath'] as String);
      return true;
    });
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    historyDao.tasks.addAll([
      _notificationTask('first', '/downloads/First.mp4'),
      _notificationTask('second', '/downloads/Second.mp4'),
    ]);
    NotificationService().acceptTapPayload('completed:first');
    await pumpApp(tester);
    expect(opened, ['/downloads/First.mp4']);
    NotificationService().acceptTapPayload('completed:second');
    await tester.pumpAndSettle();
    expect(opened, ['/downloads/First.mp4', '/downloads/Second.mp4']);
  });

  testWidgets('missing completion file opens History and progress returns to Downloads', (tester) async {
    await pumpApp(tester);
    NotificationService().acceptTapPayload('completed:missing');
    await tester.pumpAndSettle();
    expect(find.byType(HistoryPage), findsOneWidget);
    NotificationService().acceptTapPayload('downloads');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quick-download-url')), findsOneWidget);
    NotificationService().acceptTapPayload('history');
    await tester.pumpAndSettle();
    expect(find.byType(HistoryPage), findsOneWidget);
    final channel = const MethodChannel('com.vidbee.download_navigation');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'takeDownloadsNavigation');
      return true;
    });
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('downloadsRequested'),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quick-download-url')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('non-link text shows a message without opening a dialog', (
    tester,
  ) async {
    await pumpApp(tester);
    await notifyShare(['Only a title']);
    await tester.pumpAndSettle();

    expect(_advancedDialog, findsNothing);
    expect(
      find.text('The shared text does not contain a video link.'),
      findsOneWidget,
    );
    expect(extractor.requests, isEmpty);
  });
}

class _FakeExtractor implements YtDlpService {
  final requests = <String>[];
  Completer<VideoInfo?>? gate;

  @override
  Future<VideoInfo?> getVideoInfo(String url, {String? customUA}) async {
    requests.add(url);
    return gate == null ? _videoInfo : await gate!.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDownloads implements DownloadService {
  final tasks = <DownloadTask>[];

  @override
  Future<void> initialize() async {}

  @override
  List<DownloadTask> getAllTasks() => List.of(tasks);

  @override
  Future<DownloadTask> addTask({
    required String url,
    DownloadType type = DownloadType.video,
    VideoFormat? selectedFormat,
    String? title,
    String? thumbnail,
    String? channel,
    String? duration,
    int? fileSize,
    String? downloadPath,
  }) async {
    final task = DownloadTask(
      id: 'shared-video',
      url: url,
      type: type,
      title: title,
      status: DownloadStatus.pending,
      createdAt: 0,
      selectedFormat: selectedFormat,
      downloadPath: downloadPath,
    );
    tasks.add(task);
    return task;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

DownloadTask _notificationTask(String id, String path) => DownloadTask(
  id: id,
  url: 'https://example.com/$id',
  type: DownloadType.video,
  status: DownloadStatus.completed,
  createdAt: 1000,
  downloadPath: path,
);

class _NotificationHistoryDao implements DownloadHistoryDao {
  final tasks = <DownloadTask>[];

  @override
  Future<DownloadTask?> getDownloadHistoryById(String id) async =>
      tasks.where((task) => task.id == id).firstOrNull;

  @override
  Future<List<DownloadTask>> getAllDownloadHistory() async => List.of(tasks);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
