# 呱壳：云端编译 + SideStore 自签安装说明

全程不需要 Mac。需要：一台电脑（Windows 或 Mac，只用一次，装 SideStore 用）、一个 GitHub 账号、你的 Apple ID。

## 第 1 步：拿到 IPA

工程已经在 GitHub 上（`zzz333444/guagetv`），每次推 `main` 都会自动构建：

1. 打开仓库的 **Actions** 页，最上面那条成功的 run 就是最新版（只改文档的提交不会触发构建）。
2. 进 run 页面，底部 **Artifacts** 下载 `GuageTV-unsigned-ipa-v<版本号>`，解压得到 `GuageTV-unsigned-v<版本号>.ipa`（约 5–10 分钟出一次）。
3. 没有新构建时，可以点 `build-unsigned-ipa` → **Run workflow** 手动跑一次。

> 版本号由 CI 自动加一（2.94 → 2.95），不用自己改 `project.yml`。

## 第 2 步：装 SideStore（只装一次，要用电脑）

1. 电脑上装 AltServer（sidestore.io 有官方指引），iPhone 用数据线连电脑。
2. 通过 AltServer 把 **SideStore** 装进 iPhone。
3. iPhone 上：设置 → 通用 → VPN 与设备管理 → 信任你的 Apple ID 开发者证书；
   再到 设置 → 隐私与安全性 → 打开「开发者模式」（需重启一次）。
4. 打开 SideStore，按提示登录你的 Apple ID 并完成配对文件（jitterbugpair）生成——SideStore 官方安装向导会一步步带。

## 第 3 步：装呱壳

1. 把 `GuageTV-unsigned-v<版本号>.ipa` 传到 iPhone（隔空投送 / 微信文件 / iCloud 都行）。
2. SideStore 里点 `+` → 选这个 IPA → 它会用你的 Apple ID 签名并安装。
3. 桌面出现「呱壳」即完成。

## 更新到新版本

同样从 Actions 下新 IPA，在 SideStore 里再覆盖安装一次即可——**不要先卸载**，卸载会清掉配置库和历史。

## 续签（重要）

- 免费 Apple ID 证书有效期 7 天。SideStore 开着后台刷新 + 连接同一 Wi-Fi 时会自动续签，一般无感。
- 若图标点开提示证书失效：打开 SideStore 点一次 Refresh All 即可，不要卸载。

## 已知边界

- 这条路出的 IPA 是**个人自用**性质，不能上架、不能分发给别人装（别人的设备签不了你的证书）。
- 壳本身不带内容源：装好后要自己导入 TVBox 配置，能看什么取决于你的配置和媒体服务器。
- Jar 源需要你自己跑一个 JarProxy 服务端（PC / VPS），iOS 上没有 JVM；在 设置 → Jar 代理 填地址。
