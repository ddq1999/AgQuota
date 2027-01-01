# AgQuota（纯 iPad / iPhone 单机版 Antigravity 额度看板）

不需要 Mac，也不需要部署任何后端服务。直接通过 Codemagic 打出 **未签名 `.ipa`**（`iphoneos arm64`），下载后用你的 `.p12` 证书通过 **全能签 / 轻松签** 签名安装到 iPad 上，即可查看多个反重力账号的 **Gemini / Claude 5 小时 & 每周剩余额度与重置倒计时**。

## 使用步骤

1. 在 Codemagic 下载 `AgQuota-v*-unsigned.ipa`，在 iPad 上用 **全能签** + 你的 `.p12` 证书签名安装。
2. 打开 App → 点右上角齿轮填入 Antigravity OAuth 的 **`client_secret`（`GOCSPX-...`）**（仅存本机 iOS Keychain）。
3. 点左下角 **「+ 添加账号」** 添加你的多个反重力账号（支持 Google 登录粘贴回调链接，或直接粘贴 `~/.gemini/jetski-standalone-oauth-token` JSON）。
4. 支持 iPad 横屏双列卡片、搜索、套餐/异常筛选、按 Gemini/Claude 5h 剩余额度排序、下拉刷新。

## 打包说明（Codemagic）

根目录的 `codemagic.yaml`（workflow: `ag-quota-unsigned-ipa`）会自动安装 XcodeGen、生成工程、编译 Release 未签名 `arm64` 包并打成 `build/ipa/AgQuota-v1.0.<N>-unsigned.ipa`。

可选环境变量：在 Codemagic 中设置 `AG_CLIENT_SECRET`（勾选 Secure），即可在打包时写入 `Info.plist`，装好 App 后免手动填写。
