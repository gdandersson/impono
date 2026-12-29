namespace Impono;

[Flags]
public enum SyncDirection { None = 0, Download = 1, Upload = 2, Both = Download | Upload }

public sealed class SyncSchedule
{
    public const int DefaultSeconds = 30;
    const long BatchMilliseconds = 30_000;
    long lastDownload, lastBatch;
    bool batching, pending;

    public SyncDirection Start(bool batch, long now)
    {
        lastDownload = lastBatch = now;
        // The archive may contain unsent items from before a restart.
        pending = batching = batch;
        return batch ? SyncDirection.Download : SyncDirection.Both;
    }

    public SyncDirection Changed(bool batch)
    {
        pending = batch;
        return batch ? SyncDirection.None : SyncDirection.Upload;
    }

    public SyncDirection Poll(int seconds, bool batch, long now)
    {
        var due = SyncDirection.None;
        if (batch != batching)
        {
            batching = batch;
            lastBatch = now;
            if (!batch && pending) due |= SyncDirection.Upload;
        }
        long interval = (seconds > 0 ? seconds : DefaultSeconds) * 1000L;
        if (now - lastDownload >= interval)
        {
            lastDownload += (now - lastDownload) / interval * interval;
            due |= SyncDirection.Download;
            if (!batch) due |= SyncDirection.Upload;
        }
        if (batch && now - lastBatch >= BatchMilliseconds)
        {
            lastBatch += (now - lastBatch) / BatchMilliseconds * BatchMilliseconds;
            if (pending) due |= SyncDirection.Upload;
        }
        if (due.HasFlag(SyncDirection.Upload)) pending = false;
        return due;
    }

    public SyncDirection Manual()
    {
        pending = false;
        return SyncDirection.Both;
    }

    public void RetryUpload() => pending = true;
}
