/// Drift-backed repositories for the v2 data layer.
///
/// One small repository per aggregate keeps the schema in
/// `lib/data/db/app_database.dart` and query policy here. All repositories take
/// the same [AppDatabase] instance; nothing here touches platform channels, so
/// everything is testable with `NativeDatabase.memory()`.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/drafts/draft_keys.dart';
import '../../core/fsrs/fsrs.dart';
import '../../core/vault/tags_codec.dart';
import '../../core/report/history_rows.dart';
import '../db/app_database.dart';
import 'card_state_mapper.dart';

part 'card_repository.dart';
part 'vault_query_repository.dart';
part 'attempt_repository.dart';
part 'progress_repository.dart';
part 'settings_repository.dart';
part 'entitlement_repository.dart';
part 'review_repository.dart';
