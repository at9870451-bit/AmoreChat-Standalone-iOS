# 屏幕时间锁 App（fix46）签名说明

fix46 全链路复查修复（主因）：此前五个 target 都是 `CODE_SIGNING_ALLOWED: NO`，未签名包二进制里没有 CSSLOT_ENTITLEMENTS，全能签日志「未从可执行文件 Code Signature 读到原包权限需求」正是因此——entitlements 文件写了也嵌不进去。fix46 改 ad-hoc 签名（`CODE_SIGNING_ALLOWED: YES` + `CODE_SIGNING_REQUIRED: NO` + `CODE_SIGN_IDENTITY: "-"` + 空 DEVELOPMENT_TEAM，五 target 一致，Widgets 补显式 CODE_SIGN_ENTITLEMENTS），构建即把 family-controls + App Group 嵌入主 App 与每个扩展的签名槽，全能签开「智能启用证书权限」能直接读到需求并按需启用。打包用 `scripts/build-device-ipa.sh`（内含 codesign 自检，缺 family-controls 不发包），切勿再加 `CODE_SIGNING_ALLOWED=NO`。另修人设页未授权也显示「已授权」的误导文案。仍须：描述文件本身真含 family-controls 与 App Group——全能签「证书权限配置」里若根本没有 family-controls 这一项，就是证书/描述文件不含该权限，源码改不了，需换含权限的证书；有这一项且启用、日志不再报「未读到」，授权弹窗成功后设置出现「屏幕时间访问限制」即全链路通。


fix45 修复（全能签日志「未从 Code Signature 及 Info.plist 读到原包权限需求，已保留证书全部权限」）：主 App + 三个屏幕时间扩展 + Widgets 的 Info.plist 全部新增 `AISRequiredEntitlements`（dict：`com.apple.developer.family-controls=true` + `com.apple.security.application-groups=[group.app.amorechat.standalone]`，Widgets 只有 App Group）、`AISRequiredAppGroups=[group.app.amorechat.standalone]`、`FairPlayAppGroup=group.app.amorechat.standalone`，project.yml 五个 target 的 info.properties 同步写死（XcodeGen 重生成不丢）。这样全能签开「智能启用证书权限」时能从 Info.plist 读到原包权限需求、按需启用 family-controls 与 App Group，不再走「未读到、保留全部」分支。注意：这只解决「读不到需求」；描述文件本身仍须真含 family-controls 与该 App Group，否则启用了也签不进去/授权失败。

fix44 修复：project.yml 四个 target 显式写 CODE_SIGN_ENTITLEMENTS + entitlements properties，Widgets 补 App Group entitlements；打开「给 AI 锁手机权利」自动请求授权。设置里没有「屏幕时间访问限制」= 还没授权成功（没点授权，或全能签重签时描述文件不含 family-controls 被剥掉）。全能签须在「证书权限配置」确认 family-controls 与 App Group 已启用、不要移除插件；描述文件本身不含该权限时任何源码改动都变不出来，需换含权限的证书/描述文件。

AI 决定锁时用苹果屏幕时间（FamilyControls + ManagedSettings）盾住其他应用，
打开被盾应用显示自定义锁屏卡（`<人设> 已锁定 iOS 应用` + AI 真写的惩罚文案 +
青色「回到桌面」），10 分钟到期/解锁自动清盾。打开人设「给 AI 锁手机权利」
只是授权，**不会马上锁**；只有 AI 自己决定锁才上盾。

## entitlements 必须带 family-controls（主 App + 每个扩展）

以下四个 target 的 entitlements 都已写好，内容相同：

- `AmoreChat/AmoreChat.entitlements`（主 App，`app.amorechat.standalone`）
- `ShieldConfiguration/ShieldConfiguration.entitlements`
  （`app.amorechat.standalone.shieldconfiguration`，锁屏自定义文案）
- `ShieldAction/ShieldAction.entitlements`
  （`app.amorechat.standalone.shieldaction`，「回到桌面」按钮动作）
- `DeviceActivityMonitor/DeviceActivityMonitor.entitlements`
  （`app.amorechat.standalone.deviceactivitymonitor`，到期自动清盾兜底）

每份内容：

```xml
<key>com.apple.developer.family-controls</key>
<true/>
<key>com.apple.security.application-groups</key>
<array>
    <string>group.app.amorechat.standalone</string>
</array>
```

要点：

1. **family-controls 是受限权限**：光把键写进 entitlements 不够，签名用的
   描述文件（provisioning profile）里必须真的包含
   `com.apple.developer.family-controls`，且 App Group
   `group.app.amorechat.standalone` 要在同一个团队下注册并包含在描述文件里。
   描述文件没有这个权限时，签名工具可能直接报错、或签出来授权请求失败
   （人设页会显示授权失败原因），盾上不了，只锁 AmoreChat 内锁卡。
2. **四个 target 都要带**：主 App 没带 → 授权请求失败；Shield 配置扩展没带 →
   盾是系统默认样式、没有自定义文案；Shield 动作扩展没带 → 「回到桌面」
   可能无反应；监控扩展没带 → 主 App 被杀时到期不清盾（回 AmoreChat 会清）。
3. **扩展不能被签名工具移除**：签名时不要开「移除所有插件 App」，
   三个扩展被移除后分别失去自定义文案/按钮动作/到期清盾。
4. 官方分发路线：付费开发者账号向苹果申请 Family Controls (Distribution)
   权限（按每个 bundle ID 分别批准，含三个扩展），批准后在开发者后台给每个
   App ID 开启该能力并建 App Group，再生成描述文件。侧载证书若「已启用全部
   权限」且描述文件含 family-controls，则可直接签；签完在人设页点
   「授权屏幕时间」验证，系统弹窗确认后设置里出现「屏幕时间访问限制」开关
   即为生效。

## 使用

1. 人设页打开「给 AI 锁手机权利」，点「授权屏幕时间（真锁其他应用）」，
   系统弹窗用 Face ID/密码确认。
2. 可选：点「锁定期白名单」在系统选择器勾锁定期仍可用的应用
   （默认盾住全部其他应用；电话、设置等系统应用本就盾不了）。
3. AI 在回复里自己决定锁时出锁卡并上盾；到期、关授权、删人设立即清盾。
   用户也可在系统设置里关「屏幕时间访问限制」随时撤销（令牌随之作废）。

## 已知边界

- 盾由系统执行，AmoreChat 本身不被自己的盾拦（真机重点验这一点；
  若本机被盾，把 AmoreChat 勾进白名单或在设置关屏幕时间访问限制）。
- DeviceActivity 监控区间系统要求至少 15 分钟，锁期 10 分钟的到期清盾
  区间取 [解锁前 15 分钟, 解锁时刻]；系统若拒绝该区间则退回晚 5 分钟清，
  主 App 在前台时到期会先清。
