using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Impono;

sealed class Preferences
{
    static readonly string root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Impono");
    static readonly string settings = Path.Combine(root,"settings.json");
    public bool Enabled { get; set; }
    public bool Locked { get; set; }
    public bool Login { get; set; }
    public bool Previews { get; set; }
    public int Days { get; set; } = 30;
    public int SyncLimitMB { get; set; }
    public int DownloadIntervalSeconds { get; set; } = SyncSchedule.DefaultSeconds;
    public bool BatchUploads { get; set; }
    public static readonly string PasteCache = Path.Combine(root,"Paste");

    public static void CleanPastes(Guid? id = null)
    {
        try
        {
            if (!Directory.Exists(PasteCache)) return;
            foreach (var folder in new DirectoryInfo(PasteCache).EnumerateDirectories())
            {
                if (folder.Name.Length != 73 || folder.Name[36] != '-' ||
                    !Guid.TryParseExact(folder.Name[..36],"D",out var clip) ||
                    !Guid.TryParseExact(folder.Name[37..],"D",out _)) continue;
                if (id == clip || (id == null && folder.CreationTimeUtc < DateTime.UtcNow.AddHours(-1))) folder.Delete(true);
            }
        }
        catch (IOException) { } // File still in use. Retry during the next refresh.
        catch (UnauthorizedAccessException) { }
    }
    public string Language { get; set; } = "";
    public string? Folder { get; set; }
    public byte[]? SyncKey { get; set; }
    public byte[]? Server { get; set; }

    public ServerProfile? ReadServer() => Server == null ? null :
        JsonSerializer.Deserialize<ServerProfile>(Unprotect(Server)) ?? throw new InvalidDataException();
    public Shortcut History { get; set; } = Shortcut.History;
    public Shortcut Paste { get; set; } = Shortcut.Paste;
    public Shortcut Plain { get; set; } = Shortcut.Plain;
    public bool Welcomed { get; set; }

    public static Preferences Load() => File.Exists(settings)
        ? JsonSerializer.Deserialize<Preferences>(File.ReadAllBytes(settings)) ?? throw new InvalidDataException()
        : new Preferences();

    public void Save()
    {
        Directory.CreateDirectory(root);
        File.WriteAllBytes(settings+".tmp",JsonSerializer.SerializeToUtf8Bytes(this));
        File.Move(settings+".tmp", settings, true);
    }

    public static byte[] Protect(byte[] key) => ProtectedData.Protect(key, null, DataProtectionScope.CurrentUser);
    public static byte[] Unprotect(byte[] key) => ProtectedData.Unprotect(key, null, DataProtectionScope.CurrentUser);

    public static Archive OpenLocal()
    {
        Directory.CreateDirectory(root);
        var path = Path.Combine(root,"key.dpapi");
        var store = Path.Combine(root,"History");
        if (!File.Exists(path) && !Directory.Exists(store))
            File.WriteAllBytes(path,Protect(RandomNumberGenerator.GetBytes(32)));
        return new Archive(store,Unprotect(File.ReadAllBytes(path)),true);
    }
}

static class Messages
{
    static readonly Assembly app = typeof(Messages).Assembly;
    static readonly Dictionary<string,string> files = app.GetManifestResourceNames()
        .Where(name => name.StartsWith("Strings.") && name.Contains(".lproj"))
        .ToDictionary(name => name.Split('.')[1],StringComparer.OrdinalIgnoreCase);
    public static string[] Languages => files.Keys.Order().ToArray();
    static Dictionary<string,string> table = new();
    static readonly CultureInfo system = CultureInfo.CurrentUICulture;
    public static CultureInfo Locale = system;

    public static void Set(string code)
    {
        var locale = code == "" ? system : CultureInfo.GetCultureInfo(code);
        Locale = locale;
        var id = locale.Name;
        if (locale.TwoLetterISOLanguageName == "zh")
            id = locale.Name is "zh-TW" or "zh-HK" or "zh-MO" or "zh-Hant" ? "zh-Hant" : "zh-Hans";
        else if (!files.ContainsKey(id)) id = locale.TwoLetterISOLanguageName;
        using var stream = app.GetManifestResourceStream(files.GetValueOrDefault(id, files["en"]))!;
        using var reader = new StreamReader(stream);
        table = Regex.Matches(reader.ReadToEnd(), "(?m)^\"(\\w+)\" = \"(.*)\";")
            .ToDictionary(m => m.Groups[1].Value, m => m.Groups[2].Value.Replace("⌘","Ctrl+"));
    }

    public static string T(string key) => table.GetValueOrDefault(key, key);
}
