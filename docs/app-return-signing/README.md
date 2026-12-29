# iOS 私有 API 弹回（打开其他 App 自动拉回本 App）

原理：SpringBoardServices 私有框架轮询前台 App（`SBSCopyFrontmostApplicationDisplayIdentifier`），
发现不是自己就调 `SBSLaunchApplicationWithIdentifierAndLaunchOptions` 拉回自己；
用静音音频 + Background Task 保活防止 App 被挂起。

## 文件
- `AppReturnService.swift` —— 全部逻辑，单文件，拖进 App target 即可
- `app-return-entitlements.plist` —— 签名时注入的权限文件

## 接入步骤

1. **加源码**：把 `AppReturnService.swift` 放进 iOS 工程的 App 目录
   （仓库用 xcodegen `sourceDirectories` 的话，放进目录即自动收录；若 native_selfcheck 单独列文件，需要加进去）

2. **Info.plist 加后台音频**：
   ```xml
   <key>UIBackgroundModes</key>
   <array>
       <string>audio</string>
   </array>
   ```

3. **用全能签签名并注入 entitlements**：
   - 全能签导入 unsigned IPA → 签名设置 → 权限设置 → 自定义权限 → **导入 `app-return-entitlements.plist`**
     （或手动添加下面三个键，值都为 true）：
     ```
     com.apple.springboard.launchapplications  = true
     com.apple.backboardd.launchapplications   = true
     com.apple.frontboard.launchapplications   = true
     ```
   - Bundle ID 在全能签里随便填/改都行——代码运行时动态读自己的 Bundle ID，签出来是什么就弹回什么
   - 「智能启用证书权限」的一键开关一般不含这三个键，所以必须手动导入
   - 这三个是"写进签名就生效"的私有权限，个人证书/7 天免费证书都有效
   - 签完后用全能签的「查看签名信息」确认 entitlements 里带上了这几个键

4. **设置页加开关**：
   ```swift
   @ObservedObject private var appReturn = AppReturnService.shared
   // ...
   Toggle("切到其他 App 自动拉回", isOn: $appReturn.isEnabled)
   if appReturn.isEnabled && !appReturn.running {
       Text("私有权限未生效：请用注入 entitlements 的方式重签")
   }
   ```

5. **App 启动时恢复**（App.swift 的根 View）：
   ```swift
   .onAppear { if AppReturnService.shared.isEnabled { AppReturnService.shared.start() } }
   ```

6. **跳转链接/快捷指令时临时放行**（可选）：
   ```swift
   AppReturnService.shared.allowExit(for: 60)   // 60 秒内不拉回
   ```

## 测试流程
1. Actions 出 unsigned IPA → 全能签导入 + 权限文件 → 签名安装
2. 打开 App → 设置里开「切到其他 App 自动拉回」
3. 按 Home 回桌面再开微信 → 约 1 秒内自动弹回
4. 若不弹：多半是 entitlements 没签上（设置页会显示「私有权限未生效」）

## 行为说明
- 切到微信/游戏等，约 0.5～1 秒自动弹回；回主屏幕（SpringBoard）不弹回
- 息屏不拉回；解锁回桌面后会被自动拉回（可按需去掉 skipIdentifiers 里的 springboard 改变此行为）
- 用户在任务栏强杀 App 后失效，需重新打开 App
- 后台一直循环 0.01 音量的静音 wav，耗电略增、状态栏可能出现音频指示（隐私橙点/绿点只给麦克风/摄像头，纯音频播放不亮点，但部分机型播放指示器会显示）

## 风险
- 私有 API + 特权 entitlements：上架 App Store 必被拒，仅适合自签/侧载/企业签
- 私有符号 iOS 大版本可能变动：代码已做 `available` 兜底，符号缺失时开关显示未生效，不会崩
