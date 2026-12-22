# 发布流程

本文面向维护者，说明如何构建、打包和发布 ClipDeck。普通用户请看 [README](../README.md)。

## 回归检查

发布流水线在打包前会运行同一套检查，覆盖去重、中英文检索、外置大文件、多收藏夹、清理策略、粘贴队列与预览浮窗：

```bash
swift run -c release ClipDeckChecks
```

## 本地打包

生成与流水线格式相同的 DMG、ZIP 和 SHA256SUMS：

```bash
Scripts/package-release.sh v0.1.0-rc.9 "$(mktemp -d)"
```

## 通过 GitHub Actions 发布

- **试打包**：在 Actions 页面手动运行 **Release ClipDeck**（`workflow_dispatch`），填入版本号，产物会作为构建附件上传，不会创建 Release。
- **正式发布**：推送版本标签后，流水线会构建 Universal 应用、校验产物并创建 GitHub Release。

  ```bash
  git tag -a v0.1.0-rc.9 -m "ClipDeck v0.1.0-rc.9"
  git push origin refs/tags/v0.1.0-rc.9
  ```

  带后缀的标签（如 `v0.2.0-beta.1`）会标记为预发布，正式版本使用 `vMAJOR.MINOR.PATCH` 格式。

## 签名

流水线会根据仓库里配置了哪些 Secret，自动选择签名方式：

| 方式 | 需要的 Secret | 首次打开 | 更新后辅助功能授权 |
| --- | --- | --- | --- |
| 临时签名（ad-hoc） | 无 | 需要放行一次 | 每次更新都要重新授权 |
| **自签名证书（推荐）** | `CLIPDECK_SIGNING_CERTIFICATE_*` | 需要放行一次 | 保持有效 |
| Apple Developer ID | `APPLE_*` | 直接打开 | 保持有效 |

除 Apple Developer ID 外，用户第一次打开都需要放行一次，步骤已写在 README 和每个 Release 的说明里。正式版本无论用哪种签名方式都会正常发布，只有带后缀的标签才标记为预发布。

### 自签名证书（免费）

macOS 按代码签名来识别应用。临时签名每次构建都会变，系统会把每个新版本当成另一个应用，旧的辅助功能授权就会悄悄失效。每个版本都用同一张证书签名，就能解决这个问题。

1. 生成证书（只需一次）：

   ```bash
   Scripts/create-release-certificate.sh ~/ClipDeck-signing
   ```

2. 按脚本提示把以下两项添加到仓库 **Settings → Secrets and variables → Actions**：

   | Secret | 内容 |
   | --- | --- |
   | `CLIPDECK_SIGNING_CERTIFICATE_BASE64` | `clipdeck-release-signing.p12` 的 Base64 编码 |
   | `CLIPDECK_SIGNING_CERTIFICATE_PASSWORD` | `clipdeck-release-signing.password` 中的密码 |

3. 把这两个文件备份到密码管理器等安全位置，然后从磁盘删除。

> [!WARNING]
> 证书一旦更换或丢失，用户需要再重新授权一次辅助功能。不要把 `.p12` 提交到仓库。

从临时签名切换到自签名后的第一个版本，用户还需要最后一次重新授权，之后的更新都会保留授权。

### Apple Developer ID（付费）

如果以后加入了 Apple Developer Program，在仓库 **Settings → Secrets and variables → Actions** 中配置以下 5 个 Secret，流水线会自动对应用和 DMG 进行 Developer ID 签名、公证并附上公证票据：

| Secret | 内容 |
| --- | --- |
| `APPLE_CERTIFICATE_BASE64` | 包含私钥的 Developer ID Application 证书（`.p12`），以 Base64 编码 |
| `APPLE_CERTIFICATE_PASSWORD` | `.p12` 的导出密码 |
| `APPLE_NOTARY_KEY_BASE64` | 可用于公证的 App Store Connect 团队 API 密钥（`.p8`），以 Base64 编码 |
| `APPLE_NOTARY_KEY_ID` | API 密钥 ID |
| `APPLE_NOTARY_ISSUER_ID` | API 发行者 ID |
