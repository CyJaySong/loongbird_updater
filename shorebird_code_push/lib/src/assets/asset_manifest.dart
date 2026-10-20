import 'dart:convert';

/// A single entry in an asset manifest.
class AssetFile {
  /// Creates an [AssetFile].
  const AssetFile({
    required this.path,
    required this.hash,
    required this.size,
    required this.url,
  });

  /// Decodes one manifest entry from JSON.
  factory AssetFile.fromJson(Map<String, dynamic> json) => AssetFile(
        path: json['path'] as String,
        hash: json['hash'] as String,
        size: (json['size'] as num).toInt(),
        url: json['url'] as String,
      );

  /// The asset key, for example `assets/images/logo.png`.
  ///
  /// This matches the key passed to `AssetBundle.load`.
  final String path;

  /// The sha256 of the file bytes.
  final String hash;

  /// The file size in bytes.
  final int size;

  /// The URL the file can be downloaded from.
  final String url;

  /// Encodes this entry as JSON.
  Map<String, dynamic> toJson() =>
      {'path': path, 'hash': hash, 'size': size, 'url': url};
}

/// The asset delta for one patch number.
///
/// Only files that changed or were added relative to the release baseline are
/// listed; every other asset keeps coming from the installed bundle.
class AssetManifest {
  /// Creates an [AssetManifest].
  const AssetManifest({required this.patchNumber, required this.files});

  /// Decodes a manifest from JSON.
  factory AssetManifest.fromJson(Map<String, dynamic> json) => AssetManifest(
        patchNumber: (json['patch_number'] as num).toInt(),
        files: ((json['files'] as List<dynamic>?) ?? const [])
            .map((e) => AssetFile.fromJson(e as Map<String, dynamic>))
            .toList(),
      );

  /// Decodes a manifest from a response body.
  factory AssetManifest.decode(String body) =>
      AssetManifest.fromJson(jsonDecode(body) as Map<String, dynamic>);

  /// The patch these assets belong to; `0` means the release baseline.
  final int patchNumber;

  /// The changed or added files.
  final List<AssetFile> files;

  /// Whether this patch ships no asset changes.
  bool get isEmpty => files.isEmpty;
}
