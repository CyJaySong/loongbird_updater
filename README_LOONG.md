# Loongbird Updater（Dart 插件）

本仓库是 [shorebirdtech/updater](https://github.com/shorebirdtech/updater) 的 fork（自托管控制面）。

Rust 侧（`library/`）与官方一致：代码补丁仍是 AOT 快照差分 + 引擎启动时加载。
本分支的改动集中在 `shorebird_code_push/`：**在代码补丁之外，支持资源（assets）热更**。
设备端用同一套 `shorebird.yaml` 指向自建控制面，不依赖官方服务。
代码补丁可启用签名（`hash_signature` / `patch_public_key`，见 ADR-0006）；
资源热更路径**不签名**，资源清单与文件由控制面 / HTTPS 信任。

---

## 目录

```
library/                 Rust updater（未改动）
shorebird_code_push/     Dart 插件
  lib/src/assets/        资源差量同步与覆盖加载
  lib/src/shorebird_updater.dart  代码补丁 API（与官方一致）
  example/               手动验证用示例 App
  test/assets_test.dart  资源测试
```

插件版本 `2.0.7`，要求 Dart `>=3.5.4`、Flutter `>=3.24.5`。

---

## 接入资源热更

```dart
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shorebird_code_push/shorebird_code_push.dart';

// 必须来自构建，禁止写死：决定去哪个 release 取清单。
const releaseVersion = '${String.fromEnvironment('FLUTTER_BUILD_NAME')}+'
    '${String.fromEnvironment('FLUTTER_BUILD_NUMBER')}';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final assets = await ShorebirdAssets.forCurrentPatch(
    appId: '<app-id>',
    baseUrl: Uri.parse('https://api.example.com'),
    releaseVersion: releaseVersion,
    platform: 'android',
    root: await getApplicationSupportDirectory(), // 任意可写目录
  );
  try {
    await assets.sync();
  } on AssetSyncException {
    // 下载或校验失败：保留上一份覆盖层，继续用安装包资源。
  }

  runApp(
    DefaultAssetBundle(
      bundle: ShorebirdAssetBundle(assets: assets),
      child: const MyApp(),
    ),
  );
}
```

业务代码不用改：`Image.asset`、`AssetImage`、FlutterGen 生成的 `.image()`
最终都经 `DefaultAssetBundle.of(context)`，命中覆盖层时读补丁，否则回退 `rootBundle`。

### 非 `AssetBundle` 消费方

```dart
final bytes = await assets.loadBytes('assets/audio/bgm.mp3'); // 替代 rootBundle.load
final file  = await assets.file('assets/video/intro.mp4');    // 给 VideoPlayerController.file / 分享
```

`file()` 命中补丁返回覆盖层文件；未命中时从安装包解包一次到
`<root>/shorebird_assets/.cache/<version>/`，版本升级时自动清理。

### 预取下一个补丁的资源

引擎已经下载、下次启动才生效的代码补丁，可以提前把资源备好：

```dart
final next = await ShorebirdAssets.forNextPatch(
  appId: ..., baseUrl: ..., releaseVersion: ..., platform: ..., root: ...,
);
await next.sync(); // 后台执行，避免补丁生效时首次加载变慢
```

---

## 覆盖范围

| 用法 | 生效 | 说明 |
|---|---|---|
| `Image.asset` / `AssetImage` / `DecorationImage` | ✅ | 框架用 `DefaultAssetBundle.of(context)` 构造 `ImageConfiguration` |
| `DefaultAssetBundle.of(context).load*` | ✅ | 任何从 context 取 bundle 的代码 |
| 显式传入的 `ShorebirdAssetBundle` | ✅ | `load` / `loadString` / `loadStructuredData` |
| `rootBundle.load*` | ❌ | 全局实例，改用 `assets.loadBytes(key)` |
| `FragmentProgram.fromAsset` | ❌ | 引擎层加载 |
| 字体（`FontManifest.json`） | ❌ | 引擎启动时从安装包预加载 |
| 第三方包内部用 `rootBundle` 读的资源 | ❌ | 同上 |

新增资源 key 也生效：补丁会带上变更后的 `AssetManifest.bin`，`AssetImage`
通过它解析新 key（已真机验证）。分辨率变体（`2.0x`/`3.0x`）是独立 key，
`loongbird patch` 计算差量时会整组带上。

---

## 覆盖层布局与清理

```
<root>/patches/<patchNumber>/assets/           引擎已建补丁目录时，资源跟它一起放
<root>/shorebird_assets/<releaseVersion>/<N>/  否则用插件自己的目录
<root>/shorebird_assets/.cache/<releaseVersion>/  未打补丁资源的解包缓存
```

- 清单写在覆盖目录的 `.assets.json`，切换补丁时整体替换；
- `sync()` 会删掉同一 release 下其他补丁号的覆盖目录，以及其他 release 的目录；
- 引擎目录（`patches/<N>`）里的其他补丁属于引擎，插件不删；
- 目标补丁没有资源清单（或 `patchNumber == 0`）时删除覆盖层，回退安装包。

### 生效时机

`sync()` 之后要**新建 `ShorebirdAssetBundle` 实例**并重建 UI：`CachingAssetBundle`
按实例缓存字符串，`ImageCache` 也以 `(bundle, key)` 为键，复用旧实例会读到旧字节。

---

## 与服务端的接口

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/v1/assets/{appId}/{releaseVersion}/{platform}/{patchNumber}` | 该补丁的资源清单：`{patch_number, files:[{path, hash, size, url}]}` |
| GET | `{file.url}`（通常是 `/api/v1/asset-files/{hash}`） | 按内容寻址下载单个文件 |

- 每个文件下载后按清单里的 sha256 校验，不匹配抛 `AssetSyncException`，不写入；
- 清单外（未改动）的文件永远来自安装包；
- 服务端不存**资源基线**（release 整包本身是存的）：差量在 `loongbird patch` 时从已上传的 release 制品解析 `flutter_assets` 现算。

---

## 测试

```bash
# 在工作区根目录执行；禁止使用系统 / fvm 管理的 Flutter
FL=$(ls -d "$PWD"/loongbird/bin/cache/flutter/*/bin/flutter | head -1)
cd updater/shorebird_code_push

$FL analyze                       # 应为 No issues found!
$FL test test/assets_test.dart test/src
```

`test/integration` 会在 `setUpAll` 里自动执行 `cargo build -p library_test_hooks`：
首次需要 Rust 工具链，编译要几分钟。

---

## 常见问题

**图片/文本没有更新**
同步后没有重建 `ShorebirdAssetBundle`，或 UI 没有重建。见「生效时机」。

**`rootBundle` 读到的还是旧内容**
改用 `assets.loadBytes(key)` / `assets.file(key)`。

**字体没有变化**
字体由引擎在启动时从安装包注册，`AssetBundle` 管不到，属于已知限制。

**取到了别的版本的资源**
`releaseVersion` 写死了。必须与发布时的版本一致（示例用 `FLUTTER_BUILD_NAME/NUMBER` 注入），
否则会去拉旧 release 的清单。

**换包后旧资源还在**
覆盖层按 `releaseVersion` 分目录，升级 App 后新版本号会建新目录；
`sync()` 首步就会清掉其他版本的目录。

---

## 相关文档

以下文档在同一个工作区里，不随本仓库分发：

- CLI 安装与命令：`../loongbird/README_LOONG.md`
- 控制面接口与部署：`../server/README.md`
- App 侧接入与边界：`../docs/asset-usage.md`
