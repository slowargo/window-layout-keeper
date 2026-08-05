# window-layout-keeper（窗口布局保存/恢复）

*[English](README.md) | [简体中文](README.zh-CN.md)*

在 Windows 上保存并恢复所有顶层窗口的位置、大小和状态。专门用于解决
**"RDP 远程连入 → 回到本地登录 → 窗口布局被打乱"** 的问题：当 RDP 客户端连入并
改变显示器拓扑后，再回到物理主机时所有窗口会被挤到一块屏幕上。本工具会先抓取一份
正常的布局快照，之后把它还原回去。

## 工作原理

- 使用 Win32 的 `GetWindowPlacement` / `SetWindowPlacement` API，因此位置是在
  **同一坐标系**下保存和恢复的。最大化窗口、副显示器上的窗口都能正确处理。
- RDP 切换显示器拓扑时，窗口的**句柄不会改变**，所以恢复时先按句柄匹配（快且精确），
  再按"进程名 + 窗口标题"回退匹配重启后被重新创建的窗口。
- 最大化窗口的恢复方式是：把它**真正跨越显示器边界**移动到存档记录的那块屏，再最大化。
  这样 shell 才会把窗口的**任务栏图标**重新归到目标屏（等同于手动"拖到另一块屏再拖回来"
  的修法）；只调用 SetWindowPlacement 虽然能把窗口画在正确的屏上，任务栏图标却会留在原屏。
  因此每次恢复时，最大化窗口会有短暂的移动闪烁。
- 保存有保护机制：默认只在**本地控制台会话且处于活动状态**时才保存，这样被打乱的
  RDP 布局永远不会覆盖掉好的布局。检测依据是会话的实时**客户端协议类型**（本地控制台
  / RDP）以及连接状态（Active 活动 / Disconnected 断开）。这里*不*使用 `%SESSIONNAME%`
  环境变量——它在登录时就被冻结，即使同一会话被 RDP 接管后仍然显示为 `Console`。
- 监视器会对这个信号**去抖动**（`-StableSamples`）：必须连续若干次轮询都读到
  「本地 + 活动」才认可。底层两次查询不是原子的，RDP 断开/重连的瞬间会短暂呈现
  「协议信息已清空（看起来是控制台）+ 会话仍为 Active」，因此单次采样可能在你还在
  远程时就报告为本地。任何一次非本地采样都会立刻把连续计数清零，所以暂停很快、
  恢复较慢——这是安全的方向。
- 布局以 JSON 形式存储在 `%LOCALAPPDATA%\WindowLayout\<profile>.json`。每条记录
  包含窗口句柄、进程 ID/名称、标题、显示状态（正常/最小化/最大化）、正常位置矩形，
  以及窗口所在的屏幕。

## 文件说明

| 文件 | 用途 |
| --- | --- |
| `WindowLayout.Core.ps1` | 共享核心库（原生互操作 + 保存/恢复逻辑），自身无副作用。 |
| `WindowLayout.ps1` | 命令行包装：`-Action save` / `-Action restore`。 |
| `Watch-Layout.ps1` | 前台监视器——单个轮询循环，自动保存并自动恢复。无需管理员权限。 |
| `Install-Tasks.ps1` | 注册两个计划任务（AutoSave + RestoreOnUnlock）。需以管理员身份运行。 |
| `Uninstall-Tasks.ps1` | 删除这些计划任务。需以管理员身份运行。 |
| `save-layout.cmd` | 双击即可保存当前布局（会绕过本地会话保护强制保存）。 |
| `restore-layout.cmd` | 双击即可恢复最近一次保存的布局。 |
| `watch-layout.cmd` | 双击启动前台监视器；额外参数会透传。 |

## 快速开始

### 命令行（手动）

```powershell
# 保存当前布局
powershell -ExecutionPolicy Bypass -File WindowLayout.ps1 -Action save

# 恢复最近一次保存的布局
powershell -ExecutionPolicy Bypass -File WindowLayout.ps1 -Action restore
```

或者直接双击 `save-layout.cmd` / `restore-layout.cmd`。

手动 save/restore 还会把涉及的窗口**按所在屏幕分组**打印出来，每行显示进程名、状态
（正常/最小化/最大化）和标题；恢复时额外用 `[ok]` / `[miss]` 标记每个窗口是否成功匹配。
watcher 周期日志只记数量，避免刷屏。

### 自动化——二选一

有两种自动化方式，**选其一**即可。

**方案 A —— 前台监视器（无需管理员）：**

```powershell
powershell -ExecutionPolicy Bypass -File Watch-Layout.ps1
# 或自定义时间间隔：
powershell -ExecutionPolicy Bypass -File Watch-Layout.ps1 -SaveIntervalMinutes 1 -PollSeconds 3
```

保持该窗口开启（例如把 `watch-layout.cmd` 放进 `shell:startup` 启动文件夹）。
它会在你处于本地且活动状态时按间隔自动保存，并在 **Disconnected → Active（断开→活动）**
的瞬间——也就是你从 RDP 返回的那一刻——自动恢复。

**方案 B —— 计划任务（一劳永逸，需要一次管理员权限）：**

```powershell
# 在“以管理员身份运行”的 PowerShell 中执行
powershell -ExecutionPolicy Bypass -File Install-Tasks.ps1
```

它会注册：

- `WindowLayout-AutoSave` —— 每 N 分钟保存一次布局（自动跳过 RDP / 断开的会话）。
- `WindowLayout-RestoreOnUnlock` —— 在解锁工作站时恢复布局。

用 `Get-ScheduledTask WindowLayout-*` 查看，用 `.\Uninstall-Tasks.ps1` 删除。

## 参数

| 脚本 | 参数 | 默认值 | 含义 |
| --- | --- | --- | --- |
| `WindowLayout.ps1` | `-Action` | *（必填）* | `save` 或 `restore`。 |
| | `-ProfileName` | `default` | 命名布局配置（独立的 JSON 文件）。 |
| | `-Force` | 关闭 | 即使不在本地活动会话也强制保存。 |
| | `-DelaySeconds` | `0` | 执行前等待秒数（让显示器拓扑稳定下来）。 |
| `Watch-Layout.ps1` | `-SaveIntervalMinutes` | `2` | 自动保存的频率。 |
| | `-PollSeconds` | `5` | 连接状态的轮询间隔。 |
| | `-RestoreDelaySeconds` | `2` | 进入活动状态后、恢复前的延迟。 |
| | `-StableSamples` | `3` | 需要连续多少次轮询读到「本地 + 活动」才认可。真正返回本地时会多花 `StableSamples × PollSeconds` 的延迟。 |
| `Install-Tasks.ps1` | `-SaveIntervalMinutes` | `2` | AutoSave 间隔。 |
| | `-RestoreDelaySeconds` | `2` | 解锁后恢复前的延迟。 |

## 注意事项与限制

- **锁定/解锁 vs. RDP：** 单纯的本地锁定/解锁*不会*改变会话连接状态，会被有意忽略
  ——这种情况下布局并不会被打乱。恢复仅在从 RDP 返回的边沿触发（计划任务方式额外
  会在解锁时触发）。
- **恢复同样有保护：** 与保存一样，除非处于本地控制台会话，否则恢复会被跳过——这样
  在 RDP 会话*内部*解锁或重连时，绝不会用本地保存的布局打乱远程布局。手动的
  `restore-layout.cmd`（即 `WindowLayout.ps1 -Action restore -Force`）可覆盖此保护。
- 需要 PowerShell 5.1+（Windows 自带）。
- 枚举窗口时会跳过工具窗口（tool window）以及被隐藏的 / 虚拟桌面的"幽灵"窗口，
  以避免移动那些并非真正顶层窗口的对象。
