# 呱壳 GuageTV

iOS 18+ 上的 TVBox 播放器壳：导入 TVBox 配置，跑 CMS / Python / JS(drpy) / 猫源 / Jar（经代理）各类源，双播放引擎，自签安装。产物是未签名 IPA，由 GitHub Actions 自动编译。

**怎么装** → [`安装说明-SideStore.md`](./安装说明-SideStore.md)。全程不需要 Mac：在 Actions 里下最新 IPA，用 SideStore 配自己的 Apple ID 签名装进 iPhone。

## 现在能做什么

（按 v2.94 的实现整理；版本号由 CI 自动加，数字会往前跑，功能清单以代码为准。）

### 源

| 源类型 | 运行时 | 说明 |
|---|---|---|
| TVBox 配置 JSON | 原生解析 | sites / lives / parses / flags / ads / doh 全字段，未知字段容忍 |
| CMS 站（type 0/1 采集接口） | 原生请求 | JSON / XML 采集接口 |
| Python Spider（type 3 `.py`） | 内嵌 CPython 3.13 + `spider_runner.py` | 13 个标准接口；spider 的 localProxy 走本机回环代理 |
| JS Spider / drpy（type 3 `.js` / type 4） | JavaScriptCore + cheerio + drpy2 | 同一 JS 引擎跑两种规矩 |
| 猫源（CatVod / CatPawOpen） | `MaoYuanAdapter` 转换 + JS 引擎 | 猫源配置规范成标准配置再执行 |
| Forward 模块（`.js`，ForwardWidget 规范） | JavaScriptCore 模块系统 | `Widget.http` / `html`(cheerio) / `dom` / `storage`；bangumi 播出日历 |
| Jar Spider（`csp_` / `.jar`） | 外部 JarProxy | iOS 无 JVM，需自建 PC/VPS 端代理，设置里填地址 |
| 解析接口（parses） | 原生 | type 0/1 JSON 解析；type 2 聚合与网页嗅探不做 |
| 直播 lives | 原生 + AVPlayer | m3u/txt 源、分组台标、XMLTV EPG、回看 |
| 媒体服务器 | 原生 | Emby（直连、续播、收藏）、WebDAV、SMB/NAS（回环代理带 Range） |
| 网盘凭证 | 注入给 py / JS / Jar 源 | 夸克 / UC / 阿里云盘 / 百度 / 哔哩 / 迅雷 |

### 播放

- **双引擎**：AVPlayer（原生）与 libmpv（FFmpeg + libass + dav1d + libdovi），设置里切换，mpv 可选 Metal 渲染。
- **播放页**：单击显隐、双击左右步进、竖滑亮度/音量、横滑进度、倍速、选集、截图、PiP/AirPlay、锁屏与后台音频。
- **字幕**：外部 SRT / VTT / ASS，叠加渲染所以两个引擎通用；大小、位置可调。
- **弹幕**：本地文件（b 站 XML / JSON）或自定义 API 模板，滚动 / 顶部 / 底部。
- **HLS 广告段过滤**：CUE-OUT 区间、跨域广告 CDN、关键词三类识别，VOD m3u8 先重写再播。
- **离线下载**：直链走 URLSession、HLS 走 AVAssetDownloadTask，通知提醒，重启不丢清单。
- **DLNA 投屏**：SSDP 发现局域网 MediaRenderer，AVTransport 推送当前播放地址。

### 界面

- **发现**：TMDB hero 轮播（v2.94 改为手驱，不再有分页停位偏差）+ 分类海报行。需自备 TMDB API Key。
- **资源库**：双列源卡片、分组与别名、每线 CMS/py/Jar 计数与新鲜度、站点状态点。
- **记录**：历史续播、收藏、在看、待看、观看热力。
- **设置**：播放 / 音画 / 操控 / 字幕四根快捷瓷砖，加上配置、配置库、Jar 代理、配置体检、网盘、TMDB、外观、备份、App 锁、媒体服务器、缓存、模块、Trakt、更新日志、关于。
- **视觉**：环境光背景（当前海报模糊染色）+ 毛玻璃卡片 + 悬浮胶囊底栏。

### 配置与维护

- **万能导入**：链接 / 文本 / 剪贴板 / 文件；配置库多配置共存，可分组、起别名、单独更新。
- **配置体检**：一键抽测所有线路的站点，标出死站和响应耗时。
- **站点健康分**：按历史成败与耗时排序搜索池，快的先答。
- **搜索**：跨全部源（CMS / py / JS），相关性排序，支持普通话语音输入。
- **备份**：AES-GCM 加密的 `.guagebak`，打包配置库、模块、历史、设置；可定时自动备份到 WebDAV。
- **其他**：Face ID App 锁、分享表导入 `.py` / `.js` / `.json` / `.txt`、诊断日志、Python 健康检查、蜘蛛熔断重置、TMDB 增强（背景图 / 简介 / 评分 / 演职员 / 相似）。
- **Trakt**：目前只有设置与凭证骨架，同步尚未实现，不要指望它记录进度。

## 构建

**云端（推荐，不需要 Mac）**：推到 `main` 就跑 `.github/workflows/build.yml`，约 6 分钟出 `GuageTV-unsigned-v<版本>.ipa`，在对应 run 的 Artifacts 里下载。只改文档（`**.md`、`docs/**`）不会触发构建；同一分支连续推送时旧构建自动取消。

**本地 Mac**：

```bash
brew install xcodegen
# Python 运行时（CI 会自动拉，本地要手动放仓库根目录）
curl -sSL -o /tmp/py.tar.gz https://github.com/beeware/python-apple-support/releases/download/3.13-b18/Python-3.13-iOS-support.b18.tar.gz
tar xzf /tmp/py.tar.gz Python.xcframework
xcodegen generate
open GuageTV.xcodeproj   # 选真机 + 自己的开发者证书
```

硬约束：编 IPA 必须 macOS + Xcode（含 iOS 18 SDK）；IPA 必须签名才能装，个人自用走 SideStore + 免费 Apple ID。

## 版本号

不用手改。CI 每次构建前自动加一版（`2.94` → `2.95`，`CFBundleVersion` 同步 `294` → `295`），构建成功后自动提交回 `main`：

```
v2.95 version bump (2.95/295) [skip ci]
```

提交用 `GITHUB_TOKEN` 推（它不会再次触发工作流），消息里再带 `[skip ci]` 双保险，所以不会自激。构建失败则不提交，下次重跑还是同一个版本号，不跳号。版本号的唯一依据是 `project.yml` 里的 `CFBundleShortVersionString` / `CFBundleVersion`，逻辑在 `scripts/bump_version.py`。

## 目录

```
GuageTV/Sources/      Swift 全部源码（约 3.3 万行）
GuageTV/Python/       spider_runner.py + pybundle.zip（桥模块，交给内嵌 Python 加载）
GuageTV/JSBundle/     drpy2 / cheerio / parser 等 JS 运行时
scripts/              bump_version.py（版本号）、install_python_nosign.sh（构建期装 Python）
project.yml           XcodeGen 工程定义（版本号也在这里）
.github/workflows/    build.yml（云端构建出 IPA）
```

## 边界

- 壳本身**不带任何内容源**，能看什么完全取决于你导入的配置和你的媒体服务器。
- 产物是个人自用性质：不能上架、不能分发给别人装（别人的设备签不了你的证书）。
- Jar 源必须有你自己的 JarProxy 服务端，iOS 上跑不了 JVM。
