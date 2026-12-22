using Impono;
using System.Security.Cryptography;

static void Check(bool value)
{
    if (!value) throw new InvalidDataException("Interoperability check failed.");
}
Check(Clip.Private(["ExcludeClipboardContentFromMonitorProcessing"],""));
Check(Clip.Private(["CanIncludeInClipboardHistory"],""));
Check(Clip.Private(["text"],"KeePassXC"));
Check(Clip.Classify("#FF00FF") == "color" && Clip.Classify("let a = 1") == "code");
var local = new Archive(Path.Combine(args[0],"Windows"), RandomNumberGenerator.GetBytes(32), true);
var shared = Path.Combine(args[0],"Shared");
try { _ = new Archive(shared, RandomNumberGenerator.GetBytes(32), false); throw new InvalidDataException(); }
catch (CryptographicException) {}
var remote = new Archive(shared, Enumerable.Range(0,32).Select(x => (byte)x).ToArray(), false);
var rows = local.Merge(remote, 30);
var swift = local.Load(rows.Single(x => x.Text == "Swift 🌱").Id);
Check(swift.BundleID == "test.swift" && swift.Items[0][Clip.Plain].SequenceEqual("Swift 🌱"u8.ToArray()));
Check(Math.Abs((DateTime.UtcNow - swift.Date).TotalMinutes) < 2);
local.Remove(rows.Single(x => x.Text == "Delete me").Id);
local.Put(new Clip(Guid.NewGuid(), DateTime.UtcNow, "Windows", "image","Windows ✓",
    [new() { ["public.png"] = [0,1,255] }]));
Check(local.Merge(remote,30).Count == 2 && local.Merge(remote,30).Count == 2);
Console.WriteLine("Windows read Swift records, rejected the wrong key and synced changes.");
