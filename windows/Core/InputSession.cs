using System.Text;
using System.Text.Json;

namespace CrossDevice;

/// One app-local session. Only a fresh, explicit grant can open the editor.
public sealed class InputSession(Peer peer, bool hosting)
{
    private ulong serial, blocked;
    private bool ended, requested;
    public bool Hosting => hosting;
    public string Phase { get; private set; } = "connecting";
    public bool Sending => !hosting && Phase == "remote" && !ended;

    public async Task Run(string address, string fingerprint, Action<PeerEvent> publish, MonitorSample[]? screens = null)
    {
        try
        {
            string[] args = screens is {Length: > 0} ? [address, fingerprint,"--screens",JsonSerializer.Serialize(screens)] : [address,fingerprint];
            await peer.Run(e =>
            {
                if (ended) return;
                if (e.Event is "screens" or "mapped" && (screens == null || e.Fingerprint != fingerprint)) return;
                if (e.Event == "state")
                {
                    if (e.Serial < serial || (e.Phase is "pending" or "remote" && (e.Serial <= blocked || Phase == "withdrawing"))) return;
                    requested = false;
                    if (e.Phase is "local" or "returning" or "suspended") blocked = Math.Max(blocked,e.Serial);
                    serial = e.Serial;
                    Phase = e.Phase;
                }
                if (e.Event == "input" && (!hosting || Phase != "remote" || e.Serial != serial)) return;
                publish(e);
            }, hosting ? "control-listen" : "control", args);
        }
        finally { ended = true; Phase = "local"; }
    }

    public void Map(ScreenRoute route)
    {
        if (!ended && Phase == "local") peer.Command("map " + JsonSerializer.Serialize(route));
    }

    public void DisableEdge()
    {
        if (!ended) peer.Command("unmap");
    }

    public void Border(string side, ushort x, ushort y)
    {
        if (!hosting && !ended && Phase == "local")
        {
            requested = true;
            peer.Command($"border {side} {x} {y}");
        }
    }

    public void Request()
    {
        if (!hosting && !ended && Phase == "local")
        {
            requested = true;
            peer.Command("handoff");
        }
    }

    public void Decide(bool allow)
    {
        if (!hosting || ended || Phase != "pending") return;
        if (!allow) blocked = serial;
        Phase = "deciding";
        peer.Command((allow ? "accept " : "reject ") + serial);
    }

    public void Take()
    {
        if (ended || Phase is "suspended" or "connecting" or "withdrawing") return;
        if (Phase == "local")
        {
            if (!requested) return;
            requested = false;
            Phase = "withdrawing";
            peer.Command("take");
            return;
        }
        blocked = serial;
        Phase = "local";
        peer.Command("take");
    }

    public void Move(ushort x, ushort y)
    {
        if (Sending) peer.Command($"move {x} {y}");
    }

    public void PreviewPosition(ushort x, ushort y)
    {
        if (!hosting && Phase == "pending" && !ended)
            peer.Command($"preview {serial} {x} {y}");
    }

    public void Send(string text)
    {
        if (!Sending) return;
        if (Encoding.UTF8.GetByteCount(text) is < 1 or > 4096 || text.Any(char.IsControl))
            throw new ArgumentException("每次可发送一行，最多 4096 个 UTF-8 字节。");
        peer.Command("text " + text);
    }

    public void End()
    {
        ended = true;
        Phase = "local";
        peer.Stop("control");
    }
}
