/// AdMob banner for home/dashboard surfaces only.
///
/// Hard rule (FEATURE_SET §6 as amended 2026-12-10): an ad never interrupts an
/// attempt, review, capture or grading flow. This widget therefore belongs on
/// home/dashboard surfaces, and it always lays out at its intrinsic ad height
/// so it can never overlay content.
///
/// It loads only on Android, only after [ensureAdsConsent] returns `true`, and
/// renders [SizedBox.shrink] on every other platform, before consent, or when
/// there is no fill.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:material_ui/material_ui.dart';

import '../common/motion.dart';
import 'consent.dart';

/// Google's public test banner unit.
const String kTestBannerAdUnitId = 'ca-app-pub-3940256099942544/6300978111';

/// AdMob banner unit id.
///
/// Defaults to Google's public test banner unit so debug builds never serve
/// real ads. Override at build time with
/// `--dart-define=ADMOB_BANNER_ID=ca-app-pub-.../...`.
const String kDefaultBannerAdUnitId = String.fromEnvironment(
  'ADMOB_BANNER_ID',
  defaultValue: kTestBannerAdUnitId,
);

/// Whether [unitId] is the test banner while running a release build.
///
/// Pure so both cases are unit-tested: a release that was built without a
/// real id must not request the test banner - it earns nothing and looks
/// like a real ad to the student (r106 critic).
@visibleForTesting
bool usesTestAdUnit({required bool release, required String unitId}) =>
    release && unitId == kTestBannerAdUnitId;

/// Request configuration for a 13+ student audience.
///
/// AdMob defaults every request to MA content with no age signal, which is
/// inconsistent with an exam-prep app for teenagers. PG is the strictest cap
/// that still allows ordinary tutoring ads, and [AgeRestrictedTreatment.teen]
/// tells the SDK the audience is minors without claiming child-directed
/// treatment (that tag is for under-13 apps).
@visibleForTesting
RequestConfiguration buildAdRequestConfiguration() => RequestConfiguration(
  maxAdContentRating: MaxAdContentRating.pg,
  ageRestrictedTreatment: AgeRestrictedTreatment.teen,
);

/// The request itself: always non-personalised in this build, whatever UMP
/// stored - revenue is traded for never leaking personalisation without a
/// fresh decision. Pure so the setting is asserted, not just commented.
@visibleForTesting
AdRequest buildAdRequest() => const AdRequest(nonPersonalizedAds: true);

/// Adaptive anchored banner that hides itself when it cannot show an ad.
/// Whether a consent form that was requested is still wanted.
///
/// Pure so the three conditions (mounted, visible, current route) are
/// unit-tested without a live UMP flow.
@visibleForTesting
bool consentStillWanted({
  required bool mounted,
  required bool visible,
  required bool routeCurrent,
}) => mounted && visible && routeCurrent;

class StudyAdBanner extends StatefulWidget {
  const StudyAdBanner({
    super.key,
    this.visible = true,
    this.debugIsAndroid,
    this.debugConsent,
  });

  /// Whether the current surface may show ads. The shell keeps ONE banner
  /// mounted for the app's lifetime and flips this instead of removing it:
  /// a removed banner disposed its State and threw away the loaded ad on
  /// every ad <-> non-ad tab switch, re-initialising the SDK on return
  /// (round 37 panel).
  final bool visible;

  /// Test seam: overrides the platform check. Production passes null.
  @visibleForTesting
  final bool? debugIsAndroid;

  /// Test seam: overrides the UMP consent gate. Production passes null.
  @visibleForTesting
  final Future<bool> Function(BuildContext context)? debugConsent;

  @override
  State<StudyAdBanner> createState() => _StudyAdBannerState();
}

class _StudyAdBannerState extends State<StudyAdBanner> {
  BannerAd? _ad;
  bool _loaded = false;
  bool _loadStarted = false;

  /// Width of the last request: a rotation or desktop resize changes the
  /// banner's real width, and the SDK size is fixed per request.
  int? _requestedWidth;

  /// Width the banner was last LAID OUT at; null until its first layout.
  ///
  /// The real slot, not the window: on wide layouts the navigation rail and
  /// the 840 dp reading column make the banner narrower than the window
  /// (r94 panel - capping at 840 still ignored the rail).
  int? _layoutWidth;

  /// Earliest time a failed load may retry: a failure is retried after a
  /// short backoff instead of staying dark for the session, while a mere tab
  /// switch still does not hammer the SDK.
  DateTime? _retryAt;

  /// Wakes the backoff: without it a failed load stays dark until the next
  /// navigation or consent change (r94 panel).
  Timer? _retryTimer;

  /// Only the newest load may apply its result.
  ///
  /// A width change starts a second load while the first is still awaiting;
  /// the loser used to reset the winner's latch or call the backoff for it
  /// (r95 panel).
  int _loadGeneration = 0;

  bool get _isAndroid =>
      widget.debugIsAndroid ??
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  Future<bool> _ensureConsent() =>
      widget.debugConsent?.call(context) ??
      ensureAdsConsent(
        context,
        // `mounted` is NOT "foreground": a pushed route keeps this banner
        // mounted under capture/focus/OMR, so the UMP form could still cover
        // a protected flow (round 34 panel, two shards). The route being
        // current is the honest test; with no route, do not show a form.
        // [visible] matters too: the shell keeps the banner mounted on
        // non-ad tabs, so route currency alone let a pending UMP form pop
        // over Review (round 38 panel, two shards).
        // `mounted &&` short-circuits: the route lookup on a deactivated
        // context would assert before consentStillWanted sees mounted (r101).
        stillWanted: () =>
            mounted &&
            consentStillWanted(
              mounted: mounted,
              visible: widget.visible,
              routeCurrent: ModalRoute.of(context)?.isCurrent ?? false,
            ),
      );

  @override
  void initState() {
    super.initState();
    // A consent change (privacy options, erase-all) invalidates any ad
    // requested under the old decision.
    adsConsentChanges.addListener(_onConsentChanged);
  }

  /// Drops the loaded ad and re-runs the gate: the next load sees the new
  /// decision instead of serving an ad consented to earlier.
  void _onConsentChanged() {
    if (!mounted) return;
    final ad = _ad;
    setState(() {
      _ad = null;
      _loaded = false;
      _loadStarted = false;
      _retryAt = null;
    });
    if (ad != null) unawaited(ad.dispose());
    _maybeStart();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _maybeStart();
  }

  @override
  void didUpdateWidget(covariant StudyAdBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The shell flips [visible] instead of unmounting the banner; becoming
    // visible again is a retry point (consent may have been skipped while a
    // protected flow was on top).
    _maybeStart();
  }

  /// Runs after a layout whose slot width changed: releases a creative
  /// requested for the old width and starts the new request.
  void _onLayoutWidth() {
    final width = _layoutWidth;
    if (width == null) return;
    final requested = _requestedWidth;
    if (requested != null && requested != width) {
      final ad = _ad;
      setState(() {
        _ad = null;
        _loaded = false;
        _loadStarted = false;
        _retryAt = null;
      });
      // The in-flight load is for the old width: it must bail after its
      // next await instead of applying a stale creative.
      _loadGeneration++;
      if (ad != null) unawaited(ad.dispose());
    }
    _maybeStart();
  }

  void _maybeStart() {
    // Depending on the route makes this run again when the banner's route
    // becomes current again (returning from capture/focus/OMR): the retry
    // point for a consent form that was skipped while a protected flow was
    // on top (round 36 panel).
    final route = ModalRoute.of(context);
    if (_loadStarted || !widget.visible || route == null || !route.isCurrent) {
      return;
    }
    // The test banner is never requested by a release build.
    if (usesTestAdUnit(release: kReleaseMode, unitId: kDefaultBannerAdUnitId)) {
      return;
    }
    final retryAt = _retryAt;
    if (retryAt != null && DateTime.now().isBefore(retryAt)) return;
    // The request width comes from the first layout: starting earlier would
    // request the window width and immediately have to throw it away.
    if (_layoutWidth == null) return;
    _loadStarted = true;
    unawaited(_loadBanner(++_loadGeneration));
  }

  /// Releases the latch with a short backoff: no-fill, offline and SDK errors
  /// are transient, but an immediate retry on every rebuild would hammer the
  /// SDK.
  void _retryLater() {
    _loadStarted = false;
    _retryAt = DateTime.now().add(const Duration(seconds: 30));
    _retryTimer?.cancel();
    _retryTimer = Timer(const Duration(seconds: 30), () {
      if (!mounted) return;
      setState(() {
        _retryAt = null;
        _maybeStart();
      });
    });
  }

  Future<void> _loadBanner(int generation) async {
    // Ads are Android-only right now: iOS monetization is on standby and the
    // AdMob Flutter SDK has no web/desktop implementation.
    if (!_isAndroid) return;

    bool current() => mounted && generation == _loadGeneration;

    // A consent change mid-load invalidates the answer this load is about
    // to receive: it was granted (or denied) under the old decision.
    final epoch = adsConsentEpoch;
    final consented = await _ensureConsent();
    if (!current() || epoch != adsConsentEpoch) return;
    if (!consented) {
      // Not latched: a form skipped because the student was in a protected
      // flow is forgotten by the consent controller, so the next dependency
      // change may succeed; a denial answers instantly from the memo
      // (round 36 panel).
      _loadStarted = false;
      return;
    }

    // Configure the teen audience before initialising; both SDK calls are
    // idempotent and must happen only after consent.
    try {
      await MobileAds.instance.updateRequestConfiguration(
        buildAdRequestConfiguration(),
      );
      await MobileAds.instance.initialize();
    } catch (_) {
      // A failed init must not disable the banner for the session.
      if (current()) _retryLater();
      return;
    }
    if (!current() || epoch != adsConsentEpoch) return;

    // The banner's own laid-out width (the reading column minus the rail on
    // wide windows - r94 panel).
    final width = _layoutWidth;
    if (width == null || width <= 0) {
      if (current()) _retryLater();
      return;
    }
    _requestedWidth = width;

    final size = await AdSize.getLargeAnchoredAdaptiveBannerAdSize(width);
    if (!current() || epoch != adsConsentEpoch) return;
    if (size == null) {
      if (current()) _retryLater();
      return;
    }

    final ad = BannerAd(
      adUnitId: kDefaultBannerAdUnitId,
      size: size,
      request: buildAdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (loadedAd) {
          if (!mounted || !identical(loadedAd, _ad)) return;
          setState(() => _loaded = true);
        },
        onAdFailedToLoad: (failedAd, error) {
          unawaited(failedAd.dispose());
          if (!mounted || !identical(failedAd, _ad)) return;
          setState(() {
            _ad = null;
            _loaded = false;
            // No fill is not permanent: retry after the backoff.
            _retryLater();
          });
        },
      ),
    );
    // Never overwrite a loaded ad without releasing it.
    final previous = _ad;
    _ad = ad;
    if (previous != null) unawaited(previous.dispose());
    try {
      // The SDK callbacks may never fire (offline, no fill): without a bound
      // the placeholder would reserve the ad's height forever, contradicting
      // the no-reserved-strip promise (round 35 panel).
      await ad.load().timeout(const Duration(seconds: 10));
    } catch (_) {
      unawaited(ad.dispose());
      if (!mounted || !identical(ad, _ad)) return;
      setState(() {
        _ad = null;
        _loaded = false;
        // Offline or timed out: retry after the backoff instead of staying
        // dark for the session.
        _retryLater();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // Hidden surfaces collapse without touching the loaded ad: the state
    // (and the ad) survives until the banner is genuinely disposed.
    if (!_isAndroid || !widget.visible) {
      // Not laid out: the next visible frame measures and requests.
      _layoutWidth = null;
      return const SizedBox(
        key: ValueKey('ad-banner-hidden'),
        width: 0,
        height: 0,
      );
    }
    final ad = _ad;
    final loaded = ad != null && _loaded;
    final Widget child;
    if (loaded) {
      // Fixed to the ad's intrinsic size: the banner participates in layout
      // and cannot cover surrounding content.
      child = SizedBox(
        key: const ValueKey('ad-banner-filled'),
        width: ad.size.width.toDouble(),
        height: ad.size.height.toDouble(),
        child: AdWidget(ad: ad),
      );
    } else if (ad != null) {
      // Reserved height while the request is in flight: the ad's own
      // resolved size, so the surface below never shifts when it fills
      // (round 34 panel - the fixed 50 dp was only the minimum). A failed
      // load clears [_ad], so no permanent empty strip is left behind
      // (round 27 panel).
      child = SizedBox(
        key: const ValueKey('ad-banner-placeholder'),
        height: ad.size.height.toDouble(),
      );
    } else {
      child = const SizedBox(
        key: ValueKey('ad-banner-none'),
        width: 0,
        height: 0,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.round();
        if (width > 0 && width != _layoutWidth) {
          _layoutWidth = width;
          // A width change means a new request; setState is not allowed
          // here, so it runs after the frame.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _onLayoutWidth();
          });
        }
        return AnimatedSize(
          duration: MotionTokens.durationOf(context, MotionTokens.swapIn),
          alignment: Alignment.topCenter,
          child: child,
        );
      },
    );
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    adsConsentChanges.removeListener(_onConsentChanged);
    final ad = _ad;
    _ad = null;
    if (ad != null) unawaited(ad.dispose());
    super.dispose();
  }
}
