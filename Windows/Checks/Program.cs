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
if (Environment.GetEnvironmentVariable("IMPONO_SERVER_TEST") == "exchange")
{
    var secret = Enumerable.Range(0,32).Select(x => (byte)x).ToArray();
    foreach (var service in new[] { "FTP", "SFTP" })
    {
        var profile = new ServerProfile(service,"127.0.0.1",int.Parse(Environment.GetEnvironmentVariable(service+"_PORT")!),
            "fixture","local test","/Test folder","SHA256:incorrect");
        if (service == "SFTP")
        {
            try { profile.TestConnection(); throw new InvalidDataException(); }
            catch (HostChangedException) { }
            try { profile.Prepare(secret,true); throw new InvalidDataException(); }
            catch (HostChangedException) { }
            profile = profile with { Fingerprint = profile.ReadFingerprint() };
            Check(profile.Fingerprint == Environment.GetEnvironmentVariable("SFTP_PIN"));
        }
        profile.TestConnection();
        bool Rejected(ServerProfile invalid)
        {
            try { invalid.TestConnection(); return false; }
            catch (Exception) { return true; }
        }
        Check(Rejected(profile with { Path = "/Not present" }));
        Check(Rejected(profile with { Password = "invalid fixture password" }));
        var store = new Archive(Path.Combine(args[0],service+"-local"),RandomNumberGenerator.GetBytes(32),true);
        profile.Prepare(secret,true);
        var items = profile.Sync(store,secret,30);
        Check(items.Any(x => x.Text == "Swift 🌱"));
        Check(store.Load(items.Single(c => c.Text == "Swift 🌱").Id).Items[0]["public.rtf"]
            .SequenceEqual(Enumerable.Repeat((byte)65,131073)));
        store.Remove(items.Single(x => x.Text == "Delete me").Id);
        store.Put(new Clip(Guid.NewGuid(), DateTime.UtcNow,"Windows","text","Windows ✓",
            [new() { [Clip.Plain] = "Windows ✓"u8.ToArray(), ["public.rtf"] = Enumerable.Repeat((byte)66,131073).ToArray() }]));
        Check(profile.Sync(store,secret,30).Count == 2);
        var other = profile with { Path = "/Other" };
        other.TestConnection();
        other.Prepare(secret,false);
        Check(other.Sync(store,secret,30).Count == 2);
        Console.WriteLine(service + " .NET exchange passed");
    }
    return;
}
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
