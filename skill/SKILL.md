---
name: AutoshopCtrl_MCP_v1.01
description: >
  汇川 AutoShop V4.11.0.5（Easy 系列与 H5U 系列）小型 PLC 工程自动化 MCP 能力包，自包含、无需 Python：
  服务端为 .NET Framework 可执行文件（Win10/11 自带运行环境），驱动脚本已随包收录，装上即可直接使用。
  支持关态新建 Easy/H5U 工程、关态批量生成 ST 与梯形图 LD（含 LD-FB / LD-FC、CLDBlock 多引脚块）、
  结构体、枚举、全局变量表、功能块实例表、软元件表与位注释表，以及消息级 F7 编译与结果判读。
---

# AutoshopCtrl_MCP_v1.01（Agent 快速执行手册）

> **一句话原则**：95% 的工作都在 **AutoShop 关闭态** 用 `autoshop_closedgen` 一次性写完，只有最后 **F7 编译** 才由 `autoshop_compile` 打开 AutoShop。
> 详细可照抄 JSON 模板见 `FIRST-CALL.md`（也可直接调 `autoshop_first_call` 读取）。

## 必须牢记的 5 条红线

1. **命名规范**（优先看工程同级 `NamingConvention.md`，无则按 `docs/07-命名规范.md`）：
   - 报警/故障变量前缀必须是 **`Err`**（绝不用 `x` 或 `xErr`）；
   - 数组变量前缀按**原元素数据类型**写（布尔数组用 `x`，整型数组用 `i`，报警数组用 `Err`，绝不用 `a` / `arr`）；
   - `autoshop_closedgen` 中 `sbr`/`sbr_ld` 节点名**必须以 `SBR_` 开头**（如 `SBR_Dev00_Servo`，绝不写 `Dev00_Servo`）；
   - `autoshop_closedgen` 中 `int`/`int_ld` 节点名**必须以 `INT_` 开头**（如 `INT_001`）。
2. **机型限制**：`autoshop_newproject` **只允许 Easy 系列和 H5U 系列**（默认 `Easy522`），严禁 `H3U`/`H2U` 等其他系列。
3. **写盘前必关软件**：`autoshop_flow` 发现 AutoShop 运行中时，先调 `autoshop_close`（先保存后关闭），绝不开着软件写盘。
4. **变量表首行必须是基本类型**：`gvl[0]` 放 `BOOL`/`INT`/`DINT`/`REAL`/`IP`/`BYTE`，不可放结构体/枚举/数组/STRING（否则软件读空）。
5. **编译必须先问用户**：内容写完并用 `autoshop_readbody` 核验后，先问用户同意，再调 `autoshop_compile`（`confirm=true, user_approved=true`）。

## 5 步标准工作流（W0 → W4）

| 步骤 | 做什么 | 用什么工具 | 必须先问用户 |
|---|---|---|---|
| 先查状态 | 查 AutoShop 进程/打开工程/弹窗与下一步 | `autoshop_flow` | 无需 |
| **W0** | 按名称、父目录、机型（Easy/H5U）新建空白工程（不启动软件） | `autoshop_newproject` | 允许后续打开 AutoShop（`open_approved=true`） |
| **W1** | 若软件开着 → 先保存一次再关闭 | `autoshop_close` | 告知关闭前会先保存 |
| **W2** | 关态一次性生成节点（ST/LD/FB_LD/FC_LD）、结构体、枚举、变量表、FB 实例、软元件表与 ST/LD 正文，并回读核验 | `autoshop_closedgen` → `autoshop_readbody` | 告知将修改哪个工程并做好工程外备份 |
| **W3** | 提示「内容已完成，需要打开工程编译」 | （对话） | **是否现在打开并编译？** |
| **W4** | 打开 → F7 编译 → 回读 → 判定（成功自动保存并保持打开；失败告知原因，用户确认后 W1→W2 修正） | `autoshop_compile` | 已在 W3 取得（`user_approved=true`） |

## 按意图路由

| 用户想…… | 调什么工具 | 关键注意点 |
|---|---|---|
| 新建工程（Easy / H5U） | `autoshop_newproject` | 传 `name`、`parentDir`、`model`（仅 Easy/H5U）、`confirm=true`、`open_approved=true` |
| 看当前状态与下一步 | `autoshop_flow` | 只读，随时可调 |
| 建 ST/LD 子程序、中断、FB、FC | `autoshop_closedgen` (`nodes`) | `kind`: `sbr`/`int`/`fb`/`fc`/`sbr_ld`/`int_ld`/`fb_ld`/`fc_ld`；省略 `clone_from` 自动用骨架；SBR/INT 必须带 `SBR_`/`INT_` 前缀 |
| 写结构体 / 枚举 / 变量表（单表或多表） / FB 实例 | `autoshop_closedgen` (`structs`/`enums`/`gvls`/`gvl`/`fb_instances`) | `gvls` 支持关态直接新建/覆盖多张中英文 `.gvt`（如 `GVL_Axis`、`HMI_报警`）；每张表首行必为基本类型；枚举自动写头版本 `5.03` |
| 写软元件表 / 位注释表 | `autoshop_closedgen` (`soft_elems`/`soft_elem_bits`) | 写 `VarList.gdt` / `ElemBitComm.gdtx`，支持 `replace` / `merge` |
| 写 ST / LD 程序正文 | `autoshop_closedgen` (`bodies`/`ld_bodies`) | `ld_bodies` 支持 `.LD`/`.FB`/`.FC`，单支路可写 `items`，并联用 `branches`，内置块用 `BLOCK`，**LD 调用自定义 FB 用 `CALL_FB`（传 `fb`+`inst`，左侧触点驱动固定使能引脚 `En`，不要把 `En`/`ENO` 放进 `vals`/`pins`）** |
| 离线回读核验 | `autoshop_readbody` | 支持 `.ST`/`.FB`/`.FC`/`.LD`/`.gdt`/`.gdtx`/`.fbi`，开态关态均可 |
| 打开并编译 | `autoshop_compile` | 先问用户，再传 `projectDir`、`confirm=true`、`user_approved=true` |
| 保存并关闭工程 | `autoshop_close` | 强制先存后关（G3） |
| 查梯形图指令与引脚写法（11 大类） | `autoshop_doc`（`name="08-梯形图指令调用速查.md"`） | 写 LD 块前必查：含逻辑/运算/浮点/字符串/时钟/定时器（`PT`/`ET` 必 `DINT`）/串口/以太网/OPCUA/MC 轴控/`CALL_FB` |
| 查数据类型 / 字节格式 / LiteST 语法 | `autoshop_formats` | 拼接 `docs/04` + `docs/05` |
| 查铁律 / 雷点 / 脚本清单 | `autoshop_rules` / `autoshop_pitfalls` / `autoshop_scripts` | 只读 |
| 查命名规范 | 先查工程内 `NamingConvention.md`，再看 `docs/07-命名规范.md` | 报警 `Err`、数组用原类型前缀、`SBR_`/`INT_` 必带 |

## 绝对不要做的事

- ❌ 从 shell 直接启动 `AutoShop.exe` 或 `Start-Process <hcp>`（会崩且写坏 `.hcp`）
- ❌ AutoShop 开着时直接写盘
- ❌ 跳过保存直接关软件（会写坏 `.hcp`）
- ❌ `gvl[0]` 放结构体/枚举/数组/STRING
- ❌ `autoshop_closedgen` 中建 SBR/INT 不写 `SBR_`/`INT_` 前缀
- ❌ 建 H3U / H2U 等非 Easy/H5U 型号工程
- ❌ FB/SBR 的 ST 正文引用全局变量不加 `::`
- ❌ 未经用户同意就调用 `autoshop_compile`
- ❌ 使用真实鼠标键盘脚本（`set-pane.ps1` / 坐标点击）
