// Shared purchase doubles.
//
// The same fake was copied into four test files (r102 panel); one copy here
// keeps them from drifting apart. Construct with no argument for an owned
// entitlement, or with a state to drive a specific surface.

import 'dart:async';

import 'package:study_companion/feature/monetization/purchase_service.dart';

class FakePurchaseController implements PurchaseController {
  FakePurchaseController([this._current = const PurchaseOwned()]);

  PurchaseState _current;
  final StreamController<PurchaseState> _updates =
      StreamController<PurchaseState>.broadcast();

  int initCalls = 0;
  int buyCalls = 0;
  int restoreCalls = 0;

  void emit(PurchaseState state) {
    _current = state;
    _updates.add(state);
  }

  @override
  PurchaseState get currentState => _current;

  @override
  String get productId => kPremiumProductId;

  @override
  Stream<PurchaseState> get state async* {
    yield _current;
    yield* _updates.stream;
  }

  @override
  Future<void> init() async {
    initCalls++;
  }

  @override
  Future<void> buyUnlock() async {
    buyCalls++;
  }

  @override
  Future<void> restore() async {
    restoreCalls++;
  }

  @override
  Future<void> dispose() => _updates.close();
}
