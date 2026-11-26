# MoonlightV+ MSIX（arm64）重打包

把上游 [`qiin2333/moonlight-qt`](https://github.com/qiin2333/moonlight-qt) 的
Windows ARM64 portable zip 重新封装成 MSIX 的**独立打包仓库**。

这里不含上游源码，也不编译任何东西：上游 release 里的 zip 已经是源码的构建产物，
本仓库只做「下载 → 删便携标记 → 补图标/清单 → 打包 → 签名 → 发布」。

## 目录

```
.github/workflows/check-upstream.yml 你手动点的入口：查上游有没有新版本
.github/workflows/build-msix.yml     真正打包（由上一个唤起，也可手动指定 tag）
msix/build-msix.ps1                  主脚本（下载、解包、打包、签名）
msix/gen-assets.ps1                  从 msix/assets/MoonlightVPlus.png 生成图标资源
msix/AppxManifest.xml.in             清单模板
msix/assets/MoonlightVPlus.png       图标源图（1249x1249）
```

## 一次性配置

仓库 Settings → Secrets and variables → Actions：

| Secret | 内容 |
| --- | --- |
| `MSIX_PFX_BASE64` | pfx 的 Base64（`[Convert]::ToBase64String([IO.File]::ReadAllBytes('pixez-woa.pfx'))`） |
| `MSIX_PFX_PASSWORD` | pfx 密码 |

证书 Subject 必须与脚本里的 `-Publisher`（默认 `CN=Waximell, C=CN`）逐字符一致。

> 没有任何定时任务，全是你手动点。检查那步跑在 ubuntu 上，几秒钟；
> 只有真的发现新版本才会占 Windows runner（约 5 分钟）。

## 用法

### 日常：看看上游有没有更新

Actions → **Check upstream update** → Run workflow（不用填任何东西）。

- 上游最新 tag 已经打过了 → 打印“无事发生”，什么都不做
- 没打过 → 自动唤起 **Build MSIX (arm64)** 去打包、签名、发 release

### 指定版本重打

Actions → **Build MSIX (arm64)** → Run workflow：

- `tag`：上游 tag，例如 `v6.5.7`；留空用最新
- `revision`：同版本重出包时填 1、2、3…（MSIX 版本号第四段，保证能原地升级）

同一个 tag 重跑会覆盖已有 release 的附件，不会报错。

产物发布在本仓库 Releases，tag 为 `<上游 tag>-msix`，附件包括
`.msix`、`.cer`、`source.txt`（上游资产名 + SHA256）。

## 安装

```powershell
# 1. 信任自签名证书（只需一次）
certutil -addstore -user TrustedPeople MoonlightVPlus.cer

# 2. 安装
Add-AppxPackage .\MoonlightVPlus_6.5.7_arm64.msix
```

装好后：

- 开始菜单显示 `MoonlightV+`
- 命令行任意目录敲 `Moonlight` 即可启动（AppExecutionAlias）
- 配置/缓存写入 `%LOCALAPPDATA%\Packages\Waximell.Moonlight.VPlus_*\`，
  卸载时一并清掉

## 对上游做的唯一改动

只删了一个文件：`portable.dat`。它是上游构建脚本给 portable 包放的「便携模式」标记，
程序检测到它就把 QSettings、日志、缓存全写进程序目录 —— MSIX 的安装目录只读，必须去掉。

去掉后程序走标准安装路径；同时上游更新器判断「是否支持应用内更新」也依赖这个标记，
所以自动更新会变成「打开浏览器下载」，检查更新本身仍可用。

## 已知限制

- 只出 arm64 单包，不做 x64 / bundle
- 运行中窗口的标题栏/任务栏图标来自 `Moonlight.exe` 内嵌资源，MSIX 的 Assets 管不到；
  这里没有改二进制（改 exe 图标需要重编译或用 rcedit 改资源，属另一件事）
- 应用内自动更新不可用（见上）
