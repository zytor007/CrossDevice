using System.Net;
using System.Text.Json;

namespace CrossDevice;

public sealed record Device(string Fingerprint, string Name = "", string Alias = "", string Address = "", int Side = 2, int Dead = 8, ScreenRoute? Route = null)
{
    public override string ToString() =>
        $"{(Alias != "" ? Alias : Name != "" ? Name : I18n.T("ui.devices_4"))}   ·   {Fingerprint[..Math.Min(10, Fingerprint.Length)]}";
}

public record Transfer(string Source, string Filename, string Fingerprint, bool Incoming,
    bool Saved, string Status, DateTimeOffset Time)
{
    public override string ToString() => $"{Time.LocalDateTime.ToString("g", I18n.Culture)}  ·  {Filename}  ·  {Status}";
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
            throw new InvalidDataException(I18n.T("ui.cannot_read_workspace_settings"));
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
    public string Status { get; set; } = I18n.T("ui.queued_2");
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

    public string Caption => I18n.T("ui.saved_unsaved", $"{Saved}", $"{Count}", $"{Count - Saved}")
        + (Total is long size ? I18n.T("ui.b_total", $"{size:N0}") : "");
}

public sealed class Workspace(Peer peer, Preferences settings)
{
    public static string ListeningAddress(string bind, IReadOnlyList<string> addresses)
    {
        var endpoint = IPEndPoint.Parse(bind);
        if (!endpoint.Address.Equals(IPAddress.Any)) return bind;
        return addresses.Count == 0 ? I18n.T("ui.no_lan_address_udp", $"{endpoint.Port}")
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
        if (Fingerprint == "") throw new InvalidDataException(I18n.T("ui.no_local_fingerprint_received"));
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
        if (prompt == null || paired != prompt.Fingerprint) throw new InvalidDataException(I18n.T("ui.pairing_unconfirmed"));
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
                I18n.T("ui.saved_locally_b_2", $"{e.Bytes:N0}"), DateTimeOffset.Now));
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
            throw new InvalidOperationException(I18n.T("ui.choose_a_paired_device_2"));
        if (!IPEndPoint.TryParse(address, out var endpoint) || endpoint.Port == 0 ||
            endpoint.Address.Equals(IPAddress.Any) || endpoint.Address.Equals(IPAddress.IPv6Any))
            throw new ArgumentException(I18n.T("ui.enter_the_peer_s_inbox_ip"));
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
                file.Status = I18n.T("ui.checking_file");
                update(file, null);
                try
                {
                    await peer.Run(e =>
                    {
                        if (!file.Saved && e.Event == "progress") file.Size = e.Total;
                        if (!file.Saved && e.Event == "preparing")
                            file.Status = e.PreparationStatus();
                        if (!file.Saved && e.Event is "progress" or "waiting")
                            file.Status = e.Bytes == e.Total ? I18n.T("ui.waiting_for_save_receipt") :
                                e.Event == "waiting" ? I18n.T("ui.waiting_for_progress") : I18n.T("ui.sending");
                        if (e.Event == "sent" && e.Fingerprint == target.Fingerprint && e.Path == file.Source)
                        {
                            file.Saved = true;
                            file.Size = e.Bytes;
                            file.Status = (e.Reconfirmed ? I18n.T("ui.previous_save_confirmed") : I18n.T("ui.saved_by_receiver")) + $" · {e.Bytes:N0} B";
                            var current = settings.Devices.GetValueOrDefault(target.Fingerprint) ?? target;
                            settings.Devices[target.Fingerprint] = current with { Address = address };
                        }
                        update(file, e);
                    }, "send", address, target.Fingerprint, file.Source, "--as", file.Filename);
                    if (!file.Saved) file.Status = I18n.T("ui.no_save_receipt_check_the_inbox");
                }
                catch (Exception ex) when (ex is IOException or System.ComponentModel.Win32Exception or JsonException)
                {
                    canContinue = ex.Message.Contains("already exists") || ex.Message.Contains("invalid file name")
                        || ex.Message.Contains("previously saved file moved or removed");
                    if (!file.Saved)
                        file.Status = Paused ? I18n.T("ui.paused_resume_will_verify_the_source") : cancelled ? I18n.T("ui.cancelled_check_the_inbox") :
                            ex.Message.Contains("missing saved receipt") ? I18n.T("ui.no_receipt_check_the_inbox_then") :
                            ex.Message.Contains("previously saved file moved or removed") ? I18n.T("ui.previously_saved_file_moved_or_removed") :
                            ex.Message.Contains("permission denied", StringComparison.OrdinalIgnoreCase) ? I18n.T("ui.cannot_access_this_file_or_folder") :
                            ex.Message.Contains("denied") || ex.Message.Contains("trust was revoked") || ex.Message.Contains("pair this peer")
                                ? I18n.T("ui.authorization_lost_check_pairing_on_both") :
                            ex.Message.Contains("connection lost") || ex.Message.Contains("timed out") || ex.Message.Contains("elapsed")
                                ? I18n.T("ui.connection_interrupted_check_the_inbox_before") :
                            ex.Message.Contains("insufficient disk space") ? I18n.T("ui.free_space_for_the_checkpoint_and_2") :
                            ex.Message.Contains("source changed") ? I18n.T("ui.source_changed_resume_blocked_check_and") :
                            ex.Message.Contains("checksum") ? I18n.T("ui.verification_failed_file_not_saved_check") :
                            ex.Message.Contains("already exists") ? I18n.T("ui.file_already_exists_on_the_peer") : I18n.Advice(ex.Message);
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
