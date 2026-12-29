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
    readonly TrayIcon tray;
    readonly int taskbarCreated = Desktop.RegisterWindowMessage("TaskbarCreated");
    Forms.ContextMenuStrip? trayMenu;
    readonly TraySpinner spinner;
    readonly Preferences prefs = Preferences.Load();
    readonly Archive local = Preferences.OpenLocal();
    readonly SemaphoreSlim storage = new(1,1);
    readonly nint handle;
    nint target;
    uint ignoreSequence;
    int registration;
    bool preferences, authenticating, syncing, exiting, choosing;
    readonly SyncSchedule schedule = new();
    SyncDirection queued;
    int pendingWrites;
    bool SyncConfigured => (prefs.Folder != null || prefs.Server != null) && prefs.SyncKey != null;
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
        UseLayoutRounding = true;
        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        Topmost = true;
        handle = new WindowInteropHelper(this).EnsureHandle();
        tray = new TrayIcon(handle);
        var original = System.Drawing.Icon.ExtractAssociatedIcon(Environment.ProcessPath!)
            ?? (System.Drawing.Icon)System.Drawing.SystemIcons.Application.Clone();
        spinner = new TraySpinner(tray,original);
        HwndSource.FromHwnd(handle)!.AddHook(Hook);
        Icon = Imaging.CreateBitmapSourceFromHIcon(original.Handle,Int32Rect.Empty,
            System.Windows.Media.Imaging.BitmapSizeOptions.FromEmptyOptions());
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
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        int ticks = 0;
        timer.Tick += async (_,_) => {
            if (prefs.Locked && IsVisible && (DateTime.UtcNow - activity).TotalMinutes >= 1) Dismiss();
            var due = SyncConfigured ? schedule.Poll(prefs.DownloadIntervalSeconds,prefs.BatchUploads,Environment.TickCount64)
                                     : SyncDirection.None;
            // Local retention and paste cache cleanup must still run with long download intervals.
            if (++ticks % 30 == 0 || due != SyncDirection.None) await Refresh(due);
        };
        timer.Start();
        Dispatcher.InvokeAsync(async () => {
            await StartSync();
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
        spinner.SetTitle("Impono · " + T(prefs.Enabled ? "recording" : "inactive"));
        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add(T("show"), null, (_,_) => Toggle());
        if (!prefs.Locked) menu.Items.Add(T(prefs.Enabled ? "pause" : "resume"), null, (_,_) => Pause());
        if (SyncConfigured) menu.Items.Add(T("syncNow"), null, async (_,_) => await SyncNow());
        menu.Items.Add(T("settings"), null, (_,_) => Open(true));
        menu.Items.Add(T("quit"), null, (_,_) => Quit());
        var previous = trayMenu;
        trayMenu = menu;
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
        spinner.Dispose();
        trayMenu?.Dispose();
        Application.Current.Shutdown();
    }

    void Notify(string text) => tray.Notify(text);

    nint Hook(nint hwnd, int message, nint wparam, nint lparam, ref bool handled)
    {
        if (taskbarCreated != 0 && message == taskbarCreated) Dispatcher.InvokeAsync(spinner.Update);
        if (message == TrayIcon.Callback)
        {
            handled = true;
            switch (tray.Decode(wparam,lparam))
            {
                case TrayIcon.Click.History:
                    Dispatcher.InvokeAsync(Toggle);
                    break;
                case TrayIcon.Click.Menu:
                    Desktop.SetForegroundWindow(handle);
                    trayMenu?.Show(Forms.Cursor.Position,Forms.ToolStripDropDownDirection.AboveRight);
                    break;
            }
            return 0;
        }
        if (message == 0x0312 && (int)wparam == registration) Dispatcher.InvokeAsync(Toggle);
        if (message == 0x031D && prefs.Enabled)
        {
            var version = Desktop.GetClipboardSequenceNumber();
            Dispatcher.InvokeAsync(async () => {
                if (!prefs.Enabled || version == ignoreSequence || version != Desktop.GetClipboardSequenceNumber()) return;
                try
                {
                    if (Desktop.Capture(out var files) is not Clip clip) return;
                    var includeFiles = SyncConfigured;
                    var limit = prefs.SyncLimitMB;
                    await SaveChange(async () => {
                        clip = await Task.Run(() => {
                            var saved = local.SnapshotFiles(clip,files,limit,includeFiles);
                            local.Put(saved);
                            return saved;
                        });
                        clips.Insert(0,Archive.Summary(clip));
                        return includeFiles && Archive.Allowed(clip,limit);
                    });
                }
                catch (Exception) { Notify(T("unavailable")); }
            });
        }
        return 0;
    }

    Task StartSync() => Refresh(schedule.Start(prefs.BatchUploads,Environment.TickCount64));
    Task SyncNow() => Refresh(schedule.Manual(),showActivity: true);

    // Refresh holds storage through the transfer. Keep the current animation
    // alive until a waiting write either queues its upload or is ruled out.
    async Task SaveChange(Func<Task<bool>> write)
    {
        bool instant = SyncConfigured && !prefs.BatchUploads;
        if (instant) pendingWrites++;
        Task upload = Task.CompletedTask;
        try
        {
            await storage.WaitAsync();
            bool send;
            try { send = await write(); }
            finally { storage.Release(); }
            if (IsVisible && !preferences) ShowResults();
            if (send) upload = RequestUpload();
        }
        finally
        {
            if (instant && --pendingWrites == 0 && !syncing) spinner.End();
        }
        await upload;
    }

    async Task RequestUpload()
    {
        if (!SyncConfigured || exiting) return;
        var direction = schedule.Changed(prefs.BatchUploads);
        if (direction != SyncDirection.None) await Refresh(direction,showActivity: true);
    }

    async Task Refresh(SyncDirection direction, bool showActivity = false)
    {
        if (exiting) return;
        if (showActivity && SyncConfigured) spinner.Begin();
        if (syncing) { queued |= direction; return; }
        syncing = true;
        await storage.WaitAsync();
        try
        {
            await Task.Run(() => Preferences.CleanPastes());
            var folder = prefs.Folder;
            var server = prefs.ReadServer();
            var key = prefs.SyncKey;
            int days = prefs.Days;
            int limit = prefs.SyncLimitMB;
            if ((folder != null || server != null) && key != null && direction != SyncDirection.None)
            {
                syncState = T("syncing");
                void BeginTransfer() => Dispatcher.Invoke(() => { if (!exiting) spinner.Begin(); });
                clips = await Task.Run(() => server != null
                    ? server.Sync(local,Preferences.Unprotect(key),days,limit,BeginTransfer,direction)
                    : local.Merge(new Archive(folder!,Preferences.Unprotect(key),false),days,limit,BeginTransfer,direction));
                syncState = T("synced").Replace("%@",DateTime.Now.ToString("t",Locale));
            }
            else clips = await Task.Run(() => local.Merge(null,days,direction: SyncDirection.None));
            if (SyncConfigured && local.PendingRemovals) schedule.RetryUpload();
        }
        catch (Exception error) {
            if (direction.HasFlag(SyncDirection.Upload)) schedule.RetryUpload();
            syncState = T(error is HostChangedException ? "hostChanged" : prefs.Server != null ? "serverError" : "invalidFile");
            try { clips = await Task.Run(() => local.Merge(null,prefs.Days)); }
            catch (Exception) { Notify(syncState); }
        }
        finally
        {
            storage.Release();
            syncing = false;
            if (!queued.HasFlag(SyncDirection.Upload) && pendingWrites == 0) spinner.End();
        }
        if (IsVisible && !preferences) ShowResults();
        if (queued != SyncDirection.None)
        {
            var next = queued;
            queued = SyncDirection.None;
            await Refresh(next);
        }
    }

    Task Delete(IEnumerable<Guid> ids) => SaveChange(() =>
    {
        try { foreach (var id in ids.ToArray()) { local.Remove(id); Preferences.CleanPastes(id); clips.RemoveAll(c => c.Id == id); } }
        catch (Exception) { Notify(T("invalidFile")); }
        return Task.FromResult(true);
    });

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

    bool preparingPaste;
    async void Paste(bool plain)
    {
        if (preparingPaste || selected < 0 || selected >= visible.Count || preferences || !IsVisible) return;
        var previous = target;
        var id = visible[selected].Id;
        var before = Desktop.GetClipboardSequenceNumber();
        preparingPaste = true;
        try
        {
            var item = await Task.Run(() => local.PreparePaste(id,Preferences.PasteCache));
            if (!IsVisible || preferences || previous != target || selected < 0 || selected >= visible.Count ||
                visible[selected].Id != id || before != Desktop.GetClipboardSequenceNumber()) return;
            Desktop.Write(item, plain);
        }
        catch (Exception) { Notify(T("unavailable")); return; }
        finally { preparingPaste = false; }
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
