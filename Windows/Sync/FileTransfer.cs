using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace Impono;

public record FilePreview(string Name, long? Bytes)
{
    public string? SizeLabel(CultureInfo locale)
    {
        if (Bytes is not long bytes || bytes < 0) return null;
        var mb = bytes / 1048576d;
        if (mb is > 0 and < 0.01) return "<" + 0.01.ToString("0.00",locale) + " MB";
        return mb.ToString("#,##0.##",locale) + " MB";
    }
}

public sealed partial class Archive
{
    // Wire format shared with App/FileTransfer.swift. The encrypted manifest
    // names regular files, never a path for another machine to dereference.
    const string NameKey = "com.impono.file-name", SizeKey = "com.impono.file-size";
    const string LocalSizeKey = "com.impono.local-file-size";
    static string? DisplayName(string value) =>
        Uri.TryCreate(value,UriKind.Absolute,out var url) && url.IsFile
            ? Uri.UnescapeDataString(url.AbsolutePath.TrimEnd('/').Split('/').Last()) : null;

    public static Clip Summary(Clip clip)
    {
        if (clip.Kind != "file") return clip with { Items = [] };
        var files = new List<FilePreview>();
        foreach (var item in clip.Items)
        {
            string name;
            if (item.TryGetValue(NameKey,out var raw)) name = Encoding.UTF8.GetString(raw);
            else if (item.TryGetValue("public.file-url",out var path) && DisplayName(Encoding.UTF8.GetString(path)) is string filename)
                name = filename;
            else continue;
            var size = item.GetValueOrDefault(SizeKey) ?? item.GetValueOrDefault(LocalSizeKey);
            files.Add(new(name,size != null && long.TryParse(size, NumberStyles.None, CultureInfo.InvariantCulture, out var length) ? length : null));
        }
        if (files.Count == 0 && clip.Text.StartsWith("file://",StringComparison.Ordinal))
            foreach (var line in clip.Text.Split('\n'))
                if (DisplayName(line.TrimEnd('\r')) is string name) files.Add(new(name,null));
        return clip with { Items = [], Files = files.ToArray(),
            Text = files.Count == 0 ? clip.Text : string.Join("\n",files.Select(f => f.Name)) };
    }

    internal const int ChunkSize = 4 * 1024 * 1024;
    sealed record Attachment(string Name, long Size)
    {
        public Dictionary<string,byte[]> Record() => new() {
            [NameKey] = Encoding.UTF8.GetBytes(Name),
            [SizeKey] = Encoding.UTF8.GetBytes(Size.ToString(CultureInfo.InvariantCulture))
        };

        public IEnumerable<(string Name,int Count)> Parts(Guid id, int index)
        {
            for (long offset = 0; offset < Size;)
            {
                int count = (int)Math.Min(ChunkSize,Size-offset);
                yield return (FormattableString.Invariant($"{id.ToString("D").ToUpperInvariant()}-{index}-{offset}.filepart"), count);
                offset += count;
            }
        }
    }

    static Attachment[] Attachments(Clip clip)
    {
        if (!clip.Items.Any(i => i.ContainsKey(NameKey) || i.ContainsKey(SizeKey))) return [];
        return clip.Items.Select(i => {
            if (clip.Kind != "file" || i.Count != 2 || !i.TryGetValue(NameKey,out var raw) ||
                !i.TryGetValue(SizeKey,out var size) ||
                !long.TryParse(size, NumberStyles.None, CultureInfo.InvariantCulture, out var length))
                throw new InvalidDataException();
            var name = new UTF8Encoding(false,true).GetString(raw);
            if (name is "" or "." or ".." || name.IndexOfAny(['/', '\\', '\0']) >= 0)
                throw new InvalidDataException();
            return new Attachment(name,length);
        }).ToArray();
    }

    public static bool Allowed(Clip clip, int limitMB)
    {
        if (clip.Items.Any(i => i.ContainsKey("public.file-url"))) return false;
        var entries = Attachments(clip);
        long bytes = entries.Length != 0 ? entries.Sum(f => f.Size)
            : Math.Max(Encoding.UTF8.GetByteCount(clip.Text),clip.Items.Sum(i => i.Values.Sum(b => b.LongLength)));
        return limitMB <= 0 || bytes <= limitMB * 1048576L;
    }

    // Only called with the selection captured directly from Explorer.
    public Clip SnapshotFiles(Clip clip, string[] paths, int limitMB, bool syncFiles = true)
    {
        if (clip.Kind != "file" || paths.Length == 0 || paths.Length != clip.Items.Length) return clip;
        var entries = new List<Attachment>();
        foreach (var path in paths)
        {
            if (!Path.IsPathFullyQualified(path) || path.StartsWith(@"\\") || path.IndexOf(':',2) >= 0) return clip;
            var file = new FileInfo(path);
            if (!file.Exists || (file.Attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint | FileAttributes.Device)) != 0)
                return clip;
            entries.Add(new(file.Name,file.Length));
        }
        var snapshot = clip with { Text = string.Join("\n",entries.Select(f => f.Name)), Items = entries.Select(f => f.Record()).ToArray() };
        if (!syncFiles || !Allowed(snapshot,limitMB))
            return clip with { Items = clip.Items.Select((item,index) => new Dictionary<string,byte[]>(item) {
                [LocalSizeKey] = snapshot.Items[index][SizeKey]
            }).ToArray() };
        try
        {
            for (int i = 0; i < entries.Count; i++)
            {
                using var input = File.OpenRead(paths[i]);
                foreach (var (name,count) in entries[i].Parts(clip.Id,i))
                {
                    var bytes = new byte[count];
                    input.ReadExactly(bytes);
                    Seal(name,bytes);
                }
                if (input.ReadByte() != -1) throw new IOException();
            }
            return snapshot;
        }
        catch { RemoveParts(clip.Id); throw; }
    }

    void RemoveParts(Guid id)
    {
        var prefix = id.ToString("D").ToUpperInvariant() + "-";
        var parts = names?.Where(n => n.StartsWith(prefix,StringComparison.Ordinal)).ToArray()
            ?? Directory.GetFiles(root,prefix+"*.filepart").Select(Path.GetFileName).ToArray();
        foreach (var part in parts)
        {
            if (part == null || !Regex.IsMatch(part[prefix.Length..],@"\A[0-9]+-[0-9]+\.filepart\z")) continue;
            if (server == null) File.Delete(Path.Combine(root,part));
            else if (names!.Remove(part)) server.Delete(part);
        }
    }

    byte[] ReadPart(string name, int count)
    {
        if (server == null && new FileInfo(Path.Combine(root,name)).Length != count + 28) throw new InvalidDataException();
        var data = Open(name);
        return data.Length == count ? data : throw new InvalidDataException();
    }

    void Transfer(Clip clip, Archive source)
    {
        var entries = Attachments(clip);
        for (int i = 0; i < entries.Length; i++)
        {
            foreach (var (name,count) in entries[i].Parts(clip.Id,i))
            {
                if (names?.Contains(name) ?? File.Exists(Path.Combine(root,name)))
                    _ = ReadPart(name,count); // authenticated part from an interrupted transfer
                else Seal(name,source.ReadPart(name,count));
            }
        }
        Put(clip);
    }

    static string SafeName(string name)
    {
        var safe = Regex.Replace(name,@"[<>:""|?*\x00-\x1f]","_").TrimEnd(' ','.');
        if (safe.Length == 0) return "file";
        if (Regex.IsMatch(safe,@"^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)",RegexOptions.IgnoreCase)) safe = "_" + safe;
        return safe;
    }

    public Clip PreparePaste(Guid id, string cache)
    {
        var clip = Load(id);
        var entries = Attachments(clip);
        if (entries.Length == 0) return clip;
        var folder = Path.Combine(cache,id.ToString("D")+"-"+Guid.NewGuid().ToString("D"));
        Directory.CreateDirectory(folder);
        try
        {
            var records = new List<Dictionary<string,byte[]>>();
            for (var i = 0; i < entries.Length; i++)
            {
                var dir = Directory.CreateDirectory(Path.Combine(folder,i.ToString(CultureInfo.InvariantCulture)));
                var path = Path.Combine(dir.FullName,SafeName(entries[i].Name));
                using var file = new FileStream(path,FileMode.CreateNew,FileAccess.Write);
                foreach (var (name,count) in entries[i].Parts(id,i)) file.Write(ReadPart(name,count));
                records.Add(new() { ["public.file-url"] = Encoding.UTF8.GetBytes(new Uri(path).AbsoluteUri) });
            }
            return clip with { Items = records.ToArray() };
        }
        catch { Directory.Delete(folder,true); throw; }
    }
}
