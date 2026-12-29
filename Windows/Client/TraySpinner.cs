using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Threading;

namespace Impono;

sealed class TraySpinner : IDisposable
{
    [DllImport("user32.dll")]
    static extern bool DestroyIcon(nint icon);

    readonly Icon original;
    readonly TrayIcon tray;
    readonly nint[] frames = new nint[TrayAnimation.Frames];
    readonly DispatcherTimer timer = new(DispatcherPriority.Render) { Interval = TimeSpan.FromMilliseconds(100) };
    readonly TrayAnimation animation = new();
    string idleTitle = "";
    bool disposed;

    public TraySpinner(TrayIcon tray, Icon original)
    {
        this.tray = tray;
        this.original = original;
        timer.Tick += (_,_) => Update();
    }

    public void SetTitle(string title)
    {
        idleTitle = title;
        Update();
    }

    public void Begin()
    {
        if (animation.Begin()) Update();
    }

    public void End()
    {
        if (animation.End()) Update();
    }

    public void Update()
    {
        if (disposed) return;
        var index = animation.Frame;
        nint icon = original.Handle;
        string title = idleTitle;
        if (index >= 0)
        {
            if (frames[index] == 0) frames[index] = Draw(original,index);
            icon = frames[index];
            title = "Impono · " + Messages.T("syncing");
        }
        // Keep retrying even if Explorer missed the last (idle) frame.
        var sent = tray.Display(icon,title);
        if (sent && index >= 0) animation.Presented();
        if (sent && index < 0) timer.Stop();
        else
        {
            timer.Interval = TimeSpan.FromMilliseconds(sent ? 100 : 500);
            timer.Start();
        }
    }

    static nint Draw(Icon original, int index)
    {
        using var bitmap = new Bitmap(32,32);
        using (var graphics = Graphics.FromImage(bitmap))
        {
            graphics.SmoothingMode = SmoothingMode.AntiAlias;
            using var background = new SolidBrush(Color.FromArgb(15,24,34));
            graphics.FillEllipse(background,0,0,32,32);
            graphics.DrawIcon(original,new Rectangle(7,7,18,18));
            using var arc = new Pen(Color.FromArgb(105,237,199),4.5f) { StartCap = LineCap.Round, EndCap = LineCap.Round };
            float angle = index * 30 - 90;
            graphics.DrawArc(arc,3,3,26,26,angle-216,216);
            double radians = angle * Math.PI / 180;
            graphics.FillEllipse(Brushes.White,13 + 13*(float)Math.Cos(radians),13 + 13*(float)Math.Sin(radians),6,6);
        }
        // GetHicon returns a new, owned HICON. Keep all frames alive until shutdown.
        return bitmap.GetHicon();
    }

    public void Dispose()
    {
        disposed = true;
        timer.Stop();
        tray.Remove();
        foreach (var frame in frames) if (frame != 0) DestroyIcon(frame);
        original.Dispose();
    }
}
