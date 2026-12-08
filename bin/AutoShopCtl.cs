// AutoShopCtl.cs — AutoShop V4.11 desktop control library (read/trigger via Win32 messaging, compile info via files)
// build: C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /out:autoshopctl.exe AutoShopCtl.cs
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

class Program {
    // ---------- Win32 ----------
    delegate bool EP(IntPtr h, IntPtr p);
    [DllImport("user32")] static extern bool EnumWindows(EP cb, IntPtr p);
    [DllImport("user32")] static extern bool EnumChildWindows(IntPtr h, EP cb, IntPtr p);
    [DllImport("user32")] static extern int GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr h, StringBuilder s, int max);
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern int GetWindowTextW(IntPtr h, StringBuilder s, int max);
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern int GetWindowTextLengthW(IntPtr h);
    [DllImport("user32")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32")] static extern bool ShowWindow(IntPtr h, int n);
    [DllImport("user32")] static extern IntPtr GetDlgItem(IntPtr h, int id);
    [DllImport("user32")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32")] static extern int GetDlgCtrlID(IntPtr h);
    [DllImport("user32")] static extern IntPtr GetParent(IntPtr h);
    [DllImport("user32")] static extern IntPtr SetFocus(IntPtr h);
    [DllImport("user32", CharSet = CharSet.Unicode)]
    static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, [MarshalAs(UnmanagedType.LPWStr)] string l);
    [DllImport("user32", CharSet = CharSet.Unicode)]
    static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, StringBuilder l);
    [DllImport("user32")] static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32")] static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("kernel32")] static extern IntPtr OpenProcess(uint a, bool i, uint pid);
    [DllImport("kernel32")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32")] static extern IntPtr VirtualAllocEx(IntPtr h, IntPtr a, uint s, uint t, uint pr);
    [DllImport("kernel32")] static extern bool VirtualFreeEx(IntPtr h, IntPtr a, uint s, uint t);
    [DllImport("kernel32")] static extern bool WriteProcessMemory(IntPtr h, IntPtr b, byte[] buf, int sz, out int wr);
    [DllImport("kernel32")] static extern bool ReadProcessMemory(IntPtr h, IntPtr b, byte[] buf, int sz, out int rd);

    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }

    const uint WM_SETTEXT = 0x000C, WM_GETTEXT = 0x000D, WM_GETTEXTLENGTH = 0x000E, WM_COMMAND = 0x0111, WM_CLOSE = 0x0010, BM_CLICK = 0x00F5;
    const uint SCI_SETTEXT = 2181, SCI_GETTEXT = 2182, SCI_GETTEXTLEN = 2183;

    // ---------- known command ids (from static menu extraction) ----------
    static Dictionary<string, int> CMDS = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase) {
        {"新建工程",0x805A},{"打开工程",0x805B},{"保存工程",0x805D},{"工程另存为",0x805E},{"关闭工程",0x805C},{"退出",0xE141},
        {"编译",0x80E0},{"全部编译",0x80E1},{"清理编译信息",0x8334},
        {"PLC运行",0x804B},{"PLC停止",0x804C},{"上载",0x8071},{"下载",0x8072},{"程序校验",0x8073},{"清除PLC程序存储空间",0x8076},{"PLC时间设置",0x807A},
        {"写入模式",0x80C6},{"监控",0x807D},{"时序监视图",0x81E0},{"在线修改模式",0x8083},{"添加到监控表",0x8106},
        {"通讯设置",0x807C},{"系统选项",0x80FE},{"固件升级",0x81B1},{"批量下载",0x84C1},{"插件管理",0x84DE},
        {"新建全局变量表",0x8355},{"新建数据结构",0x8356},{"新建枚举结构",0x84C4},
        {"新建FB",0x8384},{"打开FB",0x8385},{"删除FB",0x8389},{"重命名FB",0x8388},{"导出FB",0x83A4},{"导入FB",0x83A5},
        {"新建FC",0x839B},{"打开FC",0x839C},{"删除FC",0x83A0},{"重命名FC",0x839F},{"导出FC",0x83A6},{"导入FC",0x83A7},
        {"打开变量表",0x8357},{"删除变量表",0x8358},{"导出HMI变量",0x8441},{"上载工程变量值",0x849B},{"下载工程变量值",0x849C},
        {"工程管理窗口",0x8023},{"信息输出窗口",0x8024},{"AI助手",0x84D6},{"状态栏",0xE801},
        {"查找",0xE124},{"替换",0xE129},{"批量替换",0x81C4},{"关于",0xE140},
    };
    const int AFX_IDW_PANE_FIRST = 0xE860;

    // ---------- state ----------
    static IntPtr gMain = IntPtr.Zero;
    static uint gPid = 0;
    static IntPtr gHp = IntPtr.Zero;
    static string gProjPath = null;

    static string Cls(IntPtr h) { var s = new StringBuilder(200); GetClassNameW(h, s, 200); return s.ToString(); }
    static string Txt(IntPtr h) { int n = GetWindowTextLengthW(h); var s = new StringBuilder(n + 2); GetWindowTextW(h, s, s.Capacity); return s.ToString(); }
    static string Hex(IntPtr h) { return "0x" + ((long)h).ToString("X"); }
    static string RectStr(IntPtr h) { RECT r; GetWindowRect(h, out r); return (r.L) + "," + r.T + " " + (r.R - r.L) + "x" + (r.B - r.T); }

    static List<IntPtr> TopWindows() {
        var r = new List<IntPtr>();
        EnumWindows((h, p) => { uint pid; GetWindowThreadProcessId(h, out pid); if (pid == gPid) r.Add(h); return true; }, IntPtr.Zero);
        return r;
    }
    static bool Connect() {
        Process[] ps = Process.GetProcessesByName("AutoShop");
        if (ps.Length == 0) { Console.WriteLine("ERROR: AutoShop not running"); return false; }
        gPid = (uint)ps[0].Id;
        foreach (var h in TopWindows()) {
            string c = Cls(h);
            if (c.StartsWith("Afx:00400000:8:") && Txt(h).StartsWith("AutoShop")) gMain = h;
        }
        if (gMain == IntPtr.Zero) { Console.WriteLine("ERROR: main frame not found"); return false; }
        string t = Txt(gMain); // "AutoShop V4.11.0.5  C:\...\Proj - [MAIN]"
        int sp = t.IndexOf("  ");
        if (sp > 0) {
            string rest = t.Substring(sp + 2);
            int br = rest.IndexOf(" - [");
            gProjPath = br > 0 ? rest.Substring(0, br) : rest;
        }
        gHp = OpenProcess(0x1F0FFF, false, gPid);
        return true;
    }
    static void Disconnect() { if (gHp != IntPtr.Zero) CloseHandle(gHp); }

    // ---------- editor / scintilla ----------
    static List<IntPtr> FindScintillas() {
        var r = new List<IntPtr>();
        EnumChildWindows(gMain, (h, p) => { if (Cls(h) == "Scintilla") r.Add(h); return true; }, IntPtr.Zero);
        return r;
    }
    // non-blocking key/type (PostMessage) so a validation modal can never wedge the automation
    static void Key3(IntPtr h, uint vk, int reps) {
        for (int i = 0; i < reps; i++) {
            PostMessageW(h, 0x0100, (IntPtr)vk, (IntPtr)1);
            PostMessageW(h, 0x0102, (IntPtr)vk, IntPtr.Zero);
            PostMessageW(h, 0x0101, (IntPtr)vk, (IntPtr)0xC0000001);
            Thread.Sleep(40);
        }
    }
    static void Type3(IntPtr h, string s) {
        foreach (char ch in s) { PostMessageW(h, 0x0102, (IntPtr)ch, IntPtr.Zero); Thread.Sleep(35); }
    }

    static void DumpKids(IntPtr h, int depth, int maxDepth) {
        if (depth > maxDepth) return;
        var kids = new List<IntPtr>();
        EnumChildWindows(h, (c, p) => { if (GetParent(c) == h) kids.Add(c); return true; }, IntPtr.Zero);
        foreach (var k in kids) {
            Console.WriteLine(new string(' ', depth * 2) + Hex(k) + " id=" + GetDlgCtrlID(k) + " cls=[" + Cls(k) + "] txt=[" + Txt(k) + "] " + RectStr(k));
            DumpKids(k, depth + 1, maxDepth);
        }
    }

    static bool TitleMatch(string title, string want) {
        if (want == null) return true;
        string t = title.Trim();
        if (t.EndsWith(" *")) t = t.Substring(0, t.Length - 2).TrimEnd(); // dirty marker
        return t == want || t.StartsWith(want + " ") || t == want;
    }
    static IntPtr FindFrameIn(string frameTitle) {
        var frames = new List<IntPtr>();
        EnumChildWindows(gMain, (h, p) => {
            string c = Cls(h);
            if (c.StartsWith("Afx:00400000:b:") && TitleMatch(Txt(h), frameTitle)) frames.Add(h);
            return true;
        }, IntPtr.Zero);
        return frames.Count > 0 ? frames[0] : IntPtr.Zero;
    }
    static IntPtr FindScintillaIn(string frameTitle) {
        // MDI child frames are descendants of the main frame, not top-level windows
        var frames = new List<IntPtr>();
        EnumChildWindows(gMain, (h, p) => {
            string c = Cls(h);
            if (c.StartsWith("Afx:00400000:b:") && TitleMatch(Txt(h), frameTitle)) frames.Add(h);
            return true;
        }, IntPtr.Zero);
        foreach (var fr in frames) {
            IntPtr found = IntPtr.Zero;
            EnumChildWindows(fr, (c, cp) => { if (Cls(c) == "Scintilla") { found = c; return false; } return true; }, IntPtr.Zero);
            if (found != IntPtr.Zero) return found;
        }
        return IntPtr.Zero;
    }
    static string SciRead(IntPtr sci) {
        int len = SendMessageW(sci, SCI_GETTEXTLEN, IntPtr.Zero, IntPtr.Zero).ToInt32();
        if (len < 0) return null;
        IntPtr rb = VirtualAllocEx(gHp, IntPtr.Zero, (uint)(len + 8), 0x3000, 0x04);
        if (rb == IntPtr.Zero) return "<alloc>";
        SendMessageW(sci, SCI_GETTEXT, (IntPtr)(len + 1), rb);
        byte[] b = new byte[len + 4]; int rd;
        ReadProcessMemory(gHp, rb, b, b.Length, out rd);
        VirtualFreeEx(gHp, rb, 0, 0x8000);
        return Encoding.UTF8.GetString(b, 0, Math.Max(0, Math.Min(rd, len)));
    }
    static bool SciWrite(IntPtr sci, string text) {
        byte[] b = Encoding.UTF8.GetBytes(text + "\0");
        IntPtr wb = VirtualAllocEx(gHp, IntPtr.Zero, (uint)b.Length, 0x3000, 0x04);
        if (wb == IntPtr.Zero) return false;
        int wr; WriteProcessMemory(gHp, wb, b, b.Length, out wr);
        SendMessageW(sci, SCI_SETTEXT, IntPtr.Zero, wb);
        VirtualFreeEx(gHp, wb, 0, 0x8000);
        return true;
    }

    // ---------- rst ----------
    static string SttempDir() { return gProjPath == null ? null : Path.Combine(gProjPath, "STTemp"); }
    static Dictionary<string, DateTime> RstSnap() {
        var d = new Dictionary<string, DateTime>();
        string dir = SttempDir();
        if (dir == null || !Directory.Exists(dir)) return d;
        foreach (var f in Directory.GetFiles(dir, "*.rst")) d[Path.GetFileName(f)] = File.GetLastWriteTime(f);
        return d;
    }
    static List<string[]> ParseRst(string path) { // returns list of [lineNo, colNo, message]
        var res = new List<string[]>();
        if (!File.Exists(path)) return res;
        string txt;
        try { txt = File.ReadAllText(path, Encoding.UTF8); } catch { return res; }
        foreach (var raw in txt.Split(new[] { "\r\n", "\n", "\r" }, StringSplitOptions.RemoveEmptyEntries)) {
            int c1 = raw.IndexOf(',');
            int c2 = raw.IndexOf(',', c1 + 1);
            if (c1 < 0 || c2 < 0) { res.Add(new[] { "?", "?", raw }); continue; }
            res.Add(new[] { raw.Substring(0, c1), raw.Substring(c1 + 1, c2 - c1 - 1), raw.Substring(c2 + 1) });
        }
        return res;
    }

    // ---------- dialogs ----------
    static IntPtr FindDialog(string titlePart, int timeoutMs) {
        long until = Environment.TickCount + timeoutMs;
        while (true) {
            IntPtr res = IntPtr.Zero;
            EnumWindows((h, p) => {
                uint pid; GetWindowThreadProcessId(h, out pid);
                if (pid == gPid && IsWindowVisible(h) && Cls(h) == "#32770" && Txt(h).Contains(titlePart)) { res = h; return false; }
                return true;
            }, IntPtr.Zero);
            if (res != IntPtr.Zero) return res;
            if (Environment.TickCount > until) return IntPtr.Zero;
            Thread.Sleep(200);
        }
    }
    static List<IntPtr> DialogKids(IntPtr dlg) {
        var l = new List<IntPtr>();
        EnumChildWindows(dlg, (c, p) => { if (GetParent(c) == dlg) l.Add(c); return true; }, IntPtr.Zero);
        return l;
    }
    static IntPtr CtrlById(IntPtr dlg, int id) {
        foreach (var c in DialogKids(dlg)) if (GetDlgCtrlID(c) == id) return c;
        return IntPtr.Zero;
    }

    // ---------- compile ----------
    static int RunCompile(bool all, int waitSec) {
        var base_ = RstSnap();
        DateTime t0 = DateTime.Now;
        int cmd = all ? 0x80E1 : 0x80E0;
        PostMessageW(gMain, WM_COMMAND, (IntPtr)cmd, IntPtr.Zero);
        Console.WriteLine("sent " + (all ? "全部编译" : "编译") + " (" + Hex((IntPtr)cmd) + ")");
        var changed = new Dictionary<string, DateTime>();
        long until = Environment.TickCount + waitSec * 1000;
        int quietSecs = 0;
        while (Environment.TickCount < until) {
            Thread.Sleep(1000);
            var now = RstSnap();
            bool anyNew = false;
            foreach (var kv in now) {
                if (!base_.ContainsKey(kv.Key) || base_[kv.Key] != kv.Value) { changed[kv.Key] = kv.Value; anyNew = true; }
            }
            quietSecs = anyNew ? 0 : quietSecs + 1;
            if (anyNew && (DateTime.Now - t0).TotalSeconds > 3) break; // batch settled
            if (quietSecs > 12) break; // nothing moved at all -> compile finished with unchanged results
        }
        Thread.Sleep(1000);
        // report: parse every rst in STTemp (whole project truth), flag which refreshed this run
        string dir = SttempDir();
        if (dir == null) { Console.WriteLine("ERROR: project path unknown (is a project open?)"); return 1; }
        int totalErr = 0;
        Console.WriteLine("== compile result (" + (DateTime.Now - t0).TotalSeconds.ToString("F1") + "s) ==");
        foreach (var f in Directory.GetFiles(dir, "*.rst")) {
            string name = Path.GetFileNameWithoutExtension(f);
            bool refresh = changed.ContainsKey(Path.GetFileName(f));
            string content;
            try { content = File.ReadAllText(f, Encoding.UTF8).Trim(); } catch { content = ""; }
            if (content == "Success!") { Console.WriteLine("程序 [" + name + "] -> SUCCESS" + (refresh ? "" : " (unchanged this round)")); continue; }
            var items = ParseRst(f);
            var errs = items.FindAll(x => x[2].Contains("错误") || x[2].Contains("Error"));
            totalErr += errs.Count;
            Console.WriteLine("程序 [" + name + "] -> FAILED (errors=" + errs.Count + ")");
            foreach (var e in errs) Console.WriteLine("   行" + e[0] + "," + e[1] + ": " + e[2]);
        }
        Console.WriteLine("TOTAL_ERRORS=" + totalErr);
        return totalErr == 0 ? 0 : 2;
    }

    // ---------- tree ----------
    static IntPtr ProjTree() {
        foreach (var t in TopWindows()) {
            var kids = new List<IntPtr>();
            EnumChildWindows(t, (c, p) => { if (Cls(c) == "SysTreeView32") kids.Add(c); return true; }, IntPtr.Zero);
            foreach (var k in kids) {
                int n = SendMessageW(k, 0x1105, IntPtr.Zero, IntPtr.Zero).ToInt32();
                if (n > 5 && n < 300) return k;
            }
        }
        return IntPtr.Zero;
    }

    static void CollectTree(IntPtr tree, IntPtr item, int depth, List<IntPtr> acc, int max) {
        while (item != IntPtr.Zero && acc.Count < max) {
            acc.Add(item);
            IntPtr child = SendMessageW(tree, 0x110A, (IntPtr)4, item); // TVGN_CHILD
            if (child != IntPtr.Zero && depth < 5) CollectTree(tree, child, depth + 1, acc, max);
            item = SendMessageW(tree, 0x110A, (IntPtr)1, item); // TVGN_NEXT
        }
    }

    // ---------- commands ----------
    static void CmdPost(int id, string target) {
        IntPtr t = gMain;
        if (target == "tree") { IntPtr tr = ProjTree(); if (tr != IntPtr.Zero) t = tr; }
        PostMessageW(t, WM_COMMAND, (IntPtr)id, IntPtr.Zero);
        Console.WriteLine("posted " + Hex((IntPtr)id) + " -> " + Hex(t) + " (" + (target == "tree" ? "projet tree" : "main frame") + ")");
    }

    static int Main(string[] args) {
        Console.OutputEncoding = Encoding.UTF8;
        if (args.Length < 1) { Usage(); return 1; }
        string verb = args[0].ToLowerInvariant();
        if (!Connect()) return 1;
        try {
            switch (verb) {
                case "status": {
                    Console.WriteLine("pid=" + gPid + " main=" + Hex(gMain));
                    Console.WriteLine("title=" + Txt(gMain));
                    Console.WriteLine("project=" + (gProjPath ?? "<none>"));
                    var scis = FindScintillas();
                    Console.WriteLine("scintilla windows=" + scis.Count);
                    EnumChildWindows(gMain, (h, p) => {
                        if (Cls(h).StartsWith("Afx:00400000:b:")) Console.WriteLine("editor child: " + Hex(h) + " [" + Txt(h) + "]");
                        return true;
                    }, IntPtr.Zero);
                    string dir = SttempDir();
                    if (dir != null && Directory.Exists(dir))
                        foreach (var f in Directory.GetFiles(dir, "*.rst"))
                            Console.WriteLine("rst: " + Path.GetFileName(f) + " " + new FileInfo(f).Length + "B " + File.GetLastWriteTime(f).ToString("HH:mm:ss"));
                    break;
                }
                case "cmd": {
                    if (args.Length < 2) { Usage(); return 1; }
                    int id;
                    string key = args[1];
                    if (CMDS.ContainsKey(key)) id = CMDS[key];
                    else if (!int.TryParse(key.StartsWith("0x") ? key.Substring(2) : key, System.Globalization.NumberStyles.HexNumber, null, out id)) id = -1;
                    if (id < 0) { Console.WriteLine("unknown command: " + key); Console.WriteLine("known: " + string.Join(", ", new List<string>(CMDS.Keys).ToArray())); return 1; }
                    CmdPost(id, args.Length > 2 ? args[2] : "main");
                    break;
                }
                case "compile": {
                    bool all = Array.IndexOf(args, "--one") < 0;
                    int ws = 25;
                    for (int i = 1; i < args.Length - 1; i++) if (args[i] == "--wait") int.TryParse(args[i + 1], out ws);
                    return RunCompile(all, ws);
                }
                case "st": { // st [program|--program name] -> read code
                    string prog = null;
                    if (args.Length > 1) {
                        if (args[1] == "--program" && args.Length > 2) prog = args[2];
                        else if (!args[1].StartsWith("--")) prog = args[1];
                    }
                    IntPtr sci = prog == null ? (FindScintillas().Count > 0 ? FindScintillas()[0] : IntPtr.Zero) : FindScintillaIn(prog);
                    if (sci == IntPtr.Zero) { Console.WriteLine("no Scintilla editor found" + (prog != null ? " for [" + prog + "]" : "") + " (open the program editor first)"); return 1; }
                    Console.WriteLine(SciRead(sci));
                    break;
                }
                case "stwrite": { // stwrite [--text "..."] [--file x.st] [--program name]
                    string txt = null, prog = null;
                    for (int i = 1; i < args.Length; i++) {
                        if (args[i] == "--text" && i + 1 < args.Length) txt = args[++i];
                        else if (args[i] == "--file" && i + 1 < args.Length) txt = File.ReadAllText(args[++i]);
                        else if (args[i] == "--program") prog = args[++i];
                    }
                    if (txt == null) { Console.WriteLine("nothing to write (--text/--file)"); return 1; }
                    IntPtr sci2 = prog == null ? (FindScintillas().Count > 0 ? FindScintillas()[0] : IntPtr.Zero) : FindScintillaIn(prog);
                    if (sci2 == IntPtr.Zero) { Console.WriteLine("no editor"); return 1; }
                    txt = txt.Replace("\n", "\r\n");
                    SciWrite(sci2, txt);
                    string back = SciRead(sci2);
                    Console.WriteLine("written=" + txt.Length + " readback=" + (back != null ? back.Length : -1) + " match=" + (back != null && back.Replace("\n", "\r\n") == txt));
                    break;
                }
                case "dialogs": {
                    var list = new List<string>();
                    EnumWindows((h, p) => {
                        uint pid; GetWindowThreadProcessId(h, out pid);
                        if (pid == gPid && IsWindowVisible(h) && Cls(h) == "#32770") {
                            list.Add("DIALOG " + Hex(h) + " [" + Txt(h) + "] " + RectStr(h));
                            foreach (var c in DialogKids(h))
                                list.Add("   id=" + GetDlgCtrlID(c) + " cls=[" + Cls(c) + "] txt=[" + Txt(c) + "]");
                        }
                        return true;
                    }, IntPtr.Zero);
                    foreach (var s in list) Console.WriteLine(s);
                    break;
                }
                case "dialogfill": { // dialogfill <titlePart> [id=value...] [--ok|--cancel|--click id] [--wait sec]
                    if (args.Length < 2) { Usage(); return 1; }
                    string tp = args[1];
                    int waitSec = 5;
                    var fills = new List<int[]>();
                    var fillsV = new List<string>();
                    int clickId = -1; string action = "";
                    var clickBys = new List<int[]>();
                    for (int i = 2; i < args.Length; i++) {
                        string a = args[i];
                        if (a == "--ok" || a == "--cancel") { action = a; continue; }
                        if (a == "--wait") { waitSec = int.Parse(args[++i]); continue; }
                        if (a == "--click") { clickId = int.Parse(args[++i]); continue; }
                        if (a == "--clickby") {
                            int cid = int.Parse(args[++i]); int rx = int.Parse(args[++i]); int ry = int.Parse(args[++i]);
                            clickBys.Add(new int[] { cid, rx, ry });
                            continue;
                        }
                        int eq = a.IndexOf('=');
                        if (eq > 0) { int cid; if (int.TryParse(a.Substring(0, eq), out cid)) { fills.Add(new[] { cid }); fillsV.Add(a.Substring(eq + 1)); } }
                    }
                    IntPtr dlg = FindDialog(tp, waitSec * 1000);
                    if (dlg == IntPtr.Zero) { Console.WriteLine("dialog not found: " + tp); return 1; }
                    Console.WriteLine("dialog " + Hex(dlg) + " [" + Txt(dlg) + "]");
                    for (int i = 0; i < fills.Count; i++) {
                        IntPtr c = CtrlById(dlg, fills[i][0]);
                        if (c == IntPtr.Zero) { Console.WriteLine("  ctrl not found: " + fills[i][0]); continue; }
                        SendMessageW(c, WM_SETTEXT, IntPtr.Zero, fillsV[i]);
                        int rl = SendMessageW(c, WM_GETTEXTLENGTH, IntPtr.Zero, IntPtr.Zero).ToInt32();
                        Console.WriteLine("  set id=" + fills[i][0] + " verify_len=" + rl);
                    }
                    if (clickId > 0) { IntPtr b = CtrlById(dlg, clickId); if (b != IntPtr.Zero) SendMessageW(b, BM_CLICK, IntPtr.Zero, IntPtr.Zero); Console.WriteLine("clicked " + clickId); }
                    foreach (int[] cb in clickBys) {
                        IntPtr ctl = GetDlgItem(dlg, cb[0]);
                        if (ctl == IntPtr.Zero) { Console.WriteLine("clickby: ctrl " + cb[0] + " not found"); continue; }
                        PostMessageW(ctl, 0x0201, (IntPtr)0x0001, (IntPtr)((cb[2] << 16) | (cb[1] & 0xFFFF)));
                        PostMessageW(ctl, 0x0202, IntPtr.Zero, (IntPtr)((cb[2] << 16) | (cb[1] & 0xFFFF)));
                        Console.WriteLine("clicked into ctrl " + cb[0] + " @" + cb[1] + "," + cb[2]);
                        Thread.Sleep(250);
                    }
                    if (action == "--ok") PostMessageW(dlg, WM_COMMAND, (IntPtr)1, IntPtr.Zero);
                    if (action == "--cancel") PostMessageW(dlg, WM_COMMAND, (IntPtr)2, IntPtr.Zero);
                    Console.WriteLine("done");
                    break;
                }
                case "newfc": { // newfc <name> [ld|st] -> create FC (+dialog)
                    string name = args.Length > 1 ? args[1] : "AUTO_FC";
                    bool st = args.Length > 2 && args[2] == "st";
                    CmdPost(0x839B, "tree");
                    IntPtr d = FindDialog("新建", 6000);
                    if (d == IntPtr.Zero) { Console.WriteLine("create dialog did not appear"); return 1; }
                    IntPtr e = CtrlById(d, 2816); if (e != IntPtr.Zero) SendMessageW(e, WM_SETTEXT, IntPtr.Zero, name);
                    IntPtr cb = CtrlById(d, 3022); if (cb != IntPtr.Zero) SendMessageW(cb, 0x014E, (IntPtr)(st ? 1 : 0), IntPtr.Zero);
                    PostMessageW(d, WM_COMMAND, (IntPtr)1, IntPtr.Zero);
                    Console.WriteLine("created FC " + name + " lang=" + (st ? "LiteST" : "LD"));
                    break;
                }
                case "kids": { // kids <program>  -> full descendant control tree of the editor frame
                    string prog = args.Length > 1 ? args[1] : null;
                    IntPtr fr = FindFrameIn(prog);
                    if (fr == IntPtr.Zero) { Console.WriteLine("frame not found: " + prog); return 1; }
                    Console.WriteLine("FRAME " + Hex(fr) + " [" + Txt(fr) + "]");
                    DumpKids(fr, 0, 6);
                    break;
                }
                case "newfb": { // newfb <name> [st|ld]
                    string name = args.Length > 1 ? args[1] : "AUTO_FB";
                    bool st = args.Length > 2 && args[2] == "st";
                    CmdPost(0x8384, "tree");
                    IntPtr d = FindDialog("新建", 6000);
                    if (d == IntPtr.Zero) { Console.WriteLine("create dialog did not appear"); return 1; }
                    foreach (var c in DialogKids(d))
                        Console.WriteLine("   id=" + GetDlgCtrlID(c) + " cls=[" + Cls(c) + "] txt=[" + Txt(c) + "]");
                    IntPtr e = CtrlById(d, 2816); if (e != IntPtr.Zero) SendMessageW(e, WM_SETTEXT, IntPtr.Zero, name);
                    IntPtr cb = CtrlById(d, 3022); if (cb != IntPtr.Zero) SendMessageW(cb, 0x014E, (IntPtr)(st ? 1 : 0), IntPtr.Zero);
                    PostMessageW(d, WM_COMMAND, (IntPtr)1, IntPtr.Zero);
                    Thread.Sleep(2000);
                    Console.WriteLine("created FB " + name + " lang=" + (st ? "LiteST" : "LD"));
                    break;
                }
                case "gridkeys": { // gridkeys <program> <gridIdx> [--type "text"] [--key tab|enter|f2|down|right|home|end|ctrlhome|esc]+  (repeatable)
                    if (args.Length < 3) { Usage(); return 1; }
                    string prog2 = args[1];
                    int gidx = int.Parse(args[2]);
                    IntPtr fr2 = FindFrameIn(prog2);
                    if (fr2 == IntPtr.Zero) { Console.WriteLine("frame not found: " + prog2); return 1; }
                    var grids = new List<IntPtr>();
                    EnumChildWindows(fr2, (c, p) => { if (Cls(c) == "VSFlexGrid8N") grids.Add(c); return true; }, IntPtr.Zero);
                    if (gidx >= grids.Count) { Console.WriteLine("grid index out of range, found " + grids.Count); return 1; }
                    IntPtr g = grids[gidx];
                    Console.WriteLine("grid " + Hex(g) + " " + RectStr(g));
                    SetFocus(g);
                    Thread.Sleep(200);
                    for (int i = 3; i < args.Length; i++) {
                        if (args[i] == "--type" && i + 1 < args.Length) {
                            string s = args[++i];
                            foreach (char ch in s) {
                                SendMessageW(g, 0x0102, (IntPtr)ch, IntPtr.Zero); // WM_CHAR
                                Thread.Sleep(30);
                            }
                        } else if (args[i] == "--click" && i + 1 < args.Length) {
                            string[] xy = args[++i].Split(',');
                            int cx2 = int.Parse(xy[0]), cy2 = int.Parse(xy[1]);
                            IntPtr lp = (IntPtr)((cy2 << 16) | (cx2 & 0xFFFF));
                            SendMessageW(g, 0x0201, (IntPtr)0x0001, lp); // WM_LBUTTONDOWN MK_LBUTTON
                            Thread.Sleep(60);
                            SendMessageW(g, 0x0202, IntPtr.Zero, lp);   // WM_LBUTTONUP
                            Thread.Sleep(150);
                        } else if (args[i] == "--key" && i + 1 < args.Length) {
                            string k = args[++i];
                            uint vk; bool ctrl = false;
                            switch (k) {
                                case "tab": vk = 0x09; break;
                                case "enter": vk = 0x0D; break;
                                case "f2": vk = 0x71; break;
                                case "down": vk = 0x28; break;
                                case "up": vk = 0x26; break;
                                case "right": vk = 0x27; break;
                                case "left": vk = 0x25; break;
                                case "home": vk = 0x24; break;
                                case "end": vk = 0x23; break;
                                case "ctrlhome": vk = 0x24; ctrl = true; break;
                                case "esc": vk = 0x1B; break;
                                case "del": vk = 0x2E; break;
                                default: vk = 0; break;
                            }
                            if (vk != 0) {
                                if (ctrl) SendMessageW(g, 0x0100, (IntPtr)0x11, (IntPtr)0x001D0001);
                                SendMessageW(g, 0x0100, (IntPtr)vk, (IntPtr)0x0001);
                                if (ctrl) SendMessageW(g, 0x0101, (IntPtr)vk, (IntPtr)0xC0000001); else SendMessageW(g, 0x0101, (IntPtr)vk, (IntPtr)0xC0000001);
                                if (ctrl) SendMessageW(g, 0x0101, (IntPtr)0x11, (IntPtr)0xC01D0001);
                                Thread.Sleep(120);
                            }
                        }
                    }
                    Console.WriteLine("keys sent");
                    break;
                }
                case "openprog": { // openprog <name>  -> DFS tree, select node, try open cmds until MDI child [name] appears
                    string want = args.Length > 1 ? args[1] : "";
                    IntPtr tree = ProjTree();
                    if (tree == IntPtr.Zero) { Console.WriteLine("no project tree"); return 1; }
                    // lazy tree: force child insertion by expanding every node (2 passes)
                    for (int pass = 0; pass < 2; pass++) {
                        var sweep = new List<IntPtr>();
                        CollectTree(tree, SendMessageW(tree, 0x110A, IntPtr.Zero, IntPtr.Zero), 0, sweep, 400);
                        foreach (var nd in sweep) SendMessageW(tree, 0x1102, (IntPtr)2, nd); // TVE_EXPAND
                        Thread.Sleep(400);
                    }
                    var nodes = new List<IntPtr>();
                    CollectTree(tree, SendMessageW(tree, 0x110A, IntPtr.Zero, IntPtr.Zero), 0, nodes, 400);
                    Console.WriteLine("tree nodes: " + nodes.Count);
                    int[] tryCmds = { 0x8385, 0x839C, 0x8098 };
                    // scan from tail (newly created nodes append at end); close side-effect editors
                    var openedFrames = new List<IntPtr>();
                    for (int i = nodes.Count - 1; i >= 0; i--) {
                        SendMessageW(tree, 0x110B, (IntPtr)9, nodes[i]); // select
                        foreach (int oc in tryCmds) {
                            PostMessageW(tree, WM_COMMAND, (IntPtr)oc, IntPtr.Zero);
                            for (int w = 0; w < 6; w++) {
                                Thread.Sleep(180);
                                IntPtr got = FindFrameIn(want);
                                if (got != IntPtr.Zero) {
                                    foreach (var of in openedFrames) PostMessageW(of, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
                                    Console.WriteLine("opened [" + want + "] via node idx=" + i + " cmd=0x" + oc.ToString("X"));
                                    return 0;
                                }
                            }
                            // any new frame from this cmd was wrong node -> close it, keep scan clean
                            var all = new List<IntPtr>();
                            EnumChildWindows(gMain, (h, p) => {
                                string c = Cls(h);
                                if (c.StartsWith("Afx:00400000:b:") && !TitleMatch(Txt(h), want)) all.Add(h);
                                return true;
                            }, IntPtr.Zero);
                            foreach (var f in all) if (!openedFrames.Contains(f)) { openedFrames.Add(f); }
                            if (openedFrames.Count > 0) { PostMessageW(openedFrames[openedFrames.Count - 1], WM_CLOSE, IntPtr.Zero, IntPtr.Zero); openedFrames.RemoveAt(openedFrames.Count - 1); }
                        }
                    }
                    foreach (var of in openedFrames) PostMessageW(of, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
                    Console.WriteLine("could not open [" + want + "]");
                    return 1;
                }
                case "closeall": { // closeall [--keep title]...  WM_CLOSE editor frames not in keep list
                    var keeps = new List<string>();
                    for (int i = 1; i < args.Length; i++) if (args[i] == "--keep" && i + 1 < args.Length) keeps.Add(args[++i]);
                    var frames = new List<IntPtr>();
                    EnumChildWindows(gMain, (h, p) => { if (Cls(h).StartsWith("Afx:00400000:b:")) frames.Add(h); return true; }, IntPtr.Zero);
                    int closed = 0;
                    foreach (var fr3 in frames) {
                        string t = Txt(fr3);
                        bool keep = false;
                        foreach (var k in keeps) if (t.Contains(k)) { keep = true; break; }
                        if (keep) continue;
                        PostMessageW(fr3, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
                        closed++;
                        Thread.Sleep(150);
                    }
                    Thread.Sleep(1500);
                    Console.WriteLine("posted WM_CLOSE to " + closed + " frames");
                    // report pending dialogs (do NOT auto-answer)
                    var pend = new List<string>();
                    EnumWindows((h, p) => {
                        uint pid; GetWindowThreadProcessId(h, out pid);
                        if (pid == gPid && IsWindowVisible(h) && Cls(h) == "#32770") {
                            pend.Add("DIALOG " + Txt(h));
                            foreach (var c in DialogKids(h)) pend.Add("   id=" + GetDlgCtrlID(c) + " [" + Cls(c) + "] [" + Txt(c) + "]");
                        }
                        return true;
                    }, IntPtr.Zero);
                    foreach (var s in pend) Console.WriteLine(s);
                    break;
                }
                case "refresh": { // refresh  -> F5 to project tree + re-count nodes
                    IntPtr tr = ProjTree();
                    SetFocus(tr);
                    SendMessageW(tr, 0x0100, (IntPtr)0x74, (IntPtr)0x0001); // F5 down
                    SendMessageW(tr, 0x0101, (IntPtr)0x74, (IntPtr)0xC0000001);
                    Thread.Sleep(1000);
                    Console.WriteLine("after F5 nodes=" + SendMessageW(tr, 0x1105, IntPtr.Zero, IntPtr.Zero).ToInt32());
                    break;
                }
                case "insertsbr": { // insertsbr -> select a program-block node, send 插入子程序 (0x8099), detect new SBR
                    IntPtr tr2 = ProjTree();
                    if (tr2 == IntPtr.Zero) { Console.WriteLine("no tree"); return 1; }
                    int cnt0 = SendMessageW(tr2, 0x1105, IntPtr.Zero, IntPtr.Zero).ToInt32();
                    var nodes2 = new List<IntPtr>();
                    for (int pass = 0; pass < 2; pass++) {
                        var swp = new List<IntPtr>();
                        CollectTree(tr2, SendMessageW(tr2, 0x110A, IntPtr.Zero, IntPtr.Zero), 0, swp, 400);
                        foreach (var nd in swp) SendMessageW(tr2, 0x1102, (IntPtr)2, nd);
                        Thread.Sleep(400);
                    }
                    CollectTree(tr2, SendMessageW(tr2, 0x110A, IntPtr.Zero, IntPtr.Zero), 0, nodes2, 400);
                    Console.WriteLine("nodes before insert: " + nodes2.Count);
                    // existing SBR .rst files
                    string stdir = Path.Combine(gProjPath ?? "", "STTemp");
                    var known = new HashSet<string>(Directory.Exists(stdir) ? Directory.GetFiles(stdir, "SBR_*.rst") : new string[0]);
                    string sbrName = args.Length > 1 ? args[1] : "CALL_LATCH";
                    bool ld = args.Length > 2 && args[2] == "ld";
                    // The program group is around where MAIN/SBR live. Try 0x8099 on each node; the one that pops 新建 dialog wins.
                    for (int i = 0; i < nodes2.Count; i++) {
                        SendMessageW(tr2, 0x110B, (IntPtr)9, nodes2[i]);
                        PostMessageW(tr2, WM_COMMAND, (IntPtr)0x8099, IntPtr.Zero);
                        IntPtr dd = FindDialog("新建", 1500);
                        if (dd == IntPtr.Zero) continue;
                        Console.WriteLine("insert dialog at node idx=" + i + "; filling name=" + sbrName);
                        IntPtr ed = CtrlById(dd, 2816); if (ed != IntPtr.Zero) SendMessageW(ed, WM_SETTEXT, IntPtr.Zero, sbrName);
                        IntPtr cb2 = CtrlById(dd, 3022); if (cb2 != IntPtr.Zero) SendMessageW(cb2, 0x014E, (IntPtr)(ld ? 0 : 1), IntPtr.Zero); // CB_SETCURSEL LiteST
                        PostMessageW(dd, WM_COMMAND, (IntPtr)1, IntPtr.Zero);
                        Thread.Sleep(2000);
                        int cnt1 = SendMessageW(tr2, 0x1105, IntPtr.Zero, IntPtr.Zero).ToInt32();
                        Console.WriteLine("after insert+confirm: tree count " + cnt0 + "->" + cnt1);
                        PostMessageW(gMain, WM_COMMAND, (IntPtr)0x805D, IntPtr.Zero); // save
                        Thread.Sleep(4000);
                        if (Directory.Exists(stdir))
                            foreach (var f in Directory.GetFiles(stdir, "*.rst"))
                                if (!known.Contains(f)) Console.WriteLine("NEW BODY: " + Path.GetFileNameWithoutExtension(f));
                        // also check new files in project root
                        if (gProjPath != null)
                            foreach (var f in Directory.GetFiles(gProjPath, "*.ST"))
                                Console.WriteLine("ST file: " + Path.GetFileName(f));
                        return 0;
                    }
                    Console.WriteLine("no node popped the 新建 dialog (0x8099)");
                    return 1;
                }
                case "maximize": {
                    ShowWindow(gMain, 3); SetForegroundWindow(gMain);
                    Console.WriteLine("maximized " + Hex(gMain));
                    return 0;
                }
                case "fillfb": { // fillfb <program> <gridIdx> "category:name:type;category:name:type;..."  non-blocking
                    if (args.Length < 3) { Usage(); return 1; }
                    string want3 = args[1]; int gi = int.Parse(args[2]);
                    IntPtr fr3 = FindFrameIn(want3);
                    if (fr3 == IntPtr.Zero) { Console.WriteLine("frame not found: " + want3); return 1; }
                    var gr3 = new List<IntPtr>();
                    EnumChildWindows(fr3, (c, p) => { if (Cls(c) == "VSFlexGrid8N") gr3.Add(c); return true; }, IntPtr.Zero);
                    if (gi >= gr3.Count) { Console.WriteLine("no grid idx " + gi + " (found " + gr3.Count + ")"); return 1; }
                    IntPtr g3 = gr3[gi];
                    SetFocus(g3);
                    Thread.Sleep(250);
                    Key3(g3, 0x1B, 2);   // Esc x2: cancel any pending cell edit
                    Thread.Sleep(150);
                    // click row1 name cell (relative ~ x=160,y=32) to anchor
                    IntPtr lp1 = (IntPtr)((32 << 16) | (160 & 0xFFFF));
                    PostMessageW(g3, 0x0201, (IntPtr)0x0001, lp1);
                    PostMessageW(g3, 0x0202, IntPtr.Zero, lp1);
                    Thread.Sleep(250);
                    string[] rows = args[3].Split(';');
                    // geometry: default x=150,y0=32,dy=19; struct rows clicked per-row
                    int colx = 150, y0 = 32, dy = 17;
                    int ridx = 0;
                    foreach (string row in rows) {
                        if (row.Trim().Length == 0) continue;
                        string[] f = row.Split(':');
                        if (f.Length == 3) { // FB interface rhythm (auto-advance rows)
                            if (ridx == 0) { Key3(g3, 0x25, 2); }
                            Type3(g3, f[0]);
                            Key3(g3, 0x09, 2);
                            Type3(g3, f[1]);
                            Key3(g3, 0x09, 2);
                            Type3(g3, f[2]);
                            Key3(g3, 0x0D, 4);
                        } else {             // struct: click name cell, type name; if type!=BOOL click type cell too
                            int cy2 = y0 + ridx * dy;
                            IntPtr lpc = (IntPtr)((cy2 << 16) | (colx & 0xFFFF));
                            PostMessageW(g3, 0x0201, (IntPtr)0x0001, lpc);
                            PostMessageW(g3, 0x0202, IntPtr.Zero, lpc);
                            Thread.Sleep(120);
                            Type3(g3, f[0]);
                            if (f.Length > 1 && f[1].Trim() != "BOOL") {
                                IntPtr lpt = (IntPtr)((cy2 << 16) | (366 & 0xFFFF));
                                PostMessageW(g3, 0x0201, (IntPtr)0x0001, lpt);
                                PostMessageW(g3, 0x0202, IntPtr.Zero, lpt);
                                Thread.Sleep(120);
                                Type3(g3, f[1]);
                            }
                            Key3(g3, 0x0D, 2);
                        }
                        ridx++;
                        Thread.Sleep(160);
                    }
                    Console.WriteLine("filled " + rows.Length + " interface rows into " + want3);
                    return 0;
                }
                case "commands": {
                    foreach (var kv in CMDS) Console.WriteLine(kv.Value.ToString("X5") + "  " + kv.Key);
                    break;
                }
                default: Usage(); return 1;
            }
            return 0;
        } finally { Disconnect(); }
    }

    static void Usage() {
        Console.WriteLine(@"autoshopctl <verb> [args]
  status                      process/project/editor state
  cmd <name|hexid> [tree]     WM_COMMAND trigger (see 'commands')
  commands                    list known command ids
  compile [--one] [--wait N]  trigger 全部编译(默认)/编译, wait rst refresh, parse STTemp/*.rst
  st [program]                print Scintilla code (open editor first; program=MDI title to target one)
  stwrite --text|--file [--program name]  write code into editor (CRLF ok)
  dialogs                     visible #32770 dialogs + controls
  dialogfill <titlePart> id=val ... [--ok|--cancel|--click id] [--wait s]
  newfc <name> [st|ld]        create FC via tree command + fill dialog
project = title-derived; compile info source = <project>\STTemp\<program>.rst (UTF-8, line,col,message)");
    }
}
