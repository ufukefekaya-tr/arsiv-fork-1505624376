# SelectNode.ps1 - select a tree node by handle, optionally post a WM_COMMAND to the tree
param(
    [string]$handle = "",
    [int]$cmd = 0
)
$code = @"
using System;using System.Runtime.InteropServices;using System.Text;
public class SN1 {
    public delegate bool EP(IntPtr h, IntPtr p);
    [DllImport("user32")] static extern bool EnumWindows(EP cb, IntPtr p);
    [DllImport("user32")] static extern bool EnumChildWindows(IntPtr h, EP cb, IntPtr p);
    [DllImport("user32", CharSet=CharSet.Unicode)] public static extern int GetClassNameW(IntPtr h, StringBuilder s, int m);
    [DllImport("user32")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32")] public static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32")] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
    public static IntPtr tree = IntPtr.Zero;
    public static void FindTree(uint p) {
        EnumWindows((top,p2)=>{
            uint tp; GetWindowThreadProcessId(top, out tp);
            if (tp == p) {
                EnumChildWindows(top,(c,cp)=>{
                    var sb = new StringBuilder(100); GetClassNameW(c, sb, 100);
                    if (sb.ToString() == "SysTreeView32") tree = c;
                    return true; }, IntPtr.Zero);
            }
            return true; }, IntPtr.Zero);
    }
    public static void Select(IntPtr item) { SendMessageW(tree, 0x110B, (IntPtr)9, item); } // TVM_SELECTITEM TVGN_CARET
    public static int Count() { return SendMessageW(tree, 0x1105, IntPtr.Zero, IntPtr.Zero).ToInt32(); }
    public static void Command(int id) { PostMessageW(tree, 0x0111, (IntPtr)id, IntPtr.Zero); }
}
"@
Add-Type -TypeDefinition $code
$proc = Get-Process AutoShop -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $proc) { "no AutoShop"; exit 1 }
[SN1]::FindTree($proc.Id)
if ([int64][SN1]::tree -eq 0) { "no tree"; exit 1 }
if ($handle -ne "") {
    $h = [IntPtr][Convert]::ToInt64($handle, 16)
    [SN1]::Select($h)
    Start-Sleep -Milliseconds 400
    "selected $handle, tree count=" + [SN1]::Count()
}
if ($cmd -gt 0) {
    [SN1]::Command($cmd)
    "posted cmd 0x" + $cmd.ToString("X") + " to tree " + [SN1]::tree.ToString("X")
}