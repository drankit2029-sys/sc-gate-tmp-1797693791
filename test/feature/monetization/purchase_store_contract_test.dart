// The real in_app_purchase adapter over the platform interface.
//
// purchase_service_test.dart injects a fake PurchaseStore, so the adapter's
// status mapping, receipt derivation and handle guards were never executed
// (r99 panel). The platform interface is a settable singleton, so the REAL
// InAppPurchaseStore runs here against a fake platform - no channels.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
// The platform seam the plugin delegates to; a transitive package the
// adapter itself is built on.
// ignore: depend_on_referenced_packages
import 'package:in_app_purchase_platform_interface/in_app_purchase_platform_interface.dart';
import 'package:study_companion/feature/monetization/purchase_service.dart';

/// Stands in for the billing backend behind the real plugin.
class _FakeBilling extends InAppPurchasePlatform {
  final StreamController<List<PurchaseDetails>> updates =
      StreamController<List<PurchaseDetails>>.broadcast();
  ProductDetailsResponse products = ProductDetailsResponse(
    productDetails: const <ProductDetails>[],
    notFoundIDs: const <String>[],
  );
  bool available = true;
  int restores = 0;
  final List<PurchaseParam> bought = <PurchaseParam>[];
  final List<PurchaseDetails> completed = <PurchaseDetails>[];

  @override
  Stream<List<PurchaseDetails>> get purchaseStream => updates.stream;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<ProductDetailsResponse> queryProductDetails(Set<String> identifiers) async =>
      products;

  @override
  Future<bool> buyNonConsumable({required PurchaseParam purchaseParam}) async {
    bought.add(purchaseParam);
    return true;
  }

  @override
  Future<void> completePurchase(PurchaseDetails purchase) async {
    completed.add(purchase);
  }

  @override
  Future<void> restorePurchases({String? applicationUserName}) async {
    restores++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PurchaseDetails _details(
  PurchaseStatus status, {
  String localReceipt = 'receipt',
}) {
  final purchase = PurchaseDetails(
    purchaseID: 'tx1',
    productID: 'study_companion_unlock',
    verificationData: PurchaseVerificationData(
      localVerificationData: localReceipt,
      serverVerificationData: 'server',
      source: 'test',
    ),
    transactionDate: DateTime.utc(2026, 1, 2).millisecondsSinceEpoch.toString(),
    status: status,
  );
  return purchase;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeBilling billing;
  late InAppPurchaseStore store;

  setUp(() {
    billing = _FakeBilling();
    // Neither mobile platform: the singleton would register the Android or
    // StoreKit implementation and start a real billing connection. The
    // store only delegates to InAppPurchasePlatform.instance, which the
    // fake supplies.
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    InAppPurchasePlatform.instance = billing;
    store = InAppPurchaseStore(InAppPurchase.instance);
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    billing.updates.close();
  });

  test('isAvailable and restorePurchases reach the backend', () async {
    billing.available = false;
    expect(await store.isAvailable(), isFalse);
    billing.available = true;
    expect(await store.isAvailable(), isTrue);

    await store.restorePurchases();
    expect(billing.restores, 1);
  });

  test('every purchase status maps to the store status', () async {
    final expected = <PurchaseStatus, StorePurchaseStatus>{
      PurchaseStatus.purchased: StorePurchaseStatus.purchased,
      PurchaseStatus.restored: StorePurchaseStatus.restored,
      PurchaseStatus.pending: StorePurchaseStatus.pending,
      PurchaseStatus.canceled: StorePurchaseStatus.canceled,
      PurchaseStatus.error: StorePurchaseStatus.error,
    };
    final mapped = <StorePurchaseStatus>[];
    final subscription = store.purchaseStream.listen(
      (purchases) => mapped.addAll(purchases.map((p) => p.status)),
    );
    for (final entry in expected.entries) {
      billing.updates.add(<PurchaseDetails>[_details(entry.key)]);
      await Future<void>.delayed(Duration.zero);
    }
    await subscription.cancel();
    expect(mapped, expected.values.toList());
  });

  test('a receipt is reported, never carried', () async {
    late StorePurchase purchase;
    final subscription = store.purchaseStream.listen(
      (purchases) => purchase = purchases.single,
    );
    billing.updates.add(<PurchaseDetails>[_details(PurchaseStatus.purchased)]);
    await Future<void>.delayed(Duration.zero);
    expect(purchase.hasReceipt, isTrue);
    // The opaque plugin object travels for completePurchase; the receipt
    // text does not.
    expect(purchase.platformHandle, isA<PurchaseDetails>());

    billing.updates.add(
      <PurchaseDetails>[
        _details(PurchaseStatus.purchased, localReceipt: ''),
      ],
    );
    await Future<void>.delayed(Duration.zero);
    expect(purchase.hasReceipt, isFalse);
    await subscription.cancel();
  });

  test('queryProducts maps details and refuses a backend error', () async {
    billing.products = ProductDetailsResponse(
      productDetails: <ProductDetails>[
        ProductDetails(
          id: 'study_companion_unlock',
          title: 'Unlock',
          description: 'Everything',
          price: '₹499',
          rawPrice: 499,
          currencyCode: 'INR',
        ),
      ],
      notFoundIDs: const <String>[],
    );
    final products = await store.queryProducts({'study_companion_unlock'});
    expect(products.single.id, 'study_companion_unlock');
    expect(products.single.price, '₹499');

    billing.products = ProductDetailsResponse(
      productDetails: const <ProductDetails>[],
      notFoundIDs: const <String>[],
      error: IAPError(source: 'test', code: 'E', message: 'billing down'),
    );
    await expectLater(
      store.queryProducts({'study_companion_unlock'}),
      throwsA(isA<PurchaseStoreException>()),
    );
  });

  test('buy and complete require a real store handle', () async {
    const product = StoreProduct(id: 'p', title: 't', price: '₹1');
    // Both throw synchronously before returning a future.
    expect(
      () => store.buyNonConsumable(product),
      throwsA(isA<PurchaseStoreException>()),
    );
    const purchase = StorePurchase(
      productId: 'p',
      status: StorePurchaseStatus.purchased,
    );
    expect(
      () => store.completePurchase(purchase),
      throwsA(isA<PurchaseStoreException>()),
    );
  });
}
