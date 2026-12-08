# AutoshopCtrl_MCP

> 面向 **汇川 AutoShop V4.11.0.5**（**Easy 系列** 与 **H5U 系列**小型 PLC）的 **AI Agent / MCP（Model Context Protocol）工程自动化能力包**。
>
> **零 Python、零外部运行时依赖、开箱即用**：基于 Windows 10/11 自带 `.NET Framework 4.x` 与 `PowerShell 5.1`，单个可执行文件即可作为标准 stdio MCP Server 接入 Claude Desktop、Cursor、Antigravity、Windsurf 等各类 AI 客户端。

---

## 核心特性

- **关态优先，极低干扰（W0 → W4 标准工作流）**
  - 新建工程、建节点、写结构体/枚举/变量表/功能块实例/软元件表、写 ST 与梯形图 LD 程序正文 **全部在 AutoShop 关闭态纯磁盘完成**，不抢占鼠标键盘；
  - 界面窗口期只留给最后一步「安全打开 → F7 编译 → 自动回读编译统计行与 `.rst` → 成功自动保存」。
- **支持多机型新建工程（Easy 系列 & H5U 系列白名单）**
  - `autoshop_newproject` 内置空白工程模板，支持按需创建 **Easy500**（`Easy523/522/521/502/501/511-*`）、**Easy300**（`Easy320/302/301/321-*/321S-*`）与 **H5U**（`H5U/H5U-A16/H5U-A8/H5U-A8S`）系列工程；
  - 严格拦截非 Easy/H5U 型号（如 `H3U`/`H2U`），并实机编译验证通过。
- **ST 与梯形图 LD 双语言完整闭环**
  - **ST（LiteST）**：支持主程序 `MAIN`、子程序 `SBR`、中断 `INT`、功能块 `FB`、函数 `FC` 的节点创建、接口生成、加解密正文读写；
  - **梯形图（LD）**：支持普通子程序 `.LD`、中断 `.LD`、**LD 语言功能块 `FB`（`FileType=45`）**、**LD 语言函数 `FC`（`FileType=46`）**，覆盖触点/边沿/取反/触点比较、489 条应用指令、138 条内置 `CLDBlock`（`elem_type=14`）及**自定义 FB 梯形图调用 `CALL_FB`（`elem_type=15`，左侧触点直驱固定使能引脚 `En`）**，全部经实机界面打开与 F7 编译 0 错验证。
- **工程数据结构全关态读写**
  - **多全局变量表（`.gvt`）**：支持 `spec.gvls` 一次新建或覆写任意多张中英文全局变量表（如 `GVL_Axis`、`HMI_报警`），自动注册 `.hcp` 并对首行基本类型硬条件自动告警；
  - **结构体（`.stru`）与枚举（`.enum`）**：支持基础类型、一维/二维数组、结构体嵌套、枚举、`STRING<n>`、`IP`、`BYTE`、`POINTER` 及内置联合体；
  - **功能块实例表（`功能块实例.fbi`）**：支持 `replace` / `merge` 模式写入及离线回读；
  - **软元件表（`VarList.gdt`）与位注释表（`ElemBitComm.gdtx`）**：支持 `replace` / `merge` 模式关态写入，与 AutoShop 保存结果逐字节一致。
- **内置安全门禁与防呆机制**
  - 绝不从自动化 shell 直启 `AutoShop.exe`（规避受限令牌崩溃损毁 `.hcp`）；
  - 写盘前强检 AutoShop 进程归零；关闭前强走「先保存、后关闭、再复核 `.hcp` 长度」；
  - 编译前强制用户确认（`confirm=true` + `user_approved=true`）；
  - 针对大模型常见误操作内置硬拦截与容错（如 `SBR_`/`INT_` 前缀校验、`VAR_INPUT`/`input` 自动兼容、梯形图单支路 `items` 简写支持等）。

---

## 快速上手

### 1. 环境要求

| 依赖 | 说明 |
|---|---|
| 操作系统 | Windows 10 / Windows 11 |
| 运行时 | 系统自带 PowerShell 5.1 与 .NET Framework 4.x（**无需安装 Python 或 Node.js**） |
| PLC 软件 | 汇川 **AutoShop V4.11.0.5**（安装路径自动探测，无需手改配置） |

### 2. 下载并生成本机 MCP 配置

```powershell
git clone https://github.com/Ryder109/AutoshopCtrl_MCP.git
cd AutoshopCtrl_MCP

# 1) 自检：确认包内驱动、骨架、模板与数据文件齐全
.\bin\autoshop-mcp.exe selftest

# 2) 自动按当前目录生成本机绝对路径配置（写入 mcp.json，并在终端打印可粘贴的 JSON）
.\bin\autoshop-mcp.exe config --write
.\bin\autoshop-mcp.exe config
```

### 3. 接入 AI 客户端

将上一步输出的 JSON 片段粘贴到你的 MCP 客户端配置中（例如 Antigravity、Claude Desktop、Cursor 等）：

```json
{
  "mcpServers": {
    "AutoshopCtrl_MCP_v1_01": {
      "command": "D:/你的路径/AutoshopCtrl_MCP/bin/autoshop-mcp.exe",
      "args": [],
      "env": {}
    }
  }
}
```

> 服务端根据 `autoshop-mcp.exe` 自身所在位置定位包根目录，不依赖客户端的 `cwd` 配置，整包拷贝到其他电脑后只需重新执行一次 `config` 即可。

---

## 15 个内置 MCP 工具一览

| 工具名 | 作用 | 是否只读 |
|---|---|---|
| `autoshop_first_call` | 返回开工页（五条红线、W0~W4 流程与可直接照抄的 JSON 调用模板） | 是 |
| `autoshop_flow` | 实时探测 AutoShop 进程、打开的工程、弹窗，并给出下一步指引 | 是 |
| `autoshop_rules` | 返回 19 条全局铁律与严禁做法清单 | 是 |
| `autoshop_pipeline` | 返回标准工作流 W0~W4 各阶段与用户确认门禁 | 是 |
| `autoshop_formats` | 返回 `.hcp`/`.gvt`/`.stru`/`.FB`/`.FC`/`.LD`/`.fbi`/`.gdt` 字节格式、类型码与 LiteST 语法速查 | 是 |
| `autoshop_scripts` | 查询包内驱动脚本清单与参数 | 是 |
| `autoshop_pitfalls` | 查询全局铁律或指定脚本的五维操作雷点 | 是 |
| `autoshop_doc` | 按文件名读取包内文档原文 | 是 |
| `autoshop_bundle` | 列出包内驱动脚本与自检入口 | 是 |
| `autoshop_readbody` | 离线/在线只读回读 `.ST`/`.FB`/`.FC`（ST 与 LD 自动识别）/ `.LD` / `.gdt` / `.gdtx` / `.fbi` | 是 |
| `autoshop_newproject` | **W0**：关态按名称、路径与型号新建 Easy/H5U 工程（不启动 AutoShop） | 否（`confirm` + `open_approved`） |
| `autoshop_close` | **W1 / 修正前**：强制先保存再关闭 AutoShop，并复核进程归零与 `.hcp` 完整性 | 否（`confirm`） |
| `autoshop_closedgen` | **W2**：关态一次性批量生成节点、结构体、枚举、多全局变量表、FB 实例、软元件表与 ST/LD 正文 | 否（`confirm`，`dry=true` 除外） |
| `autoshop_compile` | **W4**：安全打开工程 → F7 编译 → 自动回读统计行与 `.rst` → 成功保存并保持打开 | 否（`confirm` + `user_approved`） |
| `autoshop_exec` | 执行包内白名单 PowerShell 驱动脚本（受门禁保护，不可绕过编译/关闭规则） | 否（`confirm`） |

---

## 标准工作流（W0 → W4）

| 阶段 | 执行动作 | 工具 | 进入前用户确认 |
|---|---|---|---|
| **先查状态** | 检查 AutoShop 是否运行与当前工程状态 | `autoshop_flow` | 无需 |
| **W0 新建** | 按用户指定的工程名、父目录、PLC 型号（仅 Easy/H5U）新建空白工程 | `autoshop_newproject` | 允许后续打开 AutoShop |
| **W1 关闭** | 若 AutoShop 正开着，先保存再关闭 | `autoshop_close` | 告知关闭前会先保存 |
| **W2 生成** | 关态批量生成全部节点、表、实例、软元件与 ST/LD 正文，并离线回读核验 | `autoshop_closedgen` → `autoshop_readbody` | 告知目标工程并先整目录备份 |
| **W3 确认** | 告知内容已完成，请求打开 AutoShop 进行编译 | 对话 | **必须明确同意** |
| **W4 编译** | 自动安全打开 → F7 编译 → 判读结果；成功自动保存并保持打开，失败则确认方案后回到 W1→W2 | `autoshop_compile` | 已在 W3 获得 |

---

## `autoshop_closedgen` 快速示例

一次调用即可同时新建多张全局变量表、LD 功能块、功能块实例、ST 子程序、软元件注释及主程序调用（完整模板见 [FIRST-CALL.md](FIRST-CALL.md)）：

```json
{
  "projectDir": "D:\\PLC_Projects\\DemoProj",
  "confirm": true,
  "spec": {
    "gvls": [
      {
        "name": "GVL_Axis",
        "vars": [
          { "name": "xSysReady",   "type": "BOOL",    "init": "OFF", "comment": "首行必须基本类型" },
          { "name": "ErrSysFault", "type": "BOOL",    "init": "OFF", "comment": "报警前缀用 Err" },
          { "name": "xInputs",     "type": "BOOL[8]", "init": "",    "comment": "数组按原类型前缀" }
        ]
      },
      {
        "name": "HMI_报警与参数",
        "vars": [
          { "name": "xHmiStart", "type": "BOOL", "init": "OFF", "comment": "HMI 启动" },
          { "name": "ErrEStop",  "type": "BOOL", "init": "OFF", "comment": "急停报警" }
        ]
      }
    ],
    "nodes": [
      { "kind": "sbr", "name": "SBR_Dev00_Main" },
      {
        "kind": "fb_ld",
        "name": "FB_LdStartStop",
        "interface": [
          { "section": "input",  "name": "IN_xStart",    "type": "BOOL", "comment": "启动" },
          { "section": "input",  "name": "IN_xStop",     "type": "BOOL", "comment": "停止" },
          { "section": "output", "name": "OUT_xRun",     "type": "BOOL", "comment": "运行输出" },
          { "section": "output", "name": "OUT_ErrFault", "type": "BOOL", "comment": "故障输出" }
        ]
      }
    ],
    "fb_instances": [
      { "name": "fbMotor1", "type": "FB_LdStartStop", "comment": "1 号电机实例" }
    ],
    "soft_elems": [
      { "addr": "M0", "name": "", "comment": "系统运行标志" }
    ],
    "soft_elems_mode": "merge",
    "bodies": [
      {
        "file": "MAIN.ST",
        "text": "fbMotor1(IN_xStart := xHmiStart, IN_xStop := ErrEStop);\nErrSysFault := fbMotor1.OUT_ErrFault;\nSBR_Dev00_Main();\n"
      },
      {
        "file": "SBR_Dev00_Main.ST",
        "text": "::xInputs[0] := ::xSysReady;\n"
      }
    ],
    "ld_bodies": [
      {
        "file": "FB_LdStartStop.FB",
        "networks": [
          {
            "comment": "启保停并联自锁",
            "branches": [
              [
                { "op": "LD",  "arg": "IN_xStart" },
                { "op": "LDI", "arg": "IN_xStop" },
                { "op": "OUT", "arg": "OUT_xRun" }
              ],
              [
                { "op": "LD",  "arg": "OUT_xRun", "start_col": 0, "merge_col": 1 }
              ]
            ]
          },
          {
            "comment": "双按报故障",
            "items": [
              { "op": "LD",  "arg": "IN_xStart" },
              { "op": "LD",  "arg": "IN_xStop" },
              { "op": "OUT", "arg": "OUT_ErrFault" }
            ]
          }
        ]
      }
    ]
  }
}
```

---

## 支持的 PLC 型号白名单

`autoshop_newproject` 仅允许创建 **Easy 系列**与 **H5U 系列**工程（默认 `Easy522`），其他型号一律拒绝：

| 系列 | 支持型号（均支持显示名与内部代号） |
|---|---|
| **Easy500** | `Easy523`、`Easy522`、`Easy521`、`Easy502`、`Easy501`、`Easy511-1812TNX`、`Easy511-2416TN`、`Easy511-3624TN` |
| **Easy300** | `Easy320`、`Easy302`、`Easy301`、`Easy321-*`（`1812TPX/TNX`、`1812ERX`、`2416TP/TN`、`2416ER`、`3624TP/TN`、`3624ER`、`20R`、`30`、`30R`）、`Easy321S-*` |
| **H5U** | `H5U`、`H5U-A16`、`H5U-A8`、`H5U-A8S` |

---

## 目录结构

```text
AutoshopCtrl_MCP/
├─ README.md                  项目说明（本文件）
├─ FIRST-CALL.md              Agent 开工页：红线、流程与可直接复制的 JSON 模板
├─ IRON-RULES.md              19 条全局铁律、安全门禁与避坑清单
├─ STRUCTURE.md               目录结构速览
├─ LICENSE                    MIT 开源协议
├─ mcp.json                   便携式 MCP 配置模板
├─ bin/
│   ├─ autoshop-mcp.exe       MCP 服务端（含 selftest / list / config / closedgen / readbody 子命令）
│   ├─ AutoshopMcp.cs         服务端完整源码
│   ├─ autoshopctl.exe        消息级控制 CLI
│   └─ AutoShopCtl.cs         控制 CLI 源码
├─ data/
│   ├─ scripts.json           驱动元数据、工作流与铁律数据源
│   └─ tpl/                   空白程序块骨架（st-empty.ST / fb-empty.FB / fc-empty.FC）
├─ template/                  空白工程模板（48 个基础文件）
├─ tools/                     57 个 PowerShell 驱动脚本（消息级控制与磁盘读取器）
├─ docs/                      详细技术文档（01~06 实测文档 + 07 默认命名规范 + 08 梯形图 11 大类指令调用速查）
└─ skill/
    └─ SKILL.md               AI Skill 路由入口
```

---

## 从源码重新编译（可选）

无需安装 Visual Studio，直接使用 Windows 自带的 `csc.exe` 即可编译：

```powershell
%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /optimize /target:exe /out:bin\autoshop-mcp.exe /r:System.Web.Extensions.dll bin\AutoshopMcp.cs
```

---

## 命名规范客制化

默认命名参考见 [docs/07-命名规范.md](docs/07-命名规范.md)（未硬编码进内置只读资源，方便按团队习惯自由修改）。若目标工程目录下存在 `NamingConvention.md`，AI Agent 会自动优先遵循工程自带规范。

## 重要声明

- 本工具为面向汇川 AutoShop V4.11.0.5 离线工程自动化与编译验证的社区开源 MCP 实现，**不提供也不执行向真实 PLC 设备的自动下载或在线强写操作**。
- 修改已有工程前，请务必在工程目录之外保留完整目录备份。

## License

[MIT License](LICENSE) © 2026 Ryder
