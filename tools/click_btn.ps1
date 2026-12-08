# Click a named button on the current AutoShop message dialog by its button text
param([string]$btn = "确定")
$code = @"
using System;using System.Collections.Generic;using System.Runtime.InteropServices;using System.Text;
public class DK {
    [DllImport("user32")] static extern bool EnumWindows(EP cb, IntPtr p);
    [DllImport("user32")] static extern bool EnumChildWindows(IntPtr h, EP cb, IntPtr p);
    public delegate bool EP(IntPtr h, IntPtr p);
    [DllImport("user32", CharSet=CharSet.Unicode)] static extern int GetWindowTextW(IntPtr h, StringBuilder s, int m);
    [DllImport("user32", CharSet=CharSet.Unicode)] static extern int GetClassNameW(IntPtr h, StringBuilder s, int m);
    [DllImport("user32")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32")] static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32")] static extern int GetDlgCtrlID(IntPtr h);
    static IntPtr dlg;
    public static IntPtr FindDlg(string titlePart) {
        dlg = IntPtr.Zero;
        EnumWindows((h,p)=>{ var t=new StringBuilder(200); GetWindowTextW(h,t,200); var c=new StringBuilder(100); GetClassNameW(h,c,100);
            if (IsWindowVisible(h) && c.ToString()=="#32770" && t.ToString().Contains(titlePart)) { dlg=h; return false; } return true; }, IntPtr.Zero);
        return dlg;
    }
    public static int Click(string btnText) {
        int n=0;
        EnumChildWindows(dlg,(h,p)=>{ var b=new StringBuilder(100); GetWindowTextW(h,b,100);
            var c=new StringBuilder(100); GetClassNameW(h,c,100);
            if (c.ToString()=="Button" && b.ToString().Replace("&","").Contains(btnText)) {
                PostMessageW(dlg, 0x0111, (IntPtr)GetDlgCtrlID(h), IntPtr.Zero); n++; }
            return true; }, IntPtr.Zero);
        return n;
    }
}
"@
Add-Type -TypeDefinition $code
$d = [DK]::FindDlg("AutoShop")
if ([int64]$d -eq 0) { "no AutoShop dialog"; exit 0 }
"clicked $btn on " + [DK]::Click($btn) + " button(s)"
