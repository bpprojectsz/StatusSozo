import 'dart:async';
// Test helper: a full app shell (theme, localisation, AppScope, ToastHost)
// around a screen, built on the shared fakes.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:statussozo/app/app_scope.dart';
import 'package:statussozo/app/app_services.dart';
import 'package:statussozo/core/models/app_language.dart';
import 'package:statussozo/core/models/app_settings.dart';
import 'package:statussozo/core/models/folder_grant.dart';
import 'package:statussozo/core/models/status_item.dart';
import 'package:statussozo/core/models/status_source.dart';
import 'package:statussozo/design/design.dart';
import 'package:statussozo/l10n/gen/app_localizations.dart';
import 'package:statussozo/widgets/feedback/toast_host.dart';

import '../fakes/fakes.dart';

/// Everything a screen test needs: the fakes and the container built on them.
class Rig {
  Rig._({
    required this.status,
    required this.saved,
    required this.store,
    required this.thumbs,
    required this.share,
    required this.links,
    required this.haptics,
    required this.video,
    required this.adService,
    required this.consent,
    required this.services,
    required _AdTiming adTiming,
  }) : _adTiming = adTiming;

  /// [store] lets a second rig start from what an earlier one saved, which is
  /// how a restart is simulated.
  factory Rig({FakeSettingsStore? store}) {
    final FakeStatusRepository status = FakeStatusRepository();
    final FakeSavedRepository saved = FakeSavedRepository();
    final FakeSettingsStore settingsStore = store ?? FakeSettingsStore();
    final FakeThumbnailSource thumbs = FakeThumbnailSource();
    final FakeShareService share = FakeShareService();
    final FakeLinkLauncher links = FakeLinkLauncher();
    final FakeHapticsService haptics = FakeHapticsService();
    final FakeVideoSessionFactory video = FakeVideoSessionFactory();
    final FakeAdService adService = FakeAdService();
    final FakeConsentService consent = FakeConsentService();
    final _AdTiming timing = _AdTiming();
    return Rig._(
      adTiming: timing,
      status: status,
      saved: saved,
      store: settingsStore,
      thumbs: thumbs,
      share: share,
      links: links,
      haptics: haptics,
      video: video,
      adService: adService,
      consent: consent,
      services: AppServices.forTesting(
        statusRepository: status,
        savedRepository: saved,
        thumbnails: thumbs,
        share: share,
        settingsStore: settingsStore,
        links: links,
        haptics: haptics,
        videoFactory: video,
        adService: adService,
        consent: consent,
        adDelay: timing.delay,
      ),
    );
  }

  final FakeStatusRepository status;
  final FakeSavedRepository saved;
  final FakeSettingsStore store;
  final FakeThumbnailSource thumbs;
  final FakeShareService share;
  final FakeLinkLauncher links;
  final FakeHapticsService haptics;
  final FakeAdService adService;
  final FakeConsentService consent;
  final _AdTiming _adTiming;

  /// By default the pause before a full-screen ad never ends, so a test that
  /// merely navigates is not left with a running timer. The ad tests turn real
  /// timing on and pump past it.
  set realAdTiming(bool value) => _adTiming.real = value;
  final FakeVideoSessionFactory video;
  final AppServices services;

  /// Five items: three photos and two videos, newest first overall.
  static List<StatusItem> defaultItems() => <StatusItem>[
    statusItem('p1.jpg', modifiedMs: 300),
    statusItem('v1.mp4', mime: 'video/mp4', modifiedMs: 250),
    statusItem('p2.jpg', modifiedMs: 200),
    statusItem('p3.jpg', modifiedMs: 100),
    statusItem('v2.mp4', mime: 'video/mp4', modifiedMs: 50),
  ];

  /// Grants for [sources] and a full bootstrap, so lists are loaded.
  Future<void> prime({
    List<StatusSource> sources = const <StatusSource>[StatusSource.standard],
    List<StatusItem>? items,
  }) async {
    status.itemsBySource[StatusSource.standard] = items ?? defaultItems();
    await services.settings.load();
    await services.settings.update(
      (AppSettings s) => s.copyWith(
        grants: <StatusSource, FolderGrant>{
          for (final StatusSource src in sources)
            src: FolderGrant(
              source: src,
              treeUri: 'content://tree/${src.id}',
              grantedAtMs: 1,
            ),
        },
      ),
    );
    await services.bootstrap();
  }

  /// Runs [body] in real async time. Widget tests run in fake time, where an
  /// awaited future that no pump flushes would never complete.
  Future<void> run(WidgetTester tester, Future<void> Function() body) async {
    await tester.runAsync(body);
  }

  Future<void> primeIn(
    WidgetTester tester, {
    List<StatusSource> sources = const <StatusSource>[StatusSource.standard],
    List<StatusItem>? items,
  }) => run(tester, () => prime(sources: sources, items: items));

  void dispose() => services.dispose();
}

/// A widget test that always tears the tree down and disposes the container, so
/// toast timers never outlive the test.
void screenTest(
  String description,
  Rig Function() rig,
  Future<void> Function(WidgetTester tester) body,
) {
  testWidgets(description, (WidgetTester tester) async {
    try {
      await body(tester);
    } finally {
      await tester.pumpWidget(const SizedBox());
      rig().services.dispose();
    }
  });
}

Widget screenApp(
  Rig rig,
  Widget home, {
  bool dark = false,
  TextDirection? direction,
  double textScale = 1,
  bool disableAnimations = false,
  Locale? locale,
}) {
  final TextDirection effective =
      direction ??
      (locale != null && AppLanguages.isRtl(locale.languageCode)
          ? TextDirection.rtl
          : TextDirection.ltr);
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AppTheme.light(),
    darkTheme: AppTheme.dark(),
    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (BuildContext context, Widget? app) {
      final MediaQueryData base = MediaQuery.of(context);
      return MediaQuery(
        data: base.copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: disableAnimations,
        ),
        child: Directionality(
          textDirection: effective,
          child: AppScope(
            services: rig.services,
            child: ToastHost(provider: rig.services.toasts, child: app!),
          ),
        ),
      );
    },
    home: home,
  );
}

/// Records the system UI mode calls a screen makes.
class PlatformRecorder {
  final List<String> uiModes = <String>[];

  /// The overlays kept visible by each manual mode call.
  final List<List<String>> overlays = <List<String>>[];

  void install() {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (
          MethodCall call,
        ) async {
          if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
            uiModes.add(call.arguments as String);
          }
          if (call.method == 'SystemChrome.setEnabledSystemUIOverlays') {
            uiModes.add('SystemUiMode.manual');
            overlays.add(
              (call.arguments as List<Object?>).cast<String>().toList(),
            );
          }
          return null;
        });
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  }
}

/// The pause and retry delays of the full-screen ad rules, in tests.
class _AdTiming {
  bool real = false;

  Future<void> delay(Duration pause) =>
      real ? Future<void>.delayed(pause) : Completer<void>().future;
}
