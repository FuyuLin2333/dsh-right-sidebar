# dsh-right-sidebar（适配版 0.4.0-adapted.9）

> 兼容性：已在 **DSH 0.2.2-rc.5** 与 **0.3.0-rc.1** 上实测通过（面板、清单、预览、右键菜单、跳转资源管理器均正常）。
> 0.3.0 的右侧栏 tab API（`sidebarRightTabs.register` / `openTab` / `isExpanded` / `toggleExpanded`）、会话标题栏 `conversation.session.header.utilities`、以及 `session.v4.jsonl.zstd` 日志格式都没有变化，本版只对齐了 `title(address)` 的新签名。

DSH Web 的右侧「产物」面板。打开会话后，在**会话标题栏**点一下盒子图标，右侧栏就会列出本会话生成的文件——**任何类型都在清单里**（压缩包、Office 文档、脚本、可执行文件…），可预览的能直接看，不能预览的点一下就交给系统默认程序。底部可「打开所在目录」。

本包是 [Limitinfinitude/DSH-Right-Sidebar](https://github.com/Limitinfinitude/DSH-Right-Sidebar) 的适配版，针对 **DSH 0.2.2-rc.x** 重写了接线与数据层。原版直接装在本宿主上会**完全不显示面板**（见文末差异说明）。

---

## 前置要求

- DSH 桌面端或 Web，版本约 `0.2.2-rc.1`
- 运行环境需带 Node 的 `zstd` 支持（Node ≥ 22.15 / 24 均可，桌面端内置的即可）
- 不需要 git 仓库

## 安装

### 方式一：一键脚本（桌面端，推荐）

把整个插件目录放到一个长期存在的位置（例如 `D:\tools\dsh-right-sidebar`），然后：

**双击** `scripts\install-desktop.cmd`，或者命令行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-desktop.ps1
```

脚本会自动：

1. 定位桌面端 profile（`$env:DSH_HOME\profiles\desktop` 或 `%USERPROFILE%\.dsh\profiles\desktop`）
2. 在清单里写入 `dependencies["dsh-right-sidebar"]` 与 `dsh.profile.bundles` —— **只改这两处**
3. 建 `node_modules\dsh-right-sidebar` 目录联接
4. 自检并打印结论

常用参数：

| 参数 | 作用 |
|---|---|
| `-DryRun` | 只打印将做什么，不写文件 |
| `-Profile <路径或名字>` | 指定 profile；不传则自动找 desktop |
| `-Force` | DSH 正在运行时也继续；junction 指向别处时强制改指 |
| `-Uninstall` | 卸载：移除两处条目 + 删 junction（**不动插件源码目录**） |

退出码：`0` 成功 / `2` 清单损坏未改动 / `3` DSH 正在运行 / `4` 找不到 profile / `5` 成功但有告警。

> **为什么必须用脚本，而不是手改 JSON：**
> 手工编辑 profile 的 `package.json` 时，编辑器很容易写入 UTF-8 BOM（文件头 `EF BB BF`）。DSH 启动读这份清单用的是 `readFileSync(..., 'utf8')` + `JSON.parse()`，**不会剥 BOM**，于是抛 `Unexpected token '﻿'` 直接退出——**整个客户端打不开**，且每次启动只留下一个 `crash-*-host.log`。脚本全程用 .NET 写入无 BOM 文本，并在写入前自动备份，从根上避开这个坑。

### 方式二：CLI（web / headless profile）

```powershell
# 桌面端 profile 由 Electron 独占，CLI 改不了；桌面端请用方式一。
dsh plugin --profile web add <插件目录>
```

### 方式三：手动挂载（不推荐，仅当脚本跑不了时）

> ⚠️ 手改之前先把 DSH 完全退出，并确认你的编辑器**不会**给文件加 BOM。
> 写坏后的救命步骤见下方「故障排查」。

1. 编辑 `%USERPROFILE%\.dsh\profiles\desktop\package.json`，两处各加一项：

```jsonc
{
  "dependencies": {
    // …原有依赖…
    "dsh-right-sidebar": "link:D:/tools/dsh-right-sidebar"
  },
  "dsh": {
    "profile": {
      "bundles": [
        // …原有 bundles…
        "dsh-right-sidebar"
      ]
    }
  }
}
```

2. 建目录联接：

```powershell
cmd /c mklink /J "%USERPROFILE%\.dsh\profiles\desktop\node_modules\dsh-right-sidebar" "D:\tools\dsh-right-sidebar"
```

3. **完全退出桌面端再重开**（只 F5 刷新不够，插件在启动时装载）。

### 验证装上了

打开 DSH 后，插件列表里应出现 `output-dock` / `dsh-right-sidebar`，状态为 `active`；会话标题栏右侧会出现产物按钮。

---

## 故障排查

### DSH 完全打不开，只有 crash 日志

**症状**：双击没反应 / 闪退，`crash-*-host.log` 里有 `phase: startup` 和 `Unexpected token '﻿'`。

**原因**：profile 的 `package.json` 被写入了 UTF-8 BOM。

**三步确认**（PowerShell）：

```powershell
$f = "$env:USERPROFILE\.dsh\profiles\desktop\package.json"
# 1) 看文件头三字节；若输出 239 187 191 就是 BOM
[System.IO.File]::ReadAllBytes($f)[0..2]
# 2) 看有没有备份可回退
Get-ChildItem (Split-Path $f) -Filter 'package.json*'
```

**修复**（任选其一）：

- 跑 `tools\dsh-profile-bom-fix\fix-dsh-start.cmd`（只去 BOM，不改内容）
- 或重新执行 `scripts\install-desktop.ps1` —— 它读到 BOM 会自动规范化，并生成 `package.json.bak-installer-*` 备份
- 或手工回退：把最近的 `package.json.bak-*` 复制回 `package.json`

修好后 `[System.IO.File]::ReadAllBytes($f)[0]` 应该是 `123`（即 `{`），不是 `239`。

### 脚本报了 exit 2（清单损坏）

清单 JSON 被截断，脚本**不会**动这个文件。请从同目录 `package.json.bak-*` 恢复后再跑一次。

### 装完插件没出现

1. 确认是**完全退出**（含托盘图标）后重开，不是 F5
2. 看插件列表里 `output-dock` 是否为 `active`
3. 若启动日志里出现 `skippedBundles`，说明依赖没装到位——删掉 profile 的 `node_modules\dsh-right-sidebar` 链接后重跑安装脚本

---

## 使用

1. 打开任意会话
2. 会话标题栏右侧、`打开项目`（文件夹图标）**左边**，有一个**只有图标、没有底框**的盒子按钮
3. 点它 → 右侧栏打开「产物」，先显示**清单**：
   - 顶部搜索框、类型筛选（全部 / 文档 / 图片 / 数据 / 媒体）
   - 按轮次分组，每条显示文件名、完整路径、文件大小
4. **点清单里的某一条**才进入预览；底部工具条可以复制路径、复制内容、下载、**打开所在目录**、置顶、隐藏
5. 预览时点底部最左侧的列表图标可以再唤回清单

标题栏按钮的悬停提示会带上数量，例如「打开产出物侧边栏 (3)」。

---

## 能列出什么

- **所有被写入或生成的文件**，不限类型：压缩包（zip / 7z / rar / tar）、Office（docx / xlsx / pptx）、PDF、图片、音视频、数据表、脚本、可执行文件……
- 只排除真正的仓库内部文件：`.env`、`.git` / `.github`、`node_modules`、`src`、`config`、`package.json` 与各类 lockfile、`tsconfig` 之类配置
- 来源：写文件类工具（write / edit / create / apply_patch…）的参数，以及命令行里**明确指向输出目标**的路径（`--out`、`>` 重定向、`Out-File`、`-DestinationPath`、`Compress-Archive`、`savefig`、`to_csv`、`pdf()` 等）
- 已从磁盘删除的文件**不会**列出

## 清单与预览的行为

| 类型 | 清单里 | 点击后 |
|---|---|---|
| 可预览（md / pdf / svg / 图片 / 音视频 / csv / json / txt / 代码） | 显示类型徽标 | 右侧栏内预览 |
| 不可预览（zip / docx / xlsx / exe / 其他二进制） | 徽标显示**实际扩展名**（ZIP、DOCX…） | **不进入预览**，直接用系统默认程序打开；面板停在清单 |

顶部筛选：全部 / 文档 / 图片 / 数据 / 媒体 / **其他**（压缩包、二进制等归这里）。每条都显示文件大小。

## 右键菜单

在清单条目上按右键，菜单会按文件类型给出相应项：

| 菜单项 | 出现条件 | 行为 |
|---|---|---|
| **打开** | 总是 | 用系统默认程序打开（压缩包交给解压软件，Office 交给对应程序） |
| **在侧栏预览** | 可预览类型 | 在右侧栏内渲染该文件 |
| **在资源管理器中显示** | 总是 | 打开文件管理器并**选中该文件**本身（Windows `explorer /select,`、macOS `open -R`、Linux 打开所在目录）；若系统拒绝，自动退化为打开所在文件夹 |
| **复制路径** | 总是 | 绝对路径复制到剪贴板 |
| **复制内容** | 文本类（md / svg / html / txt / 代码） | 文件内容复制到剪贴板 |
| **下载** | 总是 | 另存为该文件 |

「在资源管理器中显示」走 host 路由 `/api/output-dock/reveal`，它会在真正创建进程之后才回 204；失败回 500，前端随即改用打开文件夹，不会静默无反应。右键菜单不读取文件内容。

## 不预加载

打开面板只请求**一次清单**（文件名、路径、大小都由 host 直接给出），**不会读取或探测任何文件**：

- 不发 HEAD / GET，不预先授权
- 大小来自 host 侧的 `stat`，不是逐文件探测
- 点开面板后，面板空闲时网络上是零请求（除那一次清单）
- 只有你**点击某个条目**，才会读那一个文件（可预览类型），或用系统默认程序打开（不可预览类型）
- 顶栏不再有「文件标签条」：原版会把每个产物排成一排 chip，本版只保留右上角一个折叠按钮，其余空间全给清单

## 已知限制

- 只统计**当前会话**；跨会话汇总做不到（宿主只对已装载的会话提供数据）
- 产物路径来自会话日志里工具调用的参数。**一条命令里出现的路径都会被记录**，所以如果你让模型跑过「列目录」「批量拷贝」之类的命令，清单里可能混进一些只是被读过/列过的文件——命令行越杂，清单越杂
- 会话进行中刚写入、尚未落盘的文件可能短暂显示「无法读取这个产出物」，重开该 tab 即可

---

## 停用 / 卸载

临时停用（保留文件）：在 profile 的 `cordis.patch.yml` 末尾加

```yaml
- id: output-dock
  disabled: true
```

彻底卸载：从 `dsh.profile.bundles` 与 `dependencies` 中删掉 `dsh-right-sidebar`，删除 `node_modules\dsh-right-sidebar` 联接与安装目录，重启。

---

## 与原版（0.4.0）的差异

原版在本宿主上不可用，本包做了以下改造：

| # | 原版 | 适配版 |
|---|---|---|
| 1 | 面板注册到 `details.overlay` 插槽 | 该插槽与 `layout.openDetails` 在本宿主不存在，改为注册**右侧栏原生 tab**（`sidebar.right.pane.tab`），并用 4 方法 shim 把 `layout` 映射到 `ctx.sidebarRight` |
| 2 | 依赖 `conversationEvents` / `conversationViews` 两个客户端服务采集产物 | 本宿主没有这两个服务（插件会永久 pending），改为 **host 侧读会话日志** |
| 3 | 产物来自客户端事件流 | host 新增 `GET /api/output-dock/list?sessionId=`，读 `~/.dsh/sessions/*/<id>/session.v4.jsonl.zstd`（多帧 zstd，按魔数切片逐帧解压），从 `tool/call` 的 `data.arguments` 提路径 |
| 4 | 值导入 `@deepseek-ai/dsh-client-runtime/client` | 宿主的 module table 不对外暴露该子路径（`import failed`），已内联 `resolveWorkspacePath` 与 `isAppendSurfaceEvent`；现只外部依赖 `react` / `react-dom` / `stream` |
| 5 | 客户端用 `useSessions(state => state.current)` 取会话 | 右侧栏座位里该值为 `undefined`，改用座位注入的 `props.sessionId` |
| 6 | 相对路径直接进列表 | 按会话日志 header 的 `cwd` 锚成绝对路径，否则预览 400 |
| 7 | 列日志里提过的所有路径 | 只从**带写提示**的命令行提路径；过滤通配符、URL、未展开变量；`existsSync` 剔除已删文件 |
| 8 | 打开面板即预览最新产物，并自动展开右栏 | 改为**清单优先**：默认展示目录、不自动选中、不自动弹出 |
| 9 | 入口在 `details.overlay` + 边缘浮动按钮 | 入口改为**会话标题栏**的小图标按钮（`conversation.session.header.utilities`，`order: -20`，排在「打开项目」左边），透明无底框 |
| 10 | 标题为英文 `Outputs` | 中文界面显示「产物」 |
| 11 | 仅白名单扩展名能进清单（Word/PPT/Excel/压缩包完全不显示） | **所有文件**都进清单，新增「文件」类型与「其他」分类；不可预览类型点击交给系统默认程序，不再进入失败的预览 |
| 12 | 未知扩展名被 `outputDisposition` 兜底判为 `never` | 拆出 `isInternalPath`：只排除仓库内部文件，其余一律列出；文件大小由 host 侧 `stat` 直接带出 |

## 包内结构

```
lib/index.js            host 半（文件读取路由 + 会话日志列表路由）
lib/client.js           浏览器半（面板、清单、预览器、标题栏按钮）
cordis.patch.yml        挂载层：id = output-dock
src/                    完整源码（可重新构建）
README.md               原版英文说明
INSTALL.zh.md           本文件
LICENSE                 MIT
```

重新构建（需要 Node 与 pnpm/npm）：

```powershell
npm install
npx tsdown          # 只产出 js；不要跑 npm run build（其中的 tsc 会因宿主类型包过旧而报错）
```

## 许可

MIT，派生自 Limitinfinitude/DSH-Right-Sidebar。原版权归原作者。
