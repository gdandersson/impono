using System.Runtime.InteropServices;
using Impono;

static class TrayChecks
{
    static void Check(bool value, string description)
    {
        if (!value) throw new InvalidDataException("Tray check failed: " + description);
    }

    public static void Run()
    {
        Check(Marshal.SizeOf<TrayIcon.IconData>() == 976,"Windows x64 notification data size");
        Check(Marshal.OffsetOf<TrayIcon.IconData>("Icon") == 32,"native icon handle offset");
        var commands = new List<uint>();
        var frames = new HashSet<nint>();
        bool available = true, added = false;
        bool Send(uint command, in TrayIcon.IconData data)
        {
            Check(data.Window == 123 && data.Id == 1 && data.Size == 976,"stable identity");
            commands.Add(command);
            if (!available) return false;
            if (command == 4) return data.Version == 4;
            if (command == 2) { added = false; return true; }
            if (command == 0)
            {
                Check(data.Callback == TrayIcon.Callback && (data.Flags & 1) != 0,"callback registration");
                added = true;
            }
            if (!added) return false;
            Check((data.Flags & 2) != 0 && data.Icon != 0,"icon update");
            if (data.Tip == "Syncing") frames.Add(data.Icon);
            return true;
        }
        var tray = new TrayIcon(123,Send);
        var animation = new TrayAnimation();
        Check(animation.Frame == -1 && tray.Display(99,"Idle"),"initial idle icon");
        Check(commands.SequenceEqual([0u,4u]),"registered once with version 4");
        Check(tray.Decode(0,0x10400) == TrayIcon.Click.History,"left click");
        Check(tray.Decode(0,0x10401) == TrayIcon.Click.History,"keyboard");
        Check(tray.Decode(0,0x1007b) == TrayIcon.Click.Menu,"right click");
        Check(tray.Decode(0,0x10202) == TrayIcon.Click.None,"no duplicate click");
        Check(animation.Begin() && animation.Frame == 0,"start immediately");
        Check(tray.Display(1,"Syncing"),"first frame");
        animation.Presented();
        Check(animation.End() && animation.Frame == -1 && tray.Display(99,"Idle"),"stop before second frame");
        Check(!animation.End(),"no idle refresh on an empty poll");
        animation.Begin();
        available = false;
        Check(!tray.Display(1,"Syncing"),"failure reported");
        Check(animation.End() && animation.Frame == -1,"no stale animation during recovery");
        available = true;
        added = false;
        Check(tray.Display(99,"Idle"),"restore idle after missed upload");
        animation.Begin();
        for (int tick = 0; tick < 30; tick++)
        {
            if (tick == 3) Check(!animation.Begin(),"queued upload continues without reset");
            var frame = animation.Frame;
            Check(frame == tick % TrayAnimation.Frames,"frame progression");
            if (tick == 6) added = false; // Explorer restart
            Check(tray.Display(frame+1,"Syncing"),"frame delivery");
            animation.Presented();
        }
        Check(frames.Count == 12 && commands.TakeLast(2).All(c => c == 1),"distinct handles and modify calls");
        Check(animation.End() && animation.Frame == -1 && tray.Display(99,"Idle"),"long sync ends immediately");
        tray.Remove();
        Check(!added,"unregistered on quit");
        Console.WriteLine("Tray timing, simulated shell delivery, recovery, clicks and cleanup passed.");
    }
}
