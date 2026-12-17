using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text;
using System.Text.Json;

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
    public string PreparationStatus()
    {
        string title = Phase switch
        {
            "scanning" => "正在检查文件",
            "hashing" => "正在校验源文件",
            "connecting" => "正在连接对方",
            "negotiating" => "等待对方确认收件",
            "verifying" => "正在核对续传数据",
            _ => "正在准备发送"
        };
        return Total > 0 ? $"{title} · {Bytes * 100 / Total}%" : title;
    }

    public string LayoutCaption()
    {
        if (Usable is not { Length: 2 } span) return "重叠不足短边的 25%，边缘未启用。请减小偏移或居中后再保存。";
        var range = $"可交接 {span[0]:F1}%–{span[1]:F1}%";
        return Entry is { Length: 2 } xy
            ? $"{range} · 落点 ({xy[0]}, {xy[1]})" + (Estimated ? " · 估算" : "")
            : $"{range} · 试算点在范围外";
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
        if (!SixDigits(digits)) throw new ArgumentException("请输入对方屏幕上的六位数字。");
        if (!running.TryGetValue("pair", out var p)) throw new InvalidOperationException("配对已结束。");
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
            throw new InvalidOperationException("请先完成当前剪贴板任务。");
        if (payload != null && Encoding.UTF8.GetByteCount(payload) is < 1 or > 4096)
            throw new ArgumentException("只支持 4 KiB 以内的纯文本。");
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
        if (!done) throw new IOException("未收到剪贴板写入回执。");
    }

    internal void Command(string value)
    {
        if (value.Any(char.IsControl)) throw new ArgumentException("仅支持一行文字。");
        if (!running.TryGetValue("control", out var child)) throw new InvalidOperationException("会话已结束。");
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
        if (!running.TryAdd(slot, child)) throw new InvalidOperationException("该任务正在运行。");
        try
        {
            child.Start();
            try
            {
                string? error = null;
                while (await child.StandardOutput.ReadLineAsync() is { } line)
                {
                    var next = JsonSerializer.Deserialize<PeerEvent>(line, Json)
                        ?? throw new InvalidDataException("无效事件");
                    if (next.Event == "error") error = next.Message;
                    publish(next);
                }
                await child.WaitForExitAsync();
                if (child.ExitCode != 0) throw new IOException(error ?? $"cd-peer 退出 ({child.ExitCode})");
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
