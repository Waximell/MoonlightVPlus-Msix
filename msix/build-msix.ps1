<#
.SYNOPSIS
    把上游 Moonlight V+ 的 Windows ARM64 portable zip 重新打包成签名 MSIX。

.DESCRIPTION
    不编译源码。按 tag 从 qiin2333/moonlight-qt 的 release 下载已编译好的
    arm64 portable zip，解包后：

      1. 删除 portable.dat —— 它是"便携模式"的开关。留着的话程序会把配置、
         缓存、日志写进程序目录，而 MSIX 的安装目录是只读的。
      2. 生成图标资源（Assets\*）并生成 resources.pri —— makeappx 只压缩文件、
         不索引资源变体；没有 pri，任务栏/开始菜单会退回默认 44px 图，表现为
         "方块底色 + 图标发糊"。
      3. 生成 AppxManifest（Identity = Waximell.Moonlight.VPlus，带命令行别名
         Moonlight.exe）。
      4. makeappx 打包、signtool 签名、导出公钥 .cer。

    产物：
      out\MoonlightVPlus_<version>_arm64.msix
      out\MoonlightVPlus.cer
      out\source.txt

.EXAMPLE
    pwsh -File msix/build-msix.ps1 -UpstreamTag v6.5.7

.EXAMPLE
    # 本地测试（不签名，产物装不上）
    pwsh -File msix/build-msix.ps1 -UpstreamTag v6.5.7 -AllowUnsigned
#>
[CmdletBinding()]
param(
    # 上游 release tag，例如 v6.5.7
    [Parameter(Mandatory = $true)][string]$UpstreamTag,

    [string]$UpstreamRepo = 'qiin2333/moonlight-qt',

    # MSIX 版本号第四段。同一个上游版本重复出包时填 1、2、3… 就能原地升级，
    # 不用先卸载旧包（版本号没变 Windows 会拒绝安装）。
    [int]$Revision = 0,

    [string]$IdentityName = 'Waximell.Moonlight.VPlus',
    [string]$DisplayName = 'MoonlightV+',
    [string]$ShortName = 'MoonlightV+',
    [string]$PublisherDisplayName = 'Waximell',
    # 必须和签名证书的 Subject 逐字符一致（含 RDN 顺序、逗号后的空格）
    [string]$Publisher = 'CN=Waximell, C=CN',
    [string]$Description = 'Moonlight V+ unofficial MSIX repack (arm64)',

    # 签名材料。CI 里由 workflow 从 secrets 注入环境变量。
    [string]$PfxBase64 = $env:MSIX_PFX_BASE64,
    [string]$PfxPassword = $env:MSIX_PFX_PASSWORD,

    [string]$OutDir = '',
    [string]$WorkDir = '',

    # 只打包不签名，仅供本地检查产物
    [switch]$AllowUnsigned
)

$ErrorActionPreference = 'Stop'
if (Get-Variable -Name PSNativeCommandUseErrorActionPreference -ErrorAction SilentlyContinue) {
    $PSNativeCommandUseErrorActionPreference = $false
}

$scriptRoot = $PSScriptRoot
$repoRoot = Split-Path $scriptRoot -Parent
if (-not $OutDir) { $OutDir = Join-Path $repoRoot 'out' }
if (-not $WorkDir) { $WorkDir = Join-Path ([IO.Path]::GetTempPath()) ('moonlight-msix-' + [guid]::NewGuid().ToString('N').Substring(0, 8)) }
New-Item -ItemType Directory -Force -Path $OutDir, $WorkDir | Out-Null

function Step([string]$text) { Write-Host "`n==> $text" -ForegroundColor Cyan }

# ---------------------------------------------------------------- 工具定位
function Find-SdkTool([string]$fileName) {
    $roots = @("${env:ProgramFiles(x86)}\Windows Kits\10\bin", "$env:ProgramFiles\Windows Kits\10\bin")
    $hits = @()
    foreach ($r in $roots) {
        if (Test-Path -LiteralPath $r) {
            $hits += @(Get-ChildItem -LiteralPath $r -Recurse -File -Filter $fileName -ErrorAction SilentlyContinue)
        }
    }
    if ($hits.Count -eq 0) {
        throw "找不到 $fileName。需要 Windows SDK（App Packaging and Signing Tools）。CI 用 windows-latest 自带。"
    }
    $x64 = @($hits | Where-Object { $_.FullName -match '\\x64\\' })
    $pool = if ($x64.Count -gt 0) { $x64 } else { $hits }
    return ($pool | Sort-Object FullName -Descending | Select-Object -First 1).FullName
}

# Start-Process 包一层：拿真实退出码，且不因原生命令往 stderr 写而误判
function Invoke-Native([string]$Exe, [string[]]$Argv, [string]$What) {
    $line = ($Argv | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }) -join ' '
    $so = Join-Path $WorkDir 'native.stdout.log'
    $se = Join-Path $WorkDir 'native.stderr.log'
    $p = Start-Process -FilePath $Exe -ArgumentList $line -NoNewWindow -Wait -PassThru `
        -RedirectStandardOutput $so -RedirectStandardError $se
    Get-Content -LiteralPath $so -ErrorAction SilentlyContinue | Write-Host
    Get-Content -LiteralPath $se -ErrorAction SilentlyContinue | Write-Host
    if ($p.ExitCode -ne 0) { throw "$What 失败（exit $($p.ExitCode)）。上面是工具原始输出。" }
}

# ---------------------------------------------------------------- 版本号
$tag = $UpstreamTag.Trim()
if ($tag -notmatch '^[vV]?\d') { throw "看起来不像 release tag：$tag" }
$verNoV = $tag -replace '^[vV]', ''
$nums = @($verNoV -split '[.\-+]' |
          ForEach-Object { ($_ -replace '\D', '') } |
          Where-Object { $_ -ne '' } |
          Select-Object -First 3)
while ($nums.Count -lt 3) { $nums += '0' }
foreach ($n in $nums) {
    if ([int]$n -gt 65534) { throw "版本号段 $n 超出 MSIX 上限 65534" }
}
if ($Revision -lt 0 -or $Revision -gt 65534) { throw "Revision 必须在 0..65534" }
$msixVersion = "$($nums[0]).$($nums[1]).$($nums[2]).$Revision"
Write-Host "上游 tag : $tag"
Write-Host "MSIX 版本: $msixVersion"

# ---------------------------------------------------------------- 下载
$downloadDir = Join-Path $WorkDir 'downloads'
New-Item -ItemType Directory -Force -Path $downloadDir | Out-Null

$assetName = "Moonlight-VPlus-Portable-arm64-$verNoV.zip"
$url = "https://github.com/$UpstreamRepo/releases/download/$tag/$assetName"
$zipPath = Join-Path $downloadDir $assetName

Step "下载上游资产"
Write-Host "    $url"
try {
    Invoke-WebRequest -Uri $url -OutFile $zipPath -UseBasicParsing
} catch {
    Write-Warning "直连 URL 失败（$($_.Exception.Message)），改用 release 资产清单"
    $names = @()
    & gh api "repos/$UpstreamRepo/releases/tags/$tag" --jq '.assets[].name' 2>$null | ForEach-Object { $names += $_.Trim() }
    if ($LASTEXITCODE -ne 0 -or $names.Count -eq 0) { throw "取不到 $tag 的资产清单（gh 未认证或 tag 不存在）" }
    # 上游同时挂了一个别名资产 MoonlightPortable-arm64-*.zip（内容相同），一并兜住
    $assetName = @($names | Where-Object { $_ -match '^(Moonlight-VPlus-Portable|MoonlightPortable)-arm64-.*\.zip$' } | Select-Object -First 1)
    if (-not $assetName) { throw "tag $tag 没有 arm64 portable 资产，实际清单：`n$($names -join "`n")" }
    $zipPath = Join-Path $downloadDir $assetName
    & gh release download $tag --repo $UpstreamRepo --pattern $assetName --dir $downloadDir --clobber
    if ($LASTEXITCODE -ne 0) { throw 'gh release download 失败' }
}

$sha256 = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
$zipSize = (Get-Item -LiteralPath $zipPath).Length
Write-Host "资产     : $assetName"
Write-Host "SHA256   : $sha256"
Write-Host "体积     : $([math]::Round($zipSize / 1MB, 1)) MB"

# ---------------------------------------------------------------- 解包
Step '解包到布局目录'
$layout = Join-Path $WorkDir 'layout-arm64'
if (Test-Path -LiteralPath $layout) { Remove-Item -LiteralPath $layout -Recurse -Force }
New-Item -ItemType Directory -Force -Path $layout | Out-Null

$unzip = Join-Path $WorkDir 'unzip'
if (Test-Path -LiteralPath $unzip) { Remove-Item -LiteralPath $unzip -Recurse -Force }
Expand-Archive -LiteralPath $zipPath -DestinationPath $unzip -Force

$root = $unzip
$kids = @(Get-ChildItem -LiteralPath $unzip -Force)
if ($kids.Count -eq 1 -and $kids[0].PSIsContainer -and
    -not @(Get-ChildItem -LiteralPath $unzip -File -Filter '*.exe').Count) {
    $root = $kids[0].FullName   # zip 自带一层顶层目录 -> 提升
}
Copy-Item -Path (Join-Path $root '*') -Destination $layout -Recurse -Force

if (-not (Test-Path -LiteralPath (Join-Path $layout 'Moonlight.exe'))) {
    throw '布局根目录没有 Moonlight.exe，上游 zip 结构可能变了'
}

# ---------------------------------------------------------------- 删便携指针
Step '删除便携标记 portable.dat'
$portableFlag = Join-Path $layout 'portable.dat'
if (Test-Path -LiteralPath $portableFlag) {
    Remove-Item -LiteralPath $portableFlag -Force
    Write-Host '已删除 portable.dat -> 配置/缓存走 AppData，更新改为"浏览器打开"  ✓'
} else {
    Write-Warning 'zip 里没有 portable.dat（上游可能已改构建方式），继续'
}
# portable.dat.inactive 只是"便携被禁用"的残留标记，程序不认它，留着无妨；顺手删掉更干净
$inactive = Join-Path $layout 'portable.dat.inactive'
if (Test-Path -LiteralPath $inactive) { Remove-Item -LiteralPath $inactive -Force }

# ---------------------------------------------------------------- 图标 + 清单
Step '生成图标资源'
$assetsDir = Join-Path $layout 'Assets'
& (Join-Path $scriptRoot 'gen-assets.ps1') -OutDir $assetsDir
if (-not (Test-Path -LiteralPath (Join-Path $assetsDir 'Square44x44Logo.png'))) {
    throw 'gen-assets.ps1 没有生成预期的图标，检查 msix\assets\MoonlightVPlus.png 是否还在'
}

Step '生成 AppxManifest.xml'
$tplPath = Join-Path $scriptRoot 'AppxManifest.xml.in'
if (-not (Test-Path -LiteralPath $tplPath)) { throw "找不到清单模板：$tplPath" }
$manifest = Get-Content -LiteralPath $tplPath -Raw -Encoding UTF8
$map = [ordered]@{
    '{{IDENTITY_NAME}}'         = $IdentityName
    '{{PUBLISHER}}'             = $Publisher
    '{{VERSION}}'               = $msixVersion
    '{{DISPLAY_NAME}}'          = $DisplayName
    '{{SHORT_NAME}}'            = $ShortName
    '{{DESCRIPTION}}'           = $Description
    '{{PUBLISHER_DISPLAY_NAME}}' = $PublisherDisplayName
}
foreach ($k in $map.Keys) {
    $manifest = $manifest.Replace($k, [System.Security.SecurityElement]::Escape([string]$map[$k]))
}
$check = [regex]::Replace($manifest, '<!--.*?-->', '', [System.Text.RegularExpressions.RegexOptions]::Singleline)
if ($check -match '\{\{[A-Z_]+\}\}') { throw "清单里有没替换的占位符：$($Matches[0])" }
[IO.File]::WriteAllText((Join-Path $layout 'AppxManifest.xml'), $manifest, (New-Object System.Text.UTF8Encoding($false)))
Write-Host "Identity : $IdentityName"
Write-Host "显示名   : $DisplayName"
Write-Host "版本     : $msixVersion"

# ---------------------------------------------------------------- resources.pri
Step '生成 resources.pri（让系统能按 targetsize/altform 挑图）'
$makepri = Find-SdkTool 'makepri.exe'
Write-Host "    makepri: $makepri"
$priConfig = Join-Path $WorkDir 'priconfig.xml'
$priPath = Join-Path $layout 'resources.pri'
$priDump = Join-Path $WorkDir 'pri-dump.xml'

# 资源图都没有语言限定，/dq 只是给"没有限定符的资源"补默认值，一个就够
Invoke-Native $makepri @('createconfig', '/cf', $priConfig, '/dq', 'en-US', '/o') 'makepri createconfig'
Invoke-Native $makepri @('new', '/pr', $layout, '/cf', $priConfig, '/of', $priPath, '/o') 'makepri new'
if (-not (Test-Path -LiteralPath $priPath)) { throw '没有生成 resources.pri' }

Invoke-Native $makepri @('dump', '/if', $priPath, '/of', $priDump, '/o') 'makepri dump'
$dump = Get-Content -LiteralPath $priDump -Raw
$unplated = ([regex]::Matches($dump, 'altform-unplated', 'IgnoreCase')).Count
Write-Host "    pri 里 altform-unplated 条目数: $unplated"
if ($unplated -lt 1) { throw 'resources.pri 里没有 unplated 变体，任务栏图标会退回带底板的图' }
foreach ($s in 16, 24, 32, 48, 256) {
    # 注意不能写 \b：文件名里是 targetsize-32_altform-unplated，下划线算单词字符
    if (-not ($dump -match "targetsize-$s(?![0-9])")) { throw "resources.pri 里没有 targetsize-$s 变体" }
}
Write-Host '    targetsize 16/24/32/48/256 均已收录  ✓'

# ---------------------------------------------------------------- 打包
Step 'MakeAppx pack'
$makeappx = Find-SdkTool 'makeappx.exe'
Write-Host "    makeappx: $makeappx"
$msixName = "MoonlightVPlus_${verNoV}_arm64.msix"
$msixPath = Join-Path $OutDir $msixName
Invoke-Native $makeappx @('pack', '/o', '/v', '/h', 'SHA256', '/d', $layout, '/p', $msixPath) 'MakeAppx pack'
Write-Host "包体积: $([math]::Round((Get-Item -LiteralPath $msixPath).Length / 1MB, 1)) MB"

# ---------------------------------------------------------------- 签名
$cerPath = Join-Path $OutDir 'MoonlightVPlus.cer'
$signed = $false

if ([string]::IsNullOrWhiteSpace($PfxBase64)) {
    if (-not $AllowUnsigned) {
        throw @'
没有 MSIX_PFX_BASE64，无法签名，而 Windows 拒绝安装未签名 MSIX。
请配置 secrets（MSIX_PFX_BASE64 / MSIX_PFX_PASSWORD），或加 -AllowUnsigned 只做打包测试。
'@
    }
    Write-Warning '按 -AllowUnsigned 跳过签名（产物无法安装）'
} else {
    Step '签名'
    $pfxPath = Join-Path $WorkDir 'signing.pfx'
    [IO.File]::WriteAllBytes($pfxPath, [Convert]::FromBase64String($PfxBase64))

    # 先读证书 Subject，和 Publisher 对不上时给出比 signtool 0x8007000B 更清楚的报错
    $cert = $null
    try {
        $cert = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($pfxPath, $PfxPassword)
        if ($cert.Subject -ne $Publisher) {
            throw @"
Publisher 与证书 Subject 不一致：
  清单 Publisher : $Publisher
  证书 Subject   : $($cert.Subject)
把脚本参数 -Publisher（或 workflow 里的值）改成第二行原文。
"@
        }
        Write-Host "证书 Subject : $($cert.Subject)  ✓"

        [IO.File]::WriteAllBytes($cerPath, $cert.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Cert))
        Write-Host "公钥已导出   : $cerPath"
    } catch {
        if ($_.Exception.Message -like '*Publisher 与证书 Subject 不一致*') { throw }
        throw @"
读取 pfx 失败：$($_.Exception.Message)
多半是 MSIX_PFX_PASSWORD 不对。检查点：
  * 首尾有没有多余空格（粘贴时最容易带进来）
  * 有没有混进全角字符
  * 这个 pfx 是不是还有别的密码
"@
    }

    $signtool = Find-SdkTool 'signtool.exe'
    Write-Host "    signtool: $signtool"
    $argv = @('sign', '/fd', 'SHA256', '/td', 'SHA256', '/tr', 'http://timestamp.digicert.com', '/f', $pfxPath)
    if (-not [string]::IsNullOrEmpty($PfxPassword)) { $argv += @('/p', $PfxPassword) }
    $argv += $msixPath

    for ($i = 1; $i -le 3; $i++) {
        try {
            Invoke-Native $signtool $argv 'SignTool sign'
            $signed = $true
            break
        } catch {
            if ($i -eq 3) { throw }
            Write-Warning "第 $i 次签名失败（多为时间戳服务抖动），重试：$($_.Exception.Message)"
            Start-Sleep -Seconds (5 * $i)
        }
    }
}

# ---------------------------------------------------------------- 来源记录
$sourceLines = @(
    "upstream_repo=$UpstreamRepo",
    "upstream_tag=$tag",
    "upstream_asset=$assetName",
    "upstream_url=$url",
    "upstream_sha256=$sha256",
    "upstream_size_bytes=$zipSize",
    "msix_version=$msixVersion",
    "identity_name=$IdentityName",
    "portable_dat=removed",
    "signed=$($signed.ToString().ToLower())",
    "built_at=$([DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'))"
)
[IO.File]::WriteAllText((Join-Path $OutDir 'source.txt'), ($sourceLines -join "`n") + "`n", (New-Object System.Text.UTF8Encoding($false)))

# ---------------------------------------------------------------- 摘要
Step '完成'
Get-ChildItem -LiteralPath $OutDir -File | ForEach-Object {
    Write-Host ('  {0,-40} {1,8:N1} MB' -f $_.Name, ($_.Length / 1MB))
}

if ($env:GITHUB_OUTPUT) {
    "msix_path=$msixPath"           | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
    "msix_name=$msixName"           | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
    "msix_version=$msixVersion"     | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
    "upstream_sha256=$sha256"       | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
    "upstream_asset=$assetName"     | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
    "signed=$($signed.ToString().ToLower())" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
}
