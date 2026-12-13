# ClipDeck

ClipDeck 是一个 macOS 剪贴板历史工具。按 **⌘⇧V** 打开面板，搜索、选择并粘贴历史内容。

## 下载

在 [Releases](https://github.com/xiaoyx1107/clipboard-manager/releases) 里下载 DMG，将 ClipDeck 拖入「应用程序」。ZIP 是备用下载。两个安装包都支持 Apple 芯片和 Intel Mac，最低系统版本为 macOS 14。仓库是私有的，下载需要仓库读取权限。

如需核对下载文件，在同一目录下保存安装包和对应的 SHA256SUMS。例如，核对 DMG 可以运行以下命令。

~~~bash
grep '\.dmg$' SHA256SUMS | shasum -a 256 -c
~~~

## 构建和发布

运行 `swift run -c release ClipDeckChecks` 检查去重、编辑、搜索、清理和粘贴。检查使用临时数据库和独立剪贴板，发布流水线会在打包前执行同样的检查。

- 本地开发运行 `Scripts/build-app.sh`，生成 `ClipDeck.app`。
- 在 GitHub Actions 的 **Release ClipDeck** 里手动运行并输入版本号，可以先生成可下载的构建产物。
- 在已包含发布工作流的提交上推送版本标签，会构建 Universal 应用、校验产物并发布 GitHub Release。常用标签为 `v0.1.0`、`v0.2.0-beta.1` 和 `v0.2.0-rc.1`。发布说明由 GitHub 生成。

例如，在 `main` 更新后发布一个候选版本。

~~~bash
git tag -a v0.1.0-rc.1 -m "ClipDeck v0.1.0-rc.1"
git push origin refs/tags/v0.1.0-rc.1
~~~

本地也可以生成与流水线同格式的产物。

~~~bash
Scripts/package-release.sh v0.1.0-rc.1 "$(mktemp -d)"
~~~

### macOS 签名与公证

没有配置 Apple 凭据时，流水线会打包临时签名版本，并在 GitHub 标为预发布。正式发行需要在仓库的 **Settings → Secrets and variables → Actions** 配置以下凭据。

| Secret | 内容 |
| --- | --- |
| `APPLE_CERTIFICATE_BASE64` | 包含私钥的 Developer ID Application 证书（`.p12`），以 Base64 编码 |
| `APPLE_CERTIFICATE_PASSWORD` | `.p12` 的导出密码 |
| `APPLE_NOTARY_KEY_BASE64` | 可用于公证的 App Store Connect 团队 API 密钥（`.p8`），以 Base64 编码 |
| `APPLE_NOTARY_KEY_ID` | API 密钥 ID |
| `APPLE_NOTARY_ISSUER_ID` | API 发行者 ID |

配置完成后，流水线会为应用和 DMG 签名并附上公证票据。带后缀的版本标签仍会标为预发布，正式版本使用 `vMAJOR.MINOR.PATCH` 格式。
