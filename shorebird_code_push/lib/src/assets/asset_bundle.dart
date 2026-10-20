import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shorebird_code_push/src/assets/shorebird_assets.dart';

/// An [AssetBundle] that reads patched assets from the overlay first and
/// falls back to the bundle shipped with the app.
///
/// Usage:
/// ```dart
/// runApp(
///   DefaultAssetBundle(
///     bundle: ShorebirdAssetBundle(assets: assets),
///     child: const MyApp(),
///   ),
/// );
/// ```
class ShorebirdAssetBundle extends CachingAssetBundle {
  /// Creates a bundle backed by [assets].
  ShorebirdAssetBundle({required this.assets, AssetBundle? fallback})
      : _fallback = fallback ?? rootBundle;

  /// The patch-scoped asset source.
  final ShorebirdAssets assets;

  final AssetBundle _fallback;

  @override
  Future<ByteData> load(String key) async {
    final bytes = await assets.readAsset(key);
    if (bytes != null) {
      return ByteData.sublistView(bytes);
    }
    return _fallback.load(key);
  }

  @override
  Future<ImmutableBuffer> loadBuffer(String key) async {
    final bytes = await assets.readAsset(key);
    if (bytes != null) {
      return ImmutableBuffer.fromUint8List(bytes);
    }
    return _fallback.loadBuffer(key);
  }

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    final bytes = await assets.readAsset(key);
    if (bytes != null) {
      return utf8.decode(bytes);
    }
    return _fallback.loadString(key, cache: cache);
  }
}
