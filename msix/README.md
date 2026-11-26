# MoonlightV+ MSIX 重打包

把上游 [`qiin2333/moonlight-qt`](https://github.com/qiin2333/moonlight-qt) 的
Windows portable zip 重新封装成 MSIX 的**独立打包仓库**。

这里不含上游源码，也不编译任何东西：上游 release 里的 zip 已经是源码的构建产物，
本仓库只做「下载 → 删便携标记 → 补图标/清单 → 打包 → 签名 → 发布」。

一次同时出 **arm64** 和 **x64**，两边各打各的，最后一起进同一个 release。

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
> 只有真的发现新版本才会占 Windows runner（两个架构约 5 分钟）。

## 用法

### 日常：看看上游有没有更新

Actions → **Check upstream update** → Run workflow（不用填任何东西）。

- 上游最新 tag 已经打过了 → 打印“无事发生”，什么都不做
- 没打过 → 自动唤起 **Build MSIX**：arm64、x64 并行打包，完成后一起发到
  release `<上游 tag>-msix`，release 里**只有两个 .msix**，没有说明文字、没有证书、没有其他附件

### 指定版本重打

Actions → **Build MSIX** → Run workflow：

- `tag`：上游 tag，例如 `v6.5.7`；留空用最新
- `revision`：同版本重出包时填 1、2、3…（MSIX 版本号第四段，保证能原地升级）

同一个 tag 重跑会覆盖已有 release 里的同名附件，不会报错。

## 安装

证书已经在系统里信任过（PixEz 那张，Subject `CN=Waximell, C=CN`），直接：

```powershell
Add-AppxPackage .\MoonlightVPlus_6.5.7_arm64.msix
```

装好后：

- 开始菜单显示 `Moonlight V+`
- 命令行任意目录敲 `Moonlight` 即可启动（AppExecutionAlias）
- 配置/缓存写入 `%LOCALAPPDATA%\Packages\Waximell.Moonlight.VPlus_*\`，
  卸载时一并清掉

## 对上游做的唯一改动

只删了一个文件：`portable.dat`。它是上游构建脚本给 portable 包放的「便携模式」标记，
程序检测到它就把 QSettings、日志、缓存全写进程序目录 —— MSIX 的安装目录只读，必须去掉。

去掉后程序走标准安装路径；同时上游更新器判断「是否支持应用内更新」也依赖这个标记，
所以自动更新会变成「打开浏览器下载」，检查更新本身仍可用。

## 已知限制

- 运行中窗口的标题栏/任务栏图标来自 `Moonlight.exe` 内嵌资源，MSIX 的 Assets 管不到；
  这里没有改二进制
- 应用内自动更新不可用（见上）
