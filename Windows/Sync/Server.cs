using FluentFTP;
using Renci.SshNet;
using System.Security.Cryptography;

namespace Impono;

public sealed class HostChangedException : IOException;

public sealed record ServerProfile(string Service, string Host, int Port, string Username,
    string Password, string Path, string Fingerprint)
{
    public bool Valid => Port is > 0 and <= 65535 && !string.IsNullOrWhiteSpace(Host)
        && !Host.Any(c => char.IsControl(c) || char.IsWhiteSpace(c) || "/@?#\\".Contains(c))
        && new[] { Username, Password, Path }.All(s => s.Length > 0 && !s.Any(char.IsControl))
        && !Path.Split('/').Contains("..") && (Service == "FTP" || Service == "SFTP");

    public string ReadFingerprint()
    {
        if (!Valid || Service != "SFTP") throw new ArgumentException();
        using var probe = new SftpClient(Host,Port,Username,"");
        probe.ConnectionInfo.Timeout = TimeSpan.FromSeconds(15);
        string? found = null;
        probe.HostKeyReceived += (_,e) => {
            e.CanTrust = false;
            found = "SHA256:" + e.FingerPrintSHA256;
        };
        try { probe.Connect(); }
        catch (Exception) when (found != null) { return found; }
        throw new IOException();
    }

    public void TestConnection()
    {
        if (!Valid) throw new ArgumentException();
        using var session = new ServerFiles(this,ServerDirectory.Parent);
        _ = session.List();
    }

    public void Prepare(byte[] key, bool joining)
    {
        if (!Valid || key.Length != 32) throw new ArgumentException();
        using var session = new ServerFiles(this,joining ? ServerDirectory.ExistingHistory : ServerDirectory.CreateHistory);
        _ = new Archive(session,key,!joining);
    }

    public List<Clip> Sync(Archive local, byte[] key, int days, int limitMB = 0, Action? onTransfer = null,
                           SyncDirection direction = SyncDirection.Both)
    {
        if (!Valid || key.Length != 32) throw new ArgumentException();
        using var session = new ServerFiles(this,ServerDirectory.ExistingHistory);
        return local.Merge(new Archive(session,key,false),days,limitMB,onTransfer,direction);
    }
}

internal enum ServerDirectory { Parent, CreateHistory, ExistingHistory }

internal sealed class ServerFiles : IDisposable
{
    const string Child = "Impono History";
    readonly SftpClient? sftp;
    readonly FtpClient? ftp;

    internal ServerFiles(ServerProfile profile, ServerDirectory target)
    {
        try
        {
            if (profile.Service == "SFTP")
            {
                sftp = new SftpClient(profile.Host,profile.Port,profile.Username,profile.Password);
                sftp.ConnectionInfo.Timeout = sftp.OperationTimeout = TimeSpan.FromSeconds(15);
                bool mismatch = false;
                sftp.HostKeyReceived += (_,e) => {
                    mismatch = profile.Fingerprint != "SHA256:" + e.FingerPrintSHA256;
                    e.CanTrust = !mismatch;
                };
                try { sftp.Connect(); }
                catch (Exception) when (mismatch) { throw new HostChangedException(); }
                sftp.ChangeDirectory(profile.Path);
                if (target == ServerDirectory.Parent) return;
                if (target == ServerDirectory.CreateHistory) sftp.CreateDirectory(Child);
                sftp.ChangeDirectory(Child);
            }
            else
            {
                ftp = new FtpClient(profile.Host,profile.Username,profile.Password,profile.Port);
                ftp.Config.ConnectTimeout = ftp.Config.ReadTimeout = 15000;
                ftp.Config.DataConnectionConnectTimeout = ftp.Config.DataConnectionReadTimeout = 15000;
                ftp.Config.DataConnectionType = FtpDataConnectionType.PASVEX;
                ftp.Connect();
                ftp.SetWorkingDirectory(profile.Path);
                if (target == ServerDirectory.Parent) return;
                if (target == ServerDirectory.CreateHistory && !ftp.CreateDirectory(Child,false)) throw new IOException();
                ftp.SetWorkingDirectory(Child);
            }
        }
        catch { Dispose(); throw; }
    }

    public HashSet<string> List()
    {
        var entries = sftp != null ? sftp.ListDirectory(".").Select(item => item.Name)
            : ftp!.GetNameListing().Select(path => path.Split('/').Last());
        var names = new HashSet<string>(StringComparer.Ordinal);
        long total = 0;
        foreach (var name in entries)
        {
            if ((total += name.Length) > 16 * 1024 * 1024) throw new InvalidDataException();
            names.Add(name);
        }
        return names;
    }

    sealed class Download(int limit) : MemoryStream
    {
        public override void Write(byte[] buffer, int offset, int count)
        {
            if (Position + count > limit) throw new InvalidDataException();
            base.Write(buffer,offset,count);
        }

        public override void Write(ReadOnlySpan<byte> buffer)
        {
            if (Position + buffer.Length > limit) throw new InvalidDataException();
            base.Write(buffer);
        }
    }

    public byte[] Read(string name)
    {
        using var output = new Download(name.EndsWith(".clip",StringComparison.Ordinal) ? 160*1024*1024 :
            name.EndsWith(".filepart",StringComparison.Ordinal) ? Archive.ChunkSize + 28 : 28);
        if (sftp != null) sftp.DownloadFile(name,output);
        else if (!ftp!.DownloadStream(output,name)) throw new IOException();
        if (output.Length < 28) throw new InvalidDataException();
        return output.ToArray();
    }

    public void Publish(string name, byte[] data)
    {
        var temporary = Guid.NewGuid() + ".tmp";
        using var stream = new MemoryStream(data);
        try
        {
            if (sftp != null)
            {
                sftp.UploadFile(stream,temporary,false);
                sftp.RenameFile(temporary,name);
            }
            else
            {
                if (ftp!.UploadStream(stream,temporary,FtpRemoteExists.NoCheck) != FtpStatus.Success) throw new IOException();
                ftp.Rename(temporary,name);
            }
        }
        catch
        {
            try { Delete(temporary); } catch { }
            throw;
        }
    }

    public void Delete(string name)
    {
        if (sftp != null) sftp.DeleteFile(name);
        else ftp!.DeleteFile(name);
    }

    public void Dispose()
    {
        sftp?.Dispose();
        ftp?.Dispose();
    }
}
