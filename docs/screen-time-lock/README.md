# 屏幕时间锁 App（fix43）签名说明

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
