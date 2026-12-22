using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Threading;
using Windows.Security.Credentials.UI;
using Forms = System.Windows.Forms;
using static Impono.Messages;

namespace Impono;

public sealed partial class Shelf : Window
{
    readonly Forms.NotifyIcon tray = new();
    readonly Preferences prefs = Preferences.Load();
    readonly Archive local = Preferences.OpenLocal();
    readonly SemaphoreSlim storage = new(1,1);
    readonly nint handle;
    nint target;
    uint ignoreSequence;
    int registration;
    bool preferences, authenticating, syncing, exiting, choosing;
    List<Clip> clips = [];
    string syncState = "";
    DateTime activity = DateTime.UtcNow;

    [STAThread]
    static void Main()
    {
        using var instance = new Mutex(true, @"Local\ImponoHistory", out var first);
        if (!first) return;
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown, ThemeMode = ThemeMode.System };
        try
        {
            var shelf = new Shelf();
            app.Run();
            GC.KeepAlive(shelf);
        }
        catch (Exception e) { MessageBox.Show(e.Message,"Impono"); }
    }

    Shelf()
    {
        Set(prefs.Language);
        Title = "Impono";
        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        Topmost = true;
        handle = new WindowInteropHelper(this).EnsureHandle();
        HwndSource.FromHwnd(handle)!.AddHook(Hook);
        tray.Icon = System.Drawing.Icon.ExtractAssociatedIcon(Environment.ProcessPath!);
        tray.MouseClick += (_,e) => { if (e.Button == Forms.MouseButtons.Left) Toggle(); };
        tray.Visible = true;
        MenuItems();
        if (!Register(prefs.History)) Notify(T("busy"));
        if (!Desktop.AddClipboardFormatListener(handle)) Notify(T("clipboardDenied"));
        PreviewKeyDown += Keys;
        PreviewMouseDown += (_,_) => activity = DateTime.UtcNow;
        Closing += (_,e) => { if (!exiting) { e.Cancel = true; Dismiss(); } };
        Deactivated += (_,_) => {
            if (!authenticating && !choosing && (!preferences || prefs.Locked)) Dismiss();
        };
        Microsoft.Win32.SystemEvents.SessionSwitch += (_,_) => Dispatcher.Invoke(Dismiss);
        Microsoft.Win32.SystemEvents.PowerModeChanged += (_,e) => {
            if (e.Mode == Microsoft.Win32.PowerModes.Suspend) Dispatcher.Invoke(Dismiss);
        };
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
        int ticks = 0;
        timer.Tick += async (_,_) => {
            if (prefs.Locked && IsVisible && (DateTime.UtcNow - activity).TotalMinutes >= 1) Dismiss();
            if (++ticks % 6 == 0) await Refresh();
        };
        timer.Start();
        Dispatcher.InvokeAsync(async () => {
            await Refresh();
            if (!prefs.Welcomed) Open(true);
        });
    }

    bool Register(Shortcut key)
    {
        var next = registration == 1 ? 2 : 1;
        if (!Desktop.RegisterHotKey(handle, next, (uint)key.Modifiers | 0x4000, KeyInterop.VirtualKeyFromKey(key.Key))) return false;
        if (registration != 0) Desktop.UnregisterHotKey(handle,registration);
        registration = next;
        return true;
    }

    void MenuItems()
    {
        tray.Text = "Impono · " + T(prefs.Enabled ? "recording" : "inactive");
        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add(T("show"), null, (_,_) => Toggle());
        if (!prefs.Locked) menu.Items.Add(T(prefs.Enabled ? "pause" : "resume"), null, (_,_) => Pause());
        menu.Items.Add(T("settings"), null, (_,_) => Open(true));
        menu.Items.Add(T("quit"), null, (_,_) => Quit());
        var previous = tray.ContextMenuStrip;
        tray.ContextMenuStrip = menu;
        if (previous != null) Dispatcher.InvokeAsync(previous.Dispose);
    }

    void Pause()
    {
        prefs.Enabled = !prefs.Enabled;
        prefs.Welcomed = true;
        prefs.Save();
        MenuItems();
        if (IsVisible) Layout(preferences);
    }

    void Quit()
    {
        exiting = true;
        Desktop.RemoveClipboardFormatListener(handle);
        Desktop.UnregisterHotKey(handle, registration);
        tray.Dispose();
        Application.Current.Shutdown();
    }

    void Notify(string text) => tray.ShowBalloonTip(3500, "Impono", text, Forms.ToolTipIcon.Info);

    nint Hook(nint hwnd, int message, nint wparam, nint lparam, ref bool handled)
    {
        if (message == 0x0312 && (int)wparam == registration) Dispatcher.InvokeAsync(Toggle);
        if (message == 0x031D && prefs.Enabled)
        {
            var version = Desktop.GetClipboardSequenceNumber();
            Dispatcher.InvokeAsync(async () => {
                if (!prefs.Enabled || version == ignoreSequence || version != Desktop.GetClipboardSequenceNumber()) return;
                try
                {
                    if (Desktop.Capture() is not Clip clip) return;
                    await storage.WaitAsync();
                    try
                    {
                        await Task.Run(() => local.Put(clip));
                        clips.Insert(0,clip with { Items = [] });
                    }
                    finally { storage.Release(); }
                    if (IsVisible && !preferences) ShowResults();
                }
                catch (Exception) { Notify(T("unavailable")); }
            });
        }
        return 0;
    }

    async Task Refresh()
    {
        if (syncing) return;
        syncing = true;
        await storage.WaitAsync();
        try
        {
            var folder = prefs.Folder;
            var server = prefs.ReadServer();
            var key = prefs.SyncKey;
            int days = prefs.Days;
            if ((folder != null || server != null) && key != null)
            {
                syncState = T("syncing");
                clips = await Task.Run(() => server != null
                    ? server.Sync(local,Preferences.Unprotect(key),days)
                    : local.Merge(new Archive(folder!,Preferences.Unprotect(key),false),days));
                syncState = T("synced").Replace("%@",DateTime.Now.ToString("t",Locale));
            }
            else clips = await Task.Run(() => local.Merge(null,days));
        }
        catch (Exception error) {
            syncState = T(error is HostChangedException ? "hostChanged" : prefs.Server != null ? "serverError" : "invalidFile");
            try { clips = await Task.Run(() => local.Merge(null,prefs.Days)); }
            catch (Exception) { Notify(syncState); }
        }
        finally { storage.Release(); syncing = false; }
        if (IsVisible && !preferences) ShowResults();
    }

    async Task Delete(IEnumerable<Guid> ids)
    {
        await storage.WaitAsync();
        try { foreach (var id in ids.ToArray()) { local.Remove(id); clips.RemoveAll(c => c.Id == id); } }
        catch (Exception) { Notify(T("invalidFile")); }
        finally { storage.Release(); }
        if (IsVisible && !preferences) ShowResults();
    }

    async Task<bool> Verify()
    {
        authenticating = true;
        try
        {
            var result = await Windows.Security.Credentials.UI.UserConsentVerifierInterop
                .RequestVerificationForWindowAsync(handle,T("unlockReason"));
            if (result == UserConsentVerificationResult.Verified) return true;
        }
        catch (Exception) { }
        finally { authenticating = false; }
        Notify(T("unavailable"));
        return false;
    }

    void Toggle()
    {
        if (IsVisible) Dismiss();
        else Open(!prefs.Welcomed);
    }

    async void Open(bool settings)
    {
        if (authenticating || choosing) return;
        if (!IsVisible)
        {
            target = Desktop.GetForegroundWindow();
            if (prefs.Locked && !await Verify()) return;
        }
        activity = DateTime.UtcNow;
        Layout(settings);
        Show();
        Activate();
        if (!settings) Focus();
    }

    void Dismiss()
    {
        if (!IsVisible) return;
        Hide();
        Content = null;
        results.ItemsSource = null;
        query.Clear();
        preferences = false;
        recording = null;
        visible = [];
        filter = "";
        selected = 0;
    }

    async void Paste(bool plain)
    {
        if (selected < 0 || selected >= visible.Count || preferences || !IsVisible) return;
        var previous = target;
        try { Desktop.Write(local.Load(visible[selected].Id), plain); }
        catch (Exception) { Notify(T("unavailable")); return; }
        ignoreSequence = Desktop.GetClipboardSequenceNumber();
        var version = ignoreSequence;
        Dismiss();
        if (previous != 0 && previous != handle) Desktop.SetForegroundWindow(previous);
        for (int i = 0; i < 16; i++)
        {
            await Task.Delay(25);
            if (IsVisible || Desktop.GetClipboardSequenceNumber() != version) return;
            if (Desktop.GetForegroundWindow() != previous) break;
            if (Keyboard.Modifiers != ModifierKeys.None) continue;
            if (Desktop.Paste(previous,version)) return;
            break;
        }
        Notify(T("copied"));
    }
}
