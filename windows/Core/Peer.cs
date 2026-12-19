using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Threading.Channels;

namespace CrossDevice;

public record NearbyDevice(string Id, string Name, string Platform, string Service, string Fingerprint, string Address, string[] Addresses)
{
    public static string Suggest(IEnumerable<NearbyDevice> devices, Device? device)
    {
        if (device == null || string.IsNullOrEmpty(device.Fingerprint)) return "";
        var options = Inboxes(devices, device.Fingerprint);
        return options.Length == 0 || options.Contains(device.Address) ? device.Address : options[0];
    }

    public static string[] Inboxes(IEnumerable<NearbyDevice> devices, string? fingerprint) =>
        string.IsNullOrEmpty(fingerprint) ? [] : devices
            .Where(d => d.Service == "files" && d.Fingerprint == fingerprint)
            .SelectMany(d => d.Addresses).Distinct().ToArray();
}

public sealed record MonitorSample(int x, int y, int width, int height, int pixels_w, int pixels_h,
    double scale, double? mm_w = null, double? mm_h = null, int? rotation = null)
{
    public override string ToString() => $"{width} × {height} DIP · {pixels_w} × {pixels_h} px · {scale:P0} · ({x}, {y})"
        + (rotation.HasValue ? $" · {rotation}°" : "");
}

public sealed record ScreenRoute(string revision, int source, int target, string side, int dead, int offset, int position);

public record PeerEvent(string Event, string Fingerprint = "", string Name = "",
    string Address = "", string Code = "", string Path = "", long Bytes = 0,
    long Total = 0, string Message = "", string Text = "", string Digest = "",
    string Phase = "", ulong Serial = 0, JsonElement Input = default, NearbyDevice[]? Devices = null, long Rate = 0, long? Eta = null, bool Applied = false, int[]? Entry = null,
    MonitorSample[]? Screens = null, string Revision = "", string? Side = null, bool Valid = false, bool Estimated = false, string Id = "", ulong Request = 0,
    double[]? Usable = null, bool Delayed = false, bool Reconfirmed = false)
{
    public bool ExpiresAfter(TimeSpan delay) =>
        (Event == "input" || Event == "state" && Phase is "pending" or "remote")
        && delay >= TimeSpan.FromMilliseconds(750);

    public string PreparationStatus()
    {
        string title = Phase switch
        {
            "scanning" => I18n.T("ui.checking_file"),
            "hashing" => I18n.T("ui.verifying_source"),
            "connecting" => I18n.T("ui.connecting_2"),
            "negotiating" => I18n.T("ui.waiting_for_inbox"),
            "verifying" => I18n.T("ui.verifying_checkpoint"),
            _ => I18n.T("ui.preparing")
        };
        return Total > 0 ? $"{title} · {Bytes * 100 / Total}%" : title;
    }

    public string LayoutCaption()
    {
        if (Usable is not { Length: 2 } span) return I18n.T("ui.overlap_below_of_shorter_edge_reduce");
        var range = I18n.T("ui.usable_edge_2", $"{span[0]:F1}", $"{span[1]:F1}");
        return Entry is { Length: 2 } xy
            ? I18n.T("ui.entry_2", $"{range}", $"{xy[0]}", $"{xy[1]}") + (Estimated ? I18n.T("ui.estimated") : "")
            : I18n.T("ui.preview_outside_range_2", $"{range}");
    }

    public override string ToString() => Event;
}

/// One workspace owns all its helpers. Callbacks run on the caller's UI context.
public sealed class Peer(string executable, string profile, string name) : IAsyncDisposable
{
    private static readonly JsonSerializerOptions Json = new() { PropertyNameCaseInsensitive = true };
    private readonly ConcurrentDictionary<string, Process> running = new();
    private bool closed;

    public static bool SixDigits(string value) => value.Length == 6 && value.All(char.IsAsciiDigit);

    public void Confirm(string digits)
    {
        if (!SixDigits(digits)) throw new ArgumentException(I18n.T("ui.enter_the_six_digits_shown_on"));
        if (!running.TryGetValue("pair", out var p)) throw new InvalidOperationException(I18n.T("ui.pairing_ended"));
        p.StandardInput.WriteLine(digits);
    }

    private string digest = "";
    private long until;
    private bool clipboardCancelled;

    public void CancelClipboard()
    {
        clipboardCancelled = true;
        Stop("clipboard-listen");
        Stop("clipboard-send");
    }

    // A null payload grants one receive. Private pipe only, no text in arguments or history.
    public async Task ClipboardOnce(string fingerprint, string address, string? payload,
        Action<string> listening, Func<string, bool> apply)
    {
        if (running.ContainsKey("clipboard-listen") || running.ContainsKey("clipboard-send"))
            throw new InvalidOperationException(I18n.T("ui.finish_the_current_clipboard_task_first"));
        if (payload != null && Encoding.UTF8.GetByteCount(payload) is < 1 or > 4096)
            throw new ArgumentException(I18n.T("ui.only_plain_text_up_to_kib"));
        var op = payload == null ? "clipboard-listen" : "clipboard-send";
        var grant = new { allow_once = fingerprint, text = payload,
            previous = Environment.TickCount64 < until ? digest : "" };
        var deadline = Environment.TickCount64 + 60000;
        clipboardCancelled = false;
        var done = false;
        await Run(e =>
        {
            if (clipboardCancelled) return;
            if (e.Event == "identity") running[op].StandardInput.WriteLine(JsonSerializer.Serialize(grant));
            if (e.Event == "listening") listening(e.Address);
            if (e.Fingerprint != fingerprint) return;
            if (e.Event == "clipboard_apply" && payload == null)
            {
                var applied = Environment.TickCount64 < deadline && apply(e.Text);
                running[op].StandardInput.WriteLine(applied ? "applied" : "declined");
            }
            if (e.Event == "clipboard_done")
            {
                digest = e.Digest;
                until = Environment.TickCount64 + 10000;
                done = true;
            }
        }, op, address, fingerprint);
        if (!done) throw new IOException(I18n.T("ui.no_clipboard_receipt"));
    }

    internal void Command(string value)
    {
        if (value.Any(char.IsControl)) throw new ArgumentException(I18n.T("ui.only_one_line_is_supported"));
        if (!running.TryGetValue("control", out var child)) throw new InvalidOperationException(I18n.T("ui.session_ended_2"));
        child.StandardInput.WriteLine(value);
    }

    public void DiscoveryCommand(string line) => SendLine("discover", line);
    internal void SyncCommand(string line) => SendLine("clipboard-sync", line);
    private void SendLine(string slot,string line)
    {
        if (line.Any(char.IsControl) || !running.TryGetValue(slot, out var child)) return;
        try { child.StandardInput.WriteLine(line); }
        catch (Exception e) when (e is IOException or InvalidOperationException) { }
    }

    public void Stop(string slot)
    {
        if (!running.TryGetValue(slot, out var p)) return;
        try { p.StandardInput.Close(); }
        catch (Exception e) when (e is IOException or InvalidOperationException) { }
    }

    // Drain the control pipe independently of WPF. A stalled dispatcher must
    // not make queued input look new when it starts reading stdout again.
    private static async Task<string?> ReadControl(StreamReader reader, Action<PeerEvent> publish)
    {
        var pipe = Channel.CreateBounded<(long At, PeerEvent Event)>(256);
        using var stop = new CancellationTokenSource();
        var producer = Task.Run(async () =>
        {
            try
            {
                while (await reader.ReadLineAsync(stop.Token) is { } line)
                {
                    var stamp = Stopwatch.GetTimestamp();
                    var item = JsonSerializer.Deserialize<PeerEvent>(line, Json) ?? throw new InvalidDataException();
                    if (!pipe.Writer.TryWrite((stamp, item)))
                        throw new IOException(I18n.T("control.expired"));
                }
                pipe.Writer.TryComplete();
            }
            catch (Exception error) { pipe.Writer.TryComplete(error); }
        });
        string? failure = null;
        try
        {
            await foreach (var (stamp, item) in pipe.Reader.ReadAllAsync())
            {
                if (item.ExpiresAfter(Stopwatch.GetElapsedTime(stamp)))
                    throw new IOException(I18n.T("control.expired"));
                if (item.Event == "error") failure = item.Message;
                publish(item);
            }
        }
        finally
        {
            stop.Cancel();
            await producer;
        }
        return failure;
    }

    public async Task Run(Action<PeerEvent> publish, string operation, params string[] args)
    {
        ObjectDisposedException.ThrowIf(closed, this);
        var slot = operation switch
        {
            "pair-listen" => "pair",
            "clipboard-sync-listen" => "clipboard-sync",
            "control-listen" => "control",
            _ => operation
        };
        var info = new ProcessStartInfo(executable)
        {
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardInput = true,
            StandardInputEncoding = new UTF8Encoding(false), StandardOutputEncoding = Encoding.UTF8,
            ArgumentList = { "--events", profile, name, operation }
        };
        foreach (var arg in args) info.ArgumentList.Add(arg);
        info.Environment["CROSSDEVICE_WORKSPACE_STDIN"] = "1";
        using var child = new Process { StartInfo = info };
        if (!running.TryAdd(slot, child)) throw new InvalidOperationException(I18n.T("ui.task_already_running"));
        try
        {
            child.Start();
            try
            {
                string? error = null;
                if (slot == "control")
                    error = await ReadControl(child.StandardOutput, publish);
                else while (await child.StandardOutput.ReadLineAsync() is { } line)
                {
                    var next = JsonSerializer.Deserialize<PeerEvent>(line, Json)
                        ?? throw new InvalidDataException(I18n.T("ui.invalid_event"));
                    if (next.Event == "error") error = next.Message;
                    publish(next);
                }
                await child.WaitForExitAsync();
                if (child.ExitCode != 0) throw new IOException(error ?? I18n.T("ui.cd_peer_exited", $"{child.ExitCode}"));
            }
            finally
            {
                if (!child.HasExited)
                {
                    child.Kill();
                    await child.WaitForExitAsync();
                }
            }
        }
        finally { running.TryRemove(slot, out _); }
    }

    public async ValueTask DisposeAsync()
    {
        closed = true;
        CancelClipboard();
        foreach (var key in running.Keys) Stop(key);
        foreach (var p in running.Values)
        {
            try
            {
                await p.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(4));
            }
            catch (TimeoutException)
            {
                if (!p.HasExited) p.Kill();
                await p.WaitForExitAsync();
            }
            catch (InvalidOperationException) { } // Run already drained and disposed it.
        }
    }
}
