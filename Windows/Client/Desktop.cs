using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media.Imaging;

namespace Impono;

readonly record struct Shortcut(Key Key, ModifierKeys Modifiers)
{
    public static readonly Shortcut History = new(Key.V, ModifierKeys.Control | ModifierKeys.Shift);
    public static readonly Shortcut Paste = new(Key.Return, ModifierKeys.None);
    public static readonly Shortcut Plain = new(Key.Return, ModifierKeys.Shift);
    public override string ToString() => new KeyGesture(Key.F1, Modifiers).GetDisplayStringForCulture(
        System.Globalization.CultureInfo.InvariantCulture).Replace("F1", Key == Key.Return ? "Enter" : Key.ToString());

    public bool Valid(bool global)
    {
        if (!global && Key is Key.Return or Key.Tab) return true;
        if ((Modifiers & (ModifierKeys.Control | ModifierKeys.Alt)) == 0) return false;
        if (Modifiers == ModifierKeys.Control && Key is Key.C or Key.V or Key.X or Key.Z or Key.A or Key.F) return false;
        return Key is >= Key.A and <= Key.Z or >= Key.D0 and <= Key.D9 or Key.Space;
    }
}

static class Desktop
{
    [DllImport("user32.dll")] public static extern bool AddClipboardFormatListener(nint hwnd);
    [DllImport("user32.dll")] public static extern bool RemoveClipboardFormatListener(nint hwnd);
    [DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] public static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] static extern nint GetClipboardOwner();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(nint hwnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(nint hwnd);
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(nint hwnd, int id, uint modifiers, int key);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(nint hwnd, int id);
    [DllImport("user32.dll")] static extern uint SendInput(uint count, Input[] events, int size);

    // INPUT is 40 bytes on 64-bit Windows. The union starts at offset 8.
    [StructLayout(LayoutKind.Explicit, Size = 40)]
    struct Input {
        [FieldOffset(0)] public uint type;
        [FieldOffset(8)] public ushort key;
        [FieldOffset(12)] public uint flags;
        public Input(ushort code, bool up = false) { type = 1; key = code; flags = up ? 2u : 0u; }
    }

    public static bool Paste(nint target, uint version)
    {
        if (target == 0 || target != GetForegroundWindow() || version != GetClipboardSequenceNumber()
            || Keyboard.Modifiers != ModifierKeys.None) return false;
        return SendInput(4, [new(0x11),new(0x56),new(0x56,true),new(0x11,true)], Marshal.SizeOf<Input>()) == 4;
    }

    public static Clip? Capture()
    {
        var before = GetClipboardSequenceNumber();
        var owner = GetClipboardOwner();
        GetWindowThreadProcessId(owner != 0 ? owner : GetForegroundWindow(), out var pid);
        if (pid == Environment.ProcessId) return null;
        var source = "Windows";
        try { using var p = Process.GetProcessById((int)pid); source = p.ProcessName; } catch (ArgumentException) {}
        var data = Clipboard.GetDataObject();
        if (data == null || Clip.Private(data.GetFormats(false), source)) return null;
        string Read(string format) => data.GetData(format) as string ?? "";
        var text = Read(DataFormats.UnicodeText);
        var kind = Clip.Classify(text);
        List<Dictionary<string,byte[]>> items = [];
        if (data.GetDataPresent(DataFormats.FileDrop) && data.GetData(DataFormats.FileDrop) is string[] paths)
        {
            kind = "file";
            text = string.Join("\n",paths);
            foreach (var path in paths) items.Add(new() { ["public.file-url"] = Encoding.UTF8.GetBytes(new Uri(path).AbsoluteUri) });
        }
        else
        {
            Dictionary<string,byte[]> item = [];
            if (text.Length != 0) item[Clip.Plain] = Encoding.UTF8.GetBytes(text);
            var rich = Read(DataFormats.Rtf);
            if (rich.Length != 0) item["public.rtf"] = Encoding.ASCII.GetBytes(rich);
            var html = Read(DataFormats.Html);
            int start = html.IndexOf("<!--StartFragment-->",StringComparison.OrdinalIgnoreCase);
            int end = html.IndexOf("<!--EndFragment-->",StringComparison.OrdinalIgnoreCase);
            if (start >= 0 && end > start+20) item["public.html"] = Encoding.UTF8.GetBytes(html[(start+20)..end]);
            if (Clipboard.ContainsImage() && Clipboard.GetImage() is BitmapSource image)
            {
                if ((long)image.PixelWidth * image.PixelHeight > 48_000_000) return null;
                using var buffer = new MemoryStream();
                var encoder = new PngBitmapEncoder();
                encoder.Frames.Add(BitmapFrame.Create(image));
                encoder.Save(buffer);
                item["public.png"] = buffer.ToArray();
                kind = "image";
            }
            if (item.Count != 0) items.Add(item);
        }
        if (items.Count == 0 || items.Sum(i => i.Values.Sum(b => b.LongLength)) > 48*1024*1024
            || before != GetClipboardSequenceNumber()) return null;
        return new(Guid.NewGuid(), DateTime.UtcNow, source, kind, text, items.ToArray());
    }

    public static BitmapSource? Image(Clip item, int width = 0)
    {
        foreach (var record in item.Items)
        foreach (var type in Clip.Images)
        {
            if (!record.TryGetValue(type, out var bytes)) continue;
            using var stream = new MemoryStream(bytes);
            var pic = new BitmapImage();
            pic.BeginInit();
            pic.StreamSource = stream;
            pic.CacheOption = BitmapCacheOption.OnLoad;
            pic.DecodePixelWidth = width;
            pic.EndInit();
            pic.Freeze();
            return pic;
        }
        return null;
    }

    static string Html(string fragment)
    {
        const string template = "Version:1.0\r\nStartHTML:{0:D10}\r\nEndHTML:{1:D10}\r\nStartFragment:{2:D10}\r\nEndFragment:{3:D10}\r\n";
        const string begin = "<html><body><!--StartFragment-->", end = "<!--EndFragment--></body></html>";
        var offset = string.Format(template,0,0,0,0).Length;
        var tail = offset + begin.Length + Encoding.UTF8.GetByteCount(fragment);
        return string.Format(template,offset,tail+end.Length,offset+begin.Length,tail) + begin + fragment + end;
    }

    public static void Write(Clip item, bool plain)
    {
        var data = new DataObject();
        if (item.Text.Length > 0) data.SetText(item.Text);
        if (!plain || item.Text.Length == 0 || item.Kind is "image" or "file")
        {
            if (Image(item) is BitmapSource image) data.SetImage(image);
            var files = new System.Collections.Specialized.StringCollection();
            foreach (var part in item.Items)
            {
                if (part.TryGetValue("public.rtf",out var rich)) data.SetData(DataFormats.Rtf,Encoding.ASCII.GetString(rich));
                if (part.TryGetValue("public.html",out var html)) data.SetData(DataFormats.Html,Html(Encoding.UTF8.GetString(html)));
                if (part.TryGetValue("com.adobe.pdf",out var pdf)) data.SetData("Portable Document Format",new MemoryStream(pdf));
                if (part.TryGetValue("public.file-url",out var path) && Uri.TryCreate(Encoding.UTF8.GetString(path),UriKind.Absolute,out var url)
                    && url.IsFile && !url.IsUnc && File.Exists(url.LocalPath)) files.Add(url.LocalPath);
            }
            if (files.Count > 0) data.SetFileDropList(files);
        }
        if (data.GetFormats().Length == 0) throw new InvalidDataException();
        Clipboard.SetDataObject(data,true);
    }
}
