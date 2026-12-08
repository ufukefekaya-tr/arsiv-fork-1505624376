# 开工页（Agent 第一次接手只看这一页就能做对）

> 适用：**汇川 AutoShop V4.11.0.5** · **Easy 系列（Easy300 / Easy500）与 H5U 系列**（严禁非 Easy/H5U 型号）。
> 支持语言：**ST（LiteST）** 与 **梯形图 LD（普通子程序 / 中断 / LD 功能块 FB / LD 函数 FC）**，以及结构体、枚举、全局变量表、功能块实例表、软元件表与位注释表。

---

## 一、五条红线（动手前先背下来，违背必报错）

1. **只用 5 个主工具就能走完全流程**：
   `autoshop_flow`（查状态） → `autoshop_newproject`（新建） → `autoshop_close`（先存再关） → `autoshop_closedgen`（关态一次性生成全部内容） → `autoshop_readbody`（离线回读核验） → `autoshop_compile`（问完用户再打开编译）。
   **不要手写脚本、不要直启 `AutoShop.exe`、不要去碰旧的 `create-nodes.ps1`！**
2. **写盘前 AutoShop 必须完全关闭**：只要 `autoshop_flow` 看到 AutoShop 在运行，先调 `autoshop_close`（它会自动先保存再关闭），绝不在软件开着时改文件。
3. **机型白名单（新建工程）**：`autoshop_newproject` 的 `model` **只允许 Easy 系列和 H5U 系列**（默认 `Easy522`，常用 `Easy523/Easy522/Easy521/Easy502/Easy501/Easy511-*/Easy320/Easy302/Easy301/Easy321-*/Easy321S-*/H5U/H5U-A16/H5U-A8/H5U-A8S`），**H3U / H2U / H1U / H0U 等一律拒绝**。
4. **命名四条铁规（最易犯错，务必遵守；若工程目录存在 `NamingConvention.md` 则以其为准，否则见 `docs/07-命名规范.md`）**：
   - **报警/故障变量**：前缀必须是 **`Err`**（如 `ErrAxis01Alarm`、`OUT_ErrTimeout`），**绝不用 `x` 或 `xErr`**！
   - **数组变量**：前缀按**原元素数据类型**写（如 `BOOL[16]` 用 `xInputs`、`INT[10]` 用 `iPosTable`、`REAL[8]` 用 `rSpeeds`、报警数组用 `ErrAlarms`），**绝不用 `a` 或 `arr`**！
   - **SBR 子程序文件名/节点名**：`autoshop_closedgen` 中 `kind="sbr"` / `"sbr_ld"` 的 `name` **必须以 `SBR_` 开头**（如 `SBR_Dev00_Servo`，**绝不直接写 `Dev00_Servo`**；工具会直接拦截）。
   - **INT 中断文件名/节点名**：`autoshop_closedgen` 中 `kind="int"` / `"int_ld"` 的 `name` **必须以 `INT_` 开头**（如 `INT_001`、`INT_Dev00_Probe`；工具会直接拦截）。
5. **变量表与编译三条硬约束**：
   - **`gvl` 第 1 行必须是基本类型**（`BOOL` / `INT` / `DINT` / `REAL` / `IP` / `BYTE`），不能把结构体/枚举/数组/STRING 放第 1 行，否则软件读成空表！
   - **ST 正文在 FB/SBR 里引用全局变量要加 `::`**（如 `::xSysReady`、`OUT_iSum => ::iSumResult`），否则编译报「全局变量使用需加::符号」。
   - **编译前必须先问用户**，获得明确同意后再调 `autoshop_compile`（`confirm=true, user_approved=true`）。
   - **LD 梯形图调用功能块（FB）的 `En` 使能规则（必看！）**：
     - AutoShop 梯形图中功能块的使能接口**固定为 `En`**（右侧固定为 `ENO`），由功能块**左侧触点能流直接驱动**（如 `{"op":"LD","arg":"M8000"}` 或 `{"op":"LD","arg":"xEnable"}`）；
     - LD 调用自定义 FB 必须用 **`"op": "CALL_FB"`**（传 `fb` 类型名 + `inst` 实例名），`nin`/`nout`/`vals`/`pins` **只列自定义 `VAR_INPUT`/`VAR_OUTPUT` 接口**，**严禁把 `En`/`ENO` 放进 `vals`/`pins` 或在 FB `interface` 中声明 `En`/`ENO`**；
     - ST 调用自定义 FB 同样只传自定义接口变量（如 `fbMotor1(IN_xStart := xStart, OUT_xRun => xRun);`），不要额外传 `En := TRUE`（否则报「函数调用中参数过多」）。

---

## 二、标准工作流 W0 → W4（按顺序照做即可）

| 阶段 | 做什么 | 调哪个工具 | 必须先问用户的话 |
|---|---|---|---|
| **先查状态** | 看 AutoShop 是否开着、下一步该干啥 | `autoshop_flow` | 无需询问（只读） |
| **W0 新建** | 按用户指定的工程名、保存父目录、PLC 型号新建（全程不启动 AutoShop） | `autoshop_newproject` | 「新建工程及后续编译需要允许打开 AutoShop，是否同意？」 |
| **W1 关闭** | 如果目标工程或其它工程正在 AutoShop 中打开，先保存再关闭 | `autoshop_close` | 「关闭工程前会先保存当前内容，现在保存并关闭。」 |
| **W2 生成** | **关态一次性生成**节点、结构体、枚举、变量表、FB 实例、软元件表、ST/LD 正文，并用 `autoshop_readbody` 离线回读确认 | `autoshop_closedgen` → `autoshop_readbody` | 告知将写入哪个工程（建议先整目录备份到工程外） |
| **W3 询问** | 告诉用户内容已写完，请求打开并编译 | （纯对话，不调工具） | 「内容已全部写入工程『<名称>』。接下来需要打开 AutoShop 进行编译，窗口会短暂置顶。是否现在打开并编译？」 |
| **W4 编译** | 自动安全打开 → F7 编译 → 自动回读结果；**成功**自动保存并保持打开；**失败**不保存，报告错误等用户确认方案后回到 W1→W2 | `autoshop_compile` | 已在 W3 获得同意 |

---

## 三、可直接照抄的 JSON 调用模板（复制改值即可）

### 模板 1：新建工程（`autoshop_newproject`）
```json
{
  "name": "MyDemoProj",
  "parentDir": "D:\\PLC_Projects",
  "model": "Easy522",
  "confirm": true,
  "open_approved": true
}
```
> `model` 可选任意 Easy / H5U 型号（如 `"Easy320"`、`"Easy521"`、`"H5U-A16"`）；不传默认 `"Easy522"`；传 `H3U` 等非 Easy/H5U 型号会被拒绝。

### 模板 2：关态保存并关闭工程（`autoshop_close`）
```json
{
  "projectDir": "D:\\PLC_Projects\\MyDemoProj",
  "confirm": true
}
```

### 模板 3：关态生成 ST + 梯形图 LD + LD功能块/函数 + FB实例 + 软元件表（`autoshop_closedgen`）
> 先传 `"dry": true` 预检一遍，无报错再改 `"dry": false, "confirm": true` 正式写入！
```json
{
  "projectDir": "D:\\PLC_Projects\\MyDemoProj",
  "confirm": true,
  "spec": {
    "structs": [
      {
        "name": "ST_MotorState",
        "members": [
          { "name": "xRun", "type": "BOOL", "type_name": "", "comment": "运行中" },
          { "name": "ErrOverload", "type": "BOOL", "type_name": "", "comment": "过载报警" },
          { "name": "iSpeed", "type": "INT", "type_name": "", "comment": "当前速度" }
        ]
      }
    ],
    "enums": [
      {
        "name": "EN_WorkMode",
        "members": [
          { "name": "IDLE", "value": "0" },
          { "name": "AUTO", "value": "1" }
        ]
      }
    ],
    "gvls": [
      {
        "name": "GVL_Axis",
        "vars": [
          { "name": "xSysReady",   "type": "BOOL",          "init": "OFF", "retain": false, "comment": "每张表首行都必须是基本类型!" },
          { "name": "ErrSysFault", "type": "BOOL",          "init": "OFF", "retain": false, "comment": "系统总报警(前缀Err)" },
          { "name": "xDiFlags",    "type": "BOOL[8]",       "init": "",    "retain": false, "comment": "布尔数组(前缀x)" },
          { "name": "iSumResult",  "type": "INT",           "init": "0",   "retain": false, "comment": "计算结果" },
          { "name": "stMotor1",    "type": "ST_MotorState", "kind": "struct", "init": "", "retain": false, "comment": "电机状态" }
        ]
      },
      {
        "name": "HMI_报警与参数",
        "vars": [
          { "name": "xHmiStart", "type": "BOOL", "init": "OFF", "retain": false, "comment": "触摸屏启动" },
          { "name": "ErrEStop",  "type": "BOOL", "init": "OFF", "retain": false, "comment": "急停报警" }
        ]
      }
    ],
    "nodes": [
      { "kind": "sbr",    "name": "SBR_Dev00_MainLogic" },
      { "kind": "sbr_ld", "name": "SBR_Dev01_LdLogic" },
      { "kind": "int_ld", "name": "INT_001" },
      {
        "kind": "fb_ld",
        "name": "FB_LdStartStop",
        "interface": [
          { "section": "input",  "name": "IN_xStart",    "type": "BOOL", "comment": "启动" },
          { "section": "input",  "name": "IN_xStop",     "type": "BOOL", "comment": "停止" },
          { "section": "output", "name": "OUT_xRun",     "type": "BOOL", "comment": "运行输出" },
          { "section": "output", "name": "OUT_ErrFault", "type": "BOOL", "comment": "双按故障" },
          { "section": "var",    "name": "iRunCnt",      "type": "INT",  "comment": "启动次数" }
        ]
      },
      {
        "kind": "fc_ld",
        "name": "FC_LdAdd",
        "interface": [
          { "section": "input",  "name": "IN_iA",    "type": "INT", "comment": "加数A" },
          { "section": "input",  "name": "IN_iB",    "type": "INT", "comment": "加数B" },
          { "section": "output", "name": "OUT_iSum", "type": "INT", "comment": "和" }
        ]
      }
    ],
    "fb_instances": [
      { "name": "fbMotor1", "type": "FB_LdStartStop", "retain": false, "comment": "1号电机LD功能块实例" }
    ],
    "soft_elems": [
      { "addr": "M0", "name": "", "comment": "系统启动标志" },
      { "addr": "D0", "name": "", "comment": "当前配方号" }
    ],
    "soft_elems_mode": "merge",
    "soft_elem_bits": [
      { "bit": "D0.0", "comment": "配方就绪位" }
    ],
    "soft_elem_bits_mode": "merge",
    "bodies": [
      {
        "file": "MAIN.ST",
        "text": "fbMotor1(IN_xStart := xSysReady, IN_xStop := FALSE);\nErrSysFault := fbMotor1.OUT_ErrFault;\nFC_LdAdd(IN_iA := 10, IN_iB := 20, OUT_iSum => iSumResult);\nSBR_Dev00_MainLogic();\nSBR_Dev01_LdLogic();\n"
      },
      {
        "file": "SBR_Dev00_MainLogic.ST",
        "text": "::stMotor1.xRun := ::xSysReady;\n"
      }
    ],
    "ld_bodies": [
      {
        "file": "FB_LdStartStop.FB",
        "networks": [
          {
            "comment": "启保停并联自锁（多支路用 branches）",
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
            "comment": "单支路可直接写 items",
            "items": [
              { "op": "LDP", "arg": "OUT_xRun" },
              { "op": "INC", "arg": "iRunCnt" }
            ]
          },
          {
            "comment": "同时按下启停报故障",
            "items": [
              { "op": "LD",  "arg": "IN_xStart" },
              { "op": "LD",  "arg": "IN_xStop" },
              { "op": "OUT", "arg": "OUT_ErrFault" }
            ]
          }
        ]
      },
      {
        "file": "FC_LdAdd.FC",
        "networks": [
          {
            "comment": "整数加法",
            "items": [
              { "op": "LD",  "arg": "M8000" },
              { "op": "ADD", "arg": "IN_iA IN_iB OUT_iSum" }
            ]
          }
        ]
      },
      {
        "file": "SBR_Dev01_LdLogic.LD",
        "networks": [
          {
            "comment": "LD 调用自定义 FB：左侧触点驱动固定使能引脚 En，CALL_FB 只写自定义输入/输出引脚",
            "items": [
              { "op": "LD", "arg": "M8000" },
              {
                "op": "CALL_FB",
                "fb": "FB_LdStartStop",
                "inst": "fbMotor1",
                "nin": 2,
                "nout": 2,
                "vals": ["M0", "M1", "M2", "M3"],
                "pins": ["IN_xStart", "IN_xStop", "OUT_xRun", "OUT_ErrFault"]
              }
            ]
          },
          {
            "comment": "带内置多引脚功能块(CLDBlock)与触点比较示例（En 同样由左侧触点驱动）",
            "items": [
              { "op": "LD=", "arg": "D0 K1" },
              { "op": "BLOCK", "name": "TONR", "nin": 2, "nout": 2, "vals": ["K1000", "M1", "M2", "D10"], "pins": ["PT", "R", "Q", "ET"] }
            ]
          }
        ]
      }
    ]
  }
}
```
> - 节点 `kind` 完整列表：
>   - ST 语言：`"sbr"`（`.ST`，`name` 须 `SBR_` 开头）、`"int"`（`.ST`，`name` 须 `INT_` 开头）、`"fb"`（`.FB`）、`"fc"`（`.FC`）
>   - LD 梯形图：`"sbr_ld"`（`.LD`，`name` 须 `SBR_` 开头）、`"int_ld"`（`.LD`，`name` 须 `INT_` 开头）、`"fb_ld"`（`.FB`）、`"fc_ld"`（`.FC`）
>   - 全局变量表：推荐用 `spec.gvls` 批量新建/覆盖多张表（支持中英文名如 `GVL_Axis`、`HMI_报警`，不存在自动注册 `.hcp`），也可用 `nodes` 中 `kind:"gvl"`，或单表 `spec.gvl` 覆盖默认 `变量表.gvt`；**每张表首行都必须是基本类型**！
> - 也可写成 `{"kind":"fb","lang":"ld","name":"FB_X"}` 等价于 `kind:"fb_ld"`。
> - `interface[].section` 支持 `input`/`output`/`inout`/`var`（也兼容 `VAR_INPUT`/`VAR_OUTPUT`/`VAR_IN_OUT`/`VAR`）。

### 模板 4：离线回读核验（`autoshop_readbody`）
```json
{ "file": "D:\\PLC_Projects\\MyDemoProj\\FB_LdStartStop.FB" }
```
> 支持 `.ST` / `.FB` / `.FC`（ST 与 LD 均自动识别）/ `.LD` / `VarList.gdt` / `ElemBitComm.gdtx` / `功能块实例.fbi`，软件开态/关态都能读。

### 模板 5：打开并编译（`autoshop_compile`，先问用户再调！）
```json
{
  "projectDir": "D:\\PLC_Projects\\MyDemoProj",
  "confirm": true,
  "user_approved": true
}
```

---

## 四、工具速查（什么时候调哪个）

| 我想…… | 调这个工具 | 说明 |
|---|---|---|
| 看软件开没开、下一步干啥 | `autoshop_flow` | 只读，随时调 |
| 看全部铁律 / 避坑 | `autoshop_rules` / `autoshop_pitfalls` | 只读 |
| 查梯形图 11 大类指令写法与引脚 | `autoshop_doc`（`name="08-梯形图指令调用速查.md"`） | **写 LD 前必查**（含逻辑/运算/浮点/字符串/时钟/定时器 `DINT`/串口/以太网/OPCUA/MC 轴控/`CALL_FB`） |
| 查数据类型 / 字节格式 / LiteST 语法 | `autoshop_formats` | 只读，自动返回 `docs/04` + `docs/05` |
| 关态新建 Easy/H5U 工程 | `autoshop_newproject` | `confirm=true, open_approved=true` |
| 保存并关闭 AutoShop | `autoshop_close` | `confirm=true`（铁律 G3，绝不跳过保存） |
| 关态批量写节点/表/实例/软元件/ST/LD | `autoshop_closedgen` | `dry=true` 预检 → `confirm=true` 正式写 |
| 离线回读 ST/LD/FB/FC/软元件/实例 | `autoshop_readbody` | 只读 |
| 打开工程并 F7 编译判错 | `autoshop_compile` | 必须先问用户，`confirm=true, user_approved=true` |
| 执行包内高级驱动（如界面打开节点/导表） | `autoshop_exec` | 极少需要，普通任务不必用 |

---

## 五、遇到编译报错怎么修（铁律 G7）

1. 汇川编译器是**停止式**，一轮往往只报第一类错。
2. 看到 `COMPILE-RESULT: FAILED` 后：**不要跳过确认直接改！** 把报错整理给用户，用户确认方案后：
   - 调 `autoshop_close`（先保存并关闭工程）；
   - 调 `autoshop_closedgen` 修复对应文件；
   - 回到 W3 问用户同意，再调 `autoshop_compile` 重编，直到 `errors=0`。
3. ST 常见语法避坑：
   - 布尔值赋值用 `TRUE` / `FALSE`（不要写 `OFF`/`ON`）；
   - FB/SBR 里引用全局变量加 `::`；
   - 不要写空语句 `;`；类型转换用 `INT_TO_REAL`（不用 `DINT_TO_REAL`）；不要用保留字（如 `HoldTime`）当变量名。
