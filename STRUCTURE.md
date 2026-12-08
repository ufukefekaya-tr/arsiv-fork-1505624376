# AutoshopCtrl_MCP v1.01 · 目录结构

> 一个自包含的 AutoShop MCP 服务端：单个 exe（stdio），配数据、驱动脚本与文档，**不依赖外部工程或第三方库**。
> 适用版本：AutoShop V4.11.0.5（容器 6.0/6.1）。

## 目录树

```
AutoshopCtrl_MCP_v1.01/
├─ mcp.json                   MCP 接入配置（stdio，单 exe；路径为本机绝对路径）
├─ README.md                  主文档：边界表（哪些能做/不能做）、工具说明、工作流 W0~W4
├─ FIRST-CALL.md              开工页：探测、判据、工具速查、环境依赖
├─ IRON-RULES.md              19 条铁律全文（含解禁条件）
│
├─ bin/                       ★ 可执行与服务端源码
│   ├─ autoshop-mcp.exe       MCP 服务端（含 selftest / config / list / closedgen / readbody 子命令）
│   ├─ AutoshopMcp.cs         服务端源码（可用系统自带 csc 重编译，无需 SDK）
│   ├─ autoshopctl.exe        消息级控制 CLI（status / dialogs / cmd / …）
│   └─ AutoShopCtl.cs         控制 CLI 源码
│
├─ data/                      ★ 唯一数据源
│   ├─ scripts.json           22 条目 + 6 分类 + 标准工作流 + 19 条铁律
│   └─ tpl/                   程序块骨架：st-empty.ST / fb-empty.FB / fc-empty.FC
│                             （.FB 骨架必须与当前软件版本一致，否则接口会读空）
├─ docs/
│   ├─ 01-脚本总表.md         实测快照：57 个驱动的速查索引与分类明细
│   ├─ 02-操作雷点.md         实测快照：逐脚本五维雷点
│   ├─ 03-执行顺序.md         工作流细则与门禁顺序
│   ├─ 04-格式与类型码速查.md  .hcp/.gvt/.stru/.FB/.FC 格式、类型码、LiteST 语法
│   ├─ 05-数据类型矩阵.md     四张表（结构体/变量表/FB/FC）可用的全部数据类型与实测证据
│   ├─ 06-能力总表.md         五维总表：功能模块 / 具体功能 / 工具 / 实现方式 / 雷点
│   └─ 07-命名规范.md         数据类型前缀、节点/实例/表命名、报警规则、反例与自检
│
├─ skill/
│   └─ SKILL.md               Skill 入口（供 AI 客户端加载的技能描述）
│
├─ template/                  ★ 空白工程模板（48 文件，TEMPLATE.hcp）
│                             `autoshop_newproject` 不带模板参数时默认用它
└─ tools/                     57 个 PowerShell 驱动（消息级 + 磁盘读取器）
    └─ lib/                   库类型字典（磁盘读取器展开库 FB 成员用）
```

## 使用步骤

1. **接入**：把 `mcp.json` 合并到客户端的 MCP 配置（或直接跑 `bin\autoshop-mcp.exe config --write` 重新生成，路径随本机走）。
2. **自检**：`bin\autoshop-mcp.exe selftest` —— 应看到 `tools: 57 drivers` 且全部 `[OK]`（含 `template/TEMPLATE.hcp`）。
3. **开工**：先调 `autoshop_first_call` / `autoshop_flow` 确认状态，再按 W0~W4 走。
4. **新建工程**：`autoshop_newproject`（默认用本包 `template/`，无需外部模板）。

## 维护要点

- **改名**：包内服务器名与 `mcp.json` 的键都取自文件夹名（源码里 `PackageName()`），改文件夹名后重跑 `config --write` 即可。
- **升级软件**：`.hcp/.gvt/.FB/.FC` 的容器版本或骨架可能变化，升级后先跑 `selftest` + 一个空白工程的端到端验证，再动真实工程。
- **源码与 exe 的一致性**：`bin/AutoshopMcp.cs` 改了必须重编译，否则 exe 仍是旧逻辑：
  ```powershell
  cd bin
  C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /target:exe /out:autoshop-mcp.exe AutoshopMcp.cs
  ```

## 本版（1.01）相对 1.00 的变更

| 项 | 内容 |
|---|---|
| 包名 | `AutoshopCtrl_MCP_v1.00` → `AutoshopCtrl_MCP_v1.01`，包内引用、`mcp.json` 键同步改名 |
| 服务端标识 | `serverInfo.name` 改为跟随文件夹名，`version` 改为 `1.01`（避免再改名时不一致） |
| `config` 输出 | 生成的 `mcp.json` 服务键改为跟随文件夹名 |
| 文档 | 新增 `docs/06-能力总表.md`；`docs/04` FC 布局修正、`docs/05` 补齐二维数组/嵌套结构体/POINTER/联合体与上限 |
| 生成能力 | 支持二维数组、结构体嵌套结构体、POINTER、特定联合体；变量名与数组长度上限写入前校验 |
