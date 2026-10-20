import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shorebird_code_push/src/assets/asset_manifest.dart';
import 'package:shorebird_code_push/src/shorebird_updater.dart';

/// Downloads the asset delta of one patch and serves it from an overlay.
///
/// When the running patch was installed by the Shorebird engine, its delta is
/// stored next to the engine's patch files so the engine's cleanup removes it:
/// `<root>/patches/<patchNumber>/assets/`.
///
/// Otherwise (no engine patch directory) the overlay lives in
/// `<root>/shorebird_assets/<releaseVersion>/<patchNumber>/`.
///
/// [root] is the app's private support directory, so the app id is not part of
/// the path.
///
/// `patchNumber == 0` means the running build has no patch: every asset comes
/// from the installed bundle and any overlay of this app is removed.
class ShorebirdAssets {
  /// Creates a [ShorebirdAssets] view for one patch number.
  ShorebirdAssets({
    required this.appId,
    required this.baseUrl,
    required this.releaseVersion,
    required this.platform,
    required this.patchNumber,
    required this.root,
    http.Client? client,
  }) : _client = client ?? http.Client();

  /// The app id from `shorebird.yaml`.
  final String appId;

  /// The control plane base URL, for example `https://api.example.com`.
  final Uri baseUrl;

  /// The release version the assets belong to, for example `1.0.0+1`.
  final String releaseVersion;

  /// The target platform, for example `android`.
  final String platform;

  /// The patch number whose delta should be used; `0` means no patch.
  final int patchNumber;

  /// A writable directory the overlay is stored under.
  final Directory root;

  final http.Client _client;

  /// Asset keys served by this patch; filled by [sync] or the local manifest.
  Set<String>? _keys;

  /// Resolves the patch currently running on the device and returns an
  /// [ShorebirdAssets] view bound to it.
  ///
  /// Use this in production: the asset overlay must follow the patch the engine
  /// actually applied. When the app is not a patch build (or the updater is
  /// unavailable) the patch number is `0` and assets come from the bundle.
  static Future<ShorebirdAssets> forCurrentPatch({
    required String appId,
    required Uri baseUrl,
    required String releaseVersion,
    required String platform,
    required Directory root,
    http.Client? client,
    Future<int?> Function()? readPatchNumber,
  }) async {
    var number = 0;
    try {
      number = await (readPatchNumber ?? _readCurrentPatchNumber)() ?? 0;
    } on Object {
      // 没有 Shorebird 引擎或读取失败时按未打补丁处理。
      number = 0;
    }
    return ShorebirdAssets(
      appId: appId,
      baseUrl: baseUrl,
      releaseVersion: releaseVersion,
      platform: platform,
      patchNumber: number,
      root: root,
      client: client,
    );
  }

  static Future<int?> _readCurrentPatchNumber() async {
    final patch = await ShorebirdUpdater().readCurrentPatch();
    return patch?.number;
  }

  /// Same as [forCurrentPatch] but bound to the patch the engine has already
  /// downloaded and will boot on the next launch.
  ///
  /// Call [sync] on it in the background so the assets are ready when the code
  /// patch activates.
  static Future<ShorebirdAssets> forNextPatch({
    required String appId,
    required Uri baseUrl,
    required String releaseVersion,
    required String platform,
    required Directory root,
    http.Client? client,
    Future<int?> Function()? readPatchNumber,
  }) async {
    var number = 0;
    try {
      number = await (readPatchNumber ?? _readNextPatchNumber)() ?? 0;
    } on Object {
      number = 0;
    }
    return ShorebirdAssets(
      appId: appId,
      baseUrl: baseUrl,
      releaseVersion: releaseVersion,
      platform: platform,
      patchNumber: number,
      root: root,
      client: client,
    );
  }

  static Future<int?> _readNextPatchNumber() async {
    final patch = await ShorebirdUpdater().readNextPatch();
    return patch?.number;
  }

  Directory get _assetsRoot => Directory(p.join(root.path, 'shorebird_assets'));

  Directory get _versionDir =>
      Directory(p.join(_assetsRoot.path, releaseVersion));

  /// The patch directory the engine created for [patchNumber].
  Directory get _enginePatchDir =>
      Directory(p.join(root.path, 'patches', '$patchNumber'));

  /// Whether the engine owns a patch dir for [patchNumber].
  ///
  /// We never create `patches/` ourselves: writing there without the engine's
  /// state file would leave the updater with an unknown patch directory.
  bool get _usesEnginePatchDir =>
      patchNumber > 0 &&
      File(p.join(_enginePatchDir.path, 'state.json')).existsSync();

  /// The overlay directory for [patchNumber], or `null` when no patch runs.
  ///
  /// Prefers the engine's `patches/<N>/assets` so the engine's cleanup takes
  /// care of it; falls back to the app-managed directory.
  Directory? get overlayDir {
    if (patchNumber <= 0) return null;
    if (_usesEnginePatchDir) {
      return Directory(p.join(_enginePatchDir.path, 'assets'));
    }
    return Directory(p.join(_versionDir.path, '$patchNumber'));
  }

  File get _manifestFile => File(p.join(overlayDir!.path, '.assets.json'));

  /// Extracted copies of packaged assets, keyed by asset key hash.
  Directory get _cacheDir =>
      Directory(p.join(_assetsRoot.path, '.cache', releaseVersion));

  /// The overlay file for [key], or `null` when the patch does not override
  /// it.
  File? overlayFile(String key) {
    final dir = overlayDir;
    if (dir == null || !_isSafeKey(key)) return null;
    if (!_loadKeys().contains(key)) return null;
    final file = File(p.join(dir.path, key));
    return file.existsSync() ? file : null;
  }

  /// Reads a patched asset.
  ///
  /// Returns `null` when this patch does not override [key]; callers must then
  /// load the asset from the installed bundle as usual.
  Future<Uint8List?> readAsset(String key) async {
    return overlayFile(key)?.readAsBytes();
  }

  /// Reads [key], preferring the patch overlay and falling back to [bundle]
  /// (the installed bundle by default).
  ///
  /// Drop-in replacement for `rootBundle.load(key)` in code that cannot reach
  /// a `BuildContext`.
  Future<Uint8List> loadBytes(String key, {AssetBundle? bundle}) async {
    final patched = await readAsset(key);
    if (patched != null) return patched;
    final data = await (bundle ?? rootBundle).load(key);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  /// Returns an on-disk file for [key].
  ///
  /// Patched keys resolve to the overlay file. Other keys are extracted from
  /// the installed bundle once into `<root>/shorebird_assets/.cache/<version>`
  /// so APIs that take a path (video players, share sheets, native plugins)
  /// see the same bytes as [loadBytes].
  Future<File> file(String key) async {
    final overlay = overlayFile(key);
    if (overlay != null) return overlay;

    final name = sha256.convert(utf8.encode(key)).toString();
    final extracted = File(p.join(_cacheDir.path, name));
    if (extracted.existsSync()) return extracted;

    final bytes = await loadBytes(key);
    await extracted.parent.create(recursive: true);
    await extracted.writeAsBytes(bytes, flush: true);
    return extracted;
  }

  /// Fetches the asset delta for [patchNumber].
  Future<AssetManifest> fetchManifest() async {
    final uri = baseUrl.replace(
      path: '${_trim(baseUrl.path)}/api/v1/assets/$appId/$releaseVersion/'
          '$platform/$patchNumber',
    );
    final resp = await _client.get(uri);
    if (resp.statusCode != 200) {
      throw AssetSyncException(
        'asset manifest failed: HTTP ${resp.statusCode}',
      );
    }
    return AssetManifest.decode(resp.body);
  }

  /// Returns the files that are missing locally or whose hash differs.
  Future<List<AssetFile>> pending(AssetManifest manifest) async {
    final dir = overlayDir;
    if (dir == null) return const [];
    final out = <AssetFile>[];
    for (final file in manifest.files) {
      if (!_isSafeKey(file.path)) {
        throw AssetSyncException('unsafe asset path: ${file.path}');
      }
      final local = File(p.join(dir.path, file.path));
      if (!local.existsSync()) {
        out.add(file);
        continue;
      }
      final digest = sha256.convert(await local.readAsBytes());
      if (digest.toString() != file.hash) out.add(file);
    }
    return out;
  }

  /// Downloads this patch's delta and drops overlays that no longer apply.
  ///
  /// Release upgrades are handled like Shorebird's code patches: overlays of
  /// other release versions are deleted. Within the running version only the
  /// current patch number is kept, and `patchNumber == 0` clears the version.
  ///
  /// Returns the number of downloaded files.
  Future<int> sync() async {
    await _removeOtherVersions();

    final dir = overlayDir;
    if (dir == null) {
      if (_versionDir.existsSync()) {
        await _versionDir.delete(recursive: true);
      }
      _keys = const {};
      return 0;
    }

    final manifest = await fetchManifest();
    // 引擎目录里的其他补丁属于引擎，不能由我们删。
    if (!_usesEnginePatchDir) await _removeOtherPatches();
    if (manifest.files.isEmpty) {
      if (dir.existsSync()) await dir.delete(recursive: true);
      _keys = const {};
      return 0;
    }

    final todo = await pending(manifest);
    await dir.create(recursive: true);
    for (final file in todo) {
      final resp = await _client.get(Uri.parse(file.url));
      if (resp.statusCode != 200) {
        throw AssetSyncException(
          'asset download failed ${file.path}: HTTP ${resp.statusCode}',
        );
      }
      final digest = sha256.convert(resp.bodyBytes).toString();
      if (digest != file.hash) {
        throw AssetSyncException(
          'asset hash mismatch ${file.path}: expected ${file.hash}',
        );
      }
      final target = File(p.join(dir.path, file.path));
      await target.parent.create(recursive: true);
      await target.writeAsBytes(resp.bodyBytes, flush: true);
    }
    await _writeManifest(dir, manifest);
    _keys = {for (final f in manifest.files) f.path};
    return todo.length;
  }

  /// Deletes overlays of every other release version.
  Future<void> _removeOtherVersions() async {
    if (!_assetsRoot.existsSync()) return;
    await for (final entry in _assetsRoot.list()) {
      if (entry is! Directory) continue;
      final name = p.basename(entry.path);
      if (name == releaseVersion) continue;
      if (name == '.cache') {
        await _pruneExtractCache(entry);
        continue;
      }
      await entry.delete(recursive: true);
    }
  }

  /// Drops extracted copies of other releases; the current one stays.
  Future<void> _pruneExtractCache(Directory cache) async {
    final stale = <Directory>[];
    await for (final entry in cache.list()) {
      if (entry is Directory && p.basename(entry.path) != releaseVersion) {
        stale.add(entry);
      }
    }
    for (final dir in stale) {
      await dir.delete(recursive: true);
    }
  }

  /// Deletes overlays of every other patch number in this release version.
  Future<void> _removeOtherPatches() async {
    if (!_versionDir.existsSync()) return;
    final keep = '$patchNumber';
    await for (final entry in _versionDir.list()) {
      if (entry is! Directory) continue;
      if (p.basename(entry.path) == keep) continue;
      await entry.delete(recursive: true);
    }
  }

  Set<String> _loadKeys() {
    final cached = _keys;
    if (cached != null) return cached;
    if (overlayDir == null) return _keys = const {};
    final file = _manifestFile;
    if (!file.existsSync()) return _keys = const {};
    try {
      final decoded =
          jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final files = decoded['files'] as List<dynamic>? ?? const [];
      return _keys = {
        for (final entry in files)
          (entry as Map<String, dynamic>)['path'] as String,
      };
    } on Object {
      return _keys = const {};
    }
  }

  Future<void> _writeManifest(Directory dir, AssetManifest manifest) async {
    final file = File(p.join(dir.path, '.assets.json'));
    await file.writeAsString(
      jsonEncode({
        'patch_number': manifest.patchNumber,
        'files': [for (final f in manifest.files) f.toJson()],
      }),
    );
  }

  static bool _isSafeKey(String key) {
    if (key.isEmpty || key.startsWith('/') || key.contains(r'\')) return false;
    return !p.url.split(key).any((segment) => segment == '..');
  }

  static String _trim(String path) =>
      path.endsWith('/') ? path.substring(0, path.length - 1) : path;
}

/// Thrown when an asset delta cannot be fetched, verified or stored.
class AssetSyncException implements Exception {
  /// Creates an [AssetSyncException] with [message].
  const AssetSyncException(this.message);

  /// A human readable description of the failure.
  final String message;

  @override
  String toString() => 'AssetSyncException: $message';
}
