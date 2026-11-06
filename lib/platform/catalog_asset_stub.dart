import 'package:flutter/services.dart';

Future<Uint8List> loadCatalogAsset({void Function(String)? onStatus}) async {
  final bytes = await rootBundle.load('catalog.db');
  return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
}
