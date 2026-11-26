param(
    [Parameter(Mandatory = $true)][string]$OutDir,
    # 源图：1249x1249 的 PNG（放在 msix\assets\ 下，随仓库一起提交，CI 直接可用）
    [string]$SourceIcon = (Join-Path $PSScriptRoot 'assets\MoonlightVPlus.png')
)

# 生成 MSIX 的图标资源。
#
# 规则：铺满画布（cover），不缩小、不留透明边 —— 源图等比放大到完全盖住目标尺寸，
# 超出的部分居中裁掉。64x64 的目标图不会出现四周 10px 的透明框。
#
# 为什么既要 scale-* 又要 targetsize-*：
#   * scale-100/125/150/200/400  —— 系统按当前 DPI 缩放挑图（磁贴、开始菜单大图）
#   * targetsize-N               —— 任务栏 / 开始菜单列表 / Alt-Tab 的小图标按这个挑
# 每个 targetsize 还要三份：
#   targetsize-N.png                        带底板（部分旧式表面用）
#   targetsize-N_altform-unplated.png       深色/默认任务栏，不要底板
#   targetsize-N_altform-lightunplated.png  浅色任务栏（Win10 1903+ / Win11 需要）
# 少了两份 unplated，系统会退回带底板的图，表现就是任务栏一块方块底色 + 图标发糊。
#
# 注意：这些文件只是"候选图"，系统能不能按尺寸挑到它们，取决于包里的
# resources.pri 是否把这些变体索引进去了 —— 由 build-msix.ps1 里的 makepri 负责。

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

if (-not (Test-Path -LiteralPath $SourceIcon)) {
    throw "找不到图标源文件：$SourceIcon"
}

$master = [System.Drawing.Bitmap]::new((Resolve-Path -LiteralPath $SourceIcon).Path)
Write-Host ("源图: {0} ({1}x{2})" -f (Split-Path $SourceIcon -Leaf), $master.Width, $master.Height)

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

function New-Asset {
    param(
        [int]$Width,
        [int]$Height,
        [string]$BaseName,
        [string]$Qualifier = ''
    )

    if ($Width -lt 1 -or $Height -lt 1) { return }

    $file = if ([string]::IsNullOrEmpty($Qualifier)) { "$BaseName.png" } else { "$BaseName.$Qualifier.png" }

    $bmp = [System.Drawing.Bitmap]::new($Width, $Height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.Clear([System.Drawing.Color]::Transparent)
        $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality

        # cover：等比放大到盖满画布，居中，超出部分自然被位图边界裁掉
        $scale = [Math]::Max($Width / $master.Width, $Height / $master.Height)
        $dw = [int][Math]::Ceiling($master.Width * $scale)
        $dh = [int][Math]::Ceiling($master.Height * $scale)
        $dx = [int][Math]::Floor(($Width - $dw) / 2)
        $dy = [int][Math]::Floor(($Height - $dh) / 2)
        $g.DrawImage($master, $dx, $dy, $dw, $dh)
    } finally {
        $g.Dispose()
    }

    $bmp.Save((Join-Path $OutDir $file), [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    Write-Host ("  {0,-62} {1}x{2}" -f $file, $Width, $Height)
}

# ---------------------------------------------------------------- 基准尺寸
$bases = @(
    @{ Name = 'Square44x44Logo';  W = 44;  H = 44  },
    @{ Name = 'Square71x71Logo';  W = 71;  H = 71  },
    @{ Name = 'Square150x150Logo'; W = 150; H = 150 },
    @{ Name = 'Square310x310Logo'; W = 310; H = 310 },
    @{ Name = 'Wide310x150Logo';  W = 310; H = 150 },
    @{ Name = 'StoreLogo';        W = 50;  H = 50  },
    @{ Name = 'SplashScreen';     W = 620; H = 300 }
)

$scales = @(
    @{ Q = '';          F = 1.0 },
    @{ Q = 'scale-125'; F = 1.25 },
    @{ Q = 'scale-150'; F = 1.5 },
    @{ Q = 'scale-200'; F = 2.0 },
    @{ Q = 'scale-400'; F = 4.0 }
)

foreach ($b in $bases) {
    $isSquare44 = ($b.Name -eq 'Square44x44Logo')

    # 大图在 400% 下会放大到 1000px 以上，源图只有 1249px，收益很小、体积很大
    foreach ($s in $scales) {
        if ($s.F -ge 4 -and ([Math]::Max($b.W, $b.H) * $s.F) -gt 400) { continue }
        New-Asset -Width ([int][Math]::Round($b.W * $s.F)) -Height ([int][Math]::Round($b.H * $s.F)) -BaseName $b.Name -Qualifier $s.Q
    }

    # 71 和 SplashScreen 只出无后缀的原图（系统会按需缩放）
    # Square44x44 另外补一整套 targetsize
    if ($isSquare44) {
        foreach ($ts in 16, 20, 24, 30, 32, 36, 40, 44, 48, 60, 64, 72, 80, 96, 256) {
            New-Asset -Width $ts -Height $ts -BaseName $b.Name -Qualifier "targetsize-$ts"
            New-Asset -Width $ts -Height $ts -BaseName $b.Name -Qualifier "targetsize-${ts}_altform-unplated"
            New-Asset -Width $ts -Height $ts -BaseName $b.Name -Qualifier "targetsize-${ts}_altform-lightunplated"
        }
    }
}

$master.Dispose()
Write-Host ("`n共生成 {0} 个 PNG" -f @(Get-ChildItem $OutDir -Filter '*.png').Count)
