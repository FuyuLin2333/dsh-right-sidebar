# fix-dsh-profile-bom.ps1  (v2)
# 用途：修复 DeepSeek Harness 启动崩溃 —— profile 的 package.json 前面被写入了
#       UTF-8 BOM（文件头三个字节 EF BB BF），Host 启动时 JSON.parse 直接抛
#       "Unexpected token ''" 并退出，客户端完全打不开。
# 顺带检查：profile 里登记的每个插件依赖是否真的装到位（安装过程中断会留下空目录）。
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File fix-dsh-profile-bom.ps1            # 修复 + 检查
#   powershell -ExecutionPolicy Bypass -File fix-dsh-profile-bom.ps1 -DryRun    # 只看不动
#   powershell -ExecutionPolicy Bypass -File fix-dsh-profile-bom.ps1 -NoAudit   # 只修不检查
#
# 注意：先把 DSH 完全退出（含托盘图标），否则加 -Force 强制继续。

[CmdletBinding()]
param(
    [string]$ProfileDir,
    [switch]$DryRun,
    [switch]$NoAudit,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$script:fixedCount = 0
$script:bomCount = 0
$script:brokenCount = 0
$script:auditBadCount = 0

function Say {
    param([string]$Text, [string]$Color = 'Gray')
    Write-Host $Text -ForegroundColor $Color
}

function Get-DshHome {
    if ($env:DSH_HOME -and (Test-Path -LiteralPath $env:DSH_HOME -PathType Container)) { return $env:DSH_HOME }
    $default = Join-Path $env:USERPROFILE '.dsh'
    if (Test-Path -LiteralPath $default -PathType Container) { return $default }
    return $null
}

function Resolve-Profiles {
    param([string]$Dir)
    if ($Dir) {
        if ([System.IO.Directory]::Exists($Dir)) {
            $nested = [System.IO.Path]::Combine($Dir, 'profiles')
            if ([System.IO.Directory]::Exists($nested)) {
                return @(Get-ChildItem -LiteralPath $nested -Directory)
            }
            return @(Get-Item -LiteralPath $Dir)
        }
        $h1 = Get-DshHome
        if ($h1) {
            $byName = [System.IO.Path]::Combine($h1, 'profiles', $Dir)
            if ([System.IO.Directory]::Exists($byName)) { return @(Get-Item -LiteralPath $byName) }
        }
        throw "找不到 profile 目录：$Dir"
    }
    $h2 = Get-DshHome
    if (-not $h2) { throw "找不到 Harness 主目录（$env:USERPROFILE\.dsh），请用 -ProfileDir 指定 profile 目录" }
    $root = [System.IO.Path]::Combine($h2, 'profiles')
    if (-not [System.IO.Directory]::Exists($root)) { throw "找不到 profile 根目录：$root" }
    @(Get-ChildItem -LiteralPath $root -Directory)
}

# 检查单个插件依赖是否就位
function Get-DepStatus {
    param([string]$ProfilePath, [string]$Name, [string]$Spec)
    if ($Spec -match '^(link|file):') {
        $target = $Spec -replace '^(link|file):', ''
        if (-not [System.IO.Path]::IsPathRooted($target)) { $target = Join-Path $ProfilePath $target }
        if (Test-Path -LiteralPath (Join-Path $target 'package.json') -PathType Leaf) {
            return @{ Ok = $true;  Detail = "链接到 $target" }
        }
        if (Test-Path -LiteralPath $target -PathType Container) {
            return @{ Ok = $false; Detail = "目录存在但不是插件包（缺 package.json）：$target" }
        }
        return @{ Ok = $false; Detail = "链接目标不存在：$target" }
    }
    $pkg = Join-Path $ProfilePath ("node_modules\" + $Name + "\package.json")
    if (Test-Path -LiteralPath $pkg -PathType Leaf) { return @{ Ok = $true; Detail = 'node_modules 已装' } }
    return @{ Ok = $false; Detail = 'node_modules 里没有（安装没跑完）' }
}

function Invoke-ProfileAudit {
    param([string]$ProfilePath, $Manifest)
    Say ''
    Say '插件依赖检查：' 'Cyan'

    $deps = @{}
    if ($Manifest.PSObject.Properties.Name -contains 'dependencies' -and $Manifest.dependencies) {
        foreach ($prop in $Manifest.dependencies.PSObject.Properties) { $deps[$prop.Name] = [string]$prop.Value }
    }
    if ($deps.Count -eq 0) {
        Say '  （这个 profile 没有登记任何插件依赖）' 'DarkGray'
    }

    $depState = @{}
    foreach ($name in ($deps.Keys | Sort-Object)) {
        $st = Get-DepStatus -ProfilePath $ProfilePath -Name $name -Spec $deps[$name]
        $depState[$name] = $st
        if ($st.Ok) {
            Say ("  [OK]   " + $name + "  (" + $st.Detail + ")") 'Green'
        } else {
            Say ("  [MISS] " + $name + "  " + $st.Detail) 'Red'
            $script:auditBadCount++
        }
    }

    $bundles = @()
    if ($Manifest.PSObject.Properties.Name -contains 'dsh' -and $Manifest.dsh -and
        $Manifest.dsh.PSObject.Properties.Name -contains 'profile' -and $Manifest.dsh.profile -and
        $Manifest.dsh.profile.PSObject.Properties.Name -contains 'bundles' -and $Manifest.dsh.profile.bundles) {
        $bundles = @($Manifest.dsh.profile.bundles)
    }

    if ($bundles.Count -gt 0) {
        Say ''
        Say '启动时会加载的 bundle：' 'Cyan'
        foreach ($bundle in $bundles) {
            if ($depState.ContainsKey($bundle)) {
                if ($depState[$bundle].Ok) {
                    Say ("  [OK]   " + $bundle) 'Green'
                } else {
                    Say ("  [SKIP] " + $bundle + "  → 依赖缺失，启动时会被跳过") 'Red'
                }
                continue
            }
            $own = Join-Path $ProfilePath ("node_modules\" + $bundle + "\package.json")
            if (Test-Path -LiteralPath $own -PathType Leaf) {
                Say ("  [OK]   " + $bundle + "  (node_modules 已装)") 'Green'
            } elseif ($bundle -like '@deepseek-ai/*') {
                Say ("  [OK]   " + $bundle + "  (Harness 自带)") 'Green'
            } else {
                Say ("  [??]   " + $bundle + "  (profile 里找不到，可能由安装包自带；若启动后插件不见了，看设置里的 skippedBundles)") 'Yellow'
            }
        }
    }
}

function Repair-Manifest {
    param([string]$ProfilePath)
    $file = Join-Path $ProfilePath 'package.json'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
        Say ("[跳过] " + $file + " 不存在") 'DarkGray'
        return
    }
    $bytes = [System.IO.File]::ReadAllBytes($file)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    if (-not $hasBom) {
        Say ("[OK]   " + $file + " 没有 BOM") 'Green'
    } else {
        $text = [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
        $parsed = $null
        try {
            $parsed = $text | ConvertFrom-Json
        } catch {
            Say ("[BAD]  " + $file + " 去掉 BOM 后仍不是合法 JSON：" + $_.Exception.Message) 'Red'
            Say '       文件被截断或写坏了，需要从备份恢复，脚本不会覆盖它。' 'Yellow'
            $script:brokenCount++
            return
        }
        if ($DryRun) {
            Say ("[DRY]  " + $file + " 带 BOM（可修复，DryRun 未改动）") 'Yellow'
            $script:bomCount++
        } else {
            $backup = $file + '.bom-bak-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
            Copy-Item -LiteralPath $file -Destination $backup
            $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
            [System.IO.File]::WriteAllText($file, $text, $utf8NoBom)
            Say ("[FIX]  " + $file + " 已去掉 BOM") 'Green'
            Say ("       备份：" + $backup) 'DarkGray'
            $script:fixedCount++
        }
    }
    if (-not $NoAudit) {
        if ($parsed -eq $null) { $parsed = [System.IO.File]::ReadAllText($file) | ConvertFrom-Json }
        Invoke-ProfileAudit -ProfilePath $ProfilePath -Manifest $parsed
    }
}

# ---------- 主流程 ----------
Say ''
Say '=== DSH 启动崩溃修复（profile package.json 的 UTF-8 BOM） ===' 'White'
Say ''

$running = @(Get-Process -Name 'DeepSeek Harness' -ErrorAction SilentlyContinue)
if ($running.Count -gt 0 -and -not $Force) {
    Say '检测到 DeepSeek Harness 还在运行。请先完全退出（含托盘图标）后再运行本脚本。' 'Yellow'
    Say '如果确认它只是启动失败留下的空进程，可加 -Force 继续。' 'DarkGray'
    exit 3
}

try {
    $profiles = Resolve-Profiles $ProfileDir
} catch {
    Say $_.Exception.Message 'Red'
    Say '提示：默认位置是 %USERPROFILE%\.dsh\profiles\，也可以用 -ProfileDir 直接指定 profile 目录。' 'DarkGray'
    exit 4
}
if (-not $profiles -or @($profiles).Count -eq 0) { Say '没有找到任何 profile。' 'Red'; exit 4 }

foreach ($profItem in @($profiles)) {
    Say ('--- profile: ' + $profItem.FullName) 'White'
    Repair-Manifest -ProfilePath $profItem.FullName
}

Say ''
Say '=== 结果 ===' 'White'
if ($DryRun) {
    Say ('DryRun：未改动任何文件。带 BOM 的清单 ' + $script:bomCount + ' 个，需要人工处理 ' + $script:brokenCount + ' 个。') 'Yellow'
    if ($script:brokenCount -gt 0) { exit 2 }
    if ($script:auditBadCount -gt 0) {
        Say 'DryRun：上面标 MISS / SKIP 的插件，修复后仍不会加载。' 'Yellow'
        exit 5
    }
    exit 0
}
Say ('已修复 ' + $script:fixedCount + ' 个清单，人工处理 ' + $script:brokenCount + ' 个，依赖缺失 ' + $script:auditBadCount + ' 项。')
if ($script:brokenCount -gt 0) { exit 2 }
if ($script:auditBadCount -gt 0) {
    Say '清单已可解析，DSH 能启动了；但上面标 MISS / SKIP 的插件不会加载。' 'Yellow'
    Say '处理办法：打开 DSH → 插件页面把它重装一次（不要手改 package.json）。' 'Yellow'
    exit 5
}
Say '现在可以启动 DSH 了。' 'Green'
exit 0
