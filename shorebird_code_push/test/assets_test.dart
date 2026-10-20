import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shorebird_code_push/src/assets/asset_bundle.dart';
import 'package:shorebird_code_push/src/assets/shorebird_assets.dart';

class _FakeBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      ByteData.sublistView(Uint8List.fromList(utf8.encode('bundled:$key')));
}

void main() {
  late Directory root;
  late Map<String, List<int>> objects;
  late int manifestRequests;

  setUp(() {
    root = Directory.systemTemp.createTempSync('shorebird_assets_test');
    objects = {};
    manifestRequests = 0;
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  String putObject(List<int> bytes) {
    final hash = sha256.convert(bytes).toString();
    objects[hash] = bytes;
    return hash;
  }

  Directory versionDir(String version) =>
      Directory(p.join(root.path, 'shorebird_assets', version));

  ShorebirdAssets build({
    required int patchNumber,
    String releaseVersion = '1.0.0+1',
    List<Map<String, dynamic>> files = const [],
  }) {
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path.contains('/api/v1/assets/')) {
        manifestRequests++;
        expect(path.endsWith('/$patchNumber'), isTrue);
        return http.Response(
          jsonEncode({'patch_number': patchNumber, 'files': files}),
          200,
        );
      }
      if (path.startsWith('/api/v1/asset-files/')) {
        final bytes = objects[path.split('/').last];
        if (bytes == null) return http.Response('missing', 404);
        return http.Response.bytes(bytes, 200);
      }
      return http.Response('not found', 404);
    });
    return ShorebirdAssets(
      appId: 'app-1',
      baseUrl: Uri.parse('http://test.local'),
      releaseVersion: releaseVersion,
      platform: 'android',
      patchNumber: patchNumber,
      root: root,
      client: client,
    );
  }

  Map<String, dynamic> entry(String path, String hash, int size) => {
        'path': path,
        'hash': hash,
        'size': size,
        'url': 'http://test.local/api/v1/asset-files/$hash',
      };

  test('未打补丁时清空该版本的 overlay', () async {
    final stale = Directory(p.join(versionDir('1.0.0+1').path, '3'))
      ..createSync(recursive: true);
    File(p.join(stale.path, 'x.txt')).writeAsStringSync('old');

    final assets = build(patchNumber: 0);
    expect(await assets.sync(), 0);
    expect(manifestRequests, 0);
    expect(assets.overlayDir, isNull);
    expect(versionDir('1.0.0+1').existsSync(), isFalse);
    expect(await assets.readAsset('x.txt'), isNull);
  });

  test('只下载差量文件并从版本+补丁号的目录读取', () async {
    final bytes = utf8.encode('banner-v2');
    final hash = putObject(bytes);
    final assets = build(
      patchNumber: 2,
      files: [entry('assets/banner.txt', hash, bytes.length)],
    );

    expect(await assets.sync(), 1);
    expect(await assets.sync(), 0, reason: '第二次已是最新');
    expect(
      assets.overlayDir!.path,
      p.join(root.path, 'shorebird_assets', '1.0.0+1', '2'),
    );

    final file = File(
      p.join(versionDir('1.0.0+1').path, '2', 'assets', 'banner.txt'),
    );
    expect(file.existsSync(), isTrue);
    expect(file.readAsStringSync(), 'banner-v2');
    expect(await assets.readAsset('assets/banner.txt'), equals(bytes));
    expect(await assets.readAsset('assets/not-in-delta.txt'), isNull);
  });

  test('清单之外的文件即使存在也回退安装包', () async {
    final bytes = utf8.encode('ok');
    final hash = putObject(bytes);
    final assets = build(
      patchNumber: 1,
      files: [entry('assets/ok.txt', hash, bytes.length)],
    );
    await assets.sync();

    final extra = File(
      p.join(versionDir('1.0.0+1').path, '1', 'assets', 'extra.txt'),
    )..writeAsStringSync('stale');
    expect(extra.existsSync(), isTrue);
    expect(await assets.readAsset('assets/extra.txt'), isNull);
  });

  test('哈希不匹配时拒绝落盘', () async {
    final bytes = utf8.encode('tampered');
    final wrongHash = sha256.convert(utf8.encode('expected')).toString();
    final assets = build(
      patchNumber: 1,
      files: [entry('assets/a.txt', wrongHash, bytes.length)],
    );
    objects[wrongHash] = bytes;

    await expectLater(assets.sync(), throwsA(isA<AssetSyncException>()));
    final target = File(
      p.join(versionDir('1.0.0+1').path, '1', 'assets', 'a.txt'),
    );
    expect(target.existsSync(), isFalse);
  });

  test('本地文件损坏后重新下载', () async {
    final bytes = utf8.encode('v1');
    final hash = putObject(bytes);
    final assets = build(
      patchNumber: 1,
      files: [entry('assets/a.txt', hash, bytes.length)],
    );
    await assets.sync();

    final file = File(
      p.join(versionDir('1.0.0+1').path, '1', 'assets', 'a.txt'),
    )..writeAsStringSync('corrupted');

    final manifest = await assets.fetchManifest();
    expect((await assets.pending(manifest)).length, 1);
    expect(await assets.sync(), 1);
    expect(file.readAsStringSync(), 'v1');
  });

  test('切换补丁后清理同版本的其他补丁目录', () async {
    for (final n in [2, 4]) {
      Directory(p.join(versionDir('1.0.0+1').path, '$n'))
          .createSync(recursive: true);
    }
    final bytes = utf8.encode('three');
    final hash = putObject(bytes);
    final assets = build(
      patchNumber: 3,
      files: [entry('assets/a.txt', hash, bytes.length)],
    );

    await assets.sync();

    expect(
      Directory(p.join(versionDir('1.0.0+1').path, '2')).existsSync(),
      isFalse,
    );
    expect(
      Directory(p.join(versionDir('1.0.0+1').path, '3')).existsSync(),
      isTrue,
    );
    expect(
      Directory(p.join(versionDir('1.0.0+1').path, '4')).existsSync(),
      isFalse,
    );
  });

  test('升级 release 后删除旧版本的 overlay，补丁号复用不串数据', () async {
    final oldBytes = utf8.encode('old-release');
    final oldHash = putObject(oldBytes);
    final old = build(
      patchNumber: 5,
      files: [entry('assets/a.txt', oldHash, oldBytes.length)],
    );
    await old.sync();
    expect(await old.readAsset('assets/a.txt'), equals(oldBytes));

    final newBytes = utf8.encode('new-release');
    final newHash = putObject(newBytes);
    final fresh = build(
      patchNumber: 5,
      releaseVersion: '1.0.1+2',
      files: [entry('assets/b.txt', newHash, newBytes.length)],
    );
    await fresh.sync();

    expect(versionDir('1.0.0+1').existsSync(), isFalse);
    expect(await fresh.readAsset('assets/a.txt'), isNull);
    expect(await fresh.readAsset('assets/b.txt'), equals(newBytes));
  });

  test('空差量不留下 overlay 目录', () async {
    final assets = build(patchNumber: 7);
    expect(await assets.sync(), 0);
    expect(
      Directory(p.join(versionDir('1.0.0+1').path, '7')).existsSync(),
      isFalse,
    );
    expect(await assets.readAsset('assets/a.txt'), isNull);
  });

  test('非法路径被拒绝', () async {
    final assets = build(
      patchNumber: 1,
      files: [entry('../escape.txt', 'a' * 64, 1)],
    );
    await expectLater(assets.sync(), throwsA(isA<AssetSyncException>()));
  });

  test('引擎已建好的补丁目录里就地存放，且不动其他补丁', () async {
    final enginePatch = Directory(p.join(root.path, 'patches', '5'))
      ..createSync(recursive: true);
    File(p.join(enginePatch.path, 'state.json')).writeAsStringSync('{}');
    final otherPatch = Directory(p.join(root.path, 'patches', '2'))
      ..createSync(recursive: true);

    final bytes = utf8.encode('engine-owned');
    final hash = putObject(bytes);
    final assets = build(
      patchNumber: 5,
      files: [entry('assets/a.txt', hash, bytes.length)],
    );

    expect(assets.overlayDir!.path, p.join(enginePatch.path, 'assets'));
    await assets.sync();

    expect(
      File(p.join(enginePatch.path, 'assets', 'assets', 'a.txt')).existsSync(),
      isTrue,
    );
    expect(
      File(p.join(enginePatch.path, 'assets', '.assets.json')).existsSync(),
      isTrue,
    );
    expect(otherPatch.existsSync(), isTrue, reason: '不删引擎的其他补丁目录');
    expect(await assets.readAsset('assets/a.txt'), equals(bytes));
  });

  test('forNextPatch 使用引擎已下载但未启用的补丁号', () async {
    final assets = await ShorebirdAssets.forNextPatch(
      appId: 'app-1',
      baseUrl: Uri.parse('http://test.local'),
      releaseVersion: '1.0.0+1',
      platform: 'android',
      root: root,
      readPatchNumber: () async => 4,
    );
    expect(assets.patchNumber, 4);
  });

  test('forCurrentPatch 使用插件读到的补丁号', () async {
    final assets = await ShorebirdAssets.forCurrentPatch(
      appId: 'app-1',
      baseUrl: Uri.parse('http://test.local'),
      releaseVersion: '1.0.0+1',
      platform: 'android',
      root: root,
      readPatchNumber: () async => 3,
    );
    expect(assets.patchNumber, 3);
  });

  test('forCurrentPatch 读不到补丁号时退回基线', () async {
    final assets = await ShorebirdAssets.forCurrentPatch(
      appId: 'app-1',
      baseUrl: Uri.parse('http://test.local'),
      releaseVersion: '1.0.0+1',
      platform: 'android',
      root: root,
      readPatchNumber: () async => throw StateError('no engine'),
    );
    expect(assets.patchNumber, 0);
    expect(assets.overlayDir, isNull);
  });

  test('loadString 按 UTF-8 解码补丁资源', () async {
    final bytes = utf8.encode('中文资源');
    final hash = putObject(bytes);
    final assets = build(
      patchNumber: 1,
      files: [entry('assets/zh.txt', hash, bytes.length)],
    );
    await assets.sync();

    final bundle =
        ShorebirdAssetBundle(assets: assets, fallback: _FakeBundle());
    expect(await bundle.loadString('assets/zh.txt'), '中文资源');
  });

  test('ShorebirdAssetBundle 优先覆盖目录，缺失时回退内置资源', () async {
    final bytes = utf8.encode('overlay');
    final hash = putObject(bytes);
    final assets = build(
      patchNumber: 1,
      files: [entry('assets/overlay.txt', hash, bytes.length)],
    );
    await assets.sync();

    final bundle =
        ShorebirdAssetBundle(assets: assets, fallback: _FakeBundle());
    expect(await bundle.loadString('assets/overlay.txt'), 'overlay');
    expect(
      await bundle.loadString('assets/missing.txt'),
      'bundled:assets/missing.txt',
    );
  });
  test('loadBytes 优先补丁，缺失时回退给定 bundle', () async {
    final bytes = utf8.encode('patched');
    final hash = putObject(bytes);
    final assets = build(
      patchNumber: 1,
      files: [entry('assets/a.txt', hash, bytes.length)],
    );
    await assets.sync();

    expect(
      utf8.decode(await assets.loadBytes('assets/a.txt')),
      'patched',
    );
    expect(
      utf8.decode(
        await assets.loadBytes('assets/x.txt', bundle: _FakeBundle()),
      ),
      'bundled:assets/x.txt',
    );
  });

  test('file() 命中补丁时返回覆盖层文件', () async {
    final bytes = utf8.encode('patched');
    final hash = putObject(bytes);
    final assets = build(
      patchNumber: 2,
      files: [entry('assets/a.txt', hash, bytes.length)],
    );
    await assets.sync();

    final file = await assets.file('assets/a.txt');
    expect(file.path, p.join(assets.overlayDir!.path, 'assets/a.txt'));
    expect(await file.readAsString(), 'patched');
  });

  test('file() 对未打补丁的资源只解包一次', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var requests = 0;
    messenger.setMockMessageHandler('flutter/assets', (message) async {
      requests++;
      final key = utf8.decode(message!.buffer.asUint8List());
      if (key != 'assets/packaged.txt') return null;
      return ByteData.sublistView(
        Uint8List.fromList(utf8.encode('packaged')),
      );
    });
    addTearDown(() {
      messenger.setMockMessageHandler('flutter/assets', null);
    });

    final assets = build(patchNumber: 0);
    final first = await assets.file('assets/packaged.txt');
    final second = await assets.file('assets/packaged.txt');

    expect(await first.readAsString(), 'packaged');
    expect(second.path, first.path);
    expect(requests, 1);
  });
}
