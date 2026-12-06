import 'package:flutter_test/flutter_test.dart';
import 'package:statussozo/core/app_config.dart';
import 'package:statussozo/core/services/interstitial_policy.dart';

void main() {
  const InterstitialPolicy policy = InterstitialPolicy();
  const int minute = 60 * 1000;
  const int start = 1000000000000;

  AdDecision act(
    AdAction action,
    InterstitialState state, {
    int nowMs = start,
    int? lastFailedMs,
  }) => policy.onAction(
    action,
    state,
    nowMs: nowMs,
    lastFailedMs: lastFailedMs,
  );

  test('the settings: one action, seven minutes, a 3 second pause, 30 second retries, 5 tries', () {
    expect(AppConfig.actionsPerInterstitial, 1);
    expect(AppConfig.interstitialMinGap, const Duration(minutes: 7));
    expect(AppConfig.interstitialHold, const Duration(seconds: 3));
    expect(AppConfig.interstitialRetryAfterFailure, const Duration(seconds: 30));
    expect(AppConfig.interstitialMaxTries, 5);
    expect(AppConfig.reviewQuietAfterInterstitial, const Duration(minutes: 5));
    expect(AppConfig.interstitialAfterReview, const Duration(seconds: 60));
    expect(policy.actionsPerAd, 1);
    expect(policy.minGap, const Duration(minutes: 7));
    expect(policy.hold, const Duration(seconds: 3));
    expect(policy.retryAfterFailure, const Duration(seconds: 30));
    expect(policy.maxTries, 5);
  });

  group('one tally for the whole app', () {
    test('the first counted action makes the ad pending and fires it', () {
      for (final AdAction action in AdAction.values.where((AdAction a) => a.mayShowAd)) {
        final AdDecision d = act(action, const InterstitialState());
        expect(d.state.tally, 1, reason: action.name);
        expect(d.state.pending, isTrue, reason: action.name);
        expect(d.attempt, isTrue, reason: action.name);
      }
    });

    test('a larger target still counts every action once, whatever its kind', () {
      const InterstitialPolicy three = InterstitialPolicy(actionsPerAd: 3);
      InterstitialState state = const InterstitialState();
      for (final AdAction action in AdAction.values.take(2)) {
        state = three.onAction(action, state, nowMs: start).state;
      }
      expect(state.tally, 2);
      expect(state.pending, isFalse);
      expect(three.onAction(AdAction.shareOne, state, nowMs: start).attempt, isTrue);
    });
  });

  group('pending', () {
    test('the tally stops while an ad is pending', () {
      InterstitialState state = policy.shown(start);
      for (int i = 0; i < 10; i++) {
        state = act(AdAction.viewerClosed, state, nowMs: start + 2 * minute).state;
      }
      expect(state.tally, 1);
      expect(state.pending, isTrue);
    });

    test('inside the gap nothing fires, and the pending ad is kept', () {
      final InterstitialState shown = policy.shown(start);
      final AdDecision d = act(AdAction.viewerClosed, shown, nowMs: start + 3 * minute);
      expect(d.state.pending, isTrue);
      expect(d.attempt, isFalse);
    });

    test('the first counted action after the gap fires it', () {
      final InterstitialState shown = policy.shown(start);
      AdDecision d = act(AdAction.viewerClosed, shown, nowMs: start + 3 * minute);
      expect(d.attempt, isFalse);
      d = act(AdAction.deleteSaved, d.state, nowMs: start + 7 * minute);
      expect(d.attempt, isTrue);
    });

    test('the gap is exactly seven minutes', () {
      final InterstitialState shown = policy.shown(start);
      expect(
        act(AdAction.viewerClosed, shown, nowMs: start + 7 * minute - 1).attempt,
        isFalse,
      );
      expect(
        act(AdAction.viewerClosed, shown, nowMs: start + 7 * minute).attempt,
        isTrue,
      );
    });

    test('showing resets the tally and starts the gap again', () {
      final InterstitialState after = policy.shown(start + 99);
      expect(after.tally, 0);
      expect(after.pending, isFalse);
      expect(after.lastShownMs, start + 99);
    });

    test('there is no daily limit: any number of cycles', () {
      InterstitialState state = const InterstitialState();
      int now = start;
      int shown = 0;
      for (int i = 0; i < 200; i++) {
        now += 8 * minute;
        final AdDecision d = act(AdAction.saveFromHome, state, nowMs: now);
        state = d.state;
        if (d.attempt) {
          shown++;
          state = policy.shown(now);
        }
      }
      expect(shown, 200);
    });
  });

  group('swiping counts but never fires', () {
    test('it makes the ad pending without firing it', () {
      final AdDecision d = act(AdAction.viewerSwipe, const InterstitialState());
      expect(d.state.pending, isTrue);
      expect(d.attempt, isFalse);
    });

    test('a pending ad waits through swipes and fires on the next other action', () {
      InterstitialState state = const InterstitialState(tally: 1, pending: true);
      for (int i = 0; i < 10; i++) {
        final AdDecision d = act(AdAction.viewerSwipe, state);
        expect(d.attempt, isFalse);
        state = d.state;
      }
      expect(act(AdAction.videoEnded, state).attempt, isTrue);
    });

    test('only swiping is excluded', () {
      for (final AdAction action in AdAction.values) {
        expect(action.mayShowAd, action != AdAction.viewerSwipe, reason: action.name);
      }
    });
  });

  group('a failed attempt', () {
    const InterstitialState pending = InterstitialState(tally: 1, pending: true);

    test('waits thirty seconds before the next one', () {
      expect(
        act(AdAction.viewerClosed, pending, nowMs: start + 29 * 1000, lastFailedMs: start).attempt,
        isFalse,
      );
      expect(
        act(AdAction.viewerClosed, pending, nowMs: start + 30 * 1000, lastFailedMs: start).attempt,
        isTrue,
      );
    });

    test('keeps the ad pending and the tally where it was', () {
      final AdDecision d = act(
        AdAction.viewerClosed,
        pending,
        nowMs: start + 1000,
        lastFailedMs: start,
      );
      expect(d.state, pending);
    });
  });

  group('the state', () {
    test('equality and hash use every field', () {
      const InterstitialState a = InterstitialState(tally: 2, lastShownMs: 5);
      const InterstitialState b = InterstitialState(tally: 2, lastShownMs: 5);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(const InterstitialState(tally: 3, lastShownMs: 5)));
      expect(a, isNot(const InterstitialState(tally: 2, pending: true, lastShownMs: 5)));
      expect(a, isNot(const InterstitialState(tally: 2, lastShownMs: 6)));
    });
  });

  group('dayKey', () {
    test('is year-month-day with zero padding', () {
      expect(dayKey(DateTime(2026, 3, 9, 23, 59)), '2026-03-09');
    });
  });
}
