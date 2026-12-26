/// Pins desktop plugin registrants so a pubspec plugin add/remove cannot leave
/// a committed registrant stale while CI stays green (report-14 LOW 5).
///
/// Linux CI builds debug (regenerating in place) but does not assert a clean
/// tree afterwards, and Windows/macOS are not built in CI; this file-content
/// check is the guard.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('linux registrant registers the expected plugins', () {
    final source = File('linux/flutter/generated_plugin_registrant.cc')
        .readAsStringSync();
    for (final token in const [
      'file_selector_linux/file_selector_plugin.h',
      'flutter_timezone/flutter_timezone_plugin.h',
      'file_selector_plugin_register_with_registrar',
      'flutter_timezone_plugin_register_with_registrar',
    ]) {
      expect(source, contains(token));
    }
  });

  test('windows registrant registers the expected plugins', () {
    final source = File('windows/flutter/generated_plugin_registrant.cc')
        .readAsStringSync();
    for (final token in const [
      'file_selector_windows/file_selector_windows.h',
      'flutter_timezone/flutter_timezone_plugin_c_api.h',
      'permission_handler_windows/permission_handler_windows_plugin.h',
      'FileSelectorWindowsRegisterWithRegistrar',
      'FlutterTimezonePluginCApiRegisterWithRegistrar',
      'PermissionHandlerWindowsPluginRegisterWithRegistrar',
    ]) {
      expect(source, contains(token));
    }
  });

  test('macos registrant registers the expected plugins', () {
    final source = File('macos/Flutter/GeneratedPluginRegistrant.swift')
        .readAsStringSync();
    for (final token in const [
      'import file_picker_darwin',
      'import file_selector_macos',
      'import flutter_local_notifications',
      'import flutter_timezone',
      'import in_app_purchase_storekit',
      'import webview_flutter_wkwebview',
      'FilePickerPlugin.register',
      'FileSelectorPlugin.register',
      'FlutterLocalNotificationsPlugin.register',
      'FlutterTimezonePlugin.register',
      'InAppPurchasePlugin.register',
      'WebViewFlutterPlugin.register',
    ]) {
      expect(source, contains(token));
    }
  });
}
