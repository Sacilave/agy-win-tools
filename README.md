<div align="center">

# Antigravity Win Tools (`agy-win-tools`)

**面向 Windows 的开源 Antigravity 多开与地区解锁实用工具**  
零依赖 · 可视化设置 · 自由选择目标应用 · 开箱即用

**简体中文** | [Русский](./README.ru.md) | [English](./README.en.md)

</div>

---

## 这是什么？

一个专为 Windows 10/11 设计的轻量工具箱，无需安装 Python、Node.js 或任何运行库，解压即可使用：

- **可视化设置**：双击打开网页界面即可完成全部配置，不用手改 JSON。
- **自由选择要多开的应用**：支持在「标准版 Antigravity」与「自定义代理版 Antigravity」之间自由切换。
- **多账号隔离多开**：一键同时打开主账号与多个互相独立的小号窗口，登录态互不干扰。
- **自动地区解锁**：启动前自动检查并修复地区限制，官方更新后自动恢复，支持一键还原。
- **三语支持**：界面与文档完整支持 **简体中文（默认）**、**Русский** 与 **English**。

---

## 快速开始

### 1. 下载与解压

前往本仓库右侧 **Releases** 页面下载最新的 `agy-win-tools-v*-win.zip`，解压到任意本地目录即可（可核对附带的 `SHA256SUMS.txt`）。

### 2. 打开可视化设置中心

双击根目录下的 **`Open-Settings.bat`**：

1. 在 **「目标应用与启动方式」** 中选择模式（`智能自动` / `自定义代理应用` / `标准直连应用`），点选自动检测到的应用或点击 **「浏览...」** 指定自定义路径。
2. 在 **「多开窗口与账号隔离」** 中设置主窗口、小号数量与数据目录。
3. 点击 **「保存并立即启动」**，或点击 **「生成桌面多开快捷方式」** 方便日后一键启动。

> 直接打开 `ui/index.html` 时会自动进入离线 JSON 模式，可导入/导出配置文件。

### 3. 日常一键多开

双击 **`Launch-Multi.bat`** 或桌面上的 **`Antigravity Multi`** 快捷方式即可。之后修改设置即时生效，无需重建快捷方式。

---

## 目录结构

```text
agy-win-tools/
├── Open-Settings.bat                  # 双击：打开可视化设置中心
├── Launch-Multi.bat                   # 双击：按当前配置静默多开
├── config/
│   ├── antigravity-multi.json         # 运行时配置（可视化界面自动读写）
│   └── README.md                      # 配置示例
├── scripts/
│   ├── Launch-Antigravity-Multi.ps1   # 多开主引擎
│   ├── RegionUnlock.ps1               # 独立地区解锁模块
│   └── SettingsServer.ps1             # 本地设置界面服务（127.0.0.1）
├── ui/
│   └── index.html                     # 单文件离线可视化界面（zh / ru / en）
├── SECURITY.md                        # 安全与隐私说明
├── LICENSE                            # MIT 开源协议
├── README.md                          # 中文文档（默认）
├── README.ru.md                       # 俄语文档
└── README.en.md                       # 英语文档
```

---

## 核心配置项 (`config/antigravity-multi.json`)

| 字段 | 类型 | 默认值 | 说明 |
| :--- | :--- | :--- | :--- |
| `uiLanguage` | string | `"zh"` | 界面语言：`zh` / `ru` / `en` |
| `launchMode` | string | `"auto"` | 启动方式：`auto`（智能自动）/ `proxy`（自定义代理应用）/ `standard`（标准直连） |
| `launchPrimary` | bool | `true` | 是否启动主账号窗口 |
| `secondaryCount` | int / null | `1` | 隔离小号数量（`0` 为不开小号） |
| `profilePrefix` | string | `"Account"` | 自动命名小号前缀 |
| `profileStartIndex` | int | `2` | 自动命名起始编号（默认从 `Account2` 开始） |
| `secondaryProfiles` | string[] | `[]` | 自定义小号名称列表（不足时自动顺延补齐） |
| `profilesRoot` | string | `""` | 隔离数据与日志根目录（留空默认 `%LOCALAPPDATA%\Antigravity_Profiles`） |
| `customProxyLauncherPath` | string | `""` | 可选：自定义代理启动器或代理版应用路径（`.lnk` / `.exe` / `.bat`） |
| `customExePath` | string | `""` | 可选：自定义 `Antigravity.exe` 路径 |
| `expectedProxyPort` | int | `0` | 本地代理 TCP 探活端口（`0` 为自动读取） |
| `skipProxyPortCheck` | bool | `false` | 是否跳过启动前本地代理端口检查 |
| `noCredentialBypass` | bool | `false` | 是否禁用凭据隔离（仅 OAuth 回调异常时开启） |
| `autoRegionUnlock` | bool | `true` | 启动前是否自动检查并自愈地区解锁 |

---

## 命令行用法

兼容 Windows PowerShell 5.1 与 PowerShell 7+：

```powershell
# 创建桌面多开 / 设置快捷方式
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Launch-Antigravity-Multi.ps1" -CreateShortcut
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Launch-Antigravity-Multi.ps1" -CreateSettingsShortcut

# 临时以标准直连模式启动主窗口 + 2 个小号
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Launch-Antigravity-Multi.ps1" -LaunchMode standard -SecondaryCount 2

# 单独检测 / 解锁 / 还原 language_server.exe
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\RegionUnlock.ps1" -DryRun
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\RegionUnlock.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\RegionUnlock.ps1" -Restore
```

---

## 技术原理与安全细节

- **账号隔离机制**：为每个小号分配独立 `--user-data-dir` 与虚拟化 `USERPROFILE` / `HOME`（通过 NTFS Junction 映射 `Desktop`、`Documents`、`Downloads` 等常用目录），共享主账号扩展目录并透传 `.gitconfig` 与 `.ssh/config`；内置进程 Mutex 锁防止双击重复启动。
- **启动模式与防裸连守卫**：`auto` 模式优先使用检测到的代理启动器，未安装时平滑直连标准版；`proxy` 模式强制执行 Fail-Closed 代理 DLL 与本地 TCP 端口探活；`standard` 模式直接启动目标 `.exe` 且无代理警告。
- **PE x86-64 地区解锁自愈**：`scripts/RegionUnlock.ps1` 纯 PowerShell 解析 `language_server.exe` 的 PE `.text` 段与 Go `.gopclntab` 符号表，动态定位 `authclient.ValidateAndOnboardAccount` 中的 `"free-tier"` 分支（不写死偏移）。修补前自动创建 `.hakimi.bak` 备份并通过内存与磁盘双重校验后原子替换。
- **本地服务安全**：`scripts/SettingsServer.ps1` 仅绑定 `127.0.0.1` 随机空闲端口，校验 `Host` 请求头并要求每次运行生成的随机 `X-Agy-Token`，无外部 CDN 与任何联网遥测。详见 [SECURITY.md](./SECURITY.md)。

---

## 为什么选择 Antigravity Win Tools？（与同类开源工具对比）

目前 GitHub 上的 Google Antigravity 辅助工具大多聚焦于单一痛点（账号切换器、单独的代理注入器，或单独的地区解锁补丁）。`agy-win-tools` 专为 **Windows 10/11** 打造，将**真正的多窗口并行隔离、代理防裸连守卫与地区解锁自愈**整合进一个零依赖、纯明文脚本的轻量工具箱：

| 对比维度 | 账号切换器类工具<br>*(Account Switchers / Managers)* | 独立地区解锁补丁<br>*(Standalone Region Patchers)* | 独立代理启动器<br>*(Proxy Launchers)* | **Antigravity Win Tools (`agy-win-tools`)** |
| :--- | :---: | :---: | :---: | :---: |
| **多账号同时并排运行**（无需退出重登） | 多为单窗口切换 | 不支持 | 不支持 | **支持**（主账号 + 任意数量独立小号并行） |
| **Windows 凭据与环境彻底隔离** | 依赖替换凭据库 | 不支持 | 不支持 | **支持**（独立 `UserData` + 虚拟 `USERPROFILE` + NTFS Junction） |
| **兼容代理启动器 + Fail-Closed 防裸连** | 一般不支持 | 不支持 | 仅单开代理 | **支持**（自动检测代理启动器/DLL/本地端口，支持自由切换直连） |
| **地区解锁（`403 Not Eligible`）与更新自愈** | 不支持 | 需更新后手动重跑 | 不支持 | **支持**（内置 PE x86-64 动态补丁，更新后自动自愈，支持 UI 实时开关与还原） |
| **零依赖 & 纯明文可审计源码** | 多为编译后的桌面端/运行库 | 部分依赖 Python/Go | 多为编译后二进制 | **100% 纯 PowerShell + 单文件 HTML**，无需 Python/Node.js，无黑盒 `.exe` |
| **本地可视化设置界面** | 有桌面 GUI | 多为 CLI 命令行 | 配置文件/CLI | **支持**（双击 `Open-Settings.bat` 即开，127.0.0.1 离线运行） |

### 常见问题（FAQ）

**1. Windows 上如何同时多开多个 Google Antigravity 账号而不互相挤掉登录态？**  
直接传递 `--user-data-dir` 在 Windows 上仍可能因共享 Windows Credential Manager 凭据或环境变量导致账号互串。`agy-win-tools` 为每个小号创建独立的 `--user-data-dir` 与虚拟化 `USERPROFILE` / `HOME`，并通过 NTFS Junction 映射常用个人目录、共享扩展与 Git/SSH 配置，实现主账号与多个小号真正同时在线。

**2. Antigravity 更新后地区限制（Region Lock / `403 Not Eligible`）失效怎么办？**  
开启设置页中的**地区解锁**开关后，`agy-win-tools` 会在每次多开启动前自动检测 `language_server.exe`，采用 Go `.gopclntab` 符号表动态定位分支（不写死偏移），自动备份原文件为 `.hakimi.bak` 并完成自愈修补；关闭开关即可一键还原原版文件。

**3. 已经安装了 `antigravity-proxy` 等代理启动器，可以配合使用吗？**  
可以。默认 `智能自动（auto）` 模式会自动识别桌面与开始菜单中的代理版快捷方式（如 `Antigravity (代理).lnk`），也可在设置页「自定义程序路径」中手动指定任意 `.lnk` / `.exe` / `.bat`。在代理模式下内置 Fail-Closed 校验，防止代理未启动时误走直连。

**4. 这个工具安全吗？会联网或上传我的账号数据吗？**  
不会。本仓库全部为纯明文 PowerShell 与本地 HTML，无任何编译后的二进制可执行文件、无外部 CDN、无遥测上报；本地设置服务仅监听 `127.0.0.1` 随机端口并校验单次随机会话 Token。

---

## 致谢与协议

- 本项目采用 **MIT License** 开源，详见 [LICENSE](./LICENSE)。
- `scripts/RegionUnlock.ps1` 中的 PE `x86-64` Go `.gopclntab` 符号扫描与自适应分支修补算法适配自 [cli117/antigravity-hakimi](https://github.com/cli117/antigravity-hakimi)（MIT License）。
