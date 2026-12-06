<div align="center">

<img src="docs/assets/icon-192.png" width="88" height="88" alt="TiebaFrosted Logo" />

# TiebaFrosted

**一款清爽、无广告、手感顺滑的开源贴吧客户端（手机 & 平板双适配）**

采用 `prism_ui` 液态玻璃设计语言，Flutter 编写，所有账号凭据只存在你自己的设备本地。

[🌐 项目主页](https://ashshay.github.io/TiebaFrosted/) · [📦 下载最新版 v1.4.0](https://github.com/ashshay/TiebaFrosted/releases/latest) · [📝 更新日志](docs/release-notes-v1.4.0.md)

</div>

---

## 为什么做这个 App？

官方贴吧广告多、弹窗多、平板上直接把手机界面强行拉宽，用着实在难受。TiebaFrosted 站在 TiebaLite 的接口经验上用 Flutter 重新做了一套客户端，核心想法就三个：**看着舒服、刷着顺手、干干净净没广告**。

## 好用的功能都在这

- **📱 平板 & 折叠屏真·双栏模式（v1.4.0 新增）**
  大屏打开自动变成「左侧边导航栏 + 左右双栏」：左边逛关注贴吧、推荐流或私信列表，右边直接看吧主页、看帖子、追楼中楼或者聊私信，不用来回切页；侧栏能收成图标也能展开看文字，中间分割线还能按喜好拖宽拖窄。手机横竖屏照旧走清爽单栏，不添乱。

- **💬 实验性本地私信，不用再看网页版了（v1.4.0 新增）**
  直接连上贴吧底层的 IM 通道，把「私信」放进了消息页第三栏。实时收发文字、贴吧经典小表情（`#(滑稽)` 必须有）和**图片私信**（收图原比例展示、点开能缩放保存，也能直接从相册选图发出去），带双向「已读」状态、前台顶部横幅提醒、聊天记录本地存库离线翻看，还能直接一键拉黑禁止某人私信。
  > 贴心提示：发私信前默认有和发贴回贴同款的风险提示弹窗，嫌麻烦可以在「设置 → 使用习惯」里关掉；想翻以前更老的云端记录也随时能点菜单进网页版兜底。

- **🫧 液态玻璃与怎么调都顺眼的外观**
  悬浮底栏支持三档液态玻璃（还能自己调磨砂和折射强度），深浅色自动跟随系统，支持 Android 12+ 壁纸动态取色（Monet），字号和字重还能按标题/正文/评论/楼中楼分开微调。

- **🏠 刷吧看帖一把顺手**
  - **关注贴吧**：网格 / 单列随便切，每个吧直接亮出头像、等级头衔和今天签没签（`Lv.14 岛屿之王 ✓`），常用的吧长按直接置顶。
  - **动态三段**：推荐、关注、热榜顶部胶囊一滑就切，还支持按时间间隔自动刷新推荐流。
  - **帖子与楼中楼**：支持卡片和融合两种评论排版，融合模式在一级页也能直接瞄一眼楼中楼；切「倒序 / 热门」直接跳到评论区开头，长文自动折叠不刷屏。

- **✅ 一键全签 + 定时自动签到 + 系统通知**
  每天懒得一个个吧点签到？点一下一键全签，或者设好时间让它在后台自动签完发个通知告诉你结果。有人回复你、@你或发私信，都会推到 Android 系统通知栏，点通知直接跳进对应帖子或聊天页。

- **🛡️ 多账号与屏蔽规则**
  支持网页登录、直接粘贴 Cookie 或游客逛吧，长按底栏「我的」就能秒切小号；关键词、正则、用户、贴吧全都能屏蔽，还能加白名单防误杀。

---

## 界面预览

### 平板模式（1920×1080 双栏联动）

<table>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/tablet-home.jpg" alt="平板双栏：关注贴吧与吧主页" /><br/>
      <sub><b>关注贴吧 + 吧主页双栏</b>：左边挑吧，右边直接逛</sub>
    </td>
    <td width="50%">
      <img src="docs/screenshots/tablet-feed.jpg" alt="平板双栏：动态推荐与帖子详情" /><br/>
      <sub><b>动态推荐 + 帖子详情双栏</b>：边刷流边看楼层</sub>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/tablet-rail.jpg" alt="平板模式：展开侧边导航栏" /><br/>
      <sub><b>可展开侧边栏</b>：48dp 图标态 / 220dp 文字态一键切换</sub>
    </td>
    <td width="50%">
      <img src="docs/screenshots/tablet-dm.jpg" alt="平板双栏：实验性本地私信" /><br/>
      <sub><b>本地私信双栏（实验性）</b>：左列表右聊天，支持图文与已读</sub>
    </td>
  </tr>
</table>

### 手机模式（液态玻璃悬浮底栏）

<table>
  <tr>
    <td width="33%" align="center">
      <img src="docs/screenshots/home.jpg" alt="手机端：关注贴吧" /><br/>
      <sub><b>关注贴吧</b> · 头像与等级头衔</sub>
    </td>
    <td width="33%" align="center">
      <img src="docs/screenshots/msg.jpg" alt="手机端：消息中心" /><br/>
      <sub><b>消息中心</b> · 回复 / @提到 / 私信三段</sub>
    </td>
    <td width="33%" align="center">
      <img src="docs/screenshots/chat.jpg" alt="手机端：本地私信" /><br/>
      <sub><b>本地私信</b> · 图文收发与已读回执</sub>
    </td>
  </tr>
  <tr>
    <td width="33%" align="center">
      <img src="docs/screenshots/feed.jpg" alt="手机端：动态推荐" /><br/>
      <sub><b>动态推荐</b> · 九宫格与液态玻璃底栏</sub>
    </td>
    <td width="33%" align="center">
      <img src="docs/screenshots/hot.jpg" alt="手机端：贴吧热榜" /><br/>
      <sub><b>贴吧热榜</b> · 热议榜单与分区</sub>
    </td>
    <td width="33%" align="center">
      <img src="docs/screenshots/thread.jpg" alt="手机端：帖子详情" /><br/>
      <sub><b>帖子详情</b> · 吧名胶囊与高清看图</sub>
    </td>
  </tr>
</table>

---

## 快速安装

去 [Releases 页面](https://github.com/ashshay/TiebaFrosted/releases/latest) 下 APK 直接装就行：

- **通用包** `TiebaFrosted-1.4.0-all.apk`：包含 `arm64-v8a` / `armeabi-v7a` / `x86_64`，手机、平板、模拟器都能直接装（拿不准选这个）。
- **精简包** `TiebaFrosted-1.4.0-arm64.apk`：仅 `arm64-v8a`，体积更小，适合绝大多数近几年的安卓手机和平板。

- 系统要求：Android 7.0（API 24）及以上，包名 `com.tiebafrosted.app`，可和官方贴吧、TiebaLite 并存。
- 说明：发布包目前使用 debug 签名仅供测试，正式分发请自行签名。

---

## 给开发者：项目结构与本地构建

<details>
<summary>展开查看源码目录与构建命令</summary>

### 架构概览

```text
lib/
├── main.dart              应用入口与依赖装配
├── app.dart               PrismApp / Monet 动态取色 / 4 档 ColorStyle / 3 档液态玻璃
├── background.dart        Android 后台无头引擎入口（定时签到 / 后台通知与私信补拉）
├── core/                  纯 Dart 协议核心（MD5 签名、Helios CUID/c3_aid、ProtoWire、IM RSA/AES-ECB 加解密、富文本 AST、表情映射）
├── data/                  全协议网络层（Protobuf V11/V12/V22/V12_POST + JSON）、IM WebSocket 中枢、SQLite v2、多账号、屏蔽规则、通知中心
└── ui/
    ├── theme.dart         frostedTheme() 与 Dynamic Type 排版刻度
    ├── shell.dart         手机液态玻璃底栏 / 平板侧栏 + TwoPaneScaffold 双栏主壳
    ├── chrome.dart        顶栏/底栏滚动自动隐藏控制器
    ├── routes.dart        全页面路由、双栏分流与统一链接分发
    ├── pages/             4 个主标签页 + 39 个二级业务页面（含原生私信列表与 ChatPage）
    └── widgets/           超椭圆卡片、楼层、楼中楼、折叠头、富文本、骨架屏、下拉刷新药丸
```

### 本地构建与验证

`prism_ui`（GPL-3.0）与 `dynamic_color`（Apache-2.0）已内联在 `packages/` 下，`git clone` 后无需任何外部依赖即可直接构建：

```bash
# 需要 Flutter SDK 与 JDK 17
flutter pub get
flutter analyze --no-fatal-infos
flutter test
flutter build apk --release
flutter build apk --release --target-platform android-arm64
```

### 构建约束（勿随意回退）

- `android/app/build.gradle.kts` 把 `compileSdk` 固定为 **37**（`flutter_local_notifications` 23 的 AAR 元数据硬要求 API 37）。
- `compileOptions` 开启了 `isCoreLibraryDesugaringEnabled` 并依赖 `com.android.tools:desugar_jdk_libs`（该插件对 `java.time` 的硬要求）。
- 通知栏图标位于 `res/drawable-*/ic_stat_oksign.png`，更换应用图标时记得同步更新。

</details>

## 开源许可

本项目遵循 **GNU General Public License v3.0**（见 [`LICENSE`](LICENSE) 与 [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md)）。
