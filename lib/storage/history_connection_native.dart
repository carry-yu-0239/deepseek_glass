import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';

import 'history_database.dart';
import 'profile_directory.dart';
import 'storage_profile.dart';

HistoryDatabase openHistoryDatabase(StorageProfile profile) => HistoryDatabase(
  LazyDatabase(() async {
    final root = await profileDirectory(profile);
    await root.create(recursive: true);
    return NativeDatabase.createInBackground(
      File('${root.path}${Platform.pathSeparator}glassseek-history.sqlite'),
    );
  }),
);
