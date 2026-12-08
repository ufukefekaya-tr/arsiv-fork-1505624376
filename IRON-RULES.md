# 铁律与应避免的做法

> 每一条都对应 2026-12-02 实操中的一次实测或一次事故。违反其中任何一条，在用户那里都属于事故。
> 逐脚本的细化雷点见 `docs/02-操作雷点.md`。

## 干扰分级（所有取舍按此排序）

| 级别 | 定义 | 用户体验 | 本次对应手段 |
|---|---|---|---|
| **G0 零干扰** | 不碰窗口，纯磁盘读写 | 完全无感 | 四套 `read-*-disk.ps1`、文件基线比对 |
| **G1 进程内消息** | 只 PostMessage/SendMessage，不移动光标、不发真实键 | 无感（窗口可能闪一下） | Scintilla 读写、保存、LB 读取 |
| **G2 前台置顶** | 自动把 AutoShop 抬到前台几秒（不动光标） | 窗口跳出来，可能打断操作 | 所有 `msg-*`（内置 `Ensure-AutoShopWindow`）、F7 编译 |
| **G3 真实输入** | SetCursorPos / mouse_event / 按键注入 | **接管鼠标键盘，严禁** | `set-pane.ps1` 拖分栏、旧版 `open-node`、坐标点击 |

★ `msg-* 系列全部内置 dot-source autoshop-msg-ensure.ps1`，只要 AutoShop 不在前台就会 `SetForegroundWindow`（失败退化为 TOPMOST），**实际是 G2 而非 G1**。要达成"不干扰"：尽量用 G0/G1；G2 集中到一个约定窗口期。用户已授权编译短暂置顶。

## 19 条全局铁律

| 编号 | 规则 | 原因 | 规避 |
|---|---|---|---|
| G1 | **绝不从自动化 shell 直接启动 `AutoShop.exe` 或 `Start-Process <hcp>`** | 受限令牌下 4 秒崩于 `H530SysResMgr.dll`，且崩溃前写坏 `.hcp`（历史已损 2 个工程） | `open-project-safe.ps1` 用 explorer 代发，父进程为 explorer、用户令牌完整 |
| G2 | **写盘前 AutoShop 必须完全关闭** | 下次保存会覆写外部写入；文件可能被独占锁 | `Get-Process` 确认为空；`write-table-disk` 有进程守卫，别加 `-Force` |
| G3 | **关闭工程前必须先保存**（已机制化） | 实测跳过保存直接关闭会把 `.hcp` 写小约 1.3 KB，下次打开必崩 | 一律走 `autoshop_close`（内部强制 dialogs 检查 → `press-save -All` → `CloseMainWindow()` → 复核进程归零与 `.hcp` 长度）；`autoshop_exec` 已拦截 `safe-close` / `close-autoshop` 防绕过 |
| G4 | **关态批量生成默认用包内骨架构造（无需 `clone_from`）**：支持 ST 与梯形图 LD 全部节点（`sbr`/`int`/`fb`/`fc`/`sbr_ld`/`int_ld`/`fb_ld`/`fc_ld`）、结构体/枚举、全局变量表、功能块实例 `fb_instances`、软元件表 `soft_elems`/`soft_elem_bits`、ST/LD 正文；名字上限 128 英文字符 / 64 中文字符 | 所有容器（含 LD-FB `FT=45`、LD-FC `FT=46`、`.fbi`、`.gdt`/`.gdtx`）均已逐字节实测并通过界面打开与 F7 编译 0 错 | 一律优先走 `autoshop_closedgen`；界面 `create-nodes.ps1` 仅作兜底；写盘前做好工程外整目录备份 |
| G5 | **关态写 `.gvt` 变量表只需记住一条硬条件：第 1 行必须是基本类型** | 首行放结构体/枚举/数组/STRING（带描述符）会让 AutoShop 把整表读空；tick 用 `0xFFFFFFFF` 同样读空 | `autoshop_closedgen` 自动生成安全 tick，**只需确保 `gvl[0]` 是 `BOOL`/`INT`/`DINT`/`REAL`/`IP`/`BYTE`** 即可，后续行可自由放结构体/枚举/数组/STRING |
| G6 | **弹窗期间所有消息注入静默失效** | 模态框吞掉后续命令，留下僵尸进程与堆叠对话框 | 每步前后 `autoshopctl dialogs`；`click_btn.ps1` 清理；不认识的框只取消 |
| G7 | **编译器是停止式，一次只报一类错** | 修一个错下轮才报下一个，容易误判全绿 | 每轮只读统计行 `errors=N`，按轮次逐个修，不要一次猜改多处 |
| G8 | **首次编译 `press-f7` 的产物比对必然误报** | 没有基线产物可比对，输出 `NOT VERIFIED artifacts unchanged` | 以 `read-output` 的「统计 - (N)错误」与 `compile-report` 为权威 |
| G9 | **不用真实鼠标键盘脚本** | `set-pane.ps1` / 旧 `open-node` / 坐标点击会抢占光标 | 一律消息级；`pane=198px` 的 WARN 可忽略，实测功能正常 |
| G10 | **目标工程没有 `.hcpp` 归档** | 所有「从 `.hcpp` 还原」回退不成立；安装目录那个 7 字节 `Empty` 是模拟器占位 | 整目录备份到工程外独立路径，作为唯一可靠回滚点 |
| G11 | **`folder.txt` 是导出物，不是注册表** | 改它不建节点；节点权威在 `.hcp` 的 `<file>` 记录 | 不手工编辑 `folder.txt` |
| G12 | **AutoShop 内引用全局变量需加 `::`** | FB/SBR 正文直接写 `g_xxx` 报「全局变量使用需加::符号」 | 写 `::g_stProbe.bStart`、`rOut => ::g_rScaled` |
| G13 | **SBR / INT 文件名前缀规则（切勿混淆关态与界面脚本）** | `autoshop_closedgen` 按传入 `name` 原样建文件，必须带 `SBR_` / `INT_`（否则创建失败或被拒绝）；只有兜底界面脚本 `create-nodes.ps1` 才会由 GUI 自动补前缀 | **用 `autoshop_closedgen` 时：`sbr`/`sbr_ld` 必须以 `SBR_` 开头（如 `SBR_Dev00_Servo`），`int`/`int_ld` 必须以 `INT_` 开头（如 `INT_001`）**；仅走兜底 `create-nodes.ps1` 时才传裸名 |
| G14 | **输出窗格需 32 位 SysWOW64 PowerShell** | `LB_GETTEXT` 返回目标进程内指针，64 位解引用失效 | `read-output.ps1` 会自举位数；不要自己用 64 位 `SendMessage` 读 |
| G15 | **`msg-*` 工具会 `SetForegroundWindow`（G2）** | `msg-ensure.ps1` 内置置顶，不是纯 G1 | 把所有 G2 集中到约定窗口期 |
| G16 | **不能从 Bash 调用 PowerShell** | 本机安全策略拦截「Invoking PowerShell from Bash bypasses PowerShell security checks」 | 凡带 Windows 路径/需 PowerShell 的调用，一律用 PowerShell 工具 |
| G17 | **`.ps1` 源文件必须纯 ASCII** | PS 5.1 按 ANSI 读无 BOM 文件，中文字面量/注释会乱码毁语法 | 中文走参数、JSON 文件或 `[char]0xXXXX` 拼接 |
| G18 | **一个脚本一个进程** | 多个脚本定义同名 .NET 类型时，同进程二次 `Add-Type` 静默失效 | 用 `powershell -File` 逐个子进程调用 |
| G19 | **编译前必须提示用户，获得同意后才能编译并回读结果** | 打开工程与编译会置顶窗口并生成产物，属用户可感知的操作 | 一律走 `autoshop_compile`（`confirm=true` + `user_approved=true`）；`autoshop_exec` 已拦截 `press-f7` 与 `autoshopctl compile` 防绕过 |

## 标准工作流与交互确认（建节点、写正文已支持关态完成）

| 步骤 | 做什么 | 进入前必须取得的用户确认 |
|---|---|---|
| W0 | 确定工程：用户自行新建，或由 agent 按指定名称、保存路径与机型（**只允许 Easy / H5U 系列**，默认 Easy522）新建（`autoshop_newproject`） | agent 新建前：**允许后续打开 AutoShop**（`confirm=true, open_approved=true`） |
| W1 | 工程处于打开状态时，先保存一次再关闭（`autoshop_close`） | 告知用户关闭前会保存 |
| W2 | 关态完成建节点、表格内容、代码正文（`autoshop_closedgen`）并核验 | 告知将修改哪个工程；先整目录备份 |
| W3 | 提示「内容已完成，需要打开工程编译」 | **用户同意打开并编译** |
| W4 | 打开 → 编译 → 回读 → 判定（`autoshop_compile`） | 已在 W3 取得 |
| W4 失败 | 告知需调整程序内容；**用户确认后**保存并关闭，再修改，回到 W2 | **用户确认修改方案** |
| W4 成功 | 保存一次但**不关闭**，保持工程打开，提示工作完成 | 无 |

- 未取得 W3 的同意，**不得**打开 AutoShop、不得编译；失败分支未取得确认，**不得**关闭工程或改动内容。
- 实时状态与下一步用 `autoshop_flow` 查询（只读）。

## 应避免的做法（清单）

**打开 / 关闭**
- ❌ `AutoShop.exe "<hcp>"`、`Start-Process <hcp>`、文件关联 / shell DDE、`WM_DROPFILES`
- ❌ 最近文件 MRU（`0xE110` 直发或菜单按 1）——实测当场崩溃
- ❌ `cmd 打开工程` + 对话框自动填充（弹窗且慢，仅在用户正常启动的实例上安全）
- ❌ 依赖退出时自动保存；❌ 关视图用 `Ctrl closeall`（脏视图弹「是否保存」）

**写盘 / 改文件**
- ❌ 手改 `.hcp` 批量注册节点；❌ 手改 `folder.txt`
- ❌ AutoShop 开着时写盘；❌ 给 `write-table-disk` 加 `-Force`
- ❌ `.gvt` 首行放结构体/枚举/数组/STRING 类型（整表读空，见 G5）；❌ tick 用 `0xFFFFFFFF`
- ❌ 拿工程目录里的 `.csv` sidecar 当表内容（可能是旧版）
- ❌ 复用外来工程的加密正文 `section2`
- ❌ 修改无关文件；所有备份放工程外独立路径

**界面 / 输入**
- ❌ 真实鼠标键盘、`set-pane.ps1` 拖分栏、菜单坐标点击、journal hook
- ❌ `preflight -FitToScreen / -Fix`（改窗口几何，用户可见）
- ❌ 网格逐格 `gridkeys` 盲灌 >12 行（弹「定义数组」或重名校验模态）
- ❌ 为"后台运行"改造 `msg-*`（实测走不通）
- ❌ 不认识的对话框乱按（只按「是否保存 → 是」，其余取消/中止）

**编译 / 判读**
- ❌ `WM_COMMAND 0x80E0/0x80E1` 触发编译（实测 6 种路由全静默无效）
- ❌ 数「错误」关键词（统计行自含该词会误判）
- ❌ 64 位进程直接 `LB_GETTEXT`；❌ 截图 OCR 当主通道
- ❌ 用 `autoshop-mcp-0.4.0` 的原生编译（profile 是 H3U，与本工程 H6UA16/LiteST 不匹配）
- ❌ 未经用户明确要求就编译 / 下载到 PLC

**ST 语法**
- ❌ `OFF` 赋值（用 `FALSE/TRUE`）；❌ 空语句 `;`
- ❌ `DINT_TO_REAL`（应 `INT_TO_REAL`）
- ❌ 直接写 FB 实例内部成员；❌ 保留字做变量名（如 `HoldTime`）
- ❌ 在 FC / FB / 子程序里用 `CJ` 跳转或 `LDP`、`MC_Power` 等状态类指令
- ❌ FB 内引用全局变量不加 `::`

## 门禁（看到这些就是被拦住了，别绕过）

- 弹窗尺寸指纹不符 ⇒ 拒绝点击，重新量测而不是硬点
- `ABORT: not inside an Afx popup` ⇒ 先前置再重试
- 文件框没填上 ⇒ 拒绝按「打开/保存」，先确认填进了文件名框（不是地址栏）
- 确认框正文不是「确认删除文件 / 清空表格」⇒ 不按确定，直接取消
- `ABORT: AutoShop is running`（磁盘写工具）⇒ 正常保护，先关工程
- `.hcp` 长度变化 ⇒ 立即告警并从备份还原

## 执行工具门禁（`autoshop_exec`）

本包自 v1.00 起自带驱动脚本与统一入口，因此新增以下硬约束：

1. **必须显式授权**：MCP 的 `autoshop_exec` 不带 `confirm=true` 时只返回安全提示，不执行任何脚本；`autoshop_compile` 另需 `user_approved=true`，`autoshop_newproject` 另需 `open_approved=true`。直接用 PowerShell 调脚本时由调用者自行负责授权。
2. **白名单**：只接受裸文件名，且必须能在包内 `tools/`、`bin/` 找到；`../`、绝对路径、外部 exe 一律拒绝。
3. **不经过 shell**：参数按 Windows argv 规则拼接后直接启动进程（`UseShellExecute=false`），PowerShell 用 `-NoProfile -ExecutionPolicy Bypass -File`。
4. **执行前四查**：① 已读本铁律；② 已做工程外整目录备份（本工程无 `.hcpp`）；③ 写盘前 `Get-Process AutoShop` 为空；④ 已获用户对 G2 短暂置顶的授权。
5. **执行后三验**：目标文件 mtime/回读、标题脏标记、编译或导出结果；失败即从备份回滚。
6. **禁止用执行工具做**：从自动化 shell 直启 `AutoShop.exe`、真实鼠标键盘脚本、未确认的编译/下载、修改无关文件。
7. 查询类工具（`autoshop_rules` / `autoshop_flow` / `scripts` / `pitfalls` / `pipeline` / `formats` / `doc` / `bundle` / `first_call` / `readbody`）**始终只读**，可随意调用。
8. **拦截清单**（`autoshop_exec` 直接拒绝并给出替代做法）：`press-f7`、`autoshopctl compile`（G19，改用 `autoshop_compile`）；`safe-close` / `close-autoshop`（G3，改用 `autoshop_close`）；`autoshop-open-project.ps1`（G1，改用 `open-project-safe.ps1`）；`autoshop-set-pane.ps1`（G9）。
