using System.Net;
using System.Text.Json;

namespace CrossDevice;

public sealed record Device(string Fingerprint, string Name = "", string Alias = "", string Address = "", int Side = 2, int Dead = 8, ScreenRoute? Route = null)
{
    public override string ToString() =>
        $"{(Alias != "" ? Alias : Name != "" ? Name : "设备")}   ·   {Fingerprint[..Math.Min(10, Fingerprint.Length)]}";
}

public record Transfer(string Source, string Filename, string Fingerprint, bool Incoming,
    bool Saved, string Status, DateTimeOffset Time)
{
    public override string ToString() => $"{Time.LocalDateTime:MM/dd HH:mm}  ·  {Filename}  ·  {Status}";
}

public sealed record PendingFile(string Source, string Filename);

public sealed class Preferences
{
    public Dictionary<string, List<PendingFile>> Pending { get; set; } = [];
    public bool Discovery { get; set; }
    public string Inbox { get; set; } = "";
    public string LocalLabel { get; set; } = "";
    public Dictionary<string, Device> Devices { get; set; } = [];
    public List<Transfer> History { get; set; } = [];

    public static Preferences Load(string path)
    {
        if (!File.Exists(path)) return new();
        var p = JsonSerializer.Deserialize<Preferences>(File.ReadAllBytes(path));
        if (p is not { Inbox: not null, LocalLabel: not null, Devices: not null, History: not null, Pending: not null }
            || p.Pending.Values.Any(items => items is null || items.Any(f => f is not { Source: not null, Filename: not null })))
            throw new InvalidDataException("无法读取工作台设置。");
        return p;
    }

    public void Save(string path)
    {
        var temp = path + "." + Guid.NewGuid().ToString("N");
        try
        {
            File.WriteAllBytes(temp, JsonSerializer.SerializeToUtf8Bytes(this));
            File.Move(temp, path, true);
        }
        finally { File.Delete(temp); }
    }

    public void Record(Transfer item)
    {
        History.Insert(0, item);
        if (History.Count > 100) History.RemoveRange(100, History.Count - 100);
    }
}

public sealed class Draft(string source, string filename)
{
    public string Source { get; } = source;
    public string Filename { get; set; } = filename;
    public string Status { get; set; } = "待发送";
    public bool Saved { get; set; }
    public long? Size { get; set; }

    public async Task ReadSize()
    {
        try
        {
            var bytes = await Task.Run(() => new FileInfo(Source).Length);
            Size ??= bytes;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException) { }
    }

    public override string ToString() => $"{Filename}    ·    {Status}";
}

public readonly record struct BatchProgress(int Saved, int Count, long? Total)
{
    public double Fraction => Count > 0 ? (double)Saved / Count : 0;
    public static BatchProgress From(IReadOnlyCollection<Draft> files) =>
        new(files.Count(f => f.Saved), files.Count, files.All(f => f.Size.HasValue) ? files.Sum(f => f.Size) : null);

    public string Caption => $"已保存 {Saved}/{Count} 项 · 未保存 {Count - Saved} 项"
        + (Total is long size ? $" · 共 {size:N0} B" : "");
}

public sealed class Workspace(Peer peer, Preferences settings)
{
    public static string ListeningAddress(string bind, IReadOnlyList<string> addresses)
    {
        var endpoint = IPEndPoint.Parse(bind);
        if (!endpoint.Address.Equals(IPAddress.Any)) return bind;
        return addresses.Count == 0 ? $"暂无局域网地址 · UDP {endpoint.Port}"
            : string.Join("   ·   ", addresses.Select(ip => $"{ip}:{endpoint.Port}"));
    }

    public string Fingerprint { get; private set; } = "";
    public string Name { get; private set; } = "";
    public IReadOnlyList<Device> Trusted { get; private set; } = [];
    public bool Sending { get; private set; }
    private bool cancelled;
    public bool Paused { get; private set; }

    public async Task Refresh()
    {
        var found = new List<Device>();
        await peer.Run(e =>
        {
            if (e.Event == "identity") (Fingerprint, Name) = (e.Fingerprint, e.Name);
            if (e.Event == "peer")
            {
                var d = settings.Devices.GetValueOrDefault(e.Fingerprint);
                found.Add(d?.Fingerprint == e.Fingerprint ? d : new Device(e.Fingerprint));
            }
        }, "peers");
        if (Fingerprint == "") throw new InvalidDataException("未收到本机指纹。");
        Trusted = found;
    }

    public async Task Pair(bool listen, string address, Action<PeerEvent> update)
    {
        PeerEvent? prompt = null;
        string? paired = null;
        await peer.Run(e =>
        {
            if (e.Event == "compare") prompt = e;
            if (e.Event == "paired") paired = e.Fingerprint;
            update(e);
        }, listen ? "pair-listen" : "pair", address);
        if (prompt == null || paired != prompt.Fingerprint) throw new InvalidDataException("配对未确认。");
        var device = settings.Devices.GetValueOrDefault(paired) ?? new Device(paired);
        var host = IPEndPoint.Parse(prompt.Address).Address;
        settings.Devices[paired] = device with
        {
            Name = prompt.Name,
            Address = device.Address == "" ? new IPEndPoint(host, 49181).ToString() : device.Address
        };
        await Refresh();
    }

    public async Task Forget(string fingerprint)
    {
        await peer.Run(_ => { }, "forget", fingerprint);
        settings.Devices.Remove(fingerprint);
        settings.Pending.Remove(fingerprint);
        await Refresh();
    }

    public Task Receive(string address, Action<PeerEvent> update) => peer.Run(e =>
    {
        if (e.Event == "received")
            settings.Record(new(e.Path, Path.GetFileName(e.Path), e.Fingerprint, true, true,
                $"本机已保存 · {e.Bytes:N0} B", DateTimeOffset.Now));
        update(e);
    }, "serve", address, settings.Inbox);

    public void Cancel(bool pause = false)
    {
        Paused = pause;
        cancelled = true;
        peer.Stop("send");
    }

    public List<Draft> Restore(string id) =>
        !Sending && Trusted.Any(d => d.Fingerprint == id) && settings.Pending.TryGetValue(id, out var batch)
            ? batch.Select(item => new Draft(item.Source, item.Filename)).ToList() : [];

    public async Task Send(string address, Device target, IEnumerable<Draft> files,
        Action<Draft, PeerEvent?> update, IEnumerable<Draft>? queue = null)
    {
        if (Sending || !Trusted.Any(d => d.Fingerprint == target.Fingerprint))
            throw new InvalidOperationException("请先选择已配对的设备。");
        if (!IPEndPoint.TryParse(address, out var endpoint) || endpoint.Port == 0 ||
            endpoint.Address.Equals(IPAddress.Any) || endpoint.Address.Equals(IPAddress.IPv6Any))
            throw new ArgumentException("请填写对方的收件 IP 和端口。");
        var batch = files.Where(x => !x.Saved).ToArray();
        var all = queue?.ToArray() ?? batch;
        void Remember()
        {
            var remaining = all.Where(f => !f.Saved).Select(f => new PendingFile(f.Source, f.Filename)).ToList();
            if (remaining.Count == 0 || (cancelled && !Paused)) settings.Pending.Remove(target.Fingerprint);
            else settings.Pending[target.Fingerprint] = remaining;
        }
        Sending = true;
        cancelled = Paused = false;
        try
        {
            Remember();
            foreach (var file in batch)
            {
                if (cancelled) break;
                bool canContinue = false;
                file.Status = "正在检查文件";
                update(file, null);
                try
                {
                    await peer.Run(e =>
                    {
                        if (!file.Saved && e.Event == "progress") file.Size = e.Total;
                        if (!file.Saved && e.Event == "preparing")
                            file.Status = e.PreparationStatus();
                        if (!file.Saved && e.Event is "progress" or "waiting")
                            file.Status = e.Bytes == e.Total ? "等待保存回执" :
                                e.Event == "waiting" ? "等待传输继续" : "正在发送…";
                        if (e.Event == "sent" && e.Fingerprint == target.Fingerprint && e.Path == file.Source)
                        {
                            file.Saved = true;
                            file.Size = e.Bytes;
                            file.Status = (e.Reconfirmed ? "已核实上次保存" : "对方已保存") + $" · {e.Bytes:N0} B";
                            var current = settings.Devices.GetValueOrDefault(target.Fingerprint) ?? target;
                            settings.Devices[target.Fingerprint] = current with { Address = address };
                        }
                        update(file, e);
                    }, "send", address, target.Fingerprint, file.Source, "--as", file.Filename);
                    if (!file.Saved) file.Status = "缺少保存回执，请核对收件箱。";
                }
                catch (Exception ex) when (ex is IOException or System.ComponentModel.Win32Exception or JsonException)
                {
                    canContinue = ex.Message.Contains("already exists") || ex.Message.Contains("invalid file name")
                        || ex.Message.Contains("previously saved file moved or removed");
                    if (!file.Saved)
                        file.Status = Paused ? "已暂停，继续时将重新核对源文件和设备" : cancelled ? "已取消，请核对收件箱" :
                            ex.Message.Contains("missing saved receipt") ? "未收到回执。请先核对收件箱，保留原名重试。" :
                            ex.Message.Contains("previously saved file moved or removed") ? "已保存的文件被移动或删除。请核对后再改名发送。" :
                            ex.Message.Contains("denied") || ex.Message.Contains("trust was revoked") || ex.Message.Contains("pair this peer")
                                ? "授权已失效，请在两端核对配对状态。" :
                            ex.Message.Contains("connection lost") || ex.Message.Contains("timed out") || ex.Message.Contains("elapsed")
                                ? "连接已中断。请核对对方收件箱，确认未保存后再恢复发送。" :
                            ex.Message.Contains("insufficient disk space") ? "对方磁盘空间不足，请为暂存和最终保存预留空间。" :
                            ex.Message.Contains("source changed") ? "源文件已改变，已阻止续传。请确认后改名发送。" :
                            ex.Message.Contains("checksum") ? "文件校验失败，未保存。请检查续传任务。" :
                            ex.Message.Contains("already exists") ? "对方已有同名文件，请改名重试" : ex.Message;
                }
                settings.Record(new(file.Source, file.Filename, target.Fingerprint, false,
                    file.Saved, file.Status, DateTimeOffset.Now));
                Remember();
                update(file, null);
                if (!file.Saved && !canContinue) break;
            }
        }
        finally { Sending = false; }
    }
}
