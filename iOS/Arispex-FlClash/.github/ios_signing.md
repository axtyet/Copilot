未签名的 iOS 安装包，需要自行签名后才能安装，支持 iOS 16 及以上。

**签名要求**

- 需要付费的 Apple 开发者账号。VPN 依赖 Network Extension 权限，免费 Apple ID 无法使用。
- 主 App 和扩展 `PlugIns/PacketTunnel.appex` 都要签名，各用各的描述文件。
- 扩展的 Bundle ID 必须是主 App 的 Bundle ID 加 `.tunnel`，例如 `com.example.flclash` 和 `com.example.flclash.tunnel`。
- 这两个描述文件都要开启 Network Extensions（Packet Tunnel），并加入同一个 App Group。App Group 的名字可以自定，每个描述文件只加这一个。
- 控制中心开关 `PlugIns/Controls.appex` 需要 iOS 18 及以上，Bundle ID 为主 App 的 Bundle ID 加 `.widget`，描述文件只需开启 Network Extensions。不需要这个开关时，可以在签名前删掉它。

The IPA is unsigned. Sign it with a paid Apple developer account: the app and `PlugIns/PacketTunnel.appex` each need a
profile with Network Extensions (Packet Tunnel) and the same single App Group, and the extension's bundle ID must be the
app's plus `.tunnel`. The Control Center toggle, `PlugIns/Controls.appex`, takes the app's bundle ID plus `.widget` and a
profile with Network Extensions; delete it before signing if you do not want it.
