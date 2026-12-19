using System.Text;
using System.Text.Json;

namespace CrossDevice;

/// One app-local session. Only a fresh, explicit grant can open the editor.
public sealed class InputSession(Peer peer, bool hosting)
{
    private ulong serial, blocked, mapRequest;
    private bool ended, requested, edgeRequest, mappingPending, mapped;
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
                if (e.Event == "mapped")
                {
                    // Zero is reserved for a helper-initiated safety reset.
                    if (e.Request == 0 ? e.Valid : e.Request != mapRequest || (e.Valid && !mappingPending)) return;
                    mappingPending = false;
                    mapped = e.Valid;
                }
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
        if (ended || Phase != "local") return;
        mappingPending = true;
        mapped = false;
        var command = new { route.revision, route.source, route.target, route.side, route.dead,
            route.offset, route.position, request = ++mapRequest };
        peer.Command("map " + JsonSerializer.Serialize(command));
    }

    public void DisableEdge()
    {
        if (ended || !(mappingPending || mapped)) return;
        mappingPending = mapped = false;
        peer.Command($"unmap {++mapRequest}");
    }

    public void Border(string side, ushort x, ushort y)
    {
        if (!hosting && !ended && Phase == "local")
        {
            requested = true;
            edgeRequest = true;
            peer.Command($"border {side} {x} {y}");
        }
    }

    public void Request()
    {
        if (!hosting && !ended && Phase == "local")
        {
            requested = true;
            edgeRequest = false;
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
        if (!hosting && edgeRequest && Phase == "pending" && !ended)
            peer.Command($"preview {serial} {x} {y}");
    }

    public void Send(string text)
    {
        if (!Sending) return;
        if (Encoding.UTF8.GetByteCount(text) is < 1 or > 4096 || text.Any(char.IsControl))
            throw new ArgumentException(I18n.T("ui.use_one_line_of_up_to"));
        peer.Command("text " + text);
    }

    public void End()
    {
        ended = true;
        Phase = "local";
        peer.Stop("control");
    }
}
