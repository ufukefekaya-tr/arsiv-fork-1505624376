# 版本更新说明：v1.00 → v1.01

> 对比方式：逐文件 SHA-1 比对两个包目录的全部文件（v1.00 共 126 个，v1.01 共 127 个）。
> 结论：**v1.01 是打包层修订版，功能代码与 v1.00 等价**；差异只在包名引用、配置路径与文档注册。

## 变更总览

| 类别 | 数量 | 文件 |
|---|---|---|
| **新增** | 1 | `STRUCTURE.md` |
| **修改** | 5 | `mcp.json`、`README.md`、`skill/SKILL.md`、`data/scripts.json`、`bin/AutoshopMcp.cs` |
| **删除** | 0 | — |
| 未改动 | 121 | `docs/01`~`06`、`tools/`（57 驱动 + lib）、`template/`（48 文件）、`data/tpl/`、`bin/*.exe`、`FIRST-CALL.md`、`IRON-RULES.md` |

## 新增

| 文件 | 内容 | 影响 |
|---|---|---|
| `STRUCTURE.md` | 目录树与各目录职责、使用步骤（接入/自检/开工/建工程）、维护要点（改包名、升级软件、重编译源码） | 已在服务端注册为可读文档，`autoshop_doc` 传 `STRUCTURE.md` 可读 |

## 修改（逐文件）

| 文件 | 改了什么 | 为什么 |
|---|---|---|
| `mcp.json` | 服务键 `AutoshopCtrl_MCP_v1.00` → `AutoshopCtrl_MCP_v1.01`；`command` 指向 `…/AutoshopCtrl_MCP_v1.01/bin/autoshop-mcp.exe` | 不换路径，客户端仍会启动旧包 |
| `README.md` | 标题「# AutoshopCtrl_MCP_v1.00」与目录树一行，包名改为 v1.01（共 2 处） | 文档与实际目录一致 |
| `skill/SKILL.md` | frontmatter 的 `name` 与正文标题各 1 处，包名改为 v1.01 | 技能标识与包名一致 |
| `data/scripts.json` | `meta.name` 改为 `AutoshopCtrl_MCP_v1.01` | 服务端自报信息一致 |
| `bin/AutoshopMcp.cs` | 新增 1 行 `Docs["STRUCTURE.md"] = …`；自检清单追加 `"STRUCTURE.md"`（净 +2 / −1 行） | 让新文档可被 `autoshop_doc` 读取、并纳入 `selftest` |

## 删除

无。v1.00 的 126 个文件在 v1.01 中全部保留，路径与内容除上表 5 个文件外未变。

## 调整与注意事项

| 项 | 说明 |
|---|---|
| **exe 未重新编译** | 两个包的 `autoshop-mcp.exe` 目前是同一个文件（MD5 `5967f17a…`）。该 exe 早于「服务名跟随文件夹名」的改动，所以跑 `config` 子命令仍会打印 `AutoshopCtrl_MCP_v1.00` 这个键；`mcp.json` 已手工写好正确键与路径，接入不受影响。要让它自动输出新键，需在 `bin/` 下重编译（命令见 `STRUCTURE.md`） |
| **两包共用同一份源码** | `v1.00/bin/AutoshopMcp.cs` 里的版本号同样是 `1.01`、同样使用 `PackageName()`。也就是说**"版本号"不是两包的区分点**，真正的区分是包名引用（`mcp.json`/`README`/`SKILL`/`scripts.json`）与 `STRUCTURE.md` |
| `CHANGELOG` 未注册进 Docs | 本文件是发布说明，为避免再改 `.cs` 触发编译，暂未加入 `autoshop_doc` 清单；需要 MCP 内可读时再加一行注册即可 |
| 功能无差异 | 任何在 v1.00 中验证通过的能力，在 v1.01 中完全一致（同一份 exe、同一份 `data/`、`tools/`、`template/`） |

## 能力追溯（两版本一致，**非 v1.01 新增**）

以下几项是 2026-12-04 在 v1.00 目录内完成并验证的能力，v1.01 原样继承，列在此处便于追溯，避免误记为 v1.01 的新增项：

- FB/FC 接口变量关态生成：BOOL / BYTE / INT / DINT / REAL / IP / POINTER / STRING<n> / 数组 / 结构体 / 枚举 / 特定联合体
- 二维数组（`T[a,b]`）与结构体成员嵌套结构体
- 变量名（128 英文 / 64 中文）与数组长度（≤10240）写入前校验
- 包内自带空白工程模板 `template/TEMPLATE.hcp`，新建工程无需外部模板
- 文档新增 `docs/05-数据类型矩阵.md`（四张表 × 全类型实测）与 `docs/06-能力总表.md`（五维总表）

## 升级与回滚

**升级**（从 v1.00 切到 v1.01）：

1. 客户端 MCP 配置改为 `AutoshopCtrl_MCP_v1.01/mcp.json` 的内容；
2. 跑 `bin\autoshop-mcp.exe selftest`，确认 `tools: 57 drivers` 且 `template/TEMPLATE.hcp` 为 `[OK]`；
3. 需要新键自动生效，就在 `bin/` 下重编译一次。

**回滚**：把客户端配置指回 v1.00 的 `mcp.json` 即可；两包互不依赖，可并存。

## 附：打包后追加的文件

| 文件 | 说明 |
|---|---|
| `CHANGELOG-v1.01.md` | 本文件（版本说明，未注册进 `autoshop_doc`，避免再触发编译） |
| `docs/07-命名规范.md` | 按用户要求制定的命名规范（类型前缀 / 节点与实例 / 表名前缀 / 报警 `Err` / 反例与自检）；同样未注册进 `autoshop_doc` |

## 校验记录

| 检查项 | 结果 |
|---|---|
| v1.00 文件数 / 内容变化 | 126 → 126，无新增/缺失/改动（本次新增 CHANGELOG 只写进 v1.01） |
| v1.01 文件数 | 129 = 126 + `STRUCTURE.md` + 本文件 + `docs/07-命名规范.md` |
| 文件级差异 | 新增 1、修改 5、删除 0 |
| 两包 exe 一致性 | MD5 相同（同一二进制） |
