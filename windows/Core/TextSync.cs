using System.Text;
using System.Text.Json;

namespace CrossDevice;

/// Host receives and joiner sends unless both explicitly enable the reverse direction.
public sealed class TextSync(Peer peer, string fingerprint, bool host, bool both)
{
    private bool stopped;
    private long until;
    public bool Ready { get; private set; }
    private bool Active => !stopped && Environment.TickCount64 < until;
    public void Stop()
    {
        stopped = true;
        Ready = false;
        peer.Stop("clipboard-sync");
    }
    public void Changed(string value)
    {
        if (Active && Ready && (both || !host) && Encoding.UTF8.GetByteCount(value) is > 0 and <= 4096)
            peer.SyncCommand(JsonSerializer.Serialize(new { text = value }));
    }
    public async Task Run(string address, Func<string, bool> apply, Action<PeerEvent> update)
    {
        until = Environment.TickCount64 + 60000;
        try
        {
            await peer.Run(e =>
            {
                if (!Active) return;
                if (e.Event == "identity")
                    peer.SyncCommand(JsonSerializer.Serialize(new { allow_sync = fingerprint, both }));
                if (e.Event == "listening") update(e);
                if (e.Fingerprint != fingerprint) return;
                if (e.Event == "sync_ready") Ready = true;
                if (e.Event == "sync_apply" && Ready && (both || host))
                {
                    var applied = apply(e.Text);
                    peer.SyncCommand(JsonSerializer.Serialize(new { serial = e.Serial, applied }));
                    return;
                }
                update(e);
            },host ? "clipboard-sync-listen" : "clipboard-sync",address,fingerprint);
        }
        finally { Ready = false; stopped = true; }
    }
}
