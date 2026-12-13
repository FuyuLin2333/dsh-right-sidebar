<#
install-desktop.ps1 — dsh-right-sidebar 桌面端一键安装 / 卸载

为什么需要它：
  桌面端 profile 的 package.json 一旦被手工编辑时带上 UTF-8 BOM，
  DSH 启动阶段 JSON.parse 就会抛 "Unexpected token '﻿'" 并退出，
  整个客户端打不开。本脚本全程用 .NET 写入「无 BOM」文本，避免这个坑。

用法（PowerShell 5.1）：
  powershell -ExecutionPolicy Bypass -File install-desktop.ps1
  powershell -ExecutionPolicy Bypass -File install-desktop.ps1 -DryRun
  powershell -ExecutionPolicy Bypass -File install-desktop.ps1 -Profile D:\path\to\desktop
  powershell -ExecutionPolicy Bypass -File install-desktop.ps1 -Uninstall
  powershell -ExecutionPolicy Bypass -File install-desktop.ps1 -Force   # DSH 在跑也继续

退出码：
  0 成功    2 清单损坏（未改动文件）    3 DSH 正在运行
  4 找不到 profile                      5 成功但有告警

只改 profile package.json 的两处：
  dependencies["<插件名>"]  与  dsh.profile.bundles 的追加/移除项。
不碰任何其它插件条目，不碰 DSH 安装目录。
#>

[CmdletBinding()]
param(
    [string]$Profile,
    [switch]$Uninstall,
    [switch]$DryRun,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$script:Warnings = 0

function Say {
    param([string]$Text, [string]$Color = 'Gray')
    Write-Host $Text -ForegroundColor $Color
}
function Ok {
    param([string]$Text)
    Say ('[OK]   ' + $Text) 'Green'
}
function Fix {
    param([string]$Text)
    Say ('[FIX]  ' + $Text) 'Green'
}
function Warn {
    param([string]$Text)
    Say ('[WARN] ' + $Text) 'Yellow'
    $script:Warnings++
}
function Err {
    param([string]$Text)
    Say ('[ERR]  ' + $Text) 'Red'
}

# PowerShell 5.1 的 ConvertTo-Json 用 4 空格缩进、冒号后两个空格，写回去会把
# 用户整个清单重排一遍。这里自己序列化：2 空格缩进、": "、LF，与 DSH 自己
# 写的格式一致，改动只落在真正变了的行上。
function ConvertTo-JsonString {
    param([string]$Value)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    foreach ($ch in $Value.ToCharArray()) {
        switch ($ch) {
            '"' { [void]$sb.Append('\"') ; continue }
            '\' { [void]$sb.Append('\\') ; continue }
            "`n" { [void]$sb.Append('\n') ; continue }
            "`r" { [void]$sb.Append('\r') ; continue }
            "`t" { [void]$sb.Append('\t') ; continue }
            default {
                if ([int]$ch -lt 0x20) {
                    [void]$sb.Append(('\u{0:x4}' -f [int]$ch))
                } else {
                    [void]$sb.Append($ch)
                }
            }
        }
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function ConvertTo-PrettyJson {
    param($Value, [int]$Indent = 0)
    $pad = ' ' * $Indent
    $inner = ' ' * ($Indent + 2)

    if ($null -eq $Value) { return 'null' }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    if ($Value -is [string]) { return (ConvertTo-JsonString $Value) }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal] -or $Value -is [single]) {
        return ([string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0}', $Value))
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $items = @($Value)
        if ($items.Count -eq 0) { return '[]' }
        $lines = @()
        foreach ($item in $items) {
            $lines += ($inner + (ConvertTo-PrettyJson -Value $item -Indent ($Indent + 2)))
        }
        return ("[`n" + ($lines -join ",`n") + "`n" + $pad + ']')
    }
    if ($Value -is [psobject]) {
        $props = @($Value.PSObject.Properties)
        if ($props.Count -eq 0) { return '{}' }
        $lines = @()
        foreach ($prop in $props) {
            $lines += ($inner + (ConvertTo-JsonString $prop.Name) + ': ' + (ConvertTo-PrettyJson -Value $prop.Value -Indent ($Indent + 2)))
        }
        return ("{`n" + ($lines -join ",`n") + "`n" + $pad + '}')
    }
    return (ConvertTo-JsonString ([string]$Value))
}

# ---------------------------------------------------------------- 0. 前置检查
Say ''
Say '=== dsh-right-sidebar 桌面端安装器 ===' 'White'
Say ''

$running = @(Get-Process -Name 'DeepSeek Harness' -ErrorAction SilentlyContinue)
# 测试钩子：批量验证时用环境变量跳过进程检测，不影响正常使用。
$skipRunning = ($env:DSH_INSTALLER_SKIP_RUNNING_CHECK -eq '1')
if ($running.Count -gt 0 -and -not $skipRunning) {
    if (-not $Force) {
        Say '检测到 DeepSeek Harness 正在运行。请先完全退出（含托盘图标）后再运行本脚本。' 'Yellow'
        Say '（确认只是残留进程时可加 -Force 继续）' 'DarkGray'
        exit 3
    }
    Say '按 -Force 继续；改动需要重启客户端才生效。' 'Yellow'
}

# ------------------------------------------------------ 1. 插件自身位置与包名
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($scriptDir)) {
    Err '无法确定脚本所在目录，请用 -File 方式运行本脚本。'
    exit 4
}
$pluginDir = Split-Path -Parent $scriptDir
$pluginManifest = Join-Path $pluginDir 'package.json'
if (-not (Test-Path -LiteralPath $pluginManifest -PathType Leaf)) {
    Err ('插件目录不完整，缺少 ' + $pluginManifest + '。请把整个插件目录复制过来，而不是只复制 lib/。')
    exit 4
}
try {
    $pluginJson = [System.IO.File]::ReadAllText($pluginManifest) | ConvertFrom-Json
} catch {
    Err ('插件自己的 package.json 无法解析：' + $_.Exception.Message)
    exit 4
}
$pkgName = [string]$pluginJson.name
if ([string]::IsNullOrWhiteSpace($pkgName)) {
    Err '插件 package.json 里没有 name 字段。'
    exit 4
}
$pluginDirNormalized = ($pluginDir -replace '\\', '/').TrimEnd('/')
$linkSpec = 'link:' + $pluginDirNormalized
Say ('插件目录：' + $pluginDir)
Say ('插件名：  ' + $pkgName)

# ------------------------------------------------------------- 2. 定位 profile
function Resolve-ProfileDir {
    param([string]$Requested)
    if (-not [string]::IsNullOrWhiteSpace($Requested)) {
        if ([System.IO.Directory]::Exists($Requested)) { return (Resolve-Path -LiteralPath $Requested).Path }
        $homes = @()
        if ($env:DSH_HOME) { $homes += $env:DSH_HOME }
        $homes += (Join-Path $env:USERPROFILE '.dsh')
        foreach ($home in $homes) {
            $byName = [System.IO.Path]::Combine($home, 'profiles', $Requested)
            if ([System.IO.Directory]::Exists($byName)) { return $byName }
        }
        return $null
    }
    if ($env:DSH_HOME) {
        $candidate = [System.IO.Path]::Combine($env:DSH_HOME, 'profiles', 'desktop')
        if ([System.IO.Directory]::Exists($candidate)) { return $candidate }
    }
    $fallback = [System.IO.Path]::Combine($env:USERPROFILE, '.dsh', 'profiles', 'desktop')
    if ([System.IO.Directory]::Exists($fallback)) { return $fallback }
    return $null
}

$profileDir = Resolve-ProfileDir -Requested $Profile
if ($null -eq $profileDir) {
    Err '找不到桌面端 profile 目录。'
    Say '     已尝试：-Profile 参数、$env:DSH_HOME\profiles\desktop、%USERPROFILE%\.dsh\profiles\desktop' 'DarkGray'
    Say '     可用 -Profile 直接指定，例如 -Profile C:\Users\you\.dsh\profiles\desktop' 'DarkGray'
    exit 4
}
Say ('Profile：  ' + $profileDir)

# -------------------------------------------------------- 3. 读取 profile 清单
$manifestPath = Join-Path $profileDir 'package.json'
$linkPath = Join-Path (Join-Path $profileDir 'node_modules') $pkgName

if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    Err ('profile 里没有 package.json：' + $manifestPath)
    exit 4
}

$bytes = [System.IO.File]::ReadAllBytes($manifestPath)
$hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
if ($hasBom) {
    # 已自动修好，因此不计入告警数（不影响退出码），但仍要显眼地告诉用户。
    Say '[FIX]  profile 清单带 UTF-8 BOM——这正是让 DSH 完全打不开的原因，本次会规范化掉。' 'Yellow'
    $text = [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
} else {
    $text = [System.Text.Encoding]::UTF8.GetString($bytes)
}

$manifest = $null
try {
    $manifest = $text | ConvertFrom-Json
} catch {
    Err ('profile 清单不是合法 JSON，未改动任何文件：' + $_.Exception.Message)
    Say '     很可能是编辑时被截断。请从同目录的 package.json.bak-* 恢复后再运行。' 'DarkGray'
    exit 2
}
if ($null -eq $manifest) {
    Err 'profile 清单为空，未改动任何文件。'
    exit 2
}
Ok 'profile 清单可解析'

# --------------------------------------------------------------- 4. 修改对象
function Get-Bundles {
    param($Manifest)
    if ($Manifest.PSObject.Properties.Name -notcontains 'dsh') { return @() }
    if ($null -eq $Manifest.dsh) { return @() }
    if ($Manifest.dsh.PSObject.Properties.Name -notcontains 'profile') { return @() }
    if ($null -eq $Manifest.dsh.profile) { return @() }
    if ($Manifest.dsh.profile.PSObject.Properties.Name -notcontains 'bundles') { return @() }
    return @($Manifest.dsh.profile.bundles)
}

function Set-Bundles {
    param($Manifest, [string[]]$List)
    if ($Manifest.PSObject.Properties.Name -notcontains 'dsh') {
        $Manifest | Add-Member -NotePropertyName 'dsh' -NotePropertyValue ([pscustomobject]@{})
    }
    if ($null -eq $Manifest.dsh) {
        $Manifest.dsh = [pscustomobject]@{}
    }
    if ($Manifest.dsh.PSObject.Properties.Name -notcontains 'profile') {
        $Manifest.dsh | Add-Member -NotePropertyName 'profile' -NotePropertyValue ([pscustomobject]@{})
    }
    if ($null -eq $Manifest.dsh.profile) {
        $Manifest.dsh.profile = [pscustomobject]@{}
    }
    if ($Manifest.dsh.profile.PSObject.Properties.Name -notcontains 'bundles') {
        $Manifest.dsh.profile | Add-Member -NotePropertyName 'bundles' -NotePropertyValue @()
    }
    $Manifest.dsh.profile.bundles = @($List)
}

$currentBundles = Get-Bundles -Manifest $manifest
$haveDep = ($manifest.PSObject.Properties.Name -contains 'dependencies') -and
           ($null -ne $manifest.dependencies) -and
           ($manifest.dependencies.PSObject.Properties.Name -contains $pkgName)
$haveBundle = ($currentBundles -contains $pkgName)

if ($Uninstall) {
    if (-not $haveDep -and -not $haveBundle) {
        Ok '清单里本来就没有这个插件，无需卸载'
    } else {
        if ($DryRun) {
            Warn ('DryRun：将从 dependencies 移除 ' + $pkgName + '，并从 bundles 移除同名项')
        } else {
            if ($haveDep) { $manifest.dependencies.PSObject.Properties.Remove($pkgName) }
            if ($haveBundle) {
                $kept = @($currentBundles | Where-Object { $_ -ne $pkgName })
                Set-Bundles -Manifest $manifest -List $kept
            }
            Fix '清单条目已移除'
        }
    }
} else {
    if ($haveDep -and $haveBundle) {
        Ok '清单里已登记，跳过（幂等）'
    } else {
        if ($DryRun) {
            Warn ('DryRun：将写入 dependencies["' + $pkgName + '"] = "' + $linkSpec + '"，并把 ' + $pkgName + ' 追加到 bundles')
        } else {
            if ($manifest.PSObject.Properties.Name -notcontains 'dependencies') {
                $manifest | Add-Member -NotePropertyName 'dependencies' -NotePropertyValue ([pscustomobject]@{})
            }
            if ($null -eq $manifest.dependencies) {
                $manifest.dependencies = [pscustomobject]@{}
            }
            if (-not $haveDep) {
                $manifest.dependencies | Add-Member -NotePropertyName $pkgName -NotePropertyValue $linkSpec -Force
            }
            if (-not $haveBundle) {
                Set-Bundles -Manifest $manifest -List @($currentBundles + $pkgName)
            }
            Fix '清单条目已写入'
        }
    }
}

# ------------------------------------------------------------------- 5. 落盘
$changed = ($haveBom -or -not ($haveDep -and $haveBundle)) -and (-not $DryRun)
if ($Uninstall) {
    $changed = ($haveBom -or $haveDep -or $haveBundle) -and (-not $DryRun)
}
if ($changed) {
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = $manifestPath + '.bak-installer-' + $stamp
    Copy-Item -LiteralPath $manifestPath -Destination $backup
    Say ('       备份：' + $backup) 'DarkGray'

    $json = (ConvertTo-PrettyJson -Value $manifest -Indent 0)
    if (-not $json.EndsWith("`n")) { $json += "`n" }
    $json = $json -replace "`r`n", "`n"
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($manifestPath, $json, $utf8NoBom)
    Fix '清单已写回（无 BOM，2 空格缩进，结尾换行）'
} elseif ($DryRun) {
    Say '       DryRun：未写入任何文件' 'DarkGray'
} else {
    Ok '清单无需改写'
}

# --------------------------------------------------------------- 6. junction
function Test-ReparsePoint {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $false }
    return [bool]($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
}

function Get-LinkTarget {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return '' }
    $target = $item.Target
    if ($null -eq $target) { return '' }
    return [string](@($target)[0])
}

$nodeModules = Join-Path $profileDir 'node_modules'
if (-not (Test-Path -LiteralPath $nodeModules -PathType Container)) {
    if ($DryRun) {
        Warn ('DryRun：将创建目录 ' + $nodeModules)
    } else {
        New-Item -ItemType Directory -Path $nodeModules -Force | Out-Null
        Fix ('已创建 ' + $nodeModules)
    }
}

$linkExists = Test-Path -LiteralPath $linkPath
$linkIsJunction = Test-ReparsePoint -Path $linkPath
$currentTarget = Get-LinkTarget -Path $linkPath

if ($Uninstall) {
    if (-not $linkExists) {
        Ok 'node_modules 里没有该插件的链接'
    } elseif (-not $linkIsJunction) {
        Err ('存在同名真实目录（不是链接），拒绝删除：' + $linkPath)
        Say '     请确认那是插件本体后自行处理，脚本不会递归删除真实目录。' 'DarkGray'
        exit 5
    } else {
        if ($DryRun) {
            Warn ('DryRun：将删除 junction ' + $linkPath)
        } else {
            [System.IO.Directory]::Delete($linkPath)
            Fix 'junction 已删除（插件源码目录未动）'
        }
    }
} else {
    $sameTarget = $linkIsJunction -and
                  ($currentTarget.TrimEnd('\') -ieq $pluginDir.TrimEnd('\'))
    if ($linkIsJunction -and $sameTarget) {
        Ok 'junction 已指向本插件，跳过'
    } elseif ($linkExists -and -not $linkIsJunction) {
        Err ('同名条目已存在且不是链接：' + $linkPath)
        Say '     它可能是别处装进来的真实目录，请先人工确认，脚本不会覆盖。' 'DarkGray'
        exit 5
    } elseif ($linkExists -and $linkIsJunction -and -not $Force) {
        Warn ('junction 指向别处：' + $currentTarget)
        Say '     加 -Force 重新指向本插件。' 'DarkGray'
    } elseif ($DryRun) {
        Warn ('DryRun：将创建 junction ' + $linkPath + ' → ' + $pluginDir)
    } else {
        if ($linkExists) { [System.IO.Directory]::Delete($linkPath) }
        $made = $false
        try {
            New-Item -ItemType Junction -Path $linkPath -Target $pluginDir -ErrorAction Stop | Out-Null
            $made = $true
        } catch {
            $null = cmd /c mklink /J "$linkPath" "$pluginDir" 2>&1
            $made = Test-Path -LiteralPath $linkPath
        }
        if ($made) {
            Fix ('junction 已建立：' + $pkgName + ' → ' + $pluginDir)
        } else {
            Err 'junction 创建失败。'
            exit 5
        }
    }
}

# ------------------------------------------------------------------- 7. 自检
Say ''
Say '=== 自检 ===' 'White'

$fail = $false

$checkBytes = [System.IO.File]::ReadAllBytes($manifestPath)
if ($checkBytes.Length -eq 0) {
    Err '清单为空'
    $fail = $true
} elseif ($checkBytes[0] -ne 0x7B) {
    Err ('清单首字节是 0x' + ('{0:X2}' -f $checkBytes[0]) + '，不是 0x7B（{），DSH 会启动失败')
    $fail = $true
} else {
    Ok '清单首字节 0x7B（无 BOM）'
}

$reparsed = $null
try {
    $reparsed = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
    Ok '清单可被 JSON 解析'
} catch {
    Err ('清单解析失败：' + $_.Exception.Message)
    $fail = $true
}

if ($null -ne $reparsed) {
    $verifyBundles = Get-Bundles -Manifest $reparsed
    $depOk = ($reparsed.PSObject.Properties.Name -contains 'dependencies') -and
             ($null -ne $reparsed.dependencies) -and
             ($reparsed.dependencies.PSObject.Properties.Name -contains $pkgName)
    $bundleOk = ($verifyBundles -contains $pkgName)
    if ($Uninstall) {
        if ($depOk -or $bundleOk) {
            Err '卸载后清单里仍能查到该插件条目'
            $fail = $true
        } else {
            Ok '清单中已无该插件条目'
        }
    } else {
        if ($depOk) { Ok ('dependencies 含 ' + $pkgName) } else { Err ('dependencies 缺 ' + $pkgName); $fail = $true }
        if ($bundleOk) { Ok ('bundles 含 ' + $pkgName) } else { Err ('bundles 缺 ' + $pkgName); $fail = $true }
    }
}

if ($Uninstall) {
    if (Test-Path -LiteralPath $linkPath) {
        Err ('junction 仍在：' + $linkPath)
        $fail = $true
    } else {
        Ok 'junction 已不存在'
    }
} else {
    if (Test-Path -LiteralPath $linkPath) {
        if (-not (Test-ReparsePoint -Path $linkPath)) {
            Err '存在同名条目但不是 junction'
            $fail = $true
        } else {
            $resolvedTarget = Get-LinkTarget -Path $linkPath
            if ($resolvedTarget.TrimEnd('\') -ieq $pluginDir.TrimEnd('\')) {
                Ok ('junction 存在 → ' + $resolvedTarget)
            } else {
                Err ('junction 指向别处：' + $resolvedTarget + '（加 -Force 可改指本插件）')
                $fail = $true
            }
        }
    } else {
        Err ('junction 不存在：' + $linkPath)
        $fail = $true
    }
}

# --------------------------------------------------------------- 8. 结论输出
Say ''
if ($DryRun) {
    Say 'DryRun 结束：以上为将执行的操作，未改动任何文件。' 'Yellow'
    exit 0
}
if ($fail) {
    Say '安装器报告失败，请把上面的 [ERR] 行发回。' 'Red'
    exit 5
}
if ($Uninstall) {
    Say '卸载完成。完全退出并重开 DSH 后生效。' 'Green'
} else {
    Say '安装完成。请完全退出桌面端（含托盘图标）再重开，插件在启动时装载。' 'Green'
}
if ($script:Warnings -gt 0) {
    Say ('（本次有 ' + $script:Warnings + ' 条告警，见上方 [WARN]）') 'Yellow'
    exit 5
}
exit 0
