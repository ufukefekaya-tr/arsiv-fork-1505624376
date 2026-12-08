// AutoshopMcp.cs -- self-contained MCP server for AutoShop V4.11.0.5 / Easy522 (H6UA16).
// No Python, no third-party runtime: builds with the csc.exe shipped in every Win10/Win11
// (.NET Framework 4.x) and runs on the built-in .NET Framework.
//
// build (from package root):
//   %WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /target:exe /out:bin\autoshop-mcp.exe bin\AutoshopMcp.cs
//
// run:
//   autoshop-mcp.exe            stdio MCP server (newline-delimited JSON-RPC 2.0)
//   autoshop-mcp.exe selftest   bundle integrity check
//   autoshop-mcp.exe list       list bundled drivers
//
// The package root is derived from the exe location (bin\..), so no cwd support is needed
// from the MCP client. Query tools are read-only; execution tools (autoshop_exec / newproject /
// closedgen / close / compile) require confirm=true and only run whitelisted bundled drivers.
// Standard workflow (autoshop_flow): W0 project -> W1 save+close if open -> W2 closed-state
// generation -> W3 ask the user before opening AutoShop -> W4 compile, judge, save (keep open on
// success; on failure save+close after the user confirms, fix, and loop back to W2).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Web.Script.Serialization;

class AutoshopMcp
{
    static string Root;
    static Dictionary<string, object> Data;
    static JavaScriptSerializer J = new JavaScriptSerializer { MaxJsonLength = int.MaxValue, RecursionLimit = 256 };
    static Dictionary<string, string> Docs = new Dictionary<string, string>();

    // Standard workflow: closed-state generation first, ONE UI window for compile (see autoshop_flow).
    const string FlowSteps =
        "W0 首次调用：询问用户是【自行新建工程】（等用户建好并关闭 AutoShop 后告知目录）还是【由 agent 新建工程】" +
        "（取得名称、保存父目录和 PLC 型号——只允许 Easy 系列与 H5U 系列，默认 Easy522，严禁 H3U/H2U——并取得用户允许后续打开 AutoShop 的确认后，调 autoshop_newproject）；\n" +
        "W1 若 AutoShop 正在运行：先调 autoshop_close（内部先保存、再关闭、后复核），不得直接写盘；\n" +
        "W2 关态生成：用 autoshop_closedgen 一次完成建节点（ST/LD/LD-FB/LD-FC）、结构体、枚举、变量表（首行必为基本类型）、功能块实例、软元件表、ST/LD 正文，再用 autoshop_readbody 离线回读核验；\n" +
        "W3 告知用户『内容已完成，需要打开工程进行编译』并等待用户确认——未确认不得打开 AutoShop、不得编译；\n" +
        "W4 用户确认后调 autoshop_compile（confirm=true + user_approved=true），工具自动打开→F7编译→回读判定：\n" +
        "   FAILED → 告知错误，待用户确认修改方案后调 autoshop_close 再修改，回到 W2；\n" +
        "   SUCCESS → 已自动保存并保持工程打开，提示工作完成。";

    static readonly string Instructions =
        "AutoshopCtrl_MCP 是汇川 AutoShop V4.11.0.5（仅允许 Easy 系列与 H5U 系列）小型 PLC 工程自动化 MCP 能力包，自包含、无需 Python。" +
        "首次接手请先调 autoshop_first_call（内含可直接照抄的 JSON 模板）与 autoshop_flow；写梯形图指令前请先调 autoshop_doc(name='08-梯形图指令调用速查.md') 查 11 大类实测指令写法（严禁瞎猜指令名或引脚顺序）。\n" +
        "标准工作流 W0~W4：\n" + FlowSteps + "\n" +
        "必守红线：\n" +
        "1) 机型限制：autoshop_newproject 只允许 Easy 系列和 H5U 系列，严禁 H3U/H2U 等；\n" +
        "2) 命名硬规（详见工程内 NamingConvention.md 或 docs/07-命名规范.md）：报警变量前缀用 Err（绝不用 x/xErr）；数组变量前缀按原元素数据类型写（布尔数组用 x，绝不用 a/arr）；autoshop_closedgen 建 SBR 子程序 name 必须以 SBR_ 开头（如 SBR_Dev00_Servo），建 INT 中断 name 必须以 INT_ 开头（如 INT_001）；\n" +
        "3) 关态写盘：写盘前 AutoShop 必须关闭（先走 autoshop_close）；gvl[0] 首行必须是基本类型（BOOL/INT/DINT/REAL/IP/BYTE）；ST 正文在 FB/SBR 内引用全局变量须加 ::；\n" +
        "4) LD 调用功能块（FB）的 En 规则：AutoShop 中梯形图调用 FB 块的使能引脚固定为 En（对应输出 ENO），由功能块左侧触点能流直接驱动（如 LD M8000 / LD xEnable）；调用自定义 FB 必须用 op='CALL_FB' 并传 fb（FB 类型名）与 inst（实例名），nin/nout/vals/pins 只列自定义 VAR_INPUT/VAR_OUTPUT 接口，严禁把 En/ENO 写进 vals/pins 或在 FB interface 中重复声明；\n" +
        "5) 安全门禁：绝不直启 AutoShop.exe；编译前必须先问用户再调 autoshop_compile（confirm=true, user_approved=true）。";

    // ---------------------------------------------------------------- helpers
    static Dictionary<string, object> Obj(params object[] kv)
    {
        var d = new Dictionary<string, object>();
        for (int i = 0; i + 1 < kv.Length; i += 2) d[(string)kv[i]] = kv[i + 1];
        return d;
    }
    static List<object> Arr(params object[] items) { return new List<object>(items); }
    static string S(object o) { return o == null ? "" : o.ToString(); }
    static Dictionary<string, object> D(object o) { return o as Dictionary<string, object>; }
    static List<object> L(object o)
    {
        var l = o as List<object>;
        if (l != null) return l;
        var en = o as System.Collections.IEnumerable;
        if (en == null || o is string) return null;
        var r = new List<object>();
        foreach (var x in en) r.Add(x);
        return r;
    }
    static object Get(Dictionary<string, object> d, string k)
    { object v; return d != null && d.TryGetValue(k, out v) ? v : null; }
    static string Join(List<object> items, string sep)
    {
        var sb = new StringBuilder();
        if (items != null) foreach (var x in items) { if (sb.Length > 0) sb.Append(sep); sb.Append(S(x)); }
        return sb.ToString();
    }
    static string Pipe(string s) { return S(s).Replace("|", "\\|"); }

    // ---------------------------------------------------------------- workflow state helpers
    static int AutoShopCount()
    {
        try { return Process.GetProcessesByName("AutoShop").Length; } catch { return 0; }
    }

    // exactly one .hcp must live in a project dir; returns full path or null (err set)
    static string OneHcp(string projectDir, out string err)
    {
        err = null;
        if (string.IsNullOrEmpty(projectDir) || !Directory.Exists(projectDir)) { err = "工程目录不存在：" + projectDir; return null; }
        var hs = new List<string>();
        foreach (var f in Directory.GetFiles(projectDir))
            if (string.Equals(Path.GetExtension(f), ".hcp", StringComparison.OrdinalIgnoreCase)) hs.Add(f);
        if (hs.Count != 1) { err = "工程目录应恰好含一个 .hcp，实际 " + hs.Count + " 个：" + projectDir; return null; }
        return hs[0];
    }

    static string NormPath(string p)
    {
        try { return Path.GetFullPath(p).TrimEnd('\\').ToLowerInvariant(); } catch { return (p ?? "").TrimEnd('\\').ToLowerInvariant(); }
    }

    // autoshopctl status reports the open project as its DIRECTORY (e.g. ...\proj), so an open
    // project matches a target when it equals either the project dir or its .hcp file.
    static bool SameProject(string openPath, string hcp, string projectDir)
    {
        if (string.IsNullOrEmpty(openPath) || openPath == "<none>") return false;
        string o = NormPath(openPath);
        return o == NormPath(hcp) || o == NormPath(projectDir) || o == NormPath(Path.GetDirectoryName(hcp));
    }

    // read-only probe of the running instance: autoshopctl status / dialogs (null when not running)
    static Dictionary<string, string> CtlStatus()
    {
        var d = new Dictionary<string, string>();
        try
        {
            var r = Run("autoshopctl.exe", new List<string> { "status" }, 30);
            if (S(Get(r, "exit_code")) != "0") return null;
            foreach (var ln in S(Get(r, "stdout")).Split('\n'))
            {
                int k = ln.IndexOf('=');
                if (k > 0) d[ln.Substring(0, k).Trim()] = ln.Substring(k + 1).Trim();
            }
        }
        catch { return null; }
        return d.Count == 0 ? null : d;
    }

    static List<string> CtlDialogs()
    {
        var list = new List<string>();
        try
        {
            var r = Run("autoshopctl.exe", new List<string> { "dialogs" }, 30);
            foreach (var ln in S(Get(r, "stdout")).Split('\n'))
                if (ln.Trim().Length > 0) list.Add(ln.Trim());
        }
        catch { }
        return list;
    }

    // next-step guidance for the standard workflow, derived from live state
    static string FlowNext(string projectDir, int n, string openProject, List<string> dialogs)
    {
        if (n > 1) return "检测到 " + n + " 个 AutoShop 实例：请用户手动处理到只剩一个（或全部关闭），再继续 W1。";
        if (n == 1)
        {
            if (dialogs.Count > 0)
                return "工程处于打开状态且有 " + dialogs.Count + " 条弹窗记录：弹窗期间消息注入失效（G6）。先用 autoshop_exec click_btn.ps1 清理（不认识的框只取消），再 autoshop_close。";
            string who = openProject ?? "(未能读取)";
            return "工程处于打开状态：" + who + "。按规则先调 autoshop_close（内部先保存、再关闭、后复核），完成后才可关态生成（W2）。";
        }
        if (dialogs.Count > 0) return "AutoShop 未运行但存在残留弹窗记录，请先人工确认后继续。";
        if (string.IsNullOrEmpty(projectDir)) return "AutoShop 未运行。W0：先确认工程——询问用户是自行新建工程，还是由 agent 新建（需用户允许打开 AutoShop 的确认）；已有工程则向用户索取 .hcp 或工程目录。";
        string err;
        string hcp = OneHcp(projectDir, out err);
        if (hcp == null) return "AutoShop 未运行，但" + err + "。请与用户核对路径（W0）。";
        return "AutoShop 未运行，工程已处于关闭态：" + projectDir + "。可执行 W2：autoshop_closedgen 关态生成（建议先 dry=true 预检），完成后进入 W3（提示用户并等待编译确认）。";
    }

    static string ReadDoc(string name)
    {
        string path;
        if (!Docs.TryGetValue(name, out path) || !File.Exists(path)) return null;
        return File.ReadAllText(path, Encoding.UTF8);
    }

    static string CatName(string cid)
    {
        foreach (var c in L(Get(Data, "categories")))
        {
            var d = D(c);
            if (S(Get(d, "id")) == cid) return S(Get(d, "name"));
        }
        return cid;
    }

    // ---------------------------------------------------------------- bundle / execution
    static List<string> Bundled(string folder, string ext)
    {
        var list = new List<string>();
        string dir = Path.Combine(Root, folder);
        if (Directory.Exists(dir))
            foreach (var f in Directory.GetFiles(dir))
                if (string.Equals(Path.GetExtension(f), ext, StringComparison.OrdinalIgnoreCase))
                    list.Add(Path.GetFileName(f));
        list.Sort(StringComparer.OrdinalIgnoreCase);
        return list;
    }

    static string Resolve(string script)
    {
        if (string.IsNullOrEmpty(script) || script.IndexOfAny(new[] { '/', '\\', ':' }) >= 0
            || script != Path.GetFileName(script))
            throw new ArgumentException("script must be a bare file name (no path): " + script);
        foreach (var folder in new[] { "tools", "bin" })
        {
            string p = Path.Combine(Root, folder, script);
            if (File.Exists(p)) return p;
        }
        throw new ArgumentException("script is not bundled in this package: " + script);
    }

    static string Decode(byte[] b)
    {
        if (b == null || b.Length == 0) return "";
        try { return new UTF8Encoding(false, true).GetString(b); }
        catch (DecoderFallbackException) { return Encoding.GetEncoding(936).GetString(b); }
    }

    static Dictionary<string, object> Run(string script, List<object> args, int timeoutSec)
    {
        string path = Resolve(script);
        string ext = Path.GetExtension(path).ToLowerInvariant();
        string exe; var argv = new List<string>();
        if (ext == ".ps1")
        {
            exe = Path.Combine(Environment.GetEnvironmentVariable("SystemRoot") ?? @"C:\Windows",
                @"System32\WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(exe)) exe = "powershell.exe";
            argv.AddRange(new[] { "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", path });
        }
        else if (ext == ".exe") exe = path;
        else throw new ArgumentException("unsupported driver type: " + path);
        if (args != null) foreach (var a in args) argv.Add(S(a));

        var psi = new ProcessStartInfo
        {
            FileName = exe,
            Arguments = BuildCommandLine(argv),
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true,
            WorkingDirectory = Root
        };
        var sbOut = new StringBuilder(); var sbErr = new StringBuilder();
        using (var p = new Process())
        {
            p.StartInfo = psi;
            p.OutputDataReceived += (s, e) => { if (e.Data != null) lock (sbOut) sbOut.AppendLine(e.Data); };
            p.ErrorDataReceived += (s, e) => { if (e.Data != null) lock (sbErr) sbErr.AppendLine(e.Data); };
            p.Start();
            p.BeginOutputReadLine();
            p.BeginErrorReadLine();
            if (!p.WaitForExit(timeoutSec * 1000))
            {
                try { p.Kill(); } catch { }
                return Obj("script", script, "path", path, "exit_code", -1,
                           "stdout", "", "stderr", "timeout after " + timeoutSec + " s");
            }
            p.WaitForExit(); // flush async readers
            return Obj("script", script, "path", path, "exit_code", p.ExitCode,
                       "stdout", sbOut.ToString(), "stderr", sbErr.ToString());
        }
    }

    // convenience overload: callers that build argv from strings only
    static Dictionary<string, object> Run(string script, List<string> args, int timeoutSec)
    {
        var lo = args == null ? null : new List<object>();
        if (args != null) foreach (var a in args) lo.Add(a);
        return Run(script, lo, timeoutSec);
    }

    // Windows argv quoting (CommandLineToArgvW rules) -- never goes through a shell.
    static string BuildCommandLine(List<string> argv)
    {
        var sb = new StringBuilder();
        foreach (var a in argv)
        {
            if (sb.Length > 0) sb.Append(' ');
            if (a.Length > 0 && a.IndexOfAny(new[] { ' ', '\t', '"', '\\' }) < 0) { sb.Append(a); continue; }
            sb.Append('"');
            int backslashes = 0;
            foreach (char c in a)
            {
                if (c == '\\') { backslashes++; continue; }
                if (c == '"') { sb.Append('\\', backslashes * 2 + 1); sb.Append('"'); }
                else { if (backslashes > 0) { sb.Append('\\', backslashes); backslashes = 0; } sb.Append(c); }
            }
            sb.Append('\\', backslashes * 2);
            sb.Append('"');
        }
        return sb.ToString();
    }

    // ---------------------------------------------------------------- tool output formatting
    static string FmtScript(Dictionary<string, object> s, bool full)
    {
        var sb = new StringBuilder();
        sb.AppendFormat("### {0}  [{1} / {2} / {3}]\n", S(Get(s, "id")), CatName(S(Get(s, "category"))),
            S(Get(s, "usage")), Join(L(Get(s, "order")), ", "));
        if (!full)
        {
            sb.AppendFormat("- 用途：{0}\n- 包内：{1}\n", S(Get(s, "purpose")), S(Get(s, "bundled_path")));
            return sb.ToString();
        }
        sb.AppendFormat("- 包内路径：`{0}`（已随包收录）\n", S(Get(s, "bundled_path")));
        sb.AppendFormat("- 用途：{0}\n", S(Get(s, "purpose")));
        sb.AppendFormat("- 调用场景：{0}\n", S(Get(s, "scenario")));
        sb.Append("- 关键步骤：\n");
        int i = 1;
        foreach (var x in L(Get(s, "steps")) ?? new List<object>()) sb.AppendFormat("  {0}. {1}\n", i++, S(x));
        sb.Append("- 参数：\n");
        foreach (var pp in L(Get(s, "params")) ?? new List<object>())
        {
            var p = D(pp);
            sb.AppendFormat("  - `{0}`（{1}）：{2}\n", S(Get(p, "name")),
                Get(p, "required") is bool && (bool)Get(p, "required") ? "必填" : "可选", S(Get(p, "desc")));
        }
        sb.AppendFormat("- 依赖：{0}\n", Join(L(Get(s, "deps")), "、"));
        sb.AppendFormat("- 返回/退出码：{0}\n", S(Get(s, "exit_codes")));
        sb.AppendFormat("- 实测证据：{0}\n", S(Get(s, "evidence")));
        return sb.ToString();
    }

    static string FmtPitfalls(Dictionary<string, object> s)
    {
        var p = D(Get(s, "pitfalls"));
        var sb = new StringBuilder();
        sb.AppendFormat("### {0}\n\n**前置条件**\n", S(Get(s, "id")));
        foreach (var x in L(Get(p, "prerequisites")) ?? new List<object>()) sb.AppendFormat("- {0}\n", S(x));
        sb.Append("\n**易错步骤**\n");
        foreach (var x in L(Get(p, "error_prone")) ?? new List<object>()) sb.AppendFormat("- {0}\n", S(x));
        sb.Append("\n**环境与权限依赖**\n");
        foreach (var x in L(Get(p, "env_perms")) ?? new List<object>()) sb.AppendFormat("- {0}\n", S(x));
        sb.AppendFormat("\n**失败影响**：{0}\n\n**规避建议**\n", S(Get(p, "failure_impact")));
        foreach (var x in L(Get(p, "mitigations")) ?? new List<object>()) sb.AppendFormat("- {0}\n", S(x));
        return sb.ToString();
    }

    // ---------------------------------------------------------------- tools
    static List<object> ToolList()
    {
        Func<string, string, Dictionary<string, object>, Dictionary<string, object>> t =
            (name, desc, schema) => Obj("name", name, "description", desc, "inputSchema", schema);
        var empty = Obj("type", "object", "properties", Obj());
        return Arr(
            t("autoshop_rules", "返回 19 条全局铁律与应避免的做法全文", empty),
            t("autoshop_flow", "标准工作流（W0~W4，关态生成为主）与当前实时状态：AutoShop 是否运行、打开的是哪个工程、有无弹窗，并给出下一步该做什么、哪一步必须先征得用户确认。只读，每次进入下一步前调用",
                Obj("type", "object", "properties", Obj(
                    "projectDir", Obj("type", "string", "description", "目标工程目录（可选）；提供后会核对其 .hcp 是否唯一存在"),
                    "probe", Obj("type", "boolean", "description", "true（默认）=AutoShop 运行时读取其状态与弹窗；false=只返回流程不探测")))),
            t("autoshop_first_call", "返回开工页：探测、判据、工具速查、环境依赖", empty),
            t("autoshop_scripts", "列出已收录脚本。传 name 返回该脚本全字段；也可按 category / usage 过滤",
                Obj("type", "object", "properties", Obj(
                    "name", Obj("type", "string", "description", "脚本名，支持子串匹配"),
                    "category", Obj("type", "string", "description", "分类 id 或中文名，子串匹配"),
                    "usage", Obj("type", "string", "description", "使用方式，子串匹配，如 直接执行 / 间接调用")))),
            t("autoshop_pitfalls", "返回指定脚本的五维雷点；不传 name 则返回全局铁律表",
                Obj("type", "object", "properties", Obj(
                    "name", Obj("type", "string", "description", "脚本名，支持子串匹配")))),
            t("autoshop_pipeline", "返回标准工作流 W0~W4 各阶段、门禁，以及进入每个阶段前必须向用户取得的确认（旧开态流水线仅作兜底）", empty),
            t("autoshop_formats", "返回 .hcp/.gvt/.stru/.FB/.FC/.fbi/.hcpp 格式、类型码与 LiteST 语法速查", empty),
            t("autoshop_doc", "按文件名返回任一文档原文",
                Obj("type", "object", "properties", Obj(
                    "name", Obj("type", "string", "description", "文档文件名，如 01-脚本总表.md")),
                    "required", Arr("name"))),
            t("autoshop_bundle", "列出包内已收录的驱动脚本（tools/bin）与自检入口，确认无需外部依赖", empty),
            t("autoshop_exec", "执行包内白名单驱动脚本。必须显式 confirm=true；会真正驱动 AutoShop，需用户授权",
                Obj("type", "object", "properties", Obj(
                    "script", Obj("type", "string", "description", "裸文件名，如 open-project-safe.ps1"),
                    "args", Obj("type", "array", "items", Obj("type", "string"),
                        "description", "按位置传给脚本的参数列表"),
                    "confirm", Obj("type", "boolean", "description", "必须为 true 才执行；否则只返回安全提示"),
                    "timeout", Obj("type", "integer", "description", "超时秒数，默认 120")),
                    "required", Arr("script", "confirm"))),
            t("autoshop_closedgen", "W2 关态批量生成（要求 AutoShop 已完全关闭）。一次性支持：① nodes 注册节点（kind=sbr|int|fb|fc|sbr_ld|int_ld|fb_ld|fc_ld|gvl 或 lang='ld'）；② structs/enums 结构体与枚举；③ gvls 多全局变量表（新建或覆盖任意多个 .gvt，支持中英文表名，不存在自动注册到 .hcp）与 gvl（默认单表，首行均须为基本类型 BOOL/INT/DINT/REAL/IP/BYTE）；④ fb_instances 功能块实例表（功能块实例.fbi，支持 replace/merge）；⑤ soft_elems 软元件表 VarList.gdt 与 soft_elem_bits 位注释表 ElemBitComm.gdtx（支持 replace/merge）；⑥ bodies 写 ST 正文（.ST/.FB/.FC）；⑦ ld_bodies 写梯形图正文（.LD/.FB/.FC，支持 CLDBlock 多引脚块与 items/branches）。重要约束：kind=sbr/sbr_ld 的 name 必须以 SBR_ 开头（如 SBR_Dev00_Servo）；kind=int/int_ld 的 name 必须以 INT_ 开头（如 INT_001）。必须 confirm=true（dry=true 可省略）。",
                Obj("type", "object", "properties", Obj(
                    "projectDir", Obj("type", "string", "description", "工程目录绝对路径（含唯一 .hcp 与 .gvt；也可传 .hcp 路径）"),
                    "spec", Obj("type", "object", "properties", Obj(), "additionalProperties", true, "description",
                        "{structs:[{name:'ST_X',members:[{name:'xRun',type:'BOOL',type_name:'',comment:''}]}], enums:[{name:'EN_X',members:[{name:'IDLE',value:'0'}]}], gvls:[{name:'GVL_Axis',vars:[{name:'xAxisEn',type:'BOOL',init:'OFF',retain:false,comment:''}]}], gvl:[{name:'xReady',type:'BOOL',init:'OFF',retain:false,comment:''}], fb_instances:[{name:'fbMotor1',type:'FB_LdStartStop',retain:false,comment:''}], fb_instances_mode:'replace|merge', soft_elems:[{addr:'M0',comment:'运行标志',name:''}], soft_elems_mode:'replace|merge', soft_elem_bits:[{bit:'D0.0',comment:'Bit0',word:'D0'}], soft_elem_bits_mode:'replace|merge', nodes:[{kind:'sbr|int|fb|fc|sbr_ld|int_ld|fb_ld|fc_ld|gvl',lang:'st|ld',name:'SBR_Dev00_Servo',interface:[{name:'IN_xEn',type:'BOOL',section:'input|output|inout|var',init:'',retain:false,comment:''}]}], bodies:[{file:'SBR_Dev00_Servo.ST',text:'...'}], ld_bodies:[{file:'SBR_LD_01.LD|FB_Ld.FB|FC_Ld.FC',networks:[{comment:'网络注释',items:[{op:'LD',arg:'M8000'},{op:'CALL_FB',fb:'FB_LdStartStop',inst:'fbMotor1',nin:2,nout:2,vals:['M0','M1','M2','M3'],pins:['IN_xStart','IN_xStop','OUT_xRun','OUT_ErrFault']}],branches:[[{op:'LD|LDI|LDP|LDF|INV|MEP|MEF|LD=|OUT|INST|BLOCK|CALL_FB|MOV|...',arg:'M0',name:'TONR',fb:'FB_X',inst:'fb1',nin:2,nout:2,vals:['K1000','M1','M2','D0'],pins:['PT','R','Q','ET'],start_col:0,merge_col:1}]}]]}]}"),
                    "dry", Obj("type", "boolean", "description", "true=只检查不写盘"),
                    "emit", Obj("type", "string", "description", "只输出到该目录不动工程；省略则直接写工程（需 AutoShop 已关闭）"),
                    "confirm", Obj("type", "boolean", "description", "必须 true；dry=true 时可省略"),
                    "now", Obj("type", "string", "description", "记录时间戳，默认当前时间")),
                    "required", Arr("projectDir", "spec"))),
            t("autoshop_readbody", "只读解析工程内容器（.ST/.FB/.FC/.LD/.gdt/.gdtx/.fbi）：ST 自动解密，LD/LD-FB/LD-FC 自动解析网络/图元/多引脚块/连接器，VarList.gdt 解析软元件表，ElemBitComm.gdtx 解析位注释表，功能块实例.fbi 解析功能块实例列表。AutoShop 开态/关态均可安全只读调用。",
                Obj("type", "object", "properties", Obj(
                    "file", Obj("type", "string", "description", "容器文件绝对路径，如 D:\\proj\\MAIN.ST、D:\\proj\\FB_Ld.FB、D:\\proj\\SBR_LD_01.LD、D:\\proj\\VarList.gdt 或 D:\\proj\\ElemBitComm.gdtx")),
                    "required", Arr("file"))),
            t("autoshop_close", "W1 / 编译失败后关闭工程（强制遵循铁律 G3）：查弹窗 → press-save -All 全部保存 → CloseMainWindow → 复核进程归零与 .hcp 大小。绝不跳过保存。必须 confirm=true。",
                Obj("type", "object", "properties", Obj(
                    "projectHcp", Obj("type", "string", "description", "工程 .hcp 文件绝对路径（与 projectDir 二选一）"),
                    "projectDir", Obj("type", "string", "description", "工程目录绝对路径（推荐，目录内须恰好一个 .hcp）"),
                    "waitSec", Obj("type", "integer", "description", "等待进程退出秒数，默认 25"),
                    "confirm", Obj("type", "boolean", "description", "必须 true")),
                    "required", Arr("confirm"))),
            t("autoshop_compile", "W4 打开工程并 F7 编译判定（铁律 G19）。调用前必须先问用户『内容已完成，是否现在打开工程并编译？』获同意后传 confirm=true 且 user_approved=true。返回 COMPILE-RESULT: SUCCESS|FAILED|UNKNOWN。SUCCESS 自动保存并保持打开；FAILED 不保存，须征得用户确认后 autoshop_close 再修改。",
                Obj("type", "object", "properties", Obj(
                    "projectDir", Obj("type", "string", "description", "工程目录绝对路径（内含唯一 .hcp）"),
                    "user_approved", Obj("type", "boolean", "description", "必须 true，且仅在用户明确同意本次打开并编译后传入"),
                    "confirm", Obj("type", "boolean", "description", "必须 true"),
                    "openIfClosed", Obj("type", "boolean", "description", "工程未打开时是否先安全打开，默认 true"),
                    "waitSec", Obj("type", "integer", "description", "编译等待秒数，默认 25")),
                    "required", Arr("projectDir", "confirm", "user_approved"))),
            t("autoshop_newproject", "W0 关态新建工程（全程不启动 AutoShop）。支持按 model 参数创建任意 Easy 系列或 H5U 系列机型（默认 Easy522；严禁非 Easy/H5U 机型如 H3U/H2U）。常用 model：Easy523/Easy522/Easy521/Easy502/Easy501/Easy511-1812TNX/Easy511-2416TN/Easy511-3624TN/Easy320/Easy302/Easy301/Easy321-2416TP/Easy321S-2416TP/H5U/H5U-A16/H5U-A8/H5U-A8S。调用前须先征得用户同意允许后续打开 AutoShop，再传 confirm=true 且 open_approved=true。",
                Obj("type", "object", "properties", Obj(
                    "name", Obj("type", "string", "description", "工程名称（同时作为目录名与 .hcp 文件名，不含路径分隔符）"),
                    "parentDir", Obj("type", "string", "description", "保存父目录绝对路径，工程将创建为 parentDir\\name"),
                    "model", Obj("type", "string", "description", "PLC 型号（可选，默认 Easy522）。只允许 Easy 系列（Easy301/302/320/321*/501/502/511*/521/522/523 或 H6U/H6UA16/H6UA8/H6E/H6EA16/H6EA8/H6EP/H6ES/E321*/E511*）和 H5U 系列（H5U/H5U-A8/H5U-A8S/H5U-A16），其余型号一律拒绝"),
                    "templateDir", Obj("type", "string", "description", "自定义模板工程目录（可选；与 templateHcpp 二选一；默认用包内 template\\）"),
                    "templateHcpp", Obj("type", "string", "description", "自定义模板 .hcpp 归档（可选）"),
                    "open_approved", Obj("type", "boolean", "description", "必须 true：代表用户已明确允许本流程打开 AutoShop"),
                    "confirm", Obj("type", "boolean", "description", "必须 true"),
                    "dry", Obj("type", "boolean", "description", "true=只校验参数与机型，不创建任何文件")),
                    "required", Arr("name", "parentDir", "open_approved", "confirm"))));
    }

    static string CallTool(string name, Dictionary<string, object> args)
    {
        if (name == "autoshop_rules") return ReadDoc("IRON-RULES.md") ?? "IRON-RULES.md 缺失";
        if (name == "autoshop_flow") return FlowReport(S(Get(args, "projectDir")), !(Get(args, "probe") is bool) || (bool)Get(args, "probe"));
        if (name == "autoshop_first_call") return ReadDoc("FIRST-CALL.md") ?? "FIRST-CALL.md 缺失";
        if (name == "autoshop_formats") return (ReadDoc("04-格式与类型码速查.md") ?? "04 文档缺失")
            + "\n\n---\n\n" + (ReadDoc("05-数据类型矩阵.md") ?? "05 文档缺失");
        if (name == "autoshop_doc")
        {
            string key = S(Get(args, "name"));
            string text = ReadDoc(key);
            if (text == null) return "未知文档：" + key + "\n可选：" + string.Join(", ", Docs.Keys);
            return text;
        }
        if (name == "autoshop_bundle")
        {
            var tools = Bundled("tools", ".ps1");
            var bin = Bundled("bin", ".exe");
            var sb = new StringBuilder();
            sb.Append("# 包内驱动脚本（自包含，无需 Python）\n\n");
            sb.AppendFormat("根目录：`{0}`\n\n", Root);
            sb.AppendFormat("- `tools/`：{0} 个 PowerShell 驱动\n", tools.Count);
            sb.AppendFormat("- `bin/`：{0}（消息级控制 + MCP 服务端）\n", string.Join("、", bin));
            sb.Append("\n自检：`autoshop-mcp.exe selftest`；列出全部驱动：`autoshop-mcp.exe list`。\n");
            sb.Append("执行驱动：`autoshop_exec` 工具（需 confirm=true）。\n");
            return sb.ToString();
        }
        if (name == "autoshop_exec")
        {
            string script = S(Get(args, "script"));
            string sl = script.ToLowerInvariant();
            // G19 gate: compile must NOT bypass autoshop_compile's user confirmation.
            if (sl.Contains("press-f7"))
                return "拒绝执行：编译受铁律 G19 保护，不能经 autoshop_exec 触发 press-f7。\n" +
                    "正确流程：1) 先向用户提问\"是否开始编译？\"；2) 用户同意后调用 autoshop_compile（user_approved=true），" +
                    "它会编译并自动回读统计行与 compile-report。";
            // G3 gate: closing must go through autoshop_close (save-first is enforced there).
            if (sl.Contains("safe-close") || sl.Contains("close-autoshop"))
                return "拒绝执行：关闭工程请改用 autoshop_close（机制化铁律 G3：先保存、后关闭、再复核）。";
            // G1 gate: never launch AutoShop.exe directly from the automation shell (corrupts .hcp).
            if (sl == "autoshop-open-project.ps1")
                return "拒绝执行：铁律 G1 禁止从自动化 shell 直接启动 AutoShop.exe。打开工程请用 open-project-safe.ps1（explorer 代发），或在用户同意编译后用 autoshop_compile 自动打开。";
            // G19 gate (cont.): autoshopctl compile is another compile entry point.
            var a0 = L(Get(args, "args"));
            if (sl == "autoshopctl.exe" && a0 != null && a0.Count > 0 && S(a0[0]).ToLowerInvariant() == "compile")
                return "拒绝执行：autoshopctl compile 同属编译入口，受铁律 G19 保护。请在用户同意后调用 autoshop_compile（user_approved=true）。";
            // G9 gate: no real cursor / mouse / keyboard scripts.
            if (sl == "autoshop-set-pane.ps1")
                return "拒绝执行：铁律 G9 禁止真实鼠标键盘脚本（会抢占用户光标）。";
            if (!(Get(args, "confirm") is bool) || !(bool)Get(args, "confirm"))
                return "拒绝执行：必须显式传 confirm=true。\n\n" +
                    "执行型工具会真正驱动 AutoShop，请先确认：\n" +
                    "1) 已读 autoshop_rules / autoshop_first_call；\n" +
                    "2) 已做工程外整目录备份（本工程无 .hcpp 归档）；\n" +
                    "3) 已获用户授权 G2 短暂置顶；\n" +
                    "4) 写盘前 AutoShop 已关闭、关闭前会显式保存。\n\n" +
                    "可用脚本见 autoshop_bundle / autoshop_scripts。";
            Dictionary<string, object> res;
            try
            {
                int timeout = 120;
                object tv = Get(args, "timeout");
                if (tv != null) { int t2; if (int.TryParse(S(tv), out t2) && t2 > 0) timeout = t2; }
                res = Run(script, L(Get(args, "args")), timeout);
            }
            catch (ArgumentException ex) { return "拒绝执行：" + ex.Message; }
            catch (Exception ex) { return "执行失败：" + ex.Message; }
            var sb = new StringBuilder();
            sb.AppendFormat("# 执行结果\n\n- 脚本：`{0}`\n- 路径：`{1}`\n- 退出码：`{2}`\n\n## stdout\n```\n{3}\n```",
                S(Get(res, "script")), S(Get(res, "path")), S(Get(res, "exit_code")),
                S(Get(res, "stdout")).TrimEnd());
            string err = S(Get(res, "stderr")).TrimEnd();
            if (err.Length > 0) sb.AppendFormat("\n\n## stderr\n```\n{0}\n```", err);
            return sb.ToString();
        }
        if (name == "autoshop_readbody")
        {
            string f = S(Get(args, "file"));
            var saved2 = Console.Out;
            try
            {
                var cap2 = new StringWriter();
                Console.SetOut(cap2);
                int rc;
                try { rc = ReadBody(f); } finally { Console.SetOut(saved2); }
                return "readbody exit=" + rc + "\n" + cap2.ToString();
            }
            catch (Exception ex) { Console.SetOut(saved2); return "readbody 失败：" + ex.Message; }
        }
        if (name == "autoshop_closedgen")
        {
            string projDir = S(Get(args, "projectDir")).Trim();
            if (projDir.Length == 0) projDir = S(Get(args, "project")).Trim();
            if (projDir.EndsWith(".hcp", StringComparison.OrdinalIgnoreCase) && File.Exists(projDir))
                projDir = Path.GetDirectoryName(projDir);
            bool dry = Get(args, "dry") is bool && (bool)Get(args, "dry");
            if (!dry && !(Get(args, "confirm") is bool && (bool)Get(args, "confirm")))
                return "拒绝执行：autoshop_closedgen 会写工程文件，必须显式 confirm=true（dry=true 除外）。\n" +
                    "前置要求：1) AutoShop 完全关闭；2) 已做工程外整目录备份；3) 建议先 dry 预检，或 emit 到临时目录审查后再落地。";
            string specFile = Path.Combine(Path.GetTempPath(), "autoshop_spec_" + Guid.NewGuid().ToString("N") + ".json");
            var argv = new List<string> { "closedgen", projDir, specFile };
            if (dry) argv.Add("--dry");
            string emit = S(Get(args, "emit"));
            if (emit.Length > 0) { argv.Add("--emit"); argv.Add(emit); }
            string nowv = S(Get(args, "now"));
            if (nowv.Length > 0) { argv.Add("--now"); argv.Add(nowv); }
            var saved = Console.Out;
            try
            {
                File.WriteAllText(specFile, J.Serialize(Get(args, "spec")), new UTF8Encoding(false));
                var cap = new StringWriter();
                Console.SetOut(cap);
                int rc;
                try { rc = ClosedGen(argv.ToArray()); }
                finally { Console.SetOut(saved); }
                return "closedgen exit=" + rc + "\n" + cap.ToString();
            }
            catch (Exception ex) { Console.SetOut(saved); return "closedgen 失败：" + ex.Message; }
            finally { try { File.Delete(specFile); } catch { } }
        }
        if (name == "autoshop_close")
        {
            if (!(Get(args, "confirm") is bool) || !(bool)Get(args, "confirm"))
                return "拒绝执行：autoshop_close 会保存并关闭工程，必须显式 confirm=true。";
            string hcp = S(Get(args, "projectHcp")).Trim();
            string pdir = S(Get(args, "projectDir")).Trim();
            if (pdir.Length == 0) pdir = S(Get(args, "project")).Trim();
            if (hcp.Length == 0 && pdir.EndsWith(".hcp", StringComparison.OrdinalIgnoreCase))
            {
                hcp = pdir;
                pdir = "";
            }
            if (hcp.Length == 0 && pdir.Length > 0)
            {
                string herr;
                hcp = OneHcp(pdir, out herr);
                if (hcp == null) return "拒绝执行：" + herr;
            }
            if (hcp.Length == 0 && AutoShopCount() > 0)
            {
                var st0 = CtlStatus();
                string op0 = st0 != null && st0.ContainsKey("project") ? st0["project"] : null;
                if (!string.IsNullOrEmpty(op0))
                {
                    if (op0.EndsWith(".hcp", StringComparison.OrdinalIgnoreCase) && File.Exists(op0)) hcp = op0;
                    else if (Directory.Exists(op0)) { string herr; hcp = OneHcp(op0, out herr) ?? ""; }
                }
            }
            if (hcp.Length == 0)
                return "拒绝执行：请传 projectDir（工程目录）或 projectHcp（.hcp 路径）。";
            var argv = new List<string> { "-ProjectHcp", hcp };
            object wv = Get(args, "waitSec");
            if (wv != null) { int t2; if (int.TryParse(S(wv), out t2) && t2 > 0) { argv.Add("-WaitSec"); argv.Add(t2.ToString()); } }
            string outp;
            try
            {
                Dictionary<string, object> res = Run("autoshop-safe-close.ps1", argv, 180);
                outp = "autoshop_close (G3) exit=" + S(Get(res, "exit_code")) + "\n" + S(Get(res, "stdout")).TrimEnd();
                string err = S(Get(res, "stderr")).TrimEnd();
                if (err.Length > 0) outp += "\n[stderr]\n" + err;
                string ec = S(Get(res, "exit_code"));
                if (AutoShopCount() == 0 && (ec == "0"))
                    outp += "\n\n状态：工程已关闭（保存先行，G3）。下一步 W2：可在关态用 autoshop_closedgen 生成/修改内容；完成后进入 W3（提示用户并等待编译确认）。";
                else
                    outp += "\n\n状态：未能确认工程已关闭——不要写盘。按上面的 ABORT 提示处理后重试 autoshop_close。";
            }
            catch (Exception ex) { outp = "autoshop_close 失败：" + ex.Message; }
            return outp;
        }
        if (name == "autoshop_newproject") return NewProject(args);
        if (name == "autoshop_compile")
        {
            bool conf = Get(args, "confirm") is bool && (bool)Get(args, "confirm");
            bool appr = (Get(args, "user_approved") is bool && (bool)Get(args, "user_approved"))
                     || (Get(args, "open_approved") is bool && (bool)Get(args, "open_approved"));
            if (!conf || !appr)
                return "拒绝执行：编译受铁律 G19 保护。必须先向用户说明『内容已完成，需要打开工程编译』并提问，" +
                    "获得明确同意后，再以 confirm=true 且 user_approved=true 重新调用。" +
                    "（本次参数：confirm=" + conf + ", user_approved=" + appr + "）";
            string projDir = S(Get(args, "projectDir")).Trim();
            if (projDir.Length == 0) projDir = S(Get(args, "project")).Trim();
            if (projDir.EndsWith(".hcp", StringComparison.OrdinalIgnoreCase) && File.Exists(projDir))
                projDir = Path.GetDirectoryName(projDir);
            string herr;
            string hcp = OneHcp(projDir, out herr);
            if (hcp == null) return "拒绝执行：" + herr;
            bool openIfClosed = !(Get(args, "openIfClosed") is bool) || (bool)Get(args, "openIfClosed");
            int waitSec = 25;
            object wv = Get(args, "waitSec");
            if (wv != null) { int t2; if (int.TryParse(S(wv), out t2) && t2 > 0) waitSec = t2; }
            var sbk = new StringBuilder();
            string result = "UNKNOWN", next = "";
            try
            {
                // 0) make sure the TARGET project is the one open (G6: no dialogs while injecting messages)
                int n = AutoShopCount();
                if (n > 1) return "拒绝执行：检测到 " + n + " 个 AutoShop 实例，请用户先处理到只剩一个。";
                if (n == 0)
                {
                    if (!openIfClosed) return "拒绝执行：工程未打开。请先征得用户同意打开工程，再以 openIfClosed=true 调用。";
                    sbk.Append("=== open-project-safe ===\n");
                    Dictionary<string, object> r0 = Run("open-project-safe.ps1", new List<string> { "-ProjectHcp", hcp, "-WaitSec", "90" }, 150);
                    sbk.Append(S(Get(r0, "stdout")).TrimEnd()).Append('\n');
                    string e0 = S(Get(r0, "stderr")).TrimEnd(); if (e0.Length > 0) sbk.Append("[stderr] ").Append(e0).Append('\n');
                    if (S(Get(r0, "exit_code")) != "0" || AutoShopCount() != 1)
                        return sbk.Append("\n结果：工程未能打开，未编译。请把上面的输出发给用户，请用户手动打开工程后重试。").ToString();
                }
                var st = CtlStatus();
                string openProj = st != null && st.ContainsKey("project") ? st["project"] : null;
                if (st != null && openProj != null && !SameProject(openProj, hcp, projDir))
                    return "拒绝执行：当前 AutoShop 打开的是另一个工程（" + openProj + "），不是目标 " + hcp +
                           "。请征得用户同意后用 autoshop_close 关闭它，再重新调用。";
                var dl = CtlDialogs();
                if (dl.Count > 0) return "拒绝执行：AutoShop 有弹窗，消息注入会失效（G6）。先用 autoshop_exec click_btn.ps1 清理后重试。\n" + string.Join("\n", dl);
                // 1) compile
                Dictionary<string, object> r1 = Run("autoshop-press-f7.ps1",
                    new List<string> { "-ProjectDir", projDir, "-VerifySec", waitSec.ToString() }, 240);
                sbk.Append("=== F7 (exit=").Append(S(Get(r1, "exit_code"))).Append(") ===\n")
                   .Append(S(Get(r1, "stdout")).TrimEnd());
                // 2) read back
                System.Threading.Thread.Sleep(4000);
                Dictionary<string, object> r2 = Run("autoshop-read-output.ps1", (List<object>)null, 180);
                sbk.Append("\n\n=== read-output ===\n").Append(S(Get(r2, "stdout")).TrimEnd());
                Dictionary<string, object> r3 = Run("autoshop-compile-report.ps1",
                    new List<string> { "-ProjectDir", projDir }, 180);
                sbk.Append("\n\n=== compile-report ===\n").Append(S(Get(r3, "stdout")).TrimEnd());
                string err = S(Get(r1, "stderr")).TrimEnd() + S(Get(r2, "stderr")).TrimEnd();
                if (err.Trim().Length > 0) sbk.Append("\n\n[stderr]\n").Append(err);
                // 3) verdict: pane statistics line is authoritative, .rst report is the file-based cross-check
                string out2 = S(Get(r2, "stdout")), out3 = S(Get(r3, "stdout"));
                var mErr = System.Text.RegularExpressions.Regex.Match(out2, @"errors=(\d+)");
                int paneErr = -1; if (mErr.Success) int.TryParse(mErr.Groups[1].Value, out paneErr);
                bool paneHasErr = out2.Contains("OUTPUT-HAS-ERRORS");
                bool rstHasErr = out3.Contains("VERDICT: COMPILE-ERRORS");
                bool rstNoFresh = out3.Contains("VERDICT: NO-FRESH-ARTIFACT");
                if (paneHasErr || rstHasErr) result = "FAILED";
                else if (paneErr == 0 && out2.Contains("OUTPUT-CLEAN")) result = "SUCCESS";
                else result = "UNKNOWN";
                if (paneErr < 0 && result == "FAILED") sbk.Append("\n注：未能取得统计行 errors=N，失败判据来自错误行/rst。");
                if (rstNoFresh && result == "SUCCESS") sbk.Append("\n注：compile-report 未见新产物，但输出窗格统计行为 0 错误，以统计行为准（G8）。");
                if (result == "UNKNOWN")
                    next = "未能判定编译结果（没有读到统计行，也没有错误报告）。请确认 AutoShop 输出窗格存在并已完成编译，稍后重新调用 autoshop_compile（需用户再次同意）。";
                else if (result == "FAILED")
                    next = "编译失败。请把上面的错误信息整理后告知用户：需要调整程序内容，并请用户确认修改方案。" +
                           "用户确认后：1) autoshop_close（先保存再关闭）；2) autoshop_closedgen 修改错误内容（G7：编译器一轮只报一类错，每轮只修一处再重编）；3) 回到 W3 重新征得编译同意。";
                else
                {
                    // 4) success: save once, keep the project OPEN
                    Dictionary<string, object> r4 = Run("autoshop-msg-press-save.ps1", new List<string> { "-All" }, 120);
                    sbk.Append("\n\n=== press-save -All (exit=").Append(S(Get(r4, "exit_code"))).Append(") ===\n").Append(S(Get(r4, "stdout")).TrimEnd());
                    string e4 = S(Get(r4, "stderr")).TrimEnd(); if (e4.Length > 0) sbk.Append("\n[stderr] ").Append(e4);
                    next = S(Get(r4, "exit_code")) == "0"
                        ? "编译成功，已保存一次，工程保持打开状态。请向用户提示：工作完成。"
                        : "编译成功，但保存步骤返回非 0 退出码——工程仍保持打开，请提示用户在 AutoShop 中手动 Ctrl+S 保存后确认。";
                }
            }
            catch (Exception ex) { sbk.Append("autoshop_compile 失败：" + ex.Message); next = "编译流程异常中断，工程可能仍处于打开状态；请向用户说明后决定是否 autoshop_close。"; }
            return "COMPILE-RESULT: " + result + "\n\n" + sbk + "\n\n下一步：" + next;
        }
        if (name == "autoshop_pipeline")
        {
            var pipe = L(Get(Data, "pipeline"));
            var sb = new StringBuilder();
            sb.AppendFormat("# 执行阶段（共 {0}）\n\n", pipe.Count);
            sb.Append("当前为标准工作流 W0~W4（关态生成为主，界面窗口期只留给编译）；实时状态与下一步请调 `autoshop_flow`。\n\n");
            sb.Append("| 阶段 | 名称 | 主要工具 | 门禁 | 进入前须取得的用户确认 |\n|---|---|---|---|---|\n");
            foreach (var st in pipe)
            {
                var d = D(st);
                var names = new List<string>();
                foreach (var x in L(Get(d, "scripts")) ?? new List<object>()) names.Add("`" + S(x) + "`");
                sb.AppendFormat("| {0} | {1} | {2} | {3} | {4} |\n", S(Get(d, "stage")), S(Get(d, "name")),
                    names.Count == 0 ? "（对话）" : string.Join("、", names), Pipe(S(Get(d, "gate"))), Pipe(S(Get(d, "ask"))));
            }
            var legacy = L(Get(Data, "pipeline_ui_legacy"));
            if (legacy != null)
                sb.Append("\n旧的开态流水线 S0~S8/X（" + legacy.Count + " 个阶段，仅作兜底与历史参考）保留在 `data/scripts.json` 的 `pipeline_ui_legacy`，" +
                          "实际轨迹见 `docs/03-执行顺序.md`。\n");
            return sb.ToString();
        }
        if (name == "autoshop_pitfalls")
        {
            string q = S(Get(args, "name")).Trim();
            if (q.Length == 0)
            {
                var gp = L(Get(Data, "global_pitfalls"));
                var sb = new StringBuilder();
                sb.AppendFormat("# 全局铁律（{0} 条）\n\n", gp.Count);
                sb.Append("| 编号 | 规则 | 原因 | 规避 |\n|---|---|---|---|\n");
                foreach (var g in gp)
                {
                    var d = D(g);
                    sb.AppendFormat("| {0} | {1} | {2} | {3} |\n", S(Get(d, "id")), Pipe(S(Get(d, "rule"))),
                        Pipe(S(Get(d, "why"))), Pipe(S(Get(d, "avoid"))));
                }
                return sb.ToString();
            }
            var hits = new List<string>();
            foreach (var s in L(Get(Data, "scripts")))
            {
                var d = D(s);
                if (S(Get(d, "id")).IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0)
                    hits.Add(FmtPitfalls(d));
            }
            if (hits.Count == 0) return "未找到脚本：" + q + "\n提示：用 autoshop_scripts 列出全部名称。";
            return string.Join("\n\n", hits);
        }
        if (name == "autoshop_scripts")
        {
            string q = S(Get(args, "name")).Trim();
            string cat = S(Get(args, "category")).Trim();
            string usage = S(Get(args, "usage")).Trim();
            var all = L(Get(Data, "scripts"));
            if (q.Length > 0)
            {
                var hits = new List<string>();
                foreach (var s in all)
                {
                    var d = D(s);
                    if (S(Get(d, "id")).IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0)
                        hits.Add(FmtScript(d, true));
                }
                if (hits.Count == 0) return "未找到脚本：" + q;
                return string.Join("\n\n", hits);
            }
            var kept = new List<Dictionary<string, object>>();
            foreach (var s in all)
            {
                var d = D(s);
                if (cat.Length > 0 && S(Get(d, "category")).IndexOf(cat, StringComparison.Ordinal) < 0
                    && CatName(S(Get(d, "category"))).IndexOf(cat, StringComparison.Ordinal) < 0) continue;
                if (usage.Length > 0 && S(Get(d, "usage")).IndexOf(usage, StringComparison.Ordinal) < 0) continue;
                kept.Add(d);
            }
            var sb = new StringBuilder();
            sb.AppendFormat("# 脚本清单（{0} / 共 {1}）\n\n提示：传 `name` 可查看单个脚本的全部字段与参数。\n", kept.Count, all.Count);
            string cur = null;
            foreach (var d in kept)
            {
                string c = CatName(S(Get(d, "category")));
                if (c != cur) { sb.AppendFormat("\n## {0}\n\n", c); cur = c; }
                sb.Append(FmtScript(d, false));
                sb.Append('\n');
            }
            return sb.ToString();
        }
        return "未知工具：" + name;
    }

    // ---------------------------------------------------------------- standard workflow (W0~W4)
    static string FlowReport(string projectDir, bool probe)
    {
        var sb = new StringBuilder();
        sb.Append("# 标准工作流（关态生成为主，界面窗口期只留给编译）\n\n");
        sb.Append("| 步骤 | 做什么 | 用什么 | 必须先取得用户的确认 | 完成判据 |\n|---|---|---|---|---|\n");
        sb.Append("| W0 | 确定工程：用户自行新建，或由 agent 按指定名称与路径新建 | `autoshop_newproject`（agent 新建时） | agent 新建前：**允许打开 AutoShop** | 工程目录内恰好一个 .hcp |\n");
        sb.Append("| W1 | 若工程处于打开状态：先保存一次，再关闭 | `autoshop_close` | 关闭会保存当前内容，需告知用户 | AutoShop 进程为 0、无弹窗 |\n");
        sb.Append("| W2 | 按工艺流程在关闭态完成：建节点、填表格内容、写代码正文，并核验 | `autoshop_closedgen` → `autoshop_readbody` | 写盘前告知用户将修改哪个工程 | readbody 读回与写入一致；建议先 dry |\n");
        sb.Append("| W3 | 提示用户：内容已完成，需要打开工程编译 | （对话） | **打开工程并编译** | 用户明确同意 |\n");
        sb.Append("| W4 | 自动打开工程 → 编译 → 回读结果并判断 | `autoshop_compile` | 已在 W3 取得 | `COMPILE-RESULT: SUCCESS` 或 `FAILED` |\n");
        sb.Append("| W4-失败 | 告知用户需调整程序内容；用户确认后保存并关闭，再修改错误内容，回到 W2 | `autoshop_close` → `autoshop_closedgen` | **修改方案** | 修改完成后重新进入 W3 |\n");
        sb.Append("| W4-成功 | 保存一次但**不关闭**，保持工程打开，提示工作完成 | （`autoshop_compile` 内置保存） | — | 已保存、AutoShop 仍在运行 |\n");
        sb.Append("\n## 当前状态\n\n");
        int n = AutoShopCount();
        string open = null; var dialogs = new List<string>();
        if (probe && n > 0)
        {
            var st = CtlStatus();
            if (st != null && st.ContainsKey("project")) open = st["project"];
            dialogs = CtlDialogs();
        }
        sb.Append("- AutoShop 进程：" + (n == 0 ? "未运行（工程处于关闭态）" : n + " 个") + (probe ? "" : "（未探测）") + "\n");
        if (n > 0 && probe) sb.Append("- 打开的工程：" + (open ?? "(未能读取)") + "\n");
        if (n > 0 && probe) sb.Append("- 弹窗：" + (dialogs.Count == 0 ? "无" : dialogs.Count + " 条") + "\n");
        if (!string.IsNullOrEmpty(projectDir))
        {
            string herr; string hcp = OneHcp(projectDir, out herr);
            sb.Append("- 目标工程：" + (hcp == null ? herr : hcp) + "\n");
        }
        sb.Append("\n## 下一步\n\n").Append(FlowNext(projectDir, n, open, dialogs)).Append('\n');
        return sb.ToString();
    }

    static void CopyTree(string src, string dst)
    {
        Directory.CreateDirectory(dst);
        foreach (var f in Directory.GetFiles(src)) File.Copy(f, Path.Combine(dst, Path.GetFileName(f)), false);
        foreach (var d in Directory.GetDirectories(src))
        {
            // compile artifacts of the template are regenerated by AutoShop; stale .rst would be
            // misread as "fresh errors" by compile-report, so they are not cloned
            string dn = Path.GetFileName(d);
            if (string.Equals(dn, "Temp", StringComparison.OrdinalIgnoreCase) || string.Equals(dn, "STTemp", StringComparison.OrdinalIgnoreCase)) continue;
            CopyTree(d, Path.Combine(dst, dn));
        }
    }

    class PlcModelInfo
    {
        public string Display, GcmModal, HardwareFile, Capbility, Series;
    }

    static readonly PlcModelInfo[] AllowedPlcModels = new PlcModelInfo[]
    {
        // Easy500 series (from AutoShop V4.11.0.5 xml/PlcSeriesModel.xml & device/*.dll)
        new PlcModelInfo { Series="Easy500", Display="Easy523", GcmModal="H6U", HardwareFile="H6U.dll", Capbility="200000" },
        new PlcModelInfo { Series="Easy500", Display="Easy522", GcmModal="H6UA16", HardwareFile="H6UA16.dll", Capbility="200000" },
        new PlcModelInfo { Series="Easy500", Display="Easy521", GcmModal="H6UA8", HardwareFile="H6UA8.dll", Capbility="200000" },
        new PlcModelInfo { Series="Easy500", Display="Easy502", GcmModal="H6EA16", HardwareFile="H6EA16.dll", Capbility="200000" },
        new PlcModelInfo { Series="Easy500", Display="Easy501", GcmModal="H6EA8", HardwareFile="H6EA8.dll", Capbility="200000" },
        new PlcModelInfo { Series="Easy500", Display="Easy511-1812TNX", GcmModal="E511-30X", HardwareFile="E511-30X.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy500", Display="Easy511-2416TN", GcmModal="E511-40", HardwareFile="E511-40.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy500", Display="Easy511-3624TN", GcmModal="E511-60", HardwareFile="E511-60.dll", Capbility="128000" },
        // Easy300 series
        new PlcModelInfo { Series="Easy300", Display="Easy320", GcmModal="H6E", HardwareFile="H6E.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy302", GcmModal="H6EP", HardwareFile="H6EP.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy301", GcmModal="H6ES", HardwareFile="H6ES.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321-1812TPX/TNX", GcmModal="E321-30X", HardwareFile="E321-30X.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321-1812ERX", GcmModal="E321-30RX", HardwareFile="E321-30RX.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321-2416TP/TN", GcmModal="E321-40", HardwareFile="E321-40.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321-2416ER", GcmModal="E321-40R", HardwareFile="E321-40R.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321-3624TP/TN", GcmModal="E321-60", HardwareFile="E321-60.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321-3624ER", GcmModal="E321-60R", HardwareFile="E321-60R.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321-20R", GcmModal="E321-20R", HardwareFile="E321-20R.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321-30", GcmModal="E321-30", HardwareFile="E321-30.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321-30R", GcmModal="E321-30R", HardwareFile="E321-30R.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321S-2416TP/TN", GcmModal="E321S-40", HardwareFile="E321S-40.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321S-2416ER", GcmModal="E321S-40R", HardwareFile="E321S-40R.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321S-3624TP/TN", GcmModal="E321S-60", HardwareFile="E321S-60.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321S-3624ER", GcmModal="E321S-60R", HardwareFile="E321S-60R.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321S-20R", GcmModal="E321S-20R", HardwareFile="E321S-20R.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321S-30", GcmModal="E321S-30", HardwareFile="E321S-30.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321S-30R", GcmModal="E321S-30R", HardwareFile="E321S-30R.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321S-30X", GcmModal="E321S-30X", HardwareFile="E321S-30X.dll", Capbility="128000" },
        new PlcModelInfo { Series="Easy300", Display="Easy321S-30RX", GcmModal="E321S-30RX", HardwareFile="E321S-30RX.dll", Capbility="128000" },
        // H5U series
        new PlcModelInfo { Series="H5U", Display="H5U", GcmModal="H5U", HardwareFile="H5U.dll", Capbility="200000" },
        new PlcModelInfo { Series="H5U", Display="H5U-A16", GcmModal="H5U-A16", HardwareFile="H5U-A16.dll", Capbility="200000" },
        new PlcModelInfo { Series="H5U", Display="H5U-A8", GcmModal="H5U-A8", HardwareFile="H5U-A8.dll", Capbility="200000" },
        new PlcModelInfo { Series="H5U", Display="H5U-A8S", GcmModal="H5U-A8S", HardwareFile="H5U-A8S.dll", Capbility="200000" },
    };

    static string NormModelKey(string s)
    {
        return (s ?? "").Trim().Replace(" ", "").Replace("_", "-").ToUpperInvariant();
    }

    static PlcModelInfo ResolvePlcModel(string raw)
    {
        string k = NormModelKey(raw);
        if (k.Length == 0) k = "EASY522";
        foreach (var m in AllowedPlcModels)
        {
            if (NormModelKey(m.Display) == k || NormModelKey(m.GcmModal) == k) return m;
            // Support short aliases like Easy321-2416TP / Easy321-2416TN for "Easy321-2416TP/TN"
            if (m.Display.Contains("/"))
            {
                int slash = m.Display.IndexOf('/');
                string left = m.Display.Substring(0, slash);
                string suffix = m.Display.Substring(slash + 1);
                string right = left.Substring(0, Math.Max(0, left.Length - suffix.Length)) + suffix;
                if (NormModelKey(left) == k || NormModelKey(right) == k) return m;
            }
        }
        return null;
    }

    static string AllowedModelsSummary()
    {
        return "Easy500: Easy523(H6U), Easy522(H6UA16), Easy521(H6UA8), Easy502(H6EA16), Easy501(H6EA8), Easy511-1812TNX(E511-30X), Easy511-2416TN(E511-40), Easy511-3624TN(E511-60); " +
               "Easy300: Easy320(H6E), Easy302(H6EP), Easy301(H6ES), Easy321-1812TPX/TNX(E321-30X), Easy321-1812ERX(E321-30RX), Easy321-2416TP/TN(E321-40), Easy321-2416ER(E321-40R), Easy321-3624TP/TN(E321-60), Easy321-3624ER(E321-60R), Easy321S-2416TP/TN(E321S-40), Easy321S-2416ER(E321S-40R), Easy321S-3624TP/TN(E321S-60), Easy321S-3624ER(E321S-60R); " +
               "H5U: H5U, H5U-A16, H5U-A8, H5U-A8S";
    }

    static string NewProject(Dictionary<string, object> args)
    {
        bool conf = Get(args, "confirm") is bool && (bool)Get(args, "confirm");
        bool appr = (Get(args, "open_approved") is bool && (bool)Get(args, "open_approved"))
                 || (Get(args, "user_approved") is bool && (bool)Get(args, "user_approved"));
        if (!conf || !appr)
            return "拒绝执行：新建工程前必须先向用户取得『允许后续打开 AutoShop』的明确确认，再以 confirm=true 且 open_approved=true 调用。" +
                   "（本次参数：confirm=" + conf + ", open_approved=" + appr + "）";
        bool dry = Get(args, "dry") is bool && (bool)Get(args, "dry");
        string name = S(Get(args, "name")).Trim();
        string parent = S(Get(args, "parentDir")).Trim();
        if (parent.Length == 0) parent = S(Get(args, "save_dir")).Trim();
        if (parent.Length == 0) parent = S(Get(args, "dir")).Trim();
        string modelReq = S(Get(args, "model")).Trim();
        string tplDir = S(Get(args, "templateDir")).Trim();
        string tplHcpp = S(Get(args, "templateHcpp")).Trim();
        if (name.Length == 0 || name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 || name == "." || name == "..")
            return "拒绝执行：工程名称不能为空，且不能含路径分隔符或非法字符：" + name;
        if (parent.Length == 0 || !Directory.Exists(parent)) return "拒绝执行：保存路径不存在：" + parent;
        if (tplDir.Length > 0 && tplHcpp.Length > 0) return "拒绝执行：templateDir 与 templateHcpp 只能二选一。";
        bool usingBuiltinTpl = (tplDir.Length == 0 && tplHcpp.Length == 0);
        PlcModelInfo plcModel = null;
        if (modelReq.Length > 0 || usingBuiltinTpl)
        {
            plcModel = ResolvePlcModel(modelReq.Length > 0 ? modelReq : "Easy522");
            if (plcModel == null)
                return "拒绝执行：只允许创建 Easy 系列和 H5U 系列工程，不支持型号「" + modelReq + "」。\n允许的型号：" + AllowedModelsSummary();
        }
        if (usingBuiltinTpl)
        {
            string def = Path.Combine(Root, "template");
            if (!Directory.Exists(def))
                return "拒绝执行：缺少模板。请传 templateDir（一个空白/已知可用的工程目录）或 templateHcpp（.hcpp 归档）；" +
                       "也可在包根目录放置 template\\ 工程目录作为默认模板。";
            tplDir = def;
        }
        string target = Path.Combine(Path.GetFullPath(parent), name);
        if ((Directory.Exists(target) && Directory.GetFileSystemEntries(target).Length > 0) || File.Exists(target))
            return "拒绝执行：目标已存在且非空，不会覆盖：" + target;

        var sb = new StringBuilder();
        string hcpOut = Path.Combine(target, name + ".hcp");
        int files = 0; bool viaHcpp = false;
        if (tplHcpp.Length > 0)
        {
            if (!File.Exists(tplHcpp)) return "拒绝执行：模板归档不存在：" + tplHcpp;
            viaHcpp = true;
            sb.Append("- 模板归档：" + tplHcpp + "\n");
        }
        else
        {
            if (!Directory.Exists(tplDir)) return "拒绝执行：模板工程目录不存在：" + tplDir;
            string terr; string thcp = OneHcp(tplDir, out terr);
            if (thcp == null) return "拒绝执行：模板目录不是可用工程——" + terr;
            int n = AutoShopCount();
            if (n > 0)
            {
                var st = CtlStatus();
                string op = st != null && st.ContainsKey("project") ? st["project"] : null;
                if (op != null && SameProject(op, thcp, tplDir))
                    return "拒绝执行：模板工程当前正在 AutoShop 中打开（" + op + "）。请先征得用户同意后 autoshop_close，再以它为模板新建。";
            }
            files = Directory.GetFiles(tplDir).Length;
            sb.Append("- 模板目录：" + tplDir + "（顶层文件 " + files + " 个，.hcp 将重命名为 " + name + ".hcp）\n");
            if (Directory.GetFiles(tplDir, "*.gvt").Length == 0)
                sb.Append("- 提示：模板目录未发现 .gvt 变量表，后续 autoshop_closedgen 写变量表会失败，请确认模板是否完整。\n");
        }
        if (plcModel != null)
            sb.Append("- 目标机型：" + plcModel.Display + "（系列=" + plcModel.Series + ", GCMModal=" + plcModel.GcmModal + ", HardwareFile=" + plcModel.HardwareFile + ", Capbility=" + plcModel.Capbility + "）\n");
        sb.Append("- 新工程目录：" + target + "\n");
        sb.Append("- 工程文件：" + hcpOut + "\n");
        if (dry) return "NEWPROJECT: DRY RUN（未创建任何文件）\n" + sb;

        string tmp = target + ".tmp-" + Guid.NewGuid().ToString("N").Substring(0, 8);
        string step = "start";
        try
        {
            if (viaHcpp)
            {
                step = "unpack template archive";
                Directory.CreateDirectory(tmp);
                var r = Run("autoshop-new-project-disk.ps1", new List<string> { "-TemplateHcpp", tplHcpp, "-OutDir", tmp, "-HcpName", name }, 120);
                sb.Append("=== new-project-disk (exit=" + S(Get(r, "exit_code")) + ") ===\n" + S(Get(r, "stdout")).TrimEnd() + "\n");
                string re = S(Get(r, "stderr")).TrimEnd(); if (re.Length > 0) sb.Append("[stderr] " + re + "\n");
                if (S(Get(r, "exit_code")) != "0") throw new Exception("模板解包失败，见上方输出");
            }
            else { step = "copy template directory"; CopyTree(tplDir, tmp); }
            // rename the single master .hcp to the requested name (inside the temp dir; the
            // whole dir is moved into place right after)
            step = "rename .hcp";
            var hs = new List<string>();
            foreach (var f in Directory.GetFiles(tmp))
                if (string.Equals(Path.GetExtension(f), ".hcp", StringComparison.OrdinalIgnoreCase)) hs.Add(f);
            if (hs.Count != 1) throw new Exception("生成结果应恰好含一个 .hcp，实际 " + hs.Count);
            string hcpInTmp = Path.Combine(tmp, name + ".hcp");
            if (!string.Equals(hs[0], hcpInTmp, StringComparison.OrdinalIgnoreCase)) File.Move(hs[0], hcpInTmp);

            step = "validate/patch PLC model in .hcp";
            string hcpXml = Encoding.Unicode.GetString(HcpDecrypt(File.ReadAllBytes(hcpInTmp)));
            if (!hcpXml.StartsWith("\ufeff<?xml")) throw new Exception("模板 .hcp 解密校验失败");
            if (plcModel == null)
            {
                var gm = System.Text.RegularExpressions.Regex.Match(hcpXml, "<GCMModal>([^<]*)</GCMModal>");
                string tplGcm = gm.Success ? gm.Groups[1].Value.Trim() : "";
                if (ResolvePlcModel(tplGcm) == null)
                    throw new Exception("只允许创建 Easy 系列和 H5U 系列工程，但模板工程的机型为「" + tplGcm + "」");
            }
            else
            {
                hcpXml = System.Text.RegularExpressions.Regex.Replace(hcpXml, "<GCMModal>[^<]*</GCMModal>", "<GCMModal>" + plcModel.GcmModal + "</GCMModal>");
                hcpXml = System.Text.RegularExpressions.Regex.Replace(hcpXml, "<HardwareFile>[^<]*</HardwareFile>", "<HardwareFile>" + plcModel.HardwareFile + "</HardwareFile>");
                hcpXml = System.Text.RegularExpressions.Regex.Replace(hcpXml, "<Capbility>[^<]*</Capbility>", "<Capbility>" + plcModel.Capbility + "</Capbility>");
                hcpXml = System.Text.RegularExpressions.Regex.Replace(hcpXml, "<projnameex>[^<]*</projnameex>", "<projnameex>" + name + "</projnameex>");
                File.WriteAllBytes(hcpInTmp, HcpEncrypt(Encoding.Unicode.GetBytes(hcpXml)));
            }

            step = "move temp directory into place";
            Directory.Move(tmp, target);
        }
        catch (Exception ex)
        {
            try { if (Directory.Exists(tmp)) Directory.Delete(tmp, true); } catch { }
            return "NEWPROJECT: FAILED（已清理临时目录，目标未创建）\n" + sb + "\n失败步骤：" + step +
                   "\n临时目录：" + tmp + "\n原因：[" + ex.GetType().FullName + "] " + ex.Message + "\n" + ex.StackTrace;
        }
        int total = Directory.GetFiles(target, "*", SearchOption.AllDirectories).Length;
        sb.Append("- 已创建文件：" + total + " 个" + (viaHcpp ? "" : "（未克隆 Temp/STTemp 编译产物）") + "\n");
        sb.Append("\n下一步：工程已就绪且处于关闭态，AutoShop 全程未启动。进入 W2：autoshop_closedgen 关态生成内容" +
                  "（节点默认由包内骨架构造，无需 clone_from；SBR 子程序名须以 SBR_ 开头，INT 中断须以 INT_ 开头）；完成后进入 W3，提示用户并等待编译确认。");
        return "NEWPROJECT: CREATED\n" + sb;
    }

    // ---------------------------------------------------------------- closed-state generation
    // Ported byte-exact from the verified Python writers (fmt/struwrite|enumwrite|gvlwrite)
    // and hcp.py; all layouts re-verified 2026-12-02 by R2/R4/R5/R7/R8 closed-state experiments.
    static readonly byte[] HcpKey = Encoding.ASCII.GetBytes("SclSoftware");
    static readonly UTF8Encoding U8 = new UTF8Encoding(false);

    static byte[] HcpDecrypt(byte[] d)
    {
        byte[] o = new byte[d.Length];
        for (int i = 0; i < d.Length; i++)
        {
            int j = (i + 1) % 11;
            int b = d[i];
            if ((i & 1) == 0) b ^= (i & 0xFF);
            o[i] = (byte)((b - HcpKey[j]) & 0xFF);
        }
        return o;
    }
    static byte[] HcpEncrypt(byte[] d)
    {
        byte[] o = new byte[d.Length];
        for (int i = 0; i < d.Length; i++)
        {
            int j = (i + 1) % 11;
            int b = (d[i] + HcpKey[j]) & 0xFF;
            if ((i & 1) == 0) b ^= (i & 0xFF);
            o[i] = (byte)b;
        }
        return o;
    }

    static void PutLE(Stream s, long v, int n) { for (int i = 0; i < n; i++) s.WriteByte((byte)((v >> (8 * i)) & 0xFF)); }
    static void PutBE(Stream s, long v, int n) { for (int i = n - 1; i >= 0; i--) s.WriteByte((byte)((v >> (8 * i)) & 0xFF)); }
    static byte[] Eb(string t) { return U8.GetBytes(t ?? ""); }
    static void EscM(MemoryStream ms, byte[] d)
    {
        if (d.Length <= 0xFE) { ms.WriteByte((byte)d.Length); }
        else { ms.WriteByte(0xFF); PutLE(ms, d.Length, 2); }
        ms.Write(d, 0, d.Length);
    }

    // struct member type codes share the same space as the variable table / FB interface
    // (BYTE is 0x2000, IP is 0x1000 - verified 2026-12-04; the old 0x02 for BYTE made the
    // compiler report 数据类型""不存在 on the member line)
    static readonly Dictionary<string, int> StruFlags = new Dictionary<string, int>
    { { "BOOL", 0x01 }, { "BYTE", 0x2000 }, { "INT", 0x04 }, { "DINT", 0x10 },
      { "REAL", 0x20 }, { "IP", 0x1000 }, { "STRUCT", 0x40 }, { "ARRAY", 0x80 },
      { "STRING", 0x800 }, { "ENUM", 0x4000 }, { "POINTER", 0x400 } };
    static readonly Dictionary<string, int> GvlCodes = new Dictionary<string, int>
    { { "BOOL", 0x0001 }, { "INT", 0x0004 }, { "DINT", 0x0010 }, { "REAL", 0x0020 },
      { "STRUCT", 0x0040 }, { "ARRAY", 0x0080 }, { "FBINST", 0x0100 }, { "IP", 0x1000 },
      { "STRING", 0x0800 }, { "BYTE", 0x2000 }, { "ENUM", 0x4000 }, { "POINTER", 0x0400 } };
    static readonly Dictionary<char, byte> Punct = new Dictionary<char, byte>
    { { '(', 0x03 }, { ')', 0x04 }, { ':', 0x06 }, { '=', 0x08 }, { ';', 0x10 }, { ',', 0x05 } };

    static int FlagsOf(string t)
    {
        int f;
        if (StruFlags.TryGetValue(t, out f)) return f;
        if (t.StartsWith("STRING")) return 0x800;
        return 0x40;
    }
    static int CodeOf(string t)
    {
        if (t.Contains("[")) return 0x80;
        if (t.ToUpperInvariant().StartsWith("STRING")) return 0x800;
        int c;
        return GvlCodes.TryGetValue(t, out c) ? c : 0;
    }
    static byte[] EncCmt(string c)
    {
        var ms = new MemoryStream();
        foreach (char ch in c ?? "")
        {
            byte pb;
            if (Punct.TryGetValue(ch, out pb)) ms.WriteByte(pb);
            else { byte[] b = Eb(ch.ToString()); ms.Write(b, 0, b.Length); }
        }
        return ms.ToArray();
    }

    static byte[] BuildStru(byte[] h217, string name, List<object> members)
    {
        var ms = new MemoryStream();
        ms.Write(h217, 0, h217.Length);
        byte[] nb = Eb(name);
        ms.WriteByte((byte)nb.Length); ms.Write(nb, 0, nb.Length);
        ms.WriteByte(0x40);
        PutBE(ms, members.Count, 4);
        for (int i = 0; i < members.Count; i++)
        {
            var m = D(members[i]);
            string t = S(Get(m, "type")); if (t.Length == 0) t = "BOOL";
            string tname = S(Get(m, "type_name"));
            byte[] tb = Eb(tname);
            CheckName(S(Get(m, "name")), "结构体成员");
            CheckArrayDims(tname, "结构体成员 " + S(Get(m, "name")));
            if (i == 0) PutBE(ms, tb.Length, 4); else ms.WriteByte((byte)tb.Length);
            if (tb.Length > 0) ms.Write(tb, 0, tb.Length);
            PutLE(ms, FlagsOf(t), 4);
            byte[] nmb = Eb(S(Get(m, "name")));
            ms.WriteByte((byte)nmb.Length); ms.Write(nmb, 0, nmb.Length);
            byte[] cm = EncCmt(S(Get(m, "comment")));
            ms.WriteByte((byte)cm.Length); ms.Write(cm, 0, cm.Length);
        }
        return ms.ToArray();
    }

    static byte[] BuildEnum(byte[] h217, string name, List<object> members)
    {
        byte[] h = (byte[])h217.Clone();
        h[20] = (byte)'5'; h[21] = (byte)'.'; h[22] = (byte)'0'; h[23] = (byte)'3'; // R5 fix
        var ms = new MemoryStream();
        ms.Write(h, 0, 217);
        byte[] nb = Eb(name);
        ms.WriteByte((byte)nb.Length); ms.Write(nb, 0, nb.Length);
        ms.WriteByte(0x00); ms.WriteByte(0x40);
        PutBE(ms, members.Count, 3);
        ms.WriteByte(0); ms.WriteByte(0); ms.WriteByte(0);
        foreach (var mm in members)
        {
            var m = D(mm);
            byte[] mb = Eb(S(Get(m, "name")));
            ms.WriteByte((byte)mb.Length); ms.Write(mb, 0, mb.Length);
            ms.WriteByte(0x00);
            byte[] vb = Encoding.ASCII.GetBytes(S(Get(m, "value")));
            ms.WriteByte((byte)vb.Length); ms.Write(vb, 0, vb.Length);
        }
        return ms.ToArray();
    }

    static byte[] BuildGvl(byte[] h217, List<object> rows)
    {
        var ms = new MemoryStream();
        ms.Write(h217, 0, h217.Length);
        PutLE(ms, rows.Count, 4);
        for (int i = 0; i < rows.Count; i++)
        {
            var r = D(rows[i]);
            string kind = S(Get(r, "kind"));
            string type = S(Get(r, "type"));
            CheckName(S(Get(r, "name")), "变量");
            CheckArrayDims(type, "变量 " + S(Get(r, "name")));
            int code = kind == "enum" ? 0x4000 : (kind == "struct" || kind == "union") ? 0x40 : (kind == "fbinst" || kind == "fb") ? 0x100 : CodeOf(type);
            if (code == 0) throw new ArgumentException("unknown gvl type: " + type);
            object f1v = Get(r, "f1");
            long f1 = f1v != null ? Convert.ToInt64(f1v) : code;
            PutLE(ms, f1, 4); PutLE(ms, f1, 4);
            EscM(ms, Eb(S(Get(r, "name"))));
            object iv = Get(r, "init");
            EscM(ms, Eb(iv == null ? "" : S(iv)));
            bool retain = Get(r, "retain") is bool && (bool)Get(r, "retain");
            ms.WriteByte((byte)(retain ? 2 : 1)); ms.Write(new byte[] { 1, 0, 0 }, 0, 3);
            object tv = Get(r, "tick");
            long tick = 0x02102000L + 0x10 * i;
            if (tv != null)
            {
                string ts = S(tv);
                if (ts.StartsWith("0x") || ts.StartsWith("0X")) tick = Convert.ToInt64(ts.Substring(2), 16);
                else if (ts.IndexOfAny("abcdefABCDEF".ToCharArray()) >= 0) tick = Convert.ToInt64(ts, 16);
                else tick = Convert.ToInt64(ts);
            }
            PutLE(ms, (uint)tick, 4);
            EscM(ms, Eb(S(Get(r, "comment"))));
            string addr = S(Get(r, "addr"));
            ms.Write(new byte[] { 0xFF, 0xFE, 0xFF }, 0, 3);
            if (addr.Length > 0)
            {
                ms.WriteByte((byte)addr.Length);
                byte[] ab = Encoding.Unicode.GetBytes(addr);
                ms.Write(ab, 0, ab.Length);
                ms.Write(new byte[8], 0, 8);
            }
            else ms.Write(new byte[9], 0, 9);
            if (code == 0x80)
            {
                // "T[n]" / "T[a,b]" - dimensions are recorded explicitly; 2D also carries a flag
                var mm = System.Text.RegularExpressions.Regex.Match(type, @"^(.+)\[([0-9,]+)\]$");
                if (!mm.Success) throw new ArgumentException("array type must look like INT[10] or INT[3,4]: " + type);
                string elem = mm.Groups[1].Value.Trim();
                string[] dims = mm.Groups[2].Value.Split(',');
                int d1 = int.Parse(dims[0].Trim());
                int d2 = dims.Length > 1 ? int.Parse(dims[1].Trim()) : 0;
                if (dims.Length > 2) throw new ArgumentException("只支持一维/二维数组：" + type);
                int total = d2 > 0 ? d1 * d2 : d1;
                int ecode = CodeOf(elem);
                ms.WriteByte(0x00);
                PutLE(ms, 0x80, 4); PutLE(ms, ecode, 4); PutLE(ms, total, 4);
                if (ecode == 0x40 || ecode == 0x800 || ecode == 0x100)
                {
                    EscM(ms, Eb(elem));
                    if (ecode == 0x800) PutLE(ms, 0x800, 4);
                }
                if (d2 > 0) { PutLE(ms, 1, 4); PutLE(ms, d1, 4); PutLE(ms, d2, 4); }   // 2D: flag + dims
                else { PutLE(ms, 0, 4); PutLE(ms, 1, 4); PutLE(ms, 1, 4); }              // 1D (verified)
            }
            else if (code == 0x40 || code == 0x800 || code == 0x100)
            {
                EscM(ms, Eb(type));
                if (code == 0x800) PutLE(ms, 0x800, 4);
            }
            else if (code == 0x4000)
            {
                EscM(ms, Eb(type));
                ms.Write(new byte[] { 0x20, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00 }, 0, 7);
            }
        }
        return ms.ToArray();
    }

    static int ClosedGen(string[] args)
    {
        // closedgen <projectDir> <specJson> [--dry] [--emit outDir] [--now "YYYY-MM-DD HH:MM:SS"]
        if (args.Length < 3) { Console.Error.WriteLine("usage: autoshop-mcp.exe closedgen <projectDir> <specJson> [--dry] [--emit dir] [--now t]"); return 2; }
        string proj = Path.GetFullPath(args[1]);
        string specPath = args[2];
        bool dry = false; string emit = null;
        string now = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss");
        for (int i = 3; i < args.Length; i++)
        {
            if (args[i] == "--dry") dry = true;
            else if (args[i] == "--emit" && i + 1 < args.Length) emit = Path.GetFullPath(args[++i]);
            else if (args[i] == "--now" && i + 1 < args.Length) now = args[++i];
        }
        if (!Directory.Exists(proj)) { Console.WriteLine("ABORT: no such project dir: " + proj); return 2; }
        var proc = Process.GetProcessesByName("AutoShop");
        if (proc.Length > 0 && emit == null)
        { Console.WriteLine("ABORT: AutoShop is running - closed-state writes need it fully closed (iron rule G2)"); return 2; }
        var hcpList = new List<string>();
        foreach (var f in Directory.GetFiles(proj))
            if (Path.GetExtension(f).Equals(".hcp", StringComparison.OrdinalIgnoreCase)) hcpList.Add(f);
        var gvtList = new List<string>();
        foreach (var f in Directory.GetFiles(proj))
            if (Path.GetExtension(f).Equals(".gvt", StringComparison.OrdinalIgnoreCase)) gvtList.Add(f);
        if (hcpList.Count != 1) { Console.WriteLine("ABORT: expected exactly one .hcp in " + proj + ", found " + hcpList.Count); return 2; }
        if (gvtList.Count == 0) { Console.WriteLine("ABORT: no .gvt template found in project"); return 2; }
        string[] hcps = hcpList.ToArray();
        string[] gvts = gvtList.ToArray();
        byte[] h217 = new byte[217];
        Array.Copy(File.ReadAllBytes(gvts[0]), 0, h217, 0, 217);

        Dictionary<string, object> spec;
        try { spec = J.Deserialize<Dictionary<string, object>>(File.ReadAllText(specPath, Encoding.UTF8)); }
        catch (Exception ex) { Console.WriteLine("ABORT: bad spec json: " + ex.Message); return 2; }
        var structs = L(Get(spec, "structs")) ?? new List<object>();
        var enums = L(Get(spec, "enums")) ?? new List<object>();
        var gvl = L(Get(spec, "gvl")) ?? new List<object>();
        var gvls = L(Get(spec, "gvls")) ?? new List<object>();
        var fbInstances = L(Get(spec, "fb_instances"));
        var softElems = L(Get(spec, "soft_elems"));
        var softElemBits = L(Get(spec, "soft_elem_bits"));
        var bodies0 = L(Get(spec, "bodies")) ?? new List<object>();
        var ldBodies0 = L(Get(spec, "ld_bodies")) ?? new List<object>();
        var nodes = L(Get(spec, "nodes")) ?? new List<object>();
        bool hasFbInstances = fbInstances != null;
        bool hasSoftElems = softElems != null;
        bool hasSoftElemBits = softElemBits != null;
        if (structs.Count + enums.Count + gvl.Count + gvls.Count + bodies0.Count + ldBodies0.Count + nodes.Count == 0 && !hasFbInstances && !hasSoftElems && !hasSoftElemBits)
        { Console.WriteLine("ABORT: empty spec"); return 2; }
        SpecTypes.Clear();
        foreach (var s in structs) SpecTypes.Add("S:" + S(Get(D(s), "name")).Trim());
        foreach (var e in enums) SpecTypes.Add("E:" + S(Get(D(e), "name")).Trim());

        byte[] raw = File.ReadAllBytes(hcps[0]);
        string xml = Encoding.Unicode.GetString(HcpDecrypt(raw));
        if (!xml.StartsWith("\ufeff<?xml")) { Console.WriteLine("ABORT: not a decoded AutoShop index"); return 2; }
        var ids = new List<int>();
        foreach (System.Text.RegularExpressions.Match m in
                 System.Text.RegularExpressions.Regex.Matches(xml, "<file id=\"(\\d+)\""))
            ids.Add(int.Parse(m.Groups[1].Value));
        int baseId = 0;
        foreach (int x in ids) if (x > baseId) baseId = x;
        Console.WriteLine(string.Format("BEFORE: hcp={0} B records={1} maxid={2} gvt_template={3} B", raw.Length, ids.Count, baseId, h217.Length));

        // collision check
        foreach (var s in structs) { if (xml.Contains(">" + S(Get(D(s), "name")) + ".stru<")) { Console.WriteLine("ABORT: node already registered: " + S(Get(D(s), "name"))); return 2; } }
        foreach (var e in enums) { if (xml.Contains(">" + S(Get(D(e), "name")) + ".enum<")) { Console.WriteLine("ABORT: node already registered: " + S(Get(D(e), "name"))); return 2; } }

        const string TPL = "\t<file id=\"{0}\">\r\n\t\t<FileType>{1}</FileType>\r\n\t\t<ProgType>3</ProgType>\r\n\t\t<Author></Author>\r\n\t\t<Caption>{2}</Caption>\r\n\t\t<Alias>{2}</Alias>\r\n\t\t<CreateTime>{3}</CreateTime>\r\n\t\t<FileName>{4}</FileName>\r\n\t\t<LastModifyTime>{3}</LastModifyTime>\r\n\t\t<FileDesc></FileDesc>\r\n\t\t<POUID>-1</POUID>\r\n\t\t<Timer>0</Timer>\r\n\t\t<Encrypted>0</Encrypted>\r\n\t\t<SysSTFunc>0</SysSTFunc>\r\n\t\t<StbParentID>0</StbParentID>\r\n\t\t<nStbRow>-1</nStbRow>\r\n\t\t<nStbCol>-1</nStbCol>\r\n\t</file>\r\n";
        var recs = new StringBuilder();
        int nid = baseId + 1;
        foreach (var s in structs)
        {
            var d = D(s); string nm = S(Get(d, "name"));
            recs.AppendFormat(TPL, nid++, 31, nm, now, nm + ".stru");
        }
        foreach (var e in enums)
        {
            var d = D(e); string nm = S(Get(d, "name"));
            recs.AppendFormat(TPL, nid++, 89, nm, now, nm + ".enum");
        }
        var registeredGvtNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var gvlPlans = new List<object[]>(); // {name, rows, isNew}
        foreach (var g in gvls)
        {
            var gd = D(g);
            string nm = S(Get(gd, "name")).Trim();
            if (nm.EndsWith(".gvt", StringComparison.OrdinalIgnoreCase)) nm = nm.Substring(0, nm.Length - 4);
            if (nm.Length == 0) { Console.WriteLine("ABORT: gvls[] item needs non-empty 'name' (e.g. GVL_Axis, HMI_报警)"); return 2; }
            CheckName(nm, "全局变量表");
            var rows = L(Get(gd, "vars")) ?? L(Get(gd, "rows")) ?? L(Get(gd, "items")) ?? new List<object>();
            bool exists = xml.Contains(">" + nm + ".gvt<") || registeredGvtNames.Contains(nm);
            if (!exists)
            {
                recs.AppendFormat(TPL, nid++, 30, nm, now, nm + ".gvt");
                registeredGvtNames.Add(nm);
            }
            gvlPlans.Add(new object[] { nm, rows, !exists });
        }
        // program nodes: wb4 recipe (clone SAME-project container + record; verified SBR/FB 2026-12-03)
        const string PTPL = "\t<file id=\"{0}\">\r\n\t\t<FileType>{1}</FileType>\r\n\t\t<ProgType>{2}</ProgType>\r\n\t\t<Author></Author>\r\n\t\t<Caption>{3}</Caption>\r\n\t\t<Alias>{3}</Alias>\r\n\t\t<CreateTime>{4}</CreateTime>\r\n\t\t<FileName>{5}</FileName>\r\n\t\t<LastModifyTime>{4}</LastModifyTime>\r\n\t\t<FileDesc></FileDesc>\r\n\t\t<POUID>{6}</POUID>\r\n\t\t<Timer>0</Timer>\r\n\t\t<Encrypted>0</Encrypted>\r\n\t\t<SysSTFunc>0</SysSTFunc>\r\n\t\t<StbParentID>0</StbParentID>\r\n\t\t<nStbRow>-1</nStbRow>\r\n\t\t<nStbCol>-1</nStbCol>\r\n\t</file>\r\n";
        int maxSub = 1;
        var msM = System.Text.RegularExpressions.Regex.Match(xml, "<MaxSubID>(\\d+)</MaxSubID>");
        if (msM.Success) maxSub = int.Parse(msM.Groups[1].Value);
        int nextPou = maxSub;
        foreach (System.Text.RegularExpressions.Match mm in
                 System.Text.RegularExpressions.Regex.Matches(xml, "<file id=\"\\d+\">(.*?)</file>", System.Text.RegularExpressions.RegexOptions.Singleline))
        {
            string bodyR = mm.Groups[1].Value;
            var kvR = new Dictionary<string, string>();
            foreach (System.Text.RegularExpressions.Match fm in
                     System.Text.RegularExpressions.Regex.Matches(bodyR, "<(\\w+)>([^<]*)</\\1>"))
                kvR[fm.Groups[1].Value.ToLowerInvariant()] = fm.Groups[2].Value;
            int pv;
            if (kvR.ContainsKey("filetype") && (kvR["filetype"] == "80" || kvR["filetype"] == "1") && kvR.ContainsKey("progtype") && kvR["progtype"] == "1"
                && kvR.ContainsKey("pouid") && int.TryParse(kvR["pouid"], out pv) && pv >= nextPou) nextPou = pv + 1;
        }
        var nodePlans = new List<object[]>(); // {name, ext, clone, nodeSpec}  clone="" => built from data/tpl skeleton
        foreach (var nd in nodes)
        {
            var d = D(nd);
            string kind = S(Get(d, "kind")).ToLowerInvariant();
            string lang = S(Get(d, "lang")).ToLowerInvariant();
            string nm = S(Get(d, "name"));
            string clone = S(Get(d, "clone_from")).Trim();
            bool scratch = clone.Length == 0 || clone.Equals("scratch", StringComparison.OrdinalIgnoreCase);
            if (nm.Length == 0) { Console.WriteLine("ABORT: nodes[] need name"); return 2; }
            if (nm.Length > 128)
            {
                Console.WriteLine("ABORT: node name is " + nm.Length + " chars; AutoShop allows at most 128 (measured 2026-12-04)");
                return 2;
            }
            int ft, pt, pou; string ext; bool isLdPou = false;
            if (kind == "sbr_ld" || (kind == "sbr" && lang == "ld")) { ft = 1; pt = 1; ext = ".LD"; pou = nextPou++; isLdPou = true; }
            else if (kind == "int_ld" || (kind == "int" && lang == "ld")) { ft = 1; pt = 2; ext = ".LD"; pou = -1; isLdPou = true; }
            else if (kind == "fb_ld" || (kind == "fb" && lang == "ld")) { ft = 45; pt = 7; ext = ".FB"; pou = -1; isLdPou = true; }
            else if (kind == "fc_ld" || (kind == "fc" && lang == "ld")) { ft = 46; pt = 8; ext = ".FC"; pou = -1; isLdPou = true; }
            else if (kind == "sbr") { ft = 80; pt = 1; ext = ".ST"; pou = nextPou++; }
            else if (kind == "int") { ft = 80; pt = 2; ext = ".ST"; pou = -1; }
            else if (kind == "fb") { ft = 81; pt = 7; ext = ".FB"; pou = -1; }
            else if (kind == "fc") { ft = 82; pt = 8; ext = ".FC"; pou = -1; }
            else if (kind == "gvl")
            {
                string gnm = nm.EndsWith(".gvt", StringComparison.OrdinalIgnoreCase) ? nm.Substring(0, nm.Length - 4) : nm;
                CheckName(gnm, "全局变量表");
                var grows = L(Get(d, "vars")) ?? L(Get(d, "rows")) ?? L(Get(d, "items")) ?? new List<object>();
                bool gexists = xml.Contains(">" + gnm + ".gvt<") || registeredGvtNames.Contains(gnm);
                if (!gexists)
                {
                    recs.AppendFormat(TPL, nid++, 30, gnm, now, gnm + ".gvt");
                    registeredGvtNames.Add(gnm);
                }
                gvlPlans.Add(new object[] { gnm, grows, !gexists });
                continue;
            }
            else { Console.WriteLine("ABORT: unknown node kind: " + kind + " (sbr|int|fb|fc|sbr_ld|int_ld|fb_ld|fc_ld|gvl)"); return 2; }
            if ((pt == 1) && !nm.StartsWith("SBR_", StringComparison.OrdinalIgnoreCase))
            {
                Console.WriteLine("ABORT: SBR 子程序文件/节点名必须以 SBR_ 开头（如 SBR_Dev00_Servo，不要直接用 Dev/Sys/Flow 当文件名前缀），收到: " + nm);
                return 2;
            }
            if ((pt == 2) && !nm.StartsWith("INT_", StringComparison.OrdinalIgnoreCase))
            {
                Console.WriteLine("ABORT: INT 中断子程序文件/节点名必须以 INT_ 开头（如 INT_001 或 INT_Dev00_Probe），收到: " + nm);
                return 2;
            }
            if (xml.Contains(">" + nm + ext + "<")) { Console.WriteLine("ABORT: node already registered: " + nm + ext); return 2; }
            if (!scratch && !File.Exists(Path.Combine(proj, clone))) { Console.WriteLine("ABORT: clone source missing: " + clone); return 2; }
            recs.AppendFormat(PTPL, nid++, ft, pt, nm, now, nm + ext, pou);
            nodePlans.Add(new object[] { nm, ext, scratch ? "" : clone, d, isLdPou });
        }
        string newXml = xml.Replace("</project>", recs.ToString() + "</project>");
        if (nextPou > maxSub)
            newXml = System.Text.RegularExpressions.Regex.Replace(newXml, "<MaxSubID>\\d+</MaxSubID>", "<MaxSubID>" + nextPou + "</MaxSubID>");
        byte[] newHcp = HcpEncrypt(Encoding.Unicode.GetBytes(newXml));

        string outDir = emit ?? proj;
        if (emit != null && !Directory.Exists(outDir)) Directory.CreateDirectory(outDir);
        var report = new List<string>();
        foreach (var s in structs)
        {
            var d = D(s); string nm = S(Get(d, "name"));
            byte[] data = BuildStru(h217, nm, L(Get(d, "members")) ?? new List<object>());
            report.Add(nm + ".stru " + data.Length + " B");
            if (!dry) File.WriteAllBytes(Path.Combine(outDir, nm + ".stru"), data);
        }
        foreach (var e in enums)
        {
            var d = D(e); string nm = S(Get(d, "name"));
            byte[] data = BuildEnum(h217, nm, L(Get(d, "members")) ?? new List<object>());
            report.Add(nm + ".enum " + data.Length + " B (ver 5.03)");
            if (!dry) File.WriteAllBytes(Path.Combine(outDir, nm + ".enum"), data);
        }
        foreach (var np in nodePlans)
        {
            string nm = (string)np[0], ext = (string)np[1], clone = (string)np[2];
            var nd = D(np[3]);
            bool isLdPou = (bool)np[4];
            var iface = L(Get(nd, "interface"));
            bool scratch = clone.Length == 0;
            if (ext == ".LD")
            {
                byte[] ldData = scratch ? BuildLd(h217, null) : File.ReadAllBytes(Path.Combine(proj, clone));
                if (!dry) File.WriteAllBytes(Path.Combine(outDir, nm + ext), ldData);
                report.Add(nm + ext + " " + ldData.Length + " B (" + (scratch ? "generated empty LD" : "clone " + clone) + ")");
                continue;
            }
            string srcLabel = scratch ? "skeleton " + (ext == ".ST" ? "st-empty" : ext == ".FC" ? "fc-empty" : "fb-empty") : "clone " + clone;
            byte[] src = scratch
                ? ReadSkeleton(ext)
                : File.ReadAllBytes(Path.Combine(proj, clone));
            if (ext == ".ST")
            {
                if (!dry) File.WriteAllBytes(Path.Combine(outDir, nm + ext), src);
                report.Add(nm + ext + " " + src.Length + " B (" + srcLabel + ", container name-free)");
            }
            else
            {
                // .FB/.FC (both ST and LD): rebuild interface section, then for LD splice empty LD body at h2+205
                byte[] cp = RenameFb(src, nm);
                string ifNote = ext == ".FC" ? "name field written"
                    : "name field rebuilt " + src[217] + " -> " + U8.GetBytes(nm).Length + " chars";
                if (iface != null && iface.Count > 0)
                {
                    cp = WithInterface(cp, ext, nm, iface, proj);
                    ifNote += ", interface " + iface.Count + " var(s)";
                    string warn = ComplexIfaceWarning(iface);
                    if (warn.Length > 0) report.Add("WARN " + nm + ext + ": " + warn);
                }
                if (isLdPou)
                {
                    cp = SpliceNestedLdBody(cp, ext, BuildLd(h217, null));
                    ifNote += ", LD body";
                }
                if (!dry) File.WriteAllBytes(Path.Combine(outDir, nm + ext), cp);
                report.Add(nm + ext + " " + cp.Length + " B (" + srcLabel + ", " + ifNote + ")");
            }
        }
        if (gvl.Count > 0)
        {
            var r0 = D(gvl[0]);
            string k0 = S(Get(r0, "kind"));
            string t0 = S(Get(r0, "type"));
            int c0 = k0 == "enum" ? 0x4000 : k0 == "struct" ? 0x40 : CodeOf(t0);
            if (c0 == 0x40 || c0 == 0x80 || c0 == 0x100 || c0 == 0x800 || c0 == 0x4000)
            {
                Console.WriteLine("WARN: gvl row #1 is a descriptor-bearing type (struct/enum/array/STRING).");
                Console.WriteLine("WARN: measured (r9/r11 vs R7/R8/r12): the app then reads the WHOLE .gvt as EMPTY.");
                Console.WriteLine("WARN: move a basic-type row (BOOL/INT/DINT/REAL/IP/BYTE) to gvl position 1.");
            }
            byte[] data = BuildGvl(h217, gvl);
            report.Add(Path.GetFileName(gvts[0]) + " rewritten: " + data.Length + " B, " + gvl.Count + " rows");
            if (!dry) File.WriteAllBytes(emit == null ? gvts[0] : Path.Combine(outDir, Path.GetFileName(gvts[0])), data);
        }
        foreach (var gp in gvlPlans)
        {
            string gnm = (string)gp[0];
            var rows = (List<object>)gp[1];
            bool isNew = (bool)gp[2];
            if (rows.Count > 0)
            {
                var r0 = D(rows[0]);
                string k0 = S(Get(r0, "kind"));
                string t0 = S(Get(r0, "type"));
                int c0 = k0 == "enum" ? 0x4000 : k0 == "struct" ? 0x40 : CodeOf(t0);
                if (c0 == 0x40 || c0 == 0x80 || c0 == 0x100 || c0 == 0x800 || c0 == 0x4000)
                {
                    Console.WriteLine("WARN: gvls[" + gnm + "] row #1 is a descriptor-bearing type (struct/enum/array/STRING).");
                    Console.WriteLine("WARN: move a basic-type row (BOOL/INT/DINT/REAL/IP/BYTE) to position 1 so AutoShop reads it properly.");
                }
            }
            byte[] data = BuildGvl(h217, rows);
            string fname = gnm + ".gvt";
            report.Add(fname + " " + (isNew ? "created" : "rewritten") + ": " + data.Length + " B, " + rows.Count + " rows");
            if (!dry) File.WriteAllBytes(Path.Combine(outDir, fname), data);
        }
        var bodies = L(Get(spec, "bodies"));
        if (bodies != null && bodies.Count > 0)
        {
            foreach (var bb in bodies)
            {
                var d = D(bb);
                string file = S(Get(d, "file"));
                string text = S(Get(d, "text"));
                string srcPath = Path.Combine(proj, file);
                string emitPath = emit == null ? null : Path.Combine(emit, file);
                bool planned = false;
                foreach (var np in nodePlans)
                    if (((string)np[0] + (string)np[1]).Equals(file, StringComparison.OrdinalIgnoreCase)) { planned = true; break; }
                if (!File.Exists(srcPath) && !planned) throw new ArgumentException("body target missing: " + srcPath);
                if (dry) { report.Add("body " + file + " (" + U8.GetBytes(text ?? "").Length + " B, dry)"); continue; }
                if (emit != null && !planned && !File.Exists(emitPath))
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(emitPath) ?? emit);
                    File.Copy(srcPath, emitPath, true);
                }
                if (emit != null) srcPath = emitPath;
                WriteBodyFile(srcPath, text);
                report.Add("body " + file + " written");
            }
        }
        if (ldBodies0.Count > 0)
        {
            foreach (var lb in ldBodies0)
            {
                var d = D(lb);
                string file = S(Get(d, "file"));
                string fext = Path.GetExtension(file).ToUpperInvariant();
                var nets = L(Get(d, "networks")) ?? new List<object>();
                string srcPath = Path.Combine(proj, file);
                string dstPath = emit == null ? srcPath : Path.Combine(emit, file);
                bool planned = false;
                foreach (var np in nodePlans)
                    if (((string)np[0] + (string)np[1]).Equals(file, StringComparison.OrdinalIgnoreCase)) { planned = true; break; }
                if (!File.Exists(srcPath) && !planned) throw new ArgumentException("ld_bodies target missing: " + srcPath);
                byte[] ldBytes = BuildLd(h217, nets);
                if (dry) { report.Add("ld_body " + file + " (" + ldBytes.Length + " B LD payload, " + nets.Count + " network(s), dry)"); continue; }
                if (emit != null) Directory.CreateDirectory(Path.GetDirectoryName(dstPath) ?? emit);
                if (fext == ".FB" || fext == ".FC")
                {
                    string containerSrc = File.Exists(dstPath) ? dstPath : srcPath;
                    byte[] container = File.ReadAllBytes(containerSrc);
                    byte[] merged = SpliceNestedLdBody(container, fext, ldBytes);
                    File.WriteAllBytes(dstPath, merged);
                    report.Add("ld_body " + file + " written (" + merged.Length + " B nested LD, " + nets.Count + " network(s))");
                }
                else
                {
                    File.WriteAllBytes(dstPath, ldBytes);
                    report.Add("ld_body " + file + " written (" + ldBytes.Length + " B, " + nets.Count + " network(s))");
                }
            }
        }
        if (hasFbInstances)
        {
            string mode = S(Get(spec, "fb_instances_mode")).Trim().ToLowerInvariant();
            bool merge = (mode == "merge");
            string fbiName = "\u529F\u80FD\u5757\u5B9E\u4F8B.fbi"; // 功能块实例.fbi
            string fbiSrc = Path.Combine(proj, fbiName);
            if (!File.Exists(fbiSrc))
            {
                var fbFiles = Directory.GetFiles(proj, "*.fbi");
                if (fbFiles.Length > 0) { fbiSrc = fbFiles[0]; fbiName = Path.GetFileName(fbiSrc); }
                else throw new ArgumentException("功能块实例 .fbi 模板不存在于工程目录: " + proj);
            }
            byte[] fbiOrig = File.ReadAllBytes(fbiSrc);
            var items = merge ? ParseFbiItems(fbiOrig) : new List<FbiRec>();
            foreach (var fi in fbInstances)
            {
                var d = D(fi);
                string iname = S(Get(d, "name")).Trim();
                string itype = S(Get(d, "type")).Trim();
                if (iname.Length == 0 || itype.Length == 0)
                    throw new ArgumentException("fb_instances[] item needs non-empty 'name' and 'type' (e.g. name='fbMotor1', type='FB_LdStartStop')");
                CheckName(iname, "功能块实例");
                string icmt = S(Get(d, "comment"));
                string iinit = S(Get(d, "init"));
                bool iretain = Get(d, "retain") is bool && (bool)Get(d, "retain");
                bool updated = false;
                if (merge)
                {
                    for (int k = 0; k < items.Count; k++)
                    {
                        if (string.Equals(items[k].Name, iname, StringComparison.OrdinalIgnoreCase))
                        {
                            items[k].Type = itype; items[k].Comment = icmt; items[k].Init = iinit; items[k].Retain = iretain;
                            updated = true; break;
                        }
                    }
                }
                if (!updated) items.Add(new FbiRec { Name = iname, Type = itype, Comment = icmt, Init = iinit, Retain = iretain });
            }
            byte[] fbiData = BuildFbi(fbiOrig, items);
            string fbiDst = emit == null ? fbiSrc : Path.Combine(outDir, fbiName);
            report.Add(fbiName + " " + (dry ? "(dry) " : "written: ") + fbiData.Length + " B, " + items.Count + " instance(s)" + (merge ? " [merge]" : " [replace]"));
            if (!dry) File.WriteAllBytes(fbiDst, fbiData);
        }
        if (hasSoftElems)
        {
            string mode = S(Get(spec, "soft_elems_mode")).Trim().ToLowerInvariant();
            bool merge = (mode == "merge");
            string gdtSrc = Path.Combine(proj, "VarList.gdt");
            byte[] hdr207 = ReadGdtHeader207(gdtSrc);
            var items = (merge && File.Exists(gdtSrc)) ? ParseGdtItems(File.ReadAllBytes(gdtSrc)) : new List<SoftElemRec>();
            foreach (var se in softElems)
            {
                var d = D(se);
                string addr = S(Get(d, "addr")).Trim().ToUpperInvariant();
                if (addr.Length == 0) throw new ArgumentException("soft_elems[] item needs non-empty 'addr' (e.g. M0, D0, X0)");
                string name = S(Get(d, "name")).Trim();
                string cmt = S(Get(d, "comment"));
                uint flags = Get(d, "flags") != null ? Convert.ToUInt32(Get(d, "flags")) : 0u;
                bool updated = false;
                if (merge)
                {
                    for (int k = 0; k < items.Count; k++)
                    {
                        if (string.Equals(items[k].Addr, addr, StringComparison.OrdinalIgnoreCase))
                        {
                            items[k].Name = name;
                            items[k].Comment = cmt;
                            items[k].Flags = flags;
                            updated = true;
                            break;
                        }
                    }
                }
                if (!updated) items.Add(new SoftElemRec { Name = name, Addr = addr, Comment = cmt, Flags = flags });
            }
            byte[] gdtData = BuildGdt(hdr207, items);
            string gdtDst = emit == null ? gdtSrc : Path.Combine(outDir, "VarList.gdt");
            report.Add("VarList.gdt " + (dry ? "(dry) " : "written: ") + gdtData.Length + " B, " + items.Count + " row(s)" + (merge ? " [merge]" : " [replace]"));
            if (!dry) File.WriteAllBytes(gdtDst, gdtData);
        }
        if (hasSoftElemBits)
        {
            string mode = S(Get(spec, "soft_elem_bits_mode")).Trim().ToLowerInvariant();
            bool merge = (mode == "merge");
            string gdtxSrc = Path.Combine(proj, "ElemBitComm.gdtx");
            byte[] hdr207 = ReadGdtHeader207(File.Exists(gdtxSrc) ? gdtxSrc : Path.Combine(proj, "VarList.gdt"));
            var items = (merge && File.Exists(gdtxSrc)) ? ParseGdtxItems(File.ReadAllBytes(gdtxSrc)) : new List<SoftElemBitRec>();
            foreach (var sbItem in softElemBits)
            {
                var d = D(sbItem);
                string bit = S(Get(d, "bit")).Trim().ToUpperInvariant();
                if (bit.Length == 0) throw new ArgumentException("soft_elem_bits[] item needs non-empty 'bit' (e.g. D0.0)");
                string word = S(Get(d, "word")).Trim().ToUpperInvariant();
                if (word.Length == 0)
                {
                    int dot = bit.IndexOf('.');
                    word = dot > 0 ? bit.Substring(0, dot) : bit;
                }
                string cmt = S(Get(d, "comment"));
                bool updated = false;
                if (merge)
                {
                    for (int k = 0; k < items.Count; k++)
                    {
                        if (string.Equals(items[k].Bit, bit, StringComparison.OrdinalIgnoreCase))
                        {
                            items[k].Word = word;
                            items[k].Comment = cmt;
                            updated = true;
                            break;
                        }
                    }
                }
                if (!updated) items.Add(new SoftElemBitRec { Word = word, Bit = bit, Comment = cmt });
            }
            byte[] gdtxData = BuildGdtx(hdr207, items);
            string gdtxDst = emit == null ? gdtxSrc : Path.Combine(outDir, "ElemBitComm.gdtx");
            report.Add("ElemBitComm.gdtx " + (dry ? "(dry) " : "written: ") + gdtxData.Length + " B, " + items.Count + " row(s)" + (merge ? " [merge]" : " [replace]"));
            if (!dry) File.WriteAllBytes(gdtxDst, gdtxData);
        }
        report.Add("qwen-index: " + hcps[0] + " " + raw.Length + " -> " + newHcp.Length + " B (+" + (nid - 1 - baseId) + " nodes)");
        if (!dry && emit == null) File.WriteAllBytes(hcps[0], newHcp);
        foreach (var r in report) Console.WriteLine("  " + r);
        Console.WriteLine(dry ? "DRY RUN - nothing written" : (emit != null ? "EMITTED to " + outDir + " (project untouched)" : "DONE closed-state generation"));
        return 0;
    }

    // Program body (verified 2026-12-03 wb1/wb2: closed write -> UI read identical -> F7 0 errors).
    //   .ST      : [217B hdr][u32 LE len @217][ct @221][trailing xref preserved]
    //   .FB/.FC  : section2 is a NESTED container; h2 = 2nd "AutoShop"+seal header (>=218),
    //              len @h2+205, ct @h2+209.  Cipher = the SAME SclSoftware transform,
    //              phase computed from 0 within the body segment (not the file offset).
    static int FindNestedHeader(byte[] d)
    {
        byte[] seal = Encoding.ASCII.GetBytes("clQobtqa");
        for (int i = 218; i + 39 < d.Length; i++)
        {
            if (d[i] != (byte)'A') continue;
            bool ok = true;
            for (int k = 0; k < 8 && ok; k++)
                if (d[i + k] != Encoding.ASCII.GetBytes("AutoShop")[k] || d[i + 31 + k] != seal[k]) ok = false;
            if (ok) return i;
        }
        return -1;
    }

    static bool BodyLocate(byte[] d, string ext, out int lenOff, out int ctOff)
    {
        lenOff = -1; ctOff = -1;
        if (ext == ".ST") { lenOff = 217; ctOff = 221; return true; }
        int h2 = FindNestedHeader(d);
        if (h2 < 0) return false;
        lenOff = h2 + 205; ctOff = h2 + 209;
        return lenOff + 4 <= d.Length;
    }

    // Ladder Diagram (.LD) closed-state builder & reader (verified byte-exact against V4.11.0.5
    // SBR_LD_Empty.LD 1594 B & SBR_LD_Demo.LD 2186 B with 0 byte diffs on 2026-12-07).
    // Layout: [217B common header][u16 elemCnt][elements...][u32 connCnt][connectors...]
    //         [u16 0][u32 0xFF][u32 nextConn][u32 netCnt][u16 netRows...][u32 rungCnt][u16 rungRows...]
    //         [u32 idxCnt][(u32 elemId, u32 0xFFFFFFFF)...]
    class LdElemRec
    {
        public uint Type, Col, Row, ConnStart, ConnEnd, F28;
        public ushort NetNo, Span;
        public string Text;
        public bool IsBlock;
        public bool IsFbCall;
        public string BlockName;
        public string InstanceName;
        public ushort NIn, NOut;
        public List<string> BlockVals;
        public List<string> BlockPins;
        public uint Id { get { return Row * 100u + Col; } }
    }
    class LdConnRec
    {
        public uint Id;
        public List<uint> Heads = new List<uint>();
        public List<uint> Tails = new List<uint>();
    }

    static bool IsCompareContactOp(string op)
    {
        return op == "CMP" || op.StartsWith("LD=") || op.StartsWith("LD>") || op.StartsWith("LD<")
            || op.StartsWith("LDD=") || op.StartsWith("LDD>") || op.StartsWith("LDD<")
            || op.StartsWith("AND=") || op.StartsWith("AND>") || op.StartsWith("AND<")
            || op.StartsWith("ANDD=") || op.StartsWith("ANDD>") || op.StartsWith("ANDD<")
            || op.StartsWith("OR=") || op.StartsWith("OR>") || op.StartsWith("OR<")
            || op.StartsWith("ORD=") || op.StartsWith("ORD>") || op.StartsWith("ORD<")
            || op.StartsWith("FLDD") || op.StartsWith("FANDD") || op.StartsWith("FORD")
            || op == "BLD" || op == "BLDI" || op == "BAND" || op == "BANDI" || op == "BOR" || op == "BORI";
    }

    static LdElemRec ResolveLdItem(Dictionary<string, object> item)
    {
        string opRaw = S(Get(item, "op")).Trim();
        string op = opRaw.ToUpperInvariant();
        string arg = S(Get(item, "arg")).Trim();
        object rawType = Get(item, "type");
        object rawSpan = Get(item, "span");
        var valsObj = L(Get(item, "vals"));
        object rawNin = Get(item, "nin");
        object rawNout = Get(item, "nout");

        var rec = new LdElemRec();
        uint etype = 0, f28 = 0;
        ushort span = 1;
        string text = "";

        // User FB call block in LD (elem_type=15, verified byte-exact against AutoShop V4.11.0.5):
        // {"op":"CALL_FB","fb":"FB_TestCtrl","inst":"fbTest1","nin":1,"nout":1,"vals":["M0","M1"],"pins":["IN_xStart","OUT_xRun"]}
        // Note: AutoShop's fixed enable pin is En (power rail on left, driven by preceding LD contact) and ENO (right).
        string instName = S(Get(item, "inst")).Trim();
        if (instName.Length == 0) instName = S(Get(item, "instance")).Trim();
        bool isFbCallOp = (op == "CALL_FB" || op == "FB" || (rawType != null && Convert.ToUInt32(rawType) == 15) || instName.Length > 0);
        if (isFbCallOp)
        {
            string fbName = S(Get(item, "fb")).Trim();
            if (fbName.Length == 0) fbName = S(Get(item, "name")).Trim();
            if (fbName.Length == 0) fbName = S(Get(item, "fb_type")).Trim();
            if (fbName.Length == 0 && op != "CALL_FB" && op != "FB" && op != "BLOCK") fbName = opRaw;
            if (fbName.Length == 0) throw new ArgumentException("LD CALL_FB needs 'fb' (FB type name, e.g. 'FB_TestCtrl')");
            if (instName.Length == 0) throw new ArgumentException("LD CALL_FB '" + fbName + "' needs 'inst' (FB instance name, e.g. 'fbTest1')");
            ushort nin = rawNin != null ? Convert.ToUInt16(rawNin) : (ushort)0;
            ushort nout = rawNout != null ? Convert.ToUInt16(rawNout) : (ushort)0;
            var vals = new List<string>();
            if (valsObj != null) foreach (var v in valsObj) vals.Add(S(v).Trim());
            if (vals.Count != nin + nout)
                throw new ArgumentException("LD CALL_FB '" + fbName + "' expects " + (nin + nout) + " vals (nin+nout, excluding fixed En/ENO rail), got " + vals.Count);
            var pins = new List<string>();
            var pinsObj = L(Get(item, "pins"));
            if (pinsObj != null && pinsObj.Count > 0)
            {
                if (pinsObj.Count != nin + nout)
                    throw new ArgumentException("LD CALL_FB '" + fbName + "' expects " + (nin + nout) + " pins (nin+nout, excluding fixed En/ENO rail), got " + pinsObj.Count);
                for (int pi = 0; pi < pinsObj.Count; pi++)
                {
                    string ps = S(pinsObj[pi]).Trim();
                    string basePin = ps.Contains("|") ? ps.Substring(0, ps.IndexOf('|')).Trim() : ps;
                    if (basePin.Equals("En", StringComparison.OrdinalIgnoreCase) || basePin.Equals("ENO", StringComparison.OrdinalIgnoreCase))
                        throw new ArgumentException("AutoShop 梯形图调用 FB 时，使能接口固定为 En（右侧固定 ENO），由功能块左侧的触点能流直接驱动（如 {\"op\":\"LD\",\"arg\":\"M8000\"}），请不要把 '" + basePin + "' 放进 pins/vals 或计入 nin/nout！");
                    string dirSuffix = (pi < nin) ? "|1|0" : "|1|1";
                    pins.Add(ps.Contains("|") ? ps : (ps + dirSuffix));
                }
            }
            else
            {
                for (int i = 0; i < nin; i++) pins.Add("IN" + (i + 1) + "|1|0");
                for (int i = 0; i < nout; i++) pins.Add("OUT" + (i + 1) + "|1|1");
            }
            rec.Type = 15;
            rec.Span = rawSpan != null ? Convert.ToUInt16(rawSpan) : (ushort)5;
            rec.Text = "CALL_FB " + fbName + " " + instName + (vals.Count > 0 ? (" " + string.Join(" ", vals.ToArray())) : "");
            rec.IsBlock = true;
            rec.IsFbCall = true;
            rec.BlockName = fbName;
            rec.InstanceName = instName;
            rec.NIn = nin;
            rec.NOut = nout;
            rec.BlockVals = vals;
            rec.BlockPins = pins;
            return rec;
        }

        // Built-in CLDBlock (elem_type=14): {"op":"BLOCK","name":"TONR","nin":2,"nout":2,"vals":["K1000","M81","M82","D250"]}
        // or shorthand {"op":"TONR","nin":2,"nout":2,"vals":[...]}
        if (op == "BLOCK" || (rawType != null && Convert.ToUInt32(rawType) == 14) || (valsObj != null && rawNin != null && rawNout != null))
        {
            string bname = S(Get(item, "name")).Trim();
            if (bname.Length == 0 && op != "BLOCK") bname = opRaw;
            if (bname.Length == 0) throw new ArgumentException("LD BLOCK needs 'name' (e.g. TONR, MC_Power)");
            if (bname.StartsWith("FB_", StringComparison.OrdinalIgnoreCase))
                throw new ArgumentException("在 LD 梯形图中调用自定义功能块 '" + bname + "' 请用 op='CALL_FB' 并传 fb='" + bname + "' 与 inst='<实例名>'（左侧触点驱动固定使能引脚 En），不要用内置 BLOCK！");
            ushort nin = rawNin != null ? Convert.ToUInt16(rawNin) : (ushort)0;
            ushort nout = rawNout != null ? Convert.ToUInt16(rawNout) : (ushort)0;
            var vals = new List<string>();
            if (valsObj != null) foreach (var v in valsObj) vals.Add(S(v).Trim());
            if (vals.Count != nin + nout)
                throw new ArgumentException("LD BLOCK '" + bname + "' expects " + (nin + nout) + " vals (nin+nout, excluding fixed En/ENO rail), got " + vals.Count);
            var pins = new List<string>();
            var pinsObj = L(Get(item, "pins"));
            if (pinsObj != null && pinsObj.Count > 0)
            {
                if (pinsObj.Count != nin + nout)
                    throw new ArgumentException("LD BLOCK '" + bname + "' expects " + (nin + nout) + " pins (nin+nout, excluding fixed En/ENO rail), got " + pinsObj.Count);
                for (int pi = 0; pi < pinsObj.Count; pi++)
                {
                    string ps = S(pinsObj[pi]).Trim();
                    string basePin = ps.Contains("|") ? ps.Substring(0, ps.IndexOf('|')).Trim() : ps;
                    if (basePin.Equals("En", StringComparison.OrdinalIgnoreCase) || basePin.Equals("ENO", StringComparison.OrdinalIgnoreCase))
                        throw new ArgumentException("AutoShop 梯形图功能块的使能引脚固定为 En（输出固定 ENO），由左侧触点能流直接驱动，请不要把 '" + basePin + "' 放进 pins/vals 或计入 nin/nout！");
                    string dirSuffix = (pi < nin) ? "|1|0" : "|1|1";
                    pins.Add(ps.Contains("|") ? ps : (ps + dirSuffix));
                }
            }
            else
            {
                for (int i = 0; i < nin; i++) pins.Add("IN" + (i + 1) + "|1|0");
                for (int i = 0; i < nout; i++) pins.Add("OUT" + (i + 1) + "|1|1");
            }
            rec.Type = 14;
            rec.Span = rawSpan != null ? Convert.ToUInt16(rawSpan) : (ushort)1;
            rec.Text = vals.Count > 0 ? (bname + " " + string.Join(" ", vals.ToArray())) : bname;
            rec.IsBlock = true;
            rec.BlockName = bname;
            rec.NIn = nin;
            rec.NOut = nout;
            rec.BlockVals = vals;
            rec.BlockPins = pins;
            return rec;
        }

        if (rawType != null)
        {
            etype = Convert.ToUInt32(rawType);
            text = arg.Length > 0 ? arg : (etype == 4 || etype == 7 || etype == 8 || etype == 9 || etype == 12 || etype == 13 ? "" : opRaw);
            span = rawSpan != null ? Convert.ToUInt16(rawSpan) : (ushort)(etype == 5 ? Math.Max(2, text.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries).Length) : etype == 10 ? 2 : 1);
            rec.Type = etype; rec.Text = text; rec.Span = span; rec.F28 = 0;
            return rec;
        }

        if (op == "LD" || op == "AND" || op == "OR" || op == "NO" || op == "CONTACT_ON")
        {
            etype = 0; text = arg; span = (ushort)(NameWidth(text) >= 14 ? 2 : 1);
        }
        else if (op == "LDI" || op == "ANDI" || op == "ORI" || op == "NC" || op == "CONTACT_OFF")
        {
            etype = 1; text = arg; span = (ushort)(NameWidth(text) >= 14 ? 2 : 1);
        }
        else if (op == "LDP" || op == "ANDP" || op == "ORP" || op == "UP")
        {
            etype = 2; text = arg; span = (ushort)(NameWidth(text) >= 14 ? 2 : 1);
        }
        else if (op == "LDF" || op == "ANDF" || op == "ORF" || op == "DOWN")
        {
            etype = 3; text = arg; span = (ushort)(NameWidth(text) >= 14 ? 2 : 1);
        }
        else if (op == "OUT" || op == "COIL")
        {
            etype = 6; text = arg; span = (ushort)(NameWidth(text) >= 14 ? 2 : 1);
        }
        else if (op == "HLINE" || op == "LINE" || op == "WIRE")
        {
            etype = 7; text = ""; span = 1;
        }
        else if (op == "INV")
        {
            etype = 9; text = ""; span = 1;
        }
        else if (op == "MEP")
        {
            etype = 12; text = ""; span = 1;
        }
        else if (op == "MEF")
        {
            etype = 13; text = ""; span = 1;
        }
        else if (op == "ILD")
        {
            etype = 18; text = arg; span = 1;
        }
        else if (op == "ILDI")
        {
            etype = 19; text = arg; span = 1;
        }
        else if (op == "IOUT")
        {
            etype = 22; text = arg; span = 1;
        }
        else if (IsCompareContactOp(op))
        {
            etype = 10;
            text = op == "CMP" ? arg : (arg.Length > 0 ? (arg.ToUpperInvariant().StartsWith(op + " ") ? arg : opRaw + " " + arg) : opRaw);
            span = 2;
        }
        else if (op == "INST" || op == "CMD")
        {
            etype = 5; text = arg;
            int toks = text.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries).Length;
            span = (ushort)Math.Max(2, Math.Min(12, toks));
        }
        else if (op.Length > 0)
        {
            // Application instruction shorthand, e.g. {"op":"MOV", "arg":"K10 D0"} -> "MOV K10 D0"
            etype = 5;
            text = arg.Length > 0 ? (arg.ToUpperInvariant().StartsWith(op + " ") ? arg : opRaw + " " + arg) : opRaw;
            int toks = text.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries).Length;
            span = (ushort)Math.Max(2, Math.Min(12, toks));
        }
        else
        {
            throw new ArgumentException("LD item needs 'op' (LD|LDI|LDP|LDF|INV|MEP|MEF|CMP|OUT|INST|BLOCK|<cmd>)");
        }
        if (rawSpan != null) span = Convert.ToUInt16(rawSpan);
        if (text.Length == 0 && etype != 4 && etype != 7 && etype != 8 && etype != 9 && etype != 12 && etype != 13)
            throw new ArgumentException("LD item '" + op + "' needs non-empty 'arg'");
        rec.Type = etype; rec.Text = text; rec.Span = span; rec.F28 = f28;
        return rec;
    }

    static byte[] BuildLd(byte[] h217, List<object> networks)
    {
        var elems = new List<LdElemRec>();
        var conns = new List<LdConnRec>();
        var connMap = new Dictionary<uint, LdConnRec>();
        Func<uint, LdConnRec> getConn = (cid) =>
        {
            LdConnRec c;
            if (!connMap.TryGetValue(cid, out c))
            {
                c = new LdConnRec { Id = cid };
                connMap[cid] = c;
                conns.Add(c);
            }
            return c;
        };
        getConn(0); // left power rail
        uint nextConn = 1;
        var netRows = new List<ushort>();
        var rungRows = new List<ushort>();
        int srcCount = networks == null ? 0 : networks.Count;
        int totalNets = Math.Max(15, srcCount);
        uint curRow = 0;

        for (int ni = 0; ni < totalNets; ni++)
        {
            Dictionary<string, object> nd = (ni < srcCount) ? D(networks[ni]) : null;
            string cmt = nd != null ? S(Get(nd, "comment")) : "";
            if (cmt.Length == 0) cmt = "\u7F51\u7EDC\u6CE8\u91CA"; // "网络注释"
            elems.Add(new LdElemRec
            {
                Type = 11, Col = 0, Row = curRow, NetNo = (ushort)(ni + 1),
                ConnStart = 0, ConnEnd = 0, Span = 12, Text = cmt, F28 = 0
            });
            netRows.Add((ushort)curRow);
            var branches = nd != null ? L(Get(nd, "branches")) : null;
            if ((branches == null || branches.Count == 0) && nd != null)
            {
                var singleItems = L(Get(nd, "items"));
                if (singleItems != null && singleItems.Count > 0)
                    branches = new List<object> { singleItems };
            }
            if (branches == null || branches.Count == 0)
            {
                curRow += 3;
                continue;
            }
            uint baseRow = curRow + 1;
            rungRows.Add((ushort)baseRow);

            // Branch 0: main trunk on row = baseRow
            var mainItems = L(branches[0]) ?? new List<object>();
            if (mainItems.Count == 0) throw new ArgumentException("LD network #" + (ni + 1) + " branches[0] is empty");
            var colConnIn = new List<uint>();  // connector entering item i
            var colConnOut = new List<uint>(); // connector leaving item i
            var itemCols = new List<uint>();   // actual grid column of item i
            var mainElems = new List<LdElemRec>(); // main trunk element refs (for setting F28 vertical-line flag)
            uint curIn = 0;
            uint curCol = 0;
            uint maxRowAdvance = (uint)(2 * branches.Count);
            for (int c = 0; c < mainItems.Count; c++)
            {
                var el = ResolveLdItem(D(mainItems[c]));
                uint curOut = nextConn++;
                el.Col = curCol;
                el.Row = baseRow;
                el.NetNo = 0;
                el.ConnStart = curIn;
                el.ConnEnd = curOut;
                elems.Add(el);
                mainElems.Add(el);
                getConn(curIn).Heads.Add(el.Id);
                getConn(curOut).Tails.Add(el.Id);
                colConnIn.Add(curIn);
                colConnOut.Add(curOut);
                itemCols.Add(curCol);
                curIn = curOut;
                curCol += el.Span;
                if (el.IsBlock)
                {
                    uint bh = (uint)Math.Max(6, 2 * Math.Max((int)el.NIn + 1, (int)el.NOut + 1) + 2);
                    if (bh > maxRowAdvance) maxRowAdvance = bh;
                }
            }

            // Branches 1..k: parallel branches on row = baseRow + 2 * b
            for (int b = 1; b < branches.Count; b++)
            {
                var bItems = L(branches[b]) ?? new List<object>();
                if (bItems.Count == 0) continue;
                uint brow = baseRow + (uint)(2 * b);
                var firstItem = D(bItems[0]);
                int startIdx = Get(firstItem, "start_col") != null ? Convert.ToInt32(Get(firstItem, "start_col")) : 0;
                int mergeIdx = Get(firstItem, "merge_col") != null ? Convert.ToInt32(Get(firstItem, "merge_col")) : (startIdx + bItems.Count);
                if (startIdx < 0 || startIdx >= colConnIn.Count)
                    throw new ArgumentException("LD parallel start_col out of range: " + startIdx);
                uint bIn = colConnIn[startIdx];
                uint bCol = itemCols[startIdx];
                bool hasMerge = (mergeIdx >= 0 && mergeIdx < colConnIn.Count);
                uint targetMergeCol = hasMerge ? itemCols[mergeIdx] : 0;
                // F28=1 tells AutoShop to draw the downward vertical line on the left edge of the trunk element
                if (startIdx > 0 && startIdx < mainElems.Count) mainElems[startIdx].F28 = 1;
                if (hasMerge && mergeIdx > 0 && mergeIdx < mainElems.Count) mainElems[mergeIdx].F28 = 1;
                for (int k = 0; k < bItems.Count; k++)
                {
                    var el = ResolveLdItem(D(bItems[k]));
                    bool isLast = (k == bItems.Count - 1);
                    bool exactMerge = isLast && hasMerge && !el.IsBlock && (bCol + el.Span == targetMergeCol);
                    uint bOut = exactMerge ? colConnIn[mergeIdx] : nextConn++;
                    el.Col = bCol;
                    el.Row = brow;
                    el.NetNo = 0;
                    el.ConnStart = bIn;
                    el.ConnEnd = bOut;
                    elems.Add(el);
                    getConn(bIn).Heads.Add(el.Id);
                    getConn(bOut).Tails.Add(el.Id);
                    bIn = bOut;
                    bCol += el.Span;
                    if (el.IsBlock)
                    {
                        uint bh = (uint)(2 * b) + (uint)Math.Max(6, 2 * Math.Max((int)el.NIn + 1, (int)el.NOut + 1) + 2);
                        if (bh > maxRowAdvance) maxRowAdvance = bh;
                    }
                }
                // Auto-bridge horizontal gap with HLINE elements so right edge aligns with merge_col
                if (hasMerge && bCol < targetMergeCol)
                {
                    while (bCol < targetMergeCol)
                    {
                        bool isFinalBridge = (bCol + 1 == targetMergeCol);
                        uint hOut = isFinalBridge ? colConnIn[mergeIdx] : nextConn++;
                        var hl = new LdElemRec
                        {
                            Type = 7, Col = bCol, Row = brow, NetNo = 0,
                            ConnStart = bIn, ConnEnd = hOut, Span = 1, Text = "", F28 = 0
                        };
                        elems.Add(hl);
                        getConn(bIn).Heads.Add(hl.Id);
                        getConn(hOut).Tails.Add(hl.Id);
                        bIn = hOut;
                        bCol += 1;
                    }
                }
            }
            curRow = baseRow + maxRowAdvance;
        }

        var ms = new MemoryStream();
        ms.Write(h217, 0, 217);
        PutLE(ms, elems.Count, 2);
        foreach (var e in elems)
        {
            PutLE(ms, e.Id, 4);
            PutLE(ms, e.Type, 4);
            PutLE(ms, 0, 2);
            PutLE(ms, e.Col, 4);
            PutLE(ms, e.Row, 4);
            PutLE(ms, e.NetNo, 2);
            PutLE(ms, e.Id, 4);
            PutLE(ms, 0, 4);
            PutLE(ms, e.F28, 4);
            PutLE(ms, 0, 4);
            PutLE(ms, e.ConnStart, 4);
            PutLE(ms, e.ConnEnd, 4);
            PutLE(ms, e.Span, 2);
            EscM(ms, Eb(e.Text));
            PutLE(ms, e.Type, 4);
            PutLE(ms, e.Type == 11 ? 1 : (e.IsFbCall ? 4 : 2), 4);
            PutLE(ms, -1, 4);
            PutLE(ms, 0, 4);
            PutLE(ms, e.IsFbCall ? 15 : 9999, 4);
            if (e.IsFbCall)
            {
                EscM(ms, Eb("0.01"));
                EscM(ms, Eb("???"));
                EscM(ms, Eb(e.InstanceName));
                PutLE(ms, e.NIn, 2);
                PutLE(ms, e.NOut, 2);
                int pCount = 1 + e.BlockVals.Count + (e.BlockPins != null ? e.BlockPins.Count : 0);
                PutLE(ms, pCount, 2);
                EscM(ms, Eb(e.BlockName));
                foreach (var v in e.BlockVals) EscM(ms, Eb(v));
                if (e.BlockPins != null) foreach (var pn in e.BlockPins) EscM(ms, Eb(pn));
            }
            else if (e.IsBlock)
            {
                EscM(ms, Eb("0.02"));
                EscM(ms, Eb(e.BlockName));
                PutLE(ms, e.NIn, 2);
                PutLE(ms, e.NOut, 2);
                int pCount = 1 + e.BlockVals.Count + (e.BlockPins != null ? e.BlockPins.Count : 0);
                PutLE(ms, pCount, 2);
                EscM(ms, Eb(e.BlockName));
                foreach (var v in e.BlockVals) EscM(ms, Eb(v));
                if (e.BlockPins != null) foreach (var pn in e.BlockPins) EscM(ms, Eb(pn));
            }
        }
        PutLE(ms, conns.Count, 4);
        foreach (var c in conns)
        {
            PutLE(ms, c.Id, 4);
            PutLE(ms, c.Heads.Count, 4); foreach (var h in c.Heads) PutLE(ms, h, 4);
            PutLE(ms, c.Tails.Count, 4); foreach (var t in c.Tails) PutLE(ms, t, 4);
            PutLE(ms, 0, 2);
        }
        PutLE(ms, 0, 2);
        PutLE(ms, 0xFF, 4);
        PutLE(ms, nextConn, 4);
        PutLE(ms, netRows.Count, 4); foreach (var r in netRows) PutLE(ms, r, 2);
        PutLE(ms, rungRows.Count, 4); foreach (var r in rungRows) PutLE(ms, r, 2);
        PutLE(ms, elems.Count, 4);
        foreach (var e in elems) { PutLE(ms, e.Id, 4); PutLE(ms, -1, 4); }
        return ms.ToArray();
    }

    static string ReadEscUtf8(byte[] b, ref int p)
    {
        int slen = b[p++];
        if (slen == 0xFF) { slen = BitConverter.ToUInt16(b, p); p += 2; }
        string s = U8.GetString(b, p, slen);
        p += slen;
        return s;
    }

    static int ReadLdBody(string path, byte[] b)
    {
        if (b.Length < 225) { Console.WriteLine("ABORT: .LD file too short: " + b.Length); return 2; }
        int p = 217;
        int elemCnt = BitConverter.ToUInt16(b, p); p += 2;
        var elems = new List<LdElemRec>();
        for (int i = 0; i < elemCnt; i++)
        {
            p += 4; // mapKey
            uint etype = BitConverter.ToUInt32(b, p); p += 4;
            p += 2;
            uint col = BitConverter.ToUInt32(b, p); p += 4;
            uint row = BitConverter.ToUInt32(b, p); p += 4;
            ushort netNo = BitConverter.ToUInt16(b, p); p += 2;
            p += 4; // elemId
            p += 4; // f24
            uint f28 = BitConverter.ToUInt32(b, p); p += 4;
            p += 4; // f32
            uint cS = BitConverter.ToUInt32(b, p); p += 4;
            uint cE = BitConverter.ToUInt32(b, p); p += 4;
            ushort span = BitConverter.ToUInt16(b, p); p += 2;
            string txt = ReadEscUtf8(b, ref p);
            p += 20;
            var rec = new LdElemRec { Type = etype, Col = col, Row = row, NetNo = netNo, ConnStart = cS, ConnEnd = cE, Span = span, Text = txt, F28 = f28 };
            if (etype == 14)
            {
                rec.IsBlock = true;
                ReadEscUtf8(b, ref p); // version "0.02"
                rec.BlockName = ReadEscUtf8(b, ref p);
                rec.NIn = BitConverter.ToUInt16(b, p); p += 2;
                rec.NOut = BitConverter.ToUInt16(b, p); p += 2;
                int pcnt = BitConverter.ToUInt16(b, p); p += 2;
                rec.BlockVals = new List<string>();
                for (int k = 0; k < pcnt; k++)
                {
                    string ps = ReadEscUtf8(b, ref p);
                    if (k > 0) rec.BlockVals.Add(ps);
                }
            }
            else if (etype == 15)
            {
                rec.IsBlock = true;
                rec.IsFbCall = true;
                ReadEscUtf8(b, ref p); // version "0.01"
                ReadEscUtf8(b, ref p); // placeholder "???"
                rec.InstanceName = ReadEscUtf8(b, ref p);
                rec.NIn = BitConverter.ToUInt16(b, p); p += 2;
                rec.NOut = BitConverter.ToUInt16(b, p); p += 2;
                int pcnt = BitConverter.ToUInt16(b, p); p += 2;
                rec.BlockVals = new List<string>();
                for (int k = 0; k < pcnt; k++)
                {
                    string ps = ReadEscUtf8(b, ref p);
                    if (k == 0) rec.BlockName = ps;
                    else rec.BlockVals.Add(ps);
                }
            }
            elems.Add(rec);
        }
        uint connCnt = BitConverter.ToUInt32(b, p); p += 4;
        var connLines = new List<string>();
        for (int i = 0; i < connCnt; i++)
        {
            uint cid = BitConverter.ToUInt32(b, p); p += 4;
            uint hc = BitConverter.ToUInt32(b, p); p += 4;
            var hs = new List<string>(); for (int k = 0; k < hc; k++) { hs.Add(BitConverter.ToUInt32(b, p).ToString()); p += 4; }
            uint tc = BitConverter.ToUInt32(b, p); p += 4;
            var ts = new List<string>(); for (int k = 0; k < tc; k++) { ts.Add(BitConverter.ToUInt32(b, p).ToString()); p += 4; }
            p += 2;
            connLines.Add("conn#" + cid + " heads=[" + string.Join(",", hs) + "] tails=[" + string.Join(",", ts) + "]");
        }
        elems.Sort((a, c2) => a.Row != c2.Row ? a.Row.CompareTo(c2.Row) : a.Col.CompareTo(c2.Col));
        Console.WriteLine("file=" + Path.GetFileName(path) + " format=LD bytes=" + b.Length + " elems=" + elemCnt + " conns=" + connCnt);
        Console.WriteLine("--- ladder ---");
        foreach (var e in elems)
        {
            if (e.Type == 11)
            {
                if (e.Text != "\u7F51\u7EDC\u6CE8\u91CA")
                    Console.WriteLine("  NET#" + e.NetNo + " (r=" + e.Row + "): " + e.Text);
                continue;
            }
            string tn = e.Type == 0 ? "NO" : e.Type == 1 ? "NC" : e.Type == 2 ? "UP" : e.Type == 3 ? "DOWN"
                : e.Type == 4 ? "T4" : e.Type == 5 ? "INST" : e.Type == 6 ? "OUT" : e.Type == 7 ? "HLINE"
                : e.Type == 8 ? "SPACE" : e.Type == 9 ? "INV" : e.Type == 10 ? "CMP"
                : e.Type == 12 ? "MEP" : e.Type == 13 ? "MEF" : e.Type == 14 ? "BLOCK" : e.Type == 15 ? "CALL_FB"
                : e.Type == 18 ? "ILD" : e.Type == 19 ? "ILDI" : e.Type == 22 ? "IOUT" : ("T" + e.Type);
            string extra = e.IsFbCall ? (" (fb=" + e.BlockName + ",inst=" + e.InstanceName + ",En<-c" + e.ConnStart + ",in=" + e.NIn + ",out=" + e.NOut + ")")
                : e.IsBlock ? (" (in=" + e.NIn + ",out=" + e.NOut + ")") : "";
            Console.WriteLine("  (r=" + e.Row + ",c=" + e.Col + ",id=" + e.Id + ") " + tn + " '" + e.Text + "'" + extra + " [span=" + e.Span + ", c" + e.ConnStart + "->c" + e.ConnEnd + "]");
        }
        Console.WriteLine("--- connectors ---");
        foreach (var cl in connLines) Console.WriteLine("  " + cl);
        return 0;
    }

    // Soft Element Table (VarList.gdt = CGVTItem[]) & Soft Element Bit Comment Table
    // (ElemBitComm.gdtx = CH530ElemBitCommItem[]), verified byte-exact against AutoShop V4.11.0.5
    // on 2026-12-07 (207 B preamble + MFC CObArray with class tag 0x8006 after 4 preamble CLVTItems).
    class SoftElemRec
    {
        public string Name, Addr, Comment;
        public uint Flags;
    }
    class SoftElemBitRec
    {
        public string Word, Bit, Comment;
    }

    static byte[] ReadGdtHeader207(string preferredPath)
    {
        string p = File.Exists(preferredPath) ? preferredPath : Path.Combine(Root, "template", "VarList.gdt");
        if (!File.Exists(p)) throw new FileNotFoundException("Missing VarList.gdt / ElemBitComm.gdtx 207B preamble template: " + p);
        byte[] raw = File.ReadAllBytes(p);
        if (raw.Length < 207) throw new ArgumentException("Invalid .gdt/.gdtx template (<207 B): " + p);
        byte[] h = new byte[207];
        Array.Copy(raw, 0, h, 0, 207);
        return h;
    }

    static uint ReadMfcCount(byte[] b, ref int p)
    {
        ushort c = BitConverter.ToUInt16(b, p); p += 2;
        if (c == 0xFFFF) { uint c32 = BitConverter.ToUInt32(b, p); p += 4; return c32; }
        return c;
    }
    static void WriteMfcCount(MemoryStream ms, int count)
    {
        if (count < 0xFFFF) PutLE(ms, count, 2);
        else { PutLE(ms, 0xFFFF, 2); PutLE(ms, count, 4); }
    }

    static List<SoftElemRec> ParseGdtItems(byte[] b)
    {
        var list = new List<SoftElemRec>();
        if (b.Length < 209) return list;
        int p = 207;
        uint cnt = ReadMfcCount(b, ref p);
        for (uint i = 0; i < cnt; i++)
        {
            ushort tag = BitConverter.ToUInt16(b, p); p += 2;
            if (tag == 0xFFFF)
            {
                p += 2; // schema
                ushort clen = BitConverter.ToUInt16(b, p); p += 2;
                p += clen; // class name ("CGVTItem")
            }
            string name = ReadEscUtf8(b, ref p);
            string addr = ReadEscUtf8(b, ref p);
            string cmt = ReadEscUtf8(b, ref p);
            uint flags = BitConverter.ToUInt32(b, p); p += 4;
            list.Add(new SoftElemRec { Name = name, Addr = addr, Comment = cmt, Flags = flags });
        }
        return list;
    }

    static byte[] BuildGdt(byte[] hdr207, List<SoftElemRec> items)
    {
        var ms = new MemoryStream();
        ms.Write(hdr207, 0, 207);
        WriteMfcCount(ms, items.Count);
        byte[] cname = Encoding.ASCII.GetBytes("CGVTItem");
        for (int i = 0; i < items.Count; i++)
        {
            if (i == 0)
            {
                PutLE(ms, 0xFFFF, 2);
                PutLE(ms, 1, 2); // schema=1
                PutLE(ms, cname.Length, 2);
                ms.Write(cname, 0, cname.Length);
            }
            else PutLE(ms, 0x8006, 2);
            EscM(ms, Eb(items[i].Name ?? ""));
            EscM(ms, Eb(items[i].Addr ?? ""));
            EscM(ms, Eb(items[i].Comment ?? ""));
            PutLE(ms, items[i].Flags, 4);
        }
        return ms.ToArray();
    }

    static List<SoftElemBitRec> ParseGdtxItems(byte[] b)
    {
        var list = new List<SoftElemBitRec>();
        if (b.Length < 209) return list;
        int p = 207;
        uint cnt = ReadMfcCount(b, ref p);
        for (uint i = 0; i < cnt; i++)
        {
            ushort tag = BitConverter.ToUInt16(b, p); p += 2;
            if (tag == 0xFFFF)
            {
                p += 2; // schema
                ushort clen = BitConverter.ToUInt16(b, p); p += 2;
                p += clen; // class name ("CH530ElemBitCommItem")
            }
            string word = ReadEscUtf8(b, ref p);
            string bit = ReadEscUtf8(b, ref p);
            string cmt = ReadEscUtf8(b, ref p);
            list.Add(new SoftElemBitRec { Word = word, Bit = bit, Comment = cmt });
        }
        return list;
    }

    static byte[] BuildGdtx(byte[] hdr207, List<SoftElemBitRec> items)
    {
        var ms = new MemoryStream();
        ms.Write(hdr207, 0, 207);
        WriteMfcCount(ms, items.Count);
        byte[] cname = Encoding.ASCII.GetBytes("CH530ElemBitCommItem");
        for (int i = 0; i < items.Count; i++)
        {
            if (i == 0)
            {
                PutLE(ms, 0xFFFF, 2);
                PutLE(ms, 1, 2); // schema=1
                PutLE(ms, cname.Length, 2);
                ms.Write(cname, 0, cname.Length);
            }
            else PutLE(ms, 0x8006, 2);
            EscM(ms, Eb(items[i].Word ?? ""));
            EscM(ms, Eb(items[i].Bit ?? ""));
            EscM(ms, Eb(items[i].Comment ?? ""));
        }
        return ms.ToArray();
    }

    class FbiRec
    {
        public string Name, Type, Init, Comment;
        public bool Retain;
    }

    static List<FbiRec> ParseFbiItems(byte[] b)
    {
        var list = new List<FbiRec>();
        if (b.Length < 221) return list;
        int cnt = BitConverter.ToInt32(b, 217);
        int p = 221;
        for (int i = 0; i < cnt; i++)
        {
            if (p + 10 > b.Length) break;
            p += 8; // 0x100, 0x100
            string nm = ReadEscUtf8(b, ref p);
            string init = ReadEscUtf8(b, ref p);
            bool retain = (p < b.Length && b[p] == 2);
            // find [len][typeName][8xFF] within next 64 bytes
            int found = -1;
            string tp = "";
            for (int k = p; k < Math.Min(p + 64, b.Length - 10); k++)
            {
                int l = b[k];
                if (l < 1 || l > 64 || k + 1 + l + 8 > b.Length) continue;
                bool ff = true;
                for (int q = 0; q < 8; q++) if (b[k + 1 + l + q] != 0xFF) { ff = false; break; }
                if (!ff) continue;
                tp = Encoding.UTF8.GetString(b, k + 1, l);
                found = k + 1 + l + 8;
                break;
            }
            if (found < 0) break;
            list.Add(new FbiRec { Name = nm, Type = tp, Init = init, Comment = "", Retain = retain });
            p = found;
        }
        return list;
    }

    static byte[] BuildFbi(byte[] templateBytes, List<FbiRec> items)
    {
        if (templateBytes.Length < 221 + 209)
            throw new ArgumentException(".fbi template too short: " + templateBytes.Length);
        var ms = new MemoryStream();
        ms.Write(templateBytes, 0, 217);
        PutLE(ms, items.Count, 4);
        for (int i = 0; i < items.Count; i++)
        {
            var r = items[i];
            PutLE(ms, 0x100, 4); PutLE(ms, 0x100, 4);
            EscM(ms, Eb(r.Name ?? ""));
            EscM(ms, Eb(r.Init ?? ""));
            ms.WriteByte((byte)(r.Retain ? 2 : 1));
            ms.Write(new byte[] { 1, 0, 0 }, 0, 3);
            PutLE(ms, (uint)(0x02102000L + 0x10 * i), 4);
            EscM(ms, Eb(r.Comment ?? ""));
            ms.Write(new byte[] { 0xFF, 0xFE, 0xFF }, 0, 3);
            ms.Write(new byte[9], 0, 9);
            EscM(ms, Eb(r.Type ?? ""));
            for (int q = 0; q < 8; q++) ms.WriteByte(0xFF);
        }
        ms.Write(templateBytes, templateBytes.Length - 209, 209);
        return ms.ToArray();
    }

    static int ReadFbiBody(string path, byte[] d)
    {
        if (d.Length < 221) { Console.WriteLine("ABORT: .fbi file too short: " + d.Length); return 2; }
        var items = ParseFbiItems(d);
        Console.WriteLine("file=" + Path.GetFileName(path) + " format=FBI bytes=" + d.Length + " instances=" + items.Count);
        Console.WriteLine("index\tname\ttype\tretain");
        for (int i = 0; i < items.Count; i++)
            Console.WriteLine((i + 1) + "\t" + items[i].Name + "\t" + items[i].Type + "\t" + (items[i].Retain ? "1" : "0"));
        return 0;
    }

    static int ReadGdtBody(string path, byte[] d)
    {
        if (d.Length < 209) { Console.WriteLine("ABORT: .gdt file too short: " + d.Length); return 2; }
        var items = ParseGdtItems(d);
        Console.WriteLine("file=" + Path.GetFileName(path) + " format=GDT bytes=" + d.Length + " rows=" + items.Count);
        Console.WriteLine("index\taddr\tname\tcomment\tflags");
        for (int i = 0; i < items.Count; i++)
            Console.WriteLine((i + 1) + "\t" + items[i].Addr + "\t" + items[i].Name + "\t" + items[i].Comment + "\t" + items[i].Flags);
        return 0;
    }

    static int ReadGdtxBody(string path, byte[] d)
    {
        if (d.Length < 209) { Console.WriteLine("ABORT: .gdtx file too short: " + d.Length); return 2; }
        var items = ParseGdtxItems(d);
        Console.WriteLine("file=" + Path.GetFileName(path) + " format=GDTX bytes=" + d.Length + " rows=" + items.Count);
        Console.WriteLine("index\tword\tbit\tcomment");
        for (int i = 0; i < items.Count; i++)
            Console.WriteLine((i + 1) + "\t" + items[i].Word + "\t" + items[i].Bit + "\t" + items[i].Comment);
        return 0;
    }

    static byte[] SpliceNestedLdBody(byte[] container, string ext, byte[] fullLdBytes)
    {
        int h2 = FindNestedHeader(container);
        if (h2 < 0 || h2 + 205 > container.Length)
            throw new ArgumentException("Nested AutoShop header not found in " + ext + " container");
        int payloadLen = fullLdBytes.Length - 217;
        bool isFb = ext.Equals(".FB", StringComparison.OrdinalIgnoreCase);
        var ms = new MemoryStream();
        ms.Write(container, 0, h2 + 205);
        ms.Write(fullLdBytes, 217, payloadLen);
        if (isFb) ms.Write(new byte[4], 0, 4);
        return ms.ToArray();
    }

    static bool LooksLikeLdBody(byte[] d, int off)
    {
        // LD body at off: [u16 elemCnt][u32 mapKey][u32 type][u16 0][u32 col][u32 row]...
        if (off + 64 > d.Length) return false;
        ushort elemCnt = BitConverter.ToUInt16(d, off);
        if (elemCnt < 1 || elemCnt > 50000) return false;
        uint mapKey = BitConverter.ToUInt32(d, off + 2);
        uint etype = BitConverter.ToUInt32(d, off + 6);
        ushort z10 = BitConverter.ToUInt16(d, off + 10);
        uint col = BitConverter.ToUInt32(d, off + 12);
        uint row = BitConverter.ToUInt32(d, off + 16);
        if (etype > 30 || z10 != 0 || col > 100 || row > 100000) return false;
        return mapKey == row * 100u + col;
    }

    static int ReadBody(string path)
    {
        if (!File.Exists(path)) { Console.WriteLine("ABORT: no such file: " + path); return 2; }
        byte[] d = File.ReadAllBytes(path);
        string ext = Path.GetExtension(path).ToUpperInvariant();
        if (ext == ".LD") return ReadLdBody(path, d);
        if (ext == ".GDT") return ReadGdtBody(path, d);
        if (ext == ".GDTX") return ReadGdtxBody(path, d);
        if (ext == ".FBI") return ReadFbiBody(path, d);
        int lenOff, ctOff;
        if (!BodyLocate(d, ext, out lenOff, out ctOff))
        { Console.WriteLine("ABORT: no container/body layout found in " + path); return 2; }
        if ((ext == ".FB" || ext == ".FC") && LooksLikeLdBody(d, lenOff))
        {
            int bodyLen = d.Length - lenOff;
            byte[] wrap = new byte[217 + bodyLen];
            Array.Copy(d, lenOff, wrap, 217, bodyLen);
            return ReadLdBody(path, wrap);
        }
        uint n = BitConverter.ToUInt32(d, lenOff);
        if (ctOff + n > d.Length) { Console.WriteLine("ABORT: body len " + n + " exceeds file " + d.Length); return 2; }
        byte[] seg = new byte[n];
        Array.Copy(d, ctOff, seg, 0, (int)n);
        string body = U8.GetString(HcpDecrypt(seg));
        Console.WriteLine("file=" + Path.GetFileName(path) + " body_len=" + n
            + " trailing=" + (d.Length - ctOff - (int)n) + " B");
        Console.WriteLine("--- body ---");
        Console.WriteLine(body);
        return 0;
    }

    static void WriteBodyFile(string path, string text)
    {
        byte[] d = File.ReadAllBytes(path);
        int lenOff, ctOff;
        if (!BodyLocate(d, Path.GetExtension(path).ToUpperInvariant(), out lenOff, out ctOff))
            throw new ArgumentException("no container/body layout in " + path);
        uint old = BitConverter.ToUInt32(d, lenOff);
        if (ctOff + old > d.Length) throw new ArgumentException("corrupt body len field in " + path);
        byte[] np = U8.GetBytes(text ?? "");
        byte[] nc = HcpEncrypt(np);
        int tailLen = d.Length - ctOff - (int)old;
        var outb = new byte[lenOff + 4 + nc.Length + tailLen];
        Array.Copy(d, 0, outb, 0, lenOff);
        Array.Copy(BitConverter.GetBytes((uint)np.Length), 0, outb, lenOff, 4);
        Array.Copy(nc, 0, outb, lenOff + 4, nc.Length);
        Array.Copy(d, ctOff + (int)old, outb, lenOff + 4 + nc.Length, tailLen);
        File.WriteAllBytes(path, outb);
        Console.WriteLine("  " + Path.GetFileName(path) + ": body " + old + " -> " + np.Length
            + " B, file " + d.Length + " -> " + outb.Length + " B");
    }

    // Node skeletons: the 217B header is a project-independent constant; an empty program block
    // is [hdr 217][u32 len=0][u32 ct][8B zero tail] and an empty FB is
    // [hdr 217][len][name][00][iface 11][nested 205][u32 len=0][12B zero tail].
    // Both verified byte-identical against real files (2026-12-04, 11 .ST of 4 projects /
    // 5 .FB of 4 projects); a fresh skeleton needs no clone source.
    static byte[] ReadSkeleton(string ext)
    {
        string name = ext == ".ST" ? "st-empty.ST" : ext == ".FC" ? "fc-empty.FC" : "fb-empty.FB";
        string f = Path.Combine(Root, "data", "tpl", name);
        if (!File.Exists(f)) throw new ArgumentException("skeleton template missing: " + f);
        return File.ReadAllBytes(f);
    }

    // Replace the length-prefixed name field at 217 with an arbitrary-length name; everything
    // after the field keeps its relative position, so no other offset has to be patched.
    static byte[] RenameFb(byte[] src, string newName)
    {
        if (src.Length < 219) throw new ArgumentException("container too short to hold a name field");
        int oldLen = src[217];
        if (218 + oldLen > src.Length) throw new ArgumentException("corrupt name field @217");
        byte[] nm = U8.GetBytes(newName ?? "");
        if (nm.Length == 0 || nm.Length > 200) throw new ArgumentException("name must be 1..200 bytes");
        var ms = new MemoryStream();
        ms.Write(src, 0, 217);
        ms.WriteByte((byte)nm.Length);
        ms.Write(nm, 0, nm.Length);
        ms.Write(src, 218 + oldLen, src.Length - (218 + oldLen));
        return ms.ToArray();
    }

    // Interface layout (solved 2026-12-04 from a 92-variable app-created FB; the 3-variable
    // rebuild is byte-identical to the app file):
    //   [00 terminator][1B lang 1=FB 2=FC][3B BE varCount][3B 0] records [4B 0]
    //   record = [1B typeNameLen][typeName][4B code][1B nameLen][name][1B cmtLen][cmt]
    //            [1B initLen][init][4B section][4B retain][4B -1][4B 0]
    // The type-name length byte is ALWAYS present - 0 selects a built-in type, otherwise the name
    // is a type reference. Missing that byte is what made earlier builds read as an empty interface.
    static readonly Dictionary<string, int> IfaceCodes = new Dictionary<string, int>
    { { "BOOL", 0x01 }, { "INT", 0x04 }, { "DINT", 0x10 }, { "REAL", 0x20 },
      { "IP", 0x1000 }, { "BYTE", 0x2000 }, { "POINTER", 0x400 } };

    static int IfaceSection(string s)
    {
        string v = (s ?? "").Trim().ToLowerInvariant();
        if (v.Length == 0 || v == "input" || v == "in" || v == "var_input" || v == "输入") return 1;
        if (v == "output" || v == "out" || v == "var_output" || v == "输出") return 2;
        if (v == "inout" || v == "in_out" || v == "var_in_out" || v == "var_inout" || v == "输入输出") return 3;
        if (v == "var" || v == "local" || v == "temp" || v == "var_temp" || v == "局部" || v == "临时") return 0;
        throw new ArgumentException("interface section must be input|output|inout|var (got '" + s + "')");
    }

    // names declared in the current spec (structs/enums) - dry runs write no files, so the
    // on-disk check alone would reject types that this very run is about to create
    static readonly HashSet<string> SpecTypes = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

    // Limits confirmed by the user on 2026-12-04 (V4.11.0.5):
    //   name      <= 128 "width" (ASCII counts 1, non-ASCII counts 2) => 128 English or 64 Chinese
    //   array     element count <= 10240; for N dimensions the PRODUCT must also stay <= 10240
    static int NameWidth(string s)
    {
        int w = 0;
        foreach (char ch in s ?? "") w += ch < 128 ? 1 : 2;
        return w;
    }

    static void CheckName(string n, string what)
    {
        if (NameWidth(n) > 128)
            throw new ArgumentException(what + " 名称过长：" + n + "（上限 128 英文字符或 64 中文字符）");
    }

    static void CheckArrayDims(string type, string what)
    {
        int open = type.IndexOf('[');
        if (open < 0) return;
        int close = type.IndexOf(']', open);
        if (close < 0) return;
        string dims = type.Substring(open + 1, close - open - 1);
        long product = 1;
        foreach (var part in dims.Split(','))
        {
            int n;
            if (!int.TryParse(part.Trim(), out n) || n <= 0)
                throw new ArgumentException(what + " 的数组长度无法解析：" + type);
            product *= n;
        }
        if (product > 10240)
            throw new ArgumentException(what + " 的数组元素总数 " + product + " 超过上限 10240：" + type);
    }

    // basic type -> bare 4B code; anything else is a named type: [len][name][4B code]
    static int NamedTypeCode(string typeName, string projDir)
    {
        string t = typeName.Trim();
        if (t.IndexOf('[') >= 0) return 0x80;                                 // array
        if (t.ToUpperInvariant().StartsWith("STRING")) return 0x800;          // STRING<n>
        if (System.Text.RegularExpressions.Regex.IsMatch(t, @"^_u[A-Za-z0-9_]*_UNION_DUT$")) return 0x40; // built-in union DUT
        if (File.Exists(Path.Combine(projDir, t + ".enum")) || SpecTypes.Contains("E:" + t)) return 0x4000;
        if (File.Exists(Path.Combine(projDir, t + ".stru")) || SpecTypes.Contains("S:" + t)) return 0x40;
        throw new ArgumentException("类型 '" + t + "' 既不是支持的内置类型，也不是本工程里的结构体/枚举/联合体"
            + "（支持 BOOL/BYTE/INT/DINT/REAL/IP/POINTER/STRING<n>/数组/结构体/枚举/_u*_UNION_DUT，见 docs/05-数据类型矩阵.md）");
    }

    static byte[] BuildInterfaceSegment(string ext, string name, List<object> vars, string projDir)
    {
        var ms = new MemoryStream();
        if (ext == ".FC")
        {
            // FC stores its own name inside the container: [1B len][name][00][02 lang]...
            byte[] fn = U8.GetBytes(name ?? "");
            ms.WriteByte((byte)fn.Length); ms.Write(fn, 0, fn.Length);
        }
        ms.WriteByte(0x00);                     // name terminator
        ms.WriteByte((byte)(ext == ".FC" ? 2 : 1));
        PutBE(ms, vars.Count, 3);
        ms.Write(new byte[3], 0, 3);
        foreach (var o in vars)
        {
            var v = D(o);
            string t = S(Get(v, "type")).Trim();
            if (t.Length == 0) throw new ArgumentException("interface var needs a type");
            string tup = t.ToUpperInvariant();
            int code;
            if (IfaceCodes.TryGetValue(tup, out code))
            {
                ms.WriteByte(0x00);                   // no type name -> built-in type
                PutLE(ms, code, 4);
            }
            else
            {
                byte[] tb = U8.GetBytes(t);
                if (tb.Length > 200) throw new ArgumentException("type name too long: " + t);
                ms.WriteByte((byte)tb.Length);
                ms.Write(tb, 0, tb.Length);
                PutLE(ms, NamedTypeCode(t, projDir), 4);
            }
            string vn = S(Get(v, "name")).Trim();
            if (vn.Length == 0) throw new ArgumentException("interface var needs a name");
            if (ext == ".FB" && (vn.Equals("En", StringComparison.OrdinalIgnoreCase) || vn.Equals("ENO", StringComparison.OrdinalIgnoreCase)))
                throw new ArgumentException("AutoShop 功能块在梯形图中已固定自带使能接口 En（与 ENO），不要在 FB interface 中声明名为 '" + vn + "' 的变量！");
            CheckName(vn, "接口变量");
            CheckArrayDims(t, "接口变量 " + vn);
            byte[] b = U8.GetBytes(vn);
            if (b.Length > 200) throw new ArgumentException("interface var name too long: " + vn);
            ms.WriteByte((byte)b.Length); ms.Write(b, 0, b.Length);
            byte[] c = U8.GetBytes(S(Get(v, "comment")));
            ms.WriteByte((byte)Math.Min(c.Length, 254)); ms.Write(c, 0, Math.Min(c.Length, 254));
            // FC records carry no init value and no retain flag (verified on an app-created FC)
            if (ext != ".FC")
            {
                string init = S(Get(v, "init"));
                if (tup == "BOOL" && init.Length == 0) init = "OFF";
                byte[] ib = U8.GetBytes(init);
                ms.WriteByte((byte)Math.Min(ib.Length, 254)); ms.Write(ib, 0, Math.Min(ib.Length, 254));
            }
            PutLE(ms, IfaceSection(S(Get(v, "section"))), 4);
            if (ext != ".FC")
            {
                object rv = Get(v, "retain");
                long retain = rv is bool ? ((bool)rv ? 1 : 0) : 1;
                PutLE(ms, retain, 4);
            }
            PutLE(ms, -1, 4);
            PutLE(ms, 0, 4);
        }
        ms.Write(new byte[4], 0, 4);
        return ms.ToArray();
    }

    // Interface vars rebuilt from a spec were verified end to end on 2026-12-04: an 8-variable FB
    // (INT/BOOL/struct/INT[10]/struct[5]/STRING<20>/DINT/OUT BOOL) exported from AutoShop's own
    // interface grid matched the spec row for row, and a 3-variable rebuild is byte-identical to
    // the app's file. Kept as a hook for future shape warnings (returns "" when nothing to say).
    static string ComplexIfaceWarning(List<object> iface)
    {
        return "";
    }

    // swap the interface segment (from the name terminator up to the nested header)
    static byte[] WithInterface(byte[] src, string ext, string name, List<object> vars, string projDir)
    {
        int n = src[217];
        int h2 = FindNestedHeader(src);
        if (h2 < 0) throw new ArgumentException("nested header not found - cannot rebuild the interface");
        int prefixEnd = ext == ".FC" ? 217 : 218 + n;   // .ST-style: FC has no name; FB keeps [len][name]
        if (prefixEnd > h2) throw new ArgumentException("corrupt name field - interface segment is empty");
        byte[] seg = BuildInterfaceSegment(ext, name, vars, projDir);
        var ms = new MemoryStream();
        ms.Write(src, 0, prefixEnd);
        ms.Write(seg, 0, seg.Length);
        ms.Write(src, h2, src.Length - h2);
        return ms.ToArray();
    }

    // ---------------------------------------------------------------- JSON-RPC
    static Dictionary<string, object> Handle(Dictionary<string, object> msg)
    {
        string method = S(Get(msg, "method"));
        object mid = Get(msg, "id");
        var pr = D(Get(msg, "params")) ?? new Dictionary<string, object>();
        if (method == "initialize")
            return Obj("jsonrpc", "2.0", "id", mid, "result", Obj(
                "protocolVersion", S(Get(pr, "protocolVersion")).Length > 0 ? S(Get(pr, "protocolVersion")) : "2024-11-05",
                "capabilities", Obj("tools", Obj("listChanged", false), "resources", Obj("listChanged", false)),
                "serverInfo", Obj("name", PackageName(), "version", "1.01"),
                "instructions", Instructions));
        if (method == "notifications/initialized" || method == "notifications/cancelled") return null;
        if (method == "ping") return Obj("jsonrpc", "2.0", "id", mid, "result", Obj());
        if (method == "tools/list") return Obj("jsonrpc", "2.0", "id", mid, "result", Obj("tools", ToolList()));
        if (method == "tools/call")
        {
            string tname = S(Get(pr, "name"));
            var args = D(Get(pr, "arguments")) ?? new Dictionary<string, object>();
            try
            {
                string text = CallTool(tname, args);
                return Obj("jsonrpc", "2.0", "id", mid,
                    "result", Obj("content", Arr(Obj("type", "text", "text", text))));
            }
            catch (Exception ex)
            {
                return Obj("jsonrpc", "2.0", "id", mid,
                    "result", Obj("content", Arr(Obj("type", "text", "text", "工具执行失败：" + ex.Message)),
                                  "isError", true));
            }
        }
        if (method == "resources/list")
        {
            var rs = new List<object>();
            foreach (var k in Docs.Keys)
                rs.Add(Obj("uri", "autoshop://doc/" + k, "name", k, "mimeType", "text/markdown"));
            return Obj("jsonrpc", "2.0", "id", mid, "result", Obj("resources", rs));
        }
        if (method == "resources/read")
        {
            string uri = S(Get(pr, "uri"));
            string key = uri.Replace("autoshop://doc/", "");
            string text = ReadDoc(key);
            if (text == null)
                return Obj("jsonrpc", "2.0", "id", mid,
                    "error", Obj("code", -32602, "message", "unknown resource: " + uri));
            return Obj("jsonrpc", "2.0", "id", mid, "result", Obj("contents",
                Arr(Obj("uri", uri, "mimeType", "text/markdown", "text", text))));
        }
        if (mid == null) return null;
        return Obj("jsonrpc", "2.0", "id", mid,
            "error", Obj("code", -32601, "message", "method not found: " + method));
    }

    static void Send(Dictionary<string, object> obj, TextWriter w)
    {
        w.WriteLine(J.Serialize(obj));
        w.Flush();
    }

    static int Serve()
    {
        Console.OutputEncoding = new UTF8Encoding(false);
        var stdin = new StreamReader(Console.OpenStandardInput(), Encoding.UTF8);
        var stdout = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false)) { NewLine = "\n" };
        string line;
        while ((line = stdin.ReadLine()) != null)
        {
            line = line.Trim().TrimStart('\uFEFF');
            if (line.Length == 0) continue;
            // tolerate LSP-style Content-Length framing from older clients
            if (line.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase))
            {
                int n;
                if (!int.TryParse(line.Substring(15).Trim(), out n)) continue;
                string h;
                while ((h = stdin.ReadLine()) != null && h.Trim().Length > 0) { }
                var buf = new char[n];
                int got = 0;
                while (got < n)
                {
                    int r = stdin.Read(buf, got, n - got);
                    if (r <= 0) break;
                    got += r;
                }
                line = new string(buf, 0, got).Trim();
                if (line.Length == 0) continue;
            }
            Dictionary<string, object> msg;
            try { msg = J.Deserialize<Dictionary<string, object>>(line); }
            catch (Exception ex)
            {
                Send(Obj("jsonrpc", "2.0", "id", null,
                    "error", Obj("code", -32700, "message", "parse error: " + ex.Message)), stdout);
                continue;
            }
            if (msg == null) continue;
            Dictionary<string, object> resp;
            try { resp = Handle(msg); }
            catch (Exception ex)
            {
                resp = Obj("jsonrpc", "2.0", "id", Get(msg, "id"),
                    "error", Obj("code", -32603, "message", "internal error: " + ex.Message));
            }
            if (resp != null) Send(resp, stdout);
        }
        return 0;
    }

    // ---------------------------------------------------------------- CLI
    static string PackageName()
    {
        return Path.GetFileName(Root.TrimEnd(Path.DirectorySeparatorChar));
    }

    static string ServerKey()
    {
        // MCP clients / LLM tool prefixes often forbid dots in server names (e.g. v1.01)
        return System.Text.RegularExpressions.Regex.Replace(PackageName(), @"[^A-Za-z0-9_-]", "_");
    }

    static string ConfigJson(string mode)
    {
        string cmd;
        if (mode == "relative")
            cmd = "./" + PackageName() + "/bin/autoshop-mcp.exe";
        else if (mode == "in-package")
            cmd = "./bin/autoshop-mcp.exe";
        else if (mode == "portable")
            cmd = "autoshop-mcp.exe";
        else
            cmd = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "autoshop-mcp.exe").Replace('\\', '/');
        return "{\n  \"mcpServers\": {\n    \"" + ServerKey() + "\": {\n      \"command\": \""
            + cmd.Replace("\\", "\\\\").Replace("\"", "\\\"")
            + "\",\n      \"args\": [],\n      \"env\": {}\n    }\n  }\n}";
    }

    static int SelfTest()
    {
        var checks = new List<KeyValuePair<string, bool>>();
        Action<string, bool> ck = (n, ok) => checks.Add(new KeyValuePair<string, bool>(n, ok));
        ck("tools bundled", Bundled("tools", ".ps1").Count > 0);
        ck("bin/autoshopctl.exe", File.Exists(Path.Combine(Root, "bin", "autoshopctl.exe")));
        foreach (var rel in new[] { "data/scripts.json", "README.md", "FIRST-CALL.md", "IRON-RULES.md",
            "docs/01-脚本总表.md", "docs/02-操作雷点.md", "docs/03-执行顺序.md", "docs/04-格式与类型码速查.md",
            "docs/05-数据类型矩阵.md", "docs/06-能力总表.md", "STRUCTURE.md",
            "tools/lib/autoshop-lib-types.txt", "mcp.json",
            "data/tpl/st-empty.ST", "data/tpl/fb-empty.FB", "data/tpl/fc-empty.FC", "template/TEMPLATE.hcp" })
            ck(rel, File.Exists(Path.Combine(Root, rel.Replace('/', Path.DirectorySeparatorChar))));
        ck("scripts.json entries", L(Get(Data, "scripts")) != null && L(Get(Data, "scripts")).Count > 0);
        ck("global rules", L(Get(Data, "global_pitfalls")) != null && L(Get(Data, "global_pitfalls")).Count > 0);

        bool allOk = true;
        foreach (var c in checks)
        {
            Console.WriteLine("  [{0}] {1}", c.Value ? "OK" : "FAIL", c.Key);
            if (!c.Value) allOk = false;
        }
        Console.WriteLine("tools: {0} drivers", Bundled("tools", ".ps1").Count);
        return allOk ? 0 : 1;
    }

    static int Main(string[] args)
    {
        Root = Path.GetFullPath(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, ".."));
        string dataPath = Path.Combine(Root, "data", "scripts.json");
        try
        {
            Data = J.Deserialize<Dictionary<string, object>>(File.ReadAllText(dataPath, Encoding.UTF8));
            if (Data == null) throw new Exception("scripts.json is not an object");
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine("failed to load data/scripts.json: " + ex.Message);
            return 1;
        }
        Docs["README.md"] = Path.Combine(Root, "README.md");
        Docs["FIRST-CALL.md"] = Path.Combine(Root, "FIRST-CALL.md");
        Docs["IRON-RULES.md"] = Path.Combine(Root, "IRON-RULES.md");
        Docs["SKILL.md"] = Path.Combine(Root, "skill", "SKILL.md");
        Docs["01-脚本总表.md"] = Path.Combine(Root, "docs", "01-脚本总表.md");
        Docs["02-操作雷点.md"] = Path.Combine(Root, "docs", "02-操作雷点.md");
        Docs["03-执行顺序.md"] = Path.Combine(Root, "docs", "03-执行顺序.md");
        Docs["04-格式与类型码速查.md"] = Path.Combine(Root, "docs", "04-格式与类型码速查.md");
        Docs["05-数据类型矩阵.md"] = Path.Combine(Root, "docs", "05-数据类型矩阵.md");
        Docs["06-能力总表.md"] = Path.Combine(Root, "docs", "06-能力总表.md");
        Docs["08-梯形图指令调用速查.md"] = Path.Combine(Root, "docs", "08-梯形图指令调用速查.md");
        Docs["STRUCTURE.md"] = Path.Combine(Root, "STRUCTURE.md");

        if (args.Length > 0)
        {
            string verb = args[0].ToLowerInvariant();
            if (verb == "selftest") return SelfTest();
            if (verb == "closedgen")
            {
                try { return ClosedGen(args); }
                catch (Exception ex) { Console.WriteLine("ABORT: " + ex.Message); return 3; }
            }
            if (verb == "readbody")
            {
                if (args.Length < 2) { Console.Error.WriteLine("usage: autoshop-mcp.exe readbody <file.ST|file.FB|file.FC>"); return 2; }
                try { return ReadBody(Path.GetFullPath(args[1])); }
                catch (Exception ex) { Console.WriteLine("ABORT: " + ex.Message); return 3; }
            }
            if (verb == "list")
            {
                foreach (var n in Bundled("tools", ".ps1")) Console.WriteLine("[tools] " + n);
                foreach (var n in Bundled("bin", ".exe")) Console.WriteLine("[bin]   " + n);
                return 0;
            }
            if (verb == "config")
            {
                // Print a ready-to-use mcp.json:
                //   default        : absolute path to this machine's autoshop-mcp.exe
                //   --relative     : "./<PackageName>/bin/autoshop-mcp.exe" (workspace-level portable, no re-register across hosts)
                //   --in-package   : "./bin/autoshop-mcp.exe" (when package root itself is the workspace)
                //   --portable     : "autoshop-mcp.exe" (for global config with bin/ on PATH)
                //   --write        : overwrite package mcp.json
                string mode = "abs";
                bool doWrite = false;
                for (int i = 1; i < args.Length; i++)
                {
                    if (args[i] == "--relative") mode = "relative";
                    else if (args[i] == "--in-package") mode = "in-package";
                    else if (args[i] == "--portable") mode = "portable";
                    else if (args[i] == "--write") doWrite = true;
                }
                string json = ConfigJson(mode);
                Console.WriteLine(json);
                if (doWrite)
                {
                    File.WriteAllText(Path.Combine(Root, "mcp.json"), json + "\n", new UTF8Encoding(false));
                    Console.WriteLine("# written: " + Path.Combine(Root, "mcp.json"));
                }
                return 0;
            }
            Console.Error.WriteLine("usage: autoshop-mcp.exe [selftest|list|config [--relative|--in-package|--portable] [--write]|closedgen <projDir> <spec.json> [--dry|--emit dir]|readbody <file>]   (no args = stdio MCP server)");
            return 2;
        }
        return Serve();
    }
}
