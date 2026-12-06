import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:statussozo/core/app_config.dart';
import 'package:statussozo/core/contracts/consent_service.dart';
import 'package:statussozo/core/providers/ad_provider.dart';
import 'package:statussozo/core/providers/settings_provider.dart';
import 'package:statussozo/core/services/interstitial_policy.dart';

import '../../fakes/fakes.dart';

void main() {
  late FakeAdService ads;
  late FakeConsentService consent;
  late FakeSettingsStore store;
  late SettingsProvider settings;
  late DateTime clock;
  late AdProvider provider;

  /// The pause before an ad. Tests open it by hand, or by default at once.
  bool holdOpensAtOnce = true;
  final List<Completer<void>> holds = <Completer<void>>[];

  /// How long each pause or retry delay was asked to be.
  final List<Duration> asked = <Duration>[];

  Future<void> hold(Duration pause) {
    asked.add(pause);
    if (holdOpensAtOnce) {
      return Future<void>.value();
    }
    final Completer<void> c = Completer<void>();
    holds.add(c);
    return c.future;
  }

  AdProvider build() => AdProvider(
    ads: ads,
    consent: consent,
    policy: const InterstitialPolicy(),
    settings: settings,
    now: () => clock,
    delay: hold,
  );

  setUp(() async {
    ads = FakeAdService();
    consent = FakeConsentService();
    store = FakeSettingsStore();
    settings = SettingsProvider(store);
    await settings.load();
    clock = DateTime(2026, 11, 3, 12);
    holdOpensAtOnce = true;
    holds.clear();
    asked.clear();
    provider = build();
  });
  tearDown(() {
    provider.dispose();
    settings.dispose();
  });

  group('start', () {
    test('does nothing before it is called', () {
      expect(provider.value.phase, AdsPhase.idle);
      expect(consent.gatherCalls, 0);
      expect(ads.initialiseCalls, 0);
    });

    test('with consent it starts the SDK and loads an interstitial', () async {
      await provider.start();
      expect(provider.value.phase, AdsPhase.ready);
      expect(provider.enabled, isTrue);
      expect(ads.initialiseCalls, 1);
      expect(ads.loadCalls, 1);
    });

    test('without consent no ad request is ever made', () async {
      consent.outcome = const ConsentOutcome(
        canRequestAds: false,
        privacyOptionsRequired: true,
      );
      await provider.start();
      expect(provider.value.phase, AdsPhase.disabled);
      expect(provider.value.privacyOptionsRequired, isTrue);
      expect(provider.enabled, isFalse);
      expect(ads.initialiseCalls, 0);
      expect(ads.loadCalls, 0);
    });

    test('an SDK that does not start disables ads without throwing', () async {
      ads.failInitialise = true;
      await provider.start();
      expect(provider.value.phase, AdsPhase.disabled);
      expect(ads.loadCalls, 0);
    });

    test('a second start while one is running is ignored', () async {
      final Future<void> first = provider.start();
      final Future<void> second = provider.start();
      await Future.wait<void>(<Future<void>>[first, second]);
      expect(consent.gatherCalls, 1);
    });

    test('the privacy choices flag follows the consent outcome', () async {
      consent.outcome = const ConsentOutcome(
        canRequestAds: true,
        privacyOptionsRequired: true,
      );
      await provider.start();
      expect(provider.value.privacyOptionsRequired, isTrue);
    });
  });

  group('resume', () {
    test('tops up the interstitial when ads are running', () async {
      await provider.start();
      final int before = ads.loadCalls;
      await provider.onResumed();
      expect(ads.loadCalls, greaterThan(before));
    });

    test('looks at consent again when ads were off', () async {
      consent.outcome = const ConsentOutcome(
        canRequestAds: false,
        privacyOptionsRequired: false,
      );
      await provider.start();
      expect(provider.enabled, isFalse);

      consent.outcome = const ConsentOutcome(
        canRequestAds: true,
        privacyOptionsRequired: false,
      );
      await provider.onResumed();
      expect(provider.enabled, isTrue);
      expect(consent.gatherCalls, 2);
    });
  });

  group('a failed consent step is retried once', () {
    const ConsentOutcome failed = ConsentOutcome(
      canRequestAds: true,
      privacyOptionsRequired: false,
      needsRetry: true,
    );
    const ConsentOutcome fine = ConsentOutcome(
      canRequestAds: true,
      privacyOptionsRequired: false,
    );

    test('ads still start while the step is failing', () async {
      consent.queue.add(failed);
      await provider.start();
      expect(provider.enabled, isTrue);
      expect(consent.gatherCalls, 1);
    });

    test('the next foreground runs the step once more', () async {
      consent.queue.add(failed);
      await provider.start();
      await provider.onResumed();
      expect(consent.gatherCalls, 2);
      expect(provider.enabled, isTrue);
    });

    test('it does not loop: later foregrounds do not run it again', () async {
      consent.queue
        ..add(failed)
        ..add(failed);
      await provider.start();
      await provider.onResumed();
      await provider.onResumed();
      await provider.onResumed();
      expect(consent.gatherCalls, 2);
    });

    test('the retry result is applied', () async {
      consent.queue
        ..add(failed)
        ..add(
          const ConsentOutcome(
            canRequestAds: false,
            privacyOptionsRequired: true,
          ),
        );
      await provider.start();
      expect(provider.enabled, isTrue);
      await provider.onResumed();
      expect(provider.enabled, isFalse);
      expect(provider.value.privacyOptionsRequired, isTrue);
    });

    test('a step that did not fail is never retried', () async {
      consent.queue.add(fine);
      await provider.start();
      await provider.onResumed();
      await provider.onResumed();
      expect(consent.gatherCalls, 1);
    });

    test('a launch that failed once has one retry, not one per failure', () async {
      consent.queue
        ..add(failed)
        ..add(fine);
      await provider.start();
      await provider.onResumed();
      await provider.onResumed();
      expect(consent.gatherCalls, 2);
    });
  });

  group('privacy options', () {
    test('reopens the form and applies the new outcome', () async {
      consent.outcome = const ConsentOutcome(
        canRequestAds: true,
        privacyOptionsRequired: true,
      );
      await provider.start();
      consent.outcome = const ConsentOutcome(
        canRequestAds: false,
        privacyOptionsRequired: true,
      );
      await provider.showPrivacyOptions();
      expect(consent.privacyCalls, 1);
      expect(provider.enabled, isFalse);
    });
  });

  group('interstitials', () {
    Future<void> act([AdAction action = AdAction.viewerClosed]) async {
      await provider.onAction(action);
      await pumpEventQueue();
    }

    /// Opens the oldest waiting pause or retry delay.
    Future<void> openNextHold() async {
      holds.removeAt(0).complete();
      await pumpEventQueue();
    }

    int tally() => settings.settings.adTally;
    bool pending() => settings.settings.adPending;

    test('the settings in force are 1 action, 3 second pause, 30 second retries', () {
      expect(AppConfig.actionsPerInterstitial, 1);
      expect(AppConfig.interstitialHold, const Duration(seconds: 3));
      expect(AppConfig.interstitialRetryAfterFailure, const Duration(seconds: 30));
      expect(AppConfig.interstitialMaxTries, 5);
    });

    test('nothing is counted before ads are ready', () async {
      await act();
      await act();
      expect(tally(), 0);
      expect(ads.showCalls, 0);
    });

    test('nothing is counted without consent', () async {
      consent.outcome = const ConsentOutcome(
        canRequestAds: false,
        privacyOptionsRequired: false,
      );
      await provider.start();
      await act();
      expect(tally(), 0);
      expect(ads.showCalls, 0);
    });

    test('the first action shows an ad after the 3 second pause, and resets', () async {
      await provider.start();
      holdOpensAtOnce = false;
      await act();
      expect(pending(), isTrue);
      expect(tally(), 1);
      expect(asked, <Duration>[const Duration(seconds: 3)]);
      // The pause has not ended: nothing yet.
      expect(ads.showCalls, 0);
      await openNextHold();
      expect(ads.showCalls, 1);
      expect(tally(), 0);
      expect(pending(), isFalse);
      expect(settings.settings.adLastShownMs, clock.millisecondsSinceEpoch);
      expect(provider.lastInterstitialAt, clock);
    });

    test('several actions during one pause make one attempt', () async {
      await provider.start();
      holdOpensAtOnce = false;
      await act();
      await act();
      await act();
      expect(holds, hasLength(1));
      await openNextHold();
      expect(ads.showCalls, 1);
    });

    test('inside the gap the ad stays pending and the tally stops', () async {
      await provider.start();
      await act();
      expect(ads.showCalls, 1);
      clock = clock.add(const Duration(minutes: 5));
      for (int i = 0; i < 12; i++) {
        await act();
      }
      expect(ads.showCalls, 1);
      expect(pending(), isTrue);
      expect(tally(), 1);
    });

    test('the first action after the seven minutes shows the pending ad', () async {
      await provider.start();
      await act();
      clock = clock.add(const Duration(minutes: 6, seconds: 59));
      await act(AdAction.shareOne);
      expect(ads.showCalls, 1);
      clock = clock.add(const Duration(seconds: 1));
      await act(AdAction.deleteSaved);
      expect(ads.showCalls, 2);
      expect(pending(), isFalse);
      expect(tally(), 0);
    });

    test('swiping counts and never shows the ad', () async {
      await provider.start();
      await act(AdAction.viewerSwipe);
      await act(AdAction.viewerSwipe);
      expect(tally(), 1);
      expect(pending(), isTrue);
      expect(ads.showCalls, 0);
      await act(AdAction.videoEnded);
      expect(ads.showCalls, 1);
    });

    test('there is no daily limit', () async {
      await provider.start();
      for (int i = 0; i < 40; i++) {
        clock = clock.add(const Duration(minutes: 8));
        await act();
        expect(ads.showCalls, i + 1, reason: 'ad ${i + 1}');
      }
    });

    group('when nothing can be shown', () {
      test('no ad ready: it asks for one and tries again every 30 seconds, 5 tries in all', () async {
        ads.loadMakesReady = false;
        await provider.start();
        holdOpensAtOnce = false;
        final int loadsAtStart = ads.loadCalls;
        await act();
        expect(asked, <Duration>[const Duration(seconds: 3)]);
        for (int i = 0; i < 4; i++) {
          await openNextHold();
          expect(asked.length, i + 2);
          expect(asked.last, const Duration(seconds: 30));
        }
        // The fifth try has failed: no further retry is scheduled.
        await openNextHold();
        expect(holds, isEmpty);
        expect(asked, hasLength(5));
        expect(ads.loadCalls, greaterThanOrEqualTo(loadsAtStart + 5));
        expect(ads.showCalls, 0);
        expect(pending(), isTrue);
      });

      test('a retry that finds an ad ready shows it and ends the series', () async {
        ads.loadMakesReady = false;
        await provider.start();
        holdOpensAtOnce = false;
        await act();
        await openNextHold();
        expect(ads.showCalls, 0);
        ads.loadMakesReady = true;
        await ads.loadInterstitial();
        await openNextHold();
        expect(ads.showCalls, 1);
        expect(pending(), isFalse);
        expect(holds, isEmpty);
      });

      test('an ad that fails to show is retried the same way', () async {
        await provider.start();
        ads.showResult = false;
        holdOpensAtOnce = false;
        await act();
        await openNextHold();
        expect(ads.showCalls, 1);
        for (int i = 0; i < 4; i++) {
          await openNextHold();
        }
        expect(ads.showCalls, 5);
        expect(holds, isEmpty);
        expect(pending(), isTrue);
        expect(provider.lastInterstitialAt, isNull);
      });

      test('after the tries run out a later action starts a new series, not before 30 seconds', () async {
        ads.loadMakesReady = false;
        await provider.start();
        holdOpensAtOnce = false;
        await act();
        for (int i = 0; i < 5; i++) {
          await openNextHold();
        }
        expect(holds, isEmpty);
        asked.clear();
        clock = clock.add(const Duration(seconds: 10));
        await act();
        expect(holds, isEmpty, reason: 'too soon after the last failure');
        clock = clock.add(const Duration(seconds: 25));
        await act();
        expect(asked, <Duration>[const Duration(seconds: 3)]);
        expect(holds, hasLength(1));
      });

      test('a guard that says no is not a failed try', () async {
        await provider.start();
        bool videoPlaying = true;
        provider.interruptionGuards.add(() => !videoPlaying);
        holdOpensAtOnce = false;
        await act();
        await openNextHold();
        expect(ads.showCalls, 0);
        expect(holds, isEmpty, reason: 'no retry is scheduled for a guard');
        expect(pending(), isTrue);
        videoPlaying = false;
        holdOpensAtOnce = true;
        await act();
        expect(ads.showCalls, 1);
      });
    });

    test('the pending ad and the last time survive a restart', () async {
      await provider.start();
      await act();
      expect(ads.showCalls, 1);
      clock = clock.add(const Duration(minutes: 1));
      await act();
      expect(pending(), isTrue);
      provider.dispose();
      final SettingsProvider again = SettingsProvider(store);
      await again.load();
      expect(again.settings.adPending, isTrue);
      expect(again.settings.adLastShownMs, isNotNull);
      provider = AdProvider(
        ads: ads,
        consent: consent,
        policy: const InterstitialPolicy(),
        settings: again,
        now: () => clock,
        delay: hold,
      );
      await provider.start();
      // Inside the gap after the restart: nothing.
      await act();
      expect(ads.showCalls, 1);
      clock = clock.add(const Duration(minutes: 7));
      await act();
      expect(ads.showCalls, 2);
      again.dispose();
    });

    test('guards are checked after the pause, not before', () async {
      await provider.start();
      bool sheetOpen = false;
      provider.interruptionGuards.add(() => !sheetOpen);
      holdOpensAtOnce = false;
      await act();
      sheetOpen = true;
      await openNextHold();
      expect(ads.showCalls, 0);
      expect(pending(), isTrue);
    });

    test('never while the app is not in front', () async {
      await provider.start();
      provider.setForeground(foreground: false);
      await act();
      expect(ads.showCalls, 0);
      provider.setForeground(foreground: true);
      await act();
      expect(ads.showCalls, 1);
    });

    test('loads the next interstitial after one is shown', () async {
      await provider.start();
      final int before = ads.loadCalls;
      await act();
      expect(ads.loadCalls, greaterThan(before));
    });
  });
}
