using System;
using System.Runtime.InteropServices;

namespace Impono;

sealed class TrayAnimation
{
    public const int Frames = 12;
    public int Frame { get; private set; } = -1;

    public bool Begin()
    {
        if (Frame >= 0) return false;
        Frame = 0;
        return true;
    }

    public bool End()
    {
        if (Frame < 0) return false;
        Frame = -1;
        return true;
    }

    public void Presented()
    {
        if (Frame >= 0) Frame = (Frame + 1) % Frames;
    }
}

// Use a single (window, ID) for the idle icon, every animation frame and notifications.
sealed class TrayIcon
{
    const uint Add = 0, Modify = 1, Delete = 2, SetVersion = 4;
    const uint Message = 1, Image = 2, Tip = 4, Info = 16, ShowTip = 128;
    public const int Callback = 0x8000 + 101;
    const uint Id = 1;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    internal struct IconData
    {
        public uint Size;
        public nint Window;
        public uint Id, Flags, Callback;
        public nint Icon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string? Tip;
        public uint State, StateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string? Info;
        public uint Version;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string? Title;
        public uint InfoFlags;
        public Guid Guid;
        public nint BalloonIcon;
    }

    [DllImport("shell32.dll", ExactSpelling = true)]
    static extern bool Shell_NotifyIconW(uint command, in IconData data);

    internal delegate bool NotifyShell(uint command, in IconData data);
    readonly NotifyShell notify;
    readonly nint window;
    bool registered, version4;

    public TrayIcon(nint window, NotifyShell? notify = null)
    {
        this.window = window;
        this.notify = notify ?? Shell_NotifyIconW;
    }

    IconData Data(uint flags) => new() {
        Size = (uint)Marshal.SizeOf<IconData>(), Window = window, Id = TrayIcon.Id, Flags = flags
    };

    public bool Display(nint icon, string title)
    {
        var data = Data(Image | Tip | ShowTip);
        data.Icon = icon;
        data.Tip = title;
        if (registered && notify(Modify,data)) return true;

        // Explorer may have lost the registration. If it still exists after a
        // transient modify failure, recover it without deleting or hiding it.
        data.Flags |= Message;
        data.Callback = Callback;
        registered = notify(Add,data) || notify(Modify,data);
        if (!registered) return false;
        var version = Data(0);
        version.Version = 4;
        version4 = notify(SetVersion,version);
        return true;
    }

    public enum Click { None, History, Menu }

    public Click Decode(nint wParam, nint lParam)
    {
        int code = (int)lParam & 0xffff;
        if (version4)
        {
            if (((uint)lParam >> 16) != Id) return Click.None;
            // NIN_SELECT, NIN_KEYSELECT, WM_CONTEXTMENU
            return code switch { 0x400 or 0x401 => Click.History, 0x7b => Click.Menu, _ => Click.None };
        }
        if (wParam != Id) return Click.None;
        return code switch { 0x202 => Click.History, 0x205 => Click.Menu, _ => Click.None };
    }

    public void Notify(string text)
    {
        var data = Data(Info);
        data.Title = "Impono";
        data.Info = text;
        data.InfoFlags = 1;
        notify(Modify,data);
    }

    public void Remove() => notify(Delete,Data(0));
}
