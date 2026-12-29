using Impono;
using System.Security.Cryptography;

static void Check(bool value)
{
    if (!value) throw new InvalidDataException("Interoperability check failed.");
}
TrayChecks.Run();
Check(Clip.Private(["ExcludeClipboardContentFromMonitorProcessing"],""));
Check(Clip.Private(["CanIncludeInClipboardHistory"],""));
Check(Clip.Private(["text"],"KeePassXC"));
Check(Clip.Classify("#FF00FF") == "color" && Clip.Classify("let a = 1") == "code");
var schedule = new SyncSchedule();
Check(schedule.Start(false,0) == SyncDirection.Both && schedule.Changed(false) == SyncDirection.Upload);
Check(schedule.Poll(30,false,29999) == SyncDirection.None && schedule.Poll(30,false,30000) == SyncDirection.Both);
Check(schedule.Start(true,0) == SyncDirection.Download && schedule.Changed(true) == SyncDirection.None);
Check(schedule.Poll(10,true,10000) == SyncDirection.Download);
Check(schedule.Poll(10,true,20000) == SyncDirection.Download);
Check(schedule.Poll(10,true,30000) == SyncDirection.Both);
Check(schedule.Changed(true) == SyncDirection.None && schedule.Poll(90,true,60000) == SyncDirection.Upload);
Check(schedule.Changed(true) == SyncDirection.None && schedule.Manual() == SyncDirection.Both);
Check(schedule.Poll(90,true,90000) == SyncDirection.None);
Check(schedule.Changed(true) == SyncDirection.None && schedule.Poll(90,false,91000) == SyncDirection.Upload);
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
        Check(profile.Sync(store,secret,30,1).All(c => c.Kind != "file"));
        var items = profile.Sync(store,secret,30,direction: SyncDirection.Download);
        var mac = items.Single(c => c.Kind == "file");
        var restored = store.PreparePaste(mac.Id, Path.Combine(args[0],"Paste"));
        var restoredPath = new Uri(System.Text.Encoding.UTF8.GetString(restored.Items.Single()["public.file-url"])).LocalPath;
        Check(File.ReadAllBytes(restoredPath).SequenceEqual(Enumerable.Repeat((byte)81,4194309)));
        store.Remove(mac.Id);
        var pc = Path.Combine(args[0],"PC file.bin");
        File.WriteAllBytes(pc,Enumerable.Repeat((byte)67,4194310).ToArray());
        var copy = new Clip(Guid.NewGuid(), DateTime.UtcNow, "explorer","file",pc,[new() { ["public.file-url"] = System.Text.Encoding.UTF8.GetBytes(new Uri(pc).AbsoluteUri) }]);
        store.Put(store.SnapshotFiles(copy,[pc],0));
        File.Delete(pc);
        Check(items.Any(x => x.Text == "Swift 🌱" && x.ReceivedViaSync));
        Check(store.Load(items.Single(c => c.Text == "Swift 🌱").Id).Items[0]["public.rtf"]
            .SequenceEqual(Enumerable.Repeat((byte)65,131073)));
        store.Remove(items.Single(x => x.Text == "Delete me").Id);
        store.Put(new Clip(Guid.NewGuid(), DateTime.UtcNow,"Windows","text","Windows ✓",
            [new() { [Clip.Plain] = "Windows ✓"u8.ToArray(), ["public.rtf"] = Enumerable.Repeat((byte)66,131073).ToArray() }]));
        Check(profile.Sync(store,secret,30,direction: SyncDirection.Upload).Count == 3);
        var other = profile with { Path = "/Other" };
        other.TestConnection();
        other.Prepare(secret,false);
        Check(other.Sync(store,secret,30).Count == 3);
        Console.WriteLine(service + " .NET exchange passed");
    }
    return;
}
var local = new Archive(Path.Combine(args[0],"Windows"), RandomNumberGenerator.GetBytes(32), true);
var shared = Path.Combine(args[0],"Shared");
try { _ = new Archive(shared, RandomNumberGenerator.GetBytes(32), false); throw new InvalidDataException(); }
catch (CryptographicException) {}
var remote = new Archive(shared, Enumerable.Range(0,32).Select(x => (byte)x).ToArray(), false);
Check(local.Merge(remote,30,direction: SyncDirection.Upload).Count == 0);
Check(local.Merge(remote,30,1).All(c => c.Kind != "file"));
int transfers = 0;
var rows = local.Merge(remote, 30,onTransfer: () => transfers++);
Check(transfers == 1);
_ = local.Merge(remote, 30,onTransfer: () => transfers++);
Check(transfers == 1);
var macFile = rows.Single(x => x.Kind == "file");
Check(macFile.Files.Length == 2 && macFile.Files[0].Name == "Mac copy 🌱.bin");
Check(macFile.Files[0].Bytes == 4194305 && macFile.Files[1].SizeLabel(System.Globalization.CultureInfo.InvariantCulture) == "0 MB");
Check(new FilePreview("test",1).SizeLabel(System.Globalization.CultureInfo.InvariantCulture) == "<0.01 MB");
var paste = local.PreparePaste(macFile.Id,Path.Combine(args[0],"Paste"));
var urls = paste.Items.Select(i => new Uri(System.Text.Encoding.UTF8.GetString(i["public.file-url"])).LocalPath).ToArray();
Check(Path.GetFileName(urls[0]) == "Mac copy 🌱.bin" && new FileInfo(urls[1]).Length == 0);
Check(File.ReadAllBytes(urls[0]).SequenceEqual(Enumerable.Repeat((byte)91,4194305)));
local.Remove(macFile.Id);
var path = Path.Combine(args[0],"Windows file.bin");
File.WriteAllBytes(path,Enumerable.Repeat((byte)72,5000001).ToArray());
var file = new Clip(Guid.NewGuid(),DateTime.UtcNow,"explorer","file",path,[new() { ["public.file-url"] = new Uri(path).AbsoluteUri.Select(c => (byte)c).ToArray() }]);
Check(Archive.Summary(file).Text == "Windows file.bin" && Archive.Summary(file).Files.Single().Bytes == null);
Check(Archive.Summary(file with { Text = "file:///Users/Mac/Old%20file.pdf", Items = [] }).Text == "Old file.pdf");
var skipped = local.SnapshotFiles(file,[path],1);
Check(skipped.Items[0].ContainsKey("public.file-url") && Archive.Summary(skipped).Files.Single().Bytes == 5000001);
local.Put(local.SnapshotFiles(file,[path],0));
File.Delete(path);
_ = local.Merge(remote,30,1);
Check(!remote.Ids().Contains(file.Id));
var swift = local.Load(rows.Single(x => x.Text == "Swift 🌱").Id);
Check(swift.ReceivedViaSync && !remote.Load(swift.Id).ReceivedViaSync);
Check(swift.BundleID == "test.swift" && swift.Items[0][Clip.Plain].SequenceEqual("Swift 🌱"u8.ToArray()));
Check(Math.Abs((DateTime.UtcNow - swift.Date).TotalMinutes) < 2);
local.Remove(rows.Single(x => x.Text == "Delete me").Id);
var capture = new Clip(Guid.NewGuid(), DateTime.UtcNow, "Windows", "image","Windows ✓",
    [new() { ["public.png"] = [0,1,255] }]) { SourceIcon = [4,5,6] };
local.Put(capture);
_ = local.Merge(remote,30,direction: SyncDirection.Download);
Check(!remote.Ids().Contains(capture.Id) && !remote.Ids().Contains(file.Id));
Check(local.Merge(remote,30,onTransfer: () => transfers++).Count == 3 && local.Merge(remote,30).Count == 3);
Check(transfers == 2);
Check(local.Load(capture.Id).SourceIcon!.SequenceEqual(new byte[] {4,5,6}));
Check(remote.Load(capture.Id).SourceIcon == null && !local.Load(capture.Id).ReceivedViaSync);
var second = new Archive(Path.Combine(args[0],"Second"), RandomNumberGenerator.GetBytes(32), true);
Check(local.Merge(second,30).Single(c => c.Id == swift.Id).ReceivedViaSync);
Check(!second.Load(swift.Id).ReceivedViaSync);
Console.WriteLine("Windows read Swift records, rejected the wrong key and synced changes.");
