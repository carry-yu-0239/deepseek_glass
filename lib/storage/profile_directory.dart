import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'storage_profile.dart';

Future<Directory> profileDirectory(StorageProfile profile) async {
  final support = await getApplicationSupportDirectory();
  if (profile.id.isEmpty) return support;
  return Directory(
    '${support.path}${Platform.pathSeparator}glassseek-profiles'
    '${Platform.pathSeparator}${profile.id}',
  );
}
