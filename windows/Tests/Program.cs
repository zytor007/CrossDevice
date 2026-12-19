using CrossDevice;
using System.Net;
using System.Net.Sockets;

static void Check(bool success, string reason)
{
    if (!success) throw new InvalidDataException(reason);
}
static async Task Failed(Task job)
{
    try { await job; }
    catch (IOException) { return; }
    throw new Exception("Expected peer rejection");
}
static TaskCompletionSource<string> Signal() => new(TaskCreationOptions.RunContinuationsAsynchronously);

var languages = Directory.CreateTempSubdirectory();
try
{
    foreach (var language in new[] { "zh-CN", "en-US", "qps-ploc" })
    {
        I18n.Save(languages.FullName, language);
        I18n.Load(languages.FullName);
        Check(I18n.Advice("wrapped: Permission denied (os error 13)") == I18n.T("ui.cannot_access_this_file_or_folder"), "error chain");
        Check(!I18n.Advice("unknown: /private/fixture").Contains("fixture"), "hide diagnostics");
        Check(I18n.Language == language, "Profile language");
        var when = new DateTimeOffset(2026, 12, 19, 12, 34, 56, TimeSpan.Zero);
        var filename = "résumé-{1}-中文🦀.txt";
        var row = new Transfer("fixture", filename, "peer", true, true, I18n.T("ui.saved_locally_b_2", "4,294,967,296"), when);
        Check(row.ToString().StartsWith(when.LocalDateTime.ToString("g", I18n.Culture)) &&
            row.ToString().Contains(filename) && row.ToString().Contains("4,294,967,296"), "History timestamp and size");
        var localizedEstimate = I18n.T("ui.mib_s_about_s_left", "1.5", "3600");
        Check(localizedEstimate.Contains("1.5") && localizedEstimate.Contains("3600"), "Transfer rate and ETA");
        Check(I18n.T("ui.items","2","{0} 文件 🦀").Contains("{0} 文件 🦀"), "Literal values");
        Check(I18n.T("ui.devices").StartsWith('⟦') == (language == "qps-ploc"), "Pseudo expansion");
        Check(I18n.T("control.expired").Length > 10 && I18n.T("ui.session_ended").Length > 2, "Control labels");
    }
    File.WriteAllText(Path.Combine(languages.FullName, "language.txt"), "unknown");
    I18n.Load(languages.FullName);
    Check(I18n.Choice == "system", "Safe fallback");
    I18n.Save(languages.FullName, "zh-CN");
    foreach (var ev in new [] {new PeerEvent("input"), new PeerEvent("state",Phase:"remote"), new PeerEvent("state",Phase:"pending")})
        Check(!ev.ExpiresAfter(TimeSpan.FromMilliseconds(749)) && ev.ExpiresAfter(TimeSpan.FromMilliseconds(750)), "Stale input");
    Check(!new PeerEvent("state",Phase:"local").ExpiresAfter(TimeSpan.FromSeconds(4)), "Always take back");
    Console.WriteLine("Desktop: localized resources, dates, bytes, ETA, isolated profile, fallback and stale control guard passed");
}
finally { languages.Delete(true); }

var interfaces = new[] { "192.0.2.8", "192.0.2.9" };
Check(Workspace.ListeningAddress("0.0.0.0:51129", interfaces) == "192.0.2.8:51129   ·   192.0.2.9:51129", "all current interfaces");
Check(Workspace.ListeningAddress("0.0.0.0:51129", []) == "暂无局域网地址 · UDP 51129", "offline listener");
Check(Workspace.ListeningAddress("0.0.0.0:51129", ["192.0.2.17"]) == "192.0.2.17:51129", "changed interface");
Check(Workspace.ListeningAddress("127.0.0.1:51200", interfaces) == "127.0.0.1:51200", "fixed endpoint");
Check(Workspace.ListeningAddress("[fe80::1%3]:51200", []) == "[fe80::1%3]:51200", "specific IPv6 binding");

// Enumeration may start on any monitor. Touching edges must remain adjacent
// when a neighbour has a different DPI or a negative origin.
var primary = new MonitorBounds(0, 0, 3840, 2160, 2);
var right = new MonitorBounds(3840, 0, 1920, 1080, 1);
var chain = MonitorBounds.Logical([
    new(5760, -120, 1350, 2400, 1.25, Angle: 90), right, primary,
    new(-2560, 0, 2560, 1440, 1.5), new(0, -1200, 1920, 1200, 1.25),
    new(0, 2160, 1920, 1080, 1)
]);
Check(chain[1].x == chain[2].width && chain[0].x == chain[1].x + chain[1].width,
    $"mixed DPI seam: {chain[2].width} -> {chain[1].x} -> {chain[0].x}");
Check(chain[0].y == -96 && chain[0].rotation == 90 && chain[3].x == -chain[3].width
    && chain[4].y == -chain[4].height && chain[5].y == chain[2].height, "negative and vertical seams");
var changed = MonitorBounds.Logical([right with { Left = 0 }, primary with { Left = -3840 }]);
Check(changed[1].x == -1920 && changed[0].x == 0, "primary change");
Check(MonitorBounds.Logical([]).Length == 0, "empty hotplug snapshot");
// Four equal seams have no unique longest path. Re-enumerating them must
// keep the same coordinates for each physical output, in caller order.
foreach (double dpi in new[] { 1, 1.25, 1.5, 1.75, 2 })
{
    MonitorBounds[] ring = [new(0, 0, 1920, 1920, dpi), new(1920, 0, 1920, 1920, 1.25),
        new(0, 1920, 1920, 1920, 1.75), new(1920, 1920, 1920, 1920, 1.5, Angle: 270)];
    var baseline = MonitorBounds.Logical(ring);
    foreach (var permutation in new[] { new[] { 0, 2, 1, 3 }, new[] { 3, 2, 1, 0 }, new[] { 1, 0, 3, 2 } })
    {
        var samples = MonitorBounds.Logical(permutation.Select(i => ring[i]).ToArray());
        for (int k = 0; k < samples.Length; k++)
        {
            var expected = baseline[permutation[k]];
            Check(samples[k] == expected, $"ring at {dpi}: ({expected.x}, {expected.y}) became ({samples[k].x}, {samples[k].y})");
        }
    }
}
Console.WriteLine("Desktop: stable mixed-DPI loop across enumeration changes, 100–200% passed");
Console.WriteLine("Desktop: synthetic mixed-DPI origins, four edges, chain and primary switch passed");

var landscape = new MonitorSample(-1440, 0, 1440, 900, 2880, 1800, 2, 480, 300, 0);
var portrait = new MonitorSample(0, -120, 1080, 1920, 1350, 2400, 1.25, 270, 480, 90);
for (int side = 0; side < 4; side++)
    foreach (var shift in new[] { -100, -20, 0, 25, 100 })
    {
        var layout = new LayoutPreview(landscape, portrait, 420, 192, side, shift);
        Check(Math.Abs(layout.Local.Width - layout.Other.Height) < 0.01, "physical scale");
        foreach (var tile in new[] { layout.Local, layout.Other })
            Check(tile.X >= 0 && tile.Y >= 0 && tile.X + tile.Width <= 420 && tile.Y + tile.Height <= 192, "tile bounds");
        Check(layout.Snap(0, 0) == (side, shift), "stable side and offset on click");
    }
for (int side = 0; side < 4; side++)
{
    LayoutPreview Same(int shift) => new(landscape, null, 420, 192, side, shift);
    var edge = Same(25).Edge(8, 31);
    Check(edge.Lands && Math.Abs(edge.UsableLo - .31) < 1e-9 && Math.Abs(edge.UsableHi - .94) < 1e-9, "live span");
    Check(!Same(25).Edge(8, 30).Lands && Same(-75).Edge(8, 15).Valid &&
        !Same(-76).Edge(8, 15).Valid && !Same(100).Edge(0, 100).Lands, "dead and non-overlap regions");
    Check(Same(-3).Snap(0, 0) == (side, 0), "center snap");
}
var estimate = new LayoutPreview(landscape with { mm_w = null, mm_h = null }, null, 420, 192, 2, 0);
Check(estimate.Local.Width == estimate.Other.Width && estimate.Snap(-270, 0) == (0, 0), "drag across estimated layout");
Console.WriteLine("Desktop: mixed scale layout, portrait, four edges and extreme offsets passed");

var executable = Path.GetFullPath(args.Single());
var temp = Directory.CreateTempSubdirectory("CrossDevice-test-");
try
{
    var root = temp.FullName;
    var alice = Path.Combine(root, "设备 A");
    var bob = Path.Combine(root, "Studio B");
    await using var pa = new Peer(executable, alice, "设备 A");
    await using var pb = new Peer(executable, bob, "Studio B");
    var sa = new Preferences();
    var sb = new Preferences { Inbox = Path.Combine(root, "我的 inbox") };
    var a = new Workspace(pa, sa);
    var b = new Workspace(pb, sb);
    await Task.WhenAll(a.Refresh(), b.Refresh());
    Check(a.Name == "设备 A" && b.Fingerprint != a.Fingerprint, "distinct identities");
    Check(Peer.SixDigits("012345") && !Peer.SixDigits("１２３４５６") && !Peer.SixDigits("12\n345"), "digits");

    async Task Pair(bool reject)
    {
        var ready = Signal();
        var x = Signal();
        var y = Signal();
        var wait = b.Pair(true, "127.0.0.1:0", e =>
        {
            if (e.Event == "listening") ready.TrySetResult(e.Address);
            if (e.Event == "compare") y.TrySetResult(e.Code);
        });
        var connect = a.Pair(false, await ready.Task, e =>
        {
            if (e.Event == "compare") x.TrySetResult(e.Code);
        });
        Check(await x.Task == await y.Task, "compare");
        pb.Confirm(await x.Task);
        pa.Confirm(reject ? ((int.Parse(await y.Task) + 1) % 1000000).ToString("D6") : await y.Task);
        if (reject)
        {
            await Task.WhenAll(Failed(wait), Failed(connect));
            await Task.WhenAll(a.Refresh(), b.Refresh());
            Check(a.Trusted.Count == 0 && b.Trusted.Count == 0, "no trust after denial");
        }
        else await Task.WhenAll(wait, connect);
    }

    await Pair(true).WaitAsync(TimeSpan.FromSeconds(30));
    await Pair(false).WaitAsync(TimeSpan.FromSeconds(30));
    var target = a.Trusted.Single();
    string[] routes = ["192.0.2.5:49181", "[fe80::1%3]:49181"];
    var found = new NearbyDevice("1", "Desk", "Linux", "files", target.Fingerprint, routes[0], routes);
    Check(NearbyDevice.Suggest([found], target with { Address = routes[1] }) == routes[1] &&
        NearbyDevice.Suggest([found], target with { Address = "[fe80::1%9]:49181" }) == routes[0] &&
        NearbyDevice.Suggest([found], target with { Fingerprint = a.Fingerprint, Address = "" }) == "", "last working route scoped to online identity");
    Check(NearbyDevice.Inboxes([found, found], target.Fingerprint).SequenceEqual(routes)
        && NearbyDevice.Inboxes([found, found with { Fingerprint = "", Service = "pair" }], "").Length == 0
        && NearbyDevice.Inboxes([found], a.Fingerprint).Length == 0, "Filter nearby addresses by peer");
    Check(target.Fingerprint == b.Fingerprint && target.Name == "Studio B", "paired device");
    var bound = Signal();
    var received = Signal();
    var listen = b.Receive("127.0.0.1:0", e =>
    {
        if (e.Event == "listening") bound.TrySetResult(e.Address);
        if (e.Event == "received") received.TrySetResult(e.Path);
    });
    var addr = await bound.Task.WaitAsync(TimeSpan.FromSeconds(10));
    var path = Path.Combine(root, "交换 🦀 1.bin");
    var empty = Path.Combine(root, "空 文件.txt");
    File.WriteAllBytes(path, new byte[1048593]);
    File.WriteAllText(empty, "");
    var first = new Draft(path, Path.GetFileName(path));
    var progress = false;
    var stages = new List<string>();
    await a.Send(addr, target, [first], (file, e) =>
    {
        if (e?.Event == "preparing")
        {
            Check(!progress && !file.Saved && file.Status == e.PreparationStatus(), "preparation status");
            if (stages.LastOrDefault() != e.Phase) stages.Add(e.Phase);
        }
        if (e?.Event == "progress")
        {
            Check(!file.Saved, "premature receipt");
            Check(file.Status == (e.Bytes == e.Total ? "等待保存回执" : "正在发送…"), "stale queue status");
            progress = true;
        }
    });
    Check(stages.SequenceEqual(["scanning", "hashing", "connecting", "negotiating"]), "preparation phases");
    var saved = await received.Task.WaitAsync(TimeSpan.FromSeconds(10));
    Check(first.Saved && progress && File.ReadAllBytes(path).SequenceEqual(File.ReadAllBytes(saved)), first.Status);
    File.WriteAllText(path, "changed");
    var conflict = new Draft(path, first.Filename);
    var second = new Draft(empty, Path.GetFileName(empty));
    await a.Send(addr, target, [conflict, second], (_, _) => { });
    Check(!conflict.Saved && second.Saved && new FileInfo(saved).Length == 1048593, "continue after conflict");
    await conflict.ReadSize();
    var partial = BatchProgress.From([conflict, second]);
    Check(partial.Fraction == .5 && partial.Total == 7 && partial.Saved == 1, "conflict cannot imply full queue saved");
    Check(BatchProgress.From([new Draft(path, "missing"), second]).Total is null, "unknown file sizes");
    conflict.Filename = "副本 2.bin";
    await a.Send(addr, target, [conflict], (_, _) => { });
    Check(conflict.Saved && File.ReadAllText(Path.Combine(sb.Inbox, conflict.Filename)) == "changed", "rename");
    Check(BatchProgress.From([conflict, second]).Fraction == 1, "batch receipt after retry");
    var metadata = Path.Combine(alice, "desktop.json");
    sa.Devices[target.Fingerprint] = sa.Devices[target.Fingerprint] with { Alias = "书房" };
    sa.Save(metadata);
    var current = Preferences.Load(metadata);
    a = new Workspace(pa, current);
    await a.Refresh();
    Check(a.Trusted.Single() is { Alias: "书房" } device && device.Address == addr &&
        Preferences.Load(metadata).History.Count == 4, "persistent settings");
    var paused = new Draft(path, "pause.bin");
    await a.Send("127.0.0.1:1", target, [paused], (_, ev) =>
    {
        if (ev?.Event == "identity") a.Cancel(true);
    });
    Check(a.Paused && !paused.Saved && paused.Status.Contains("暂停"), "pause");
    current.Save(metadata);
    current = Preferences.Load(metadata);
    a = new Workspace(pa, current);
    Check(a.Restore(target.Fingerprint).Count == 0, "revalidate trust before recovery");
    await a.Refresh();
    var pending = a.Restore(target.Fingerprint);
    Check(!a.Sending && pending.Single().Filename == paused.Filename, "restart and review queue");
    await a.Send(addr, target, pending, (_,_) => { });
    Check(!a.Paused && pending.Single().Saved && !current.Pending.Any(), "continue");
    var cancelled = new Draft(path, "cancel.bin");
    await a.Send("127.0.0.1:1", target, [cancelled, new Draft(path, "skip")],
        (_, e) => { if (e?.Event == "identity") a.Cancel(); });
    Check(!cancelled.Saved && cancelled.Status.Contains("取消"), "cancel");
    Check(!current.Pending.Any(), "cancel clears pending batch");
    Console.WriteLine("Desktop: pending files restored on demand after restart and trust validation");
    var clipReady = Signal();
    var fixture = "clipboard-fixture 🦀\n第二行";
    var written = "";
    var clip = pb.ClipboardOnce(a.Fingerprint, "127.0.0.1:0", null,
        address => clipReady.TrySetResult(address), text => { written = text; return true; });
    await pa.ClipboardOnce(target.Fingerprint, await clipReady.Task.WaitAsync(TimeSpan.FromSeconds(10)),
        fixture, _ => { }, _ => false);
    await clip;
    Check(written == fixture && !File.ReadAllText(metadata).Contains("clipboard-fixture"), "clipboard receipt");
    var cancelReady = Signal();
    var cancelClip = pa.ClipboardOnce(target.Fingerprint, "127.0.0.1:0", null,
        address => cancelReady.TrySetResult(address), _ => false);
    await cancelReady.Task.WaitAsync(TimeSpan.FromSeconds(10));
    pa.CancelClipboard();
    await Failed(cancelClip);
    Console.WriteLine("Desktop: private clipboard pipe, apply receipt and cancellation passed");
    async Task Control()
    {
        var host = new InputSession(pb, true);
        var guest = new InputSession(pa, false);
        var ready = Signal();
        var connected = Signal();
        var withdrawn = Signal();
        var rejected = Signal();
        var active = Signal();
        var receivedText = Signal();
        var moved = Signal();
        var entry = Signal();
        var mapped = Signal();
        MonitorSample[] desktop = [new(-1080,0,1080,1920,1350,2400,1.25,rotation:90)];
        var returned = Signal();
        var server = host.Run("127.0.0.1:0", a.Fingerprint, e =>
        {
            if (e.Event == "listening") ready.TrySetResult(e.Address);
            if (e.Phase == "pending") host.Decide(e.Serial is 1 or 3);
            if (e.Event != "input") return;
            if (e.Input.TryGetProperty("Text", out var text)) receivedText.TrySetResult(text.GetString()!);
            if (e.Input.TryGetProperty("Move", out var point))
            {
                if (!entry.TrySetResult(point.GetProperty("y").ToString()))
                    moved.TrySetResult(point.GetProperty("x").ToString());
            }
        },desktop);
        var endpoint = await ready.Task;
        var client = guest.Run(endpoint, b.Fingerprint, e =>
        {
            if (e.Event == "screens" && e.Screens?.Single().rotation == 90)
            {
                // Keep all three operations in one event callback so no
                // replies can be processed between the writes.
                var route = new ScreenRoute(e.Revision,0,0,"left",8,10,50);
                guest.Map(route with { side = "right" });
                guest.DisableEdge();
                guest.Map(route);
                connected.TrySetResult(e.Revision);
            }
            if (e.Event == "mapped") Check(e.Request == 3, "ignored obsolete layout replies");
            if (e.Event == "mapped" && e.Side == "left" && e.Entry is [_,768])
            {
                // Same UI turn, before the helper can dispatch pending.
                guest.Request();
                guest.Take();
                Check(!guest.Sending, "withdraw immediately");
                mapped.TrySetResult("");
            }
            if (e.Phase == "local" && e.Serial == 1) withdrawn.TrySetResult("");
            if (e.Phase == "local" && e.Serial == 2) rejected.TrySetResult("");
            if (e.Phase == "remote" && e.Serial != 3) throw new InvalidDataException("Late grant");
            if (e.Phase == "remote") active.TrySetResult("");
            if (e.Phase == "local" && e.Serial == 3) returned.TrySetResult("");
        },desktop);
        await connected.Task;
        await mapped.Task;
        await withdrawn.Task;
        guest.Send("premature");
        guest.Request();
        await rejected.Task;
        guest.Border("left",3210,32768);
        await active.Task;
        Check(await entry.Task == "26215","authorized rotated landing");
        try { guest.Send("bad\ntake"); throw new Exception("accepted multiline input"); }
        catch (ArgumentException) { }
        guest.Send("协作 🦀");
        guest.Move(3210, 17);
        Check(await receivedText.Task == "协作 🦀" && await moved.Task == "65474", "input text and pointer");
        host.Take();
        await returned.Task;
        Check(!guest.Sending && host.Phase == "local", "local control");
        host.End();
        try { await Task.WhenAll(server, client); }
        catch (IOException) { } // Stopping either pipe also closes the opposite connection.
        using var released = new UdpClient(IPEndPoint.Parse(endpoint));
    }
    await Control().WaitAsync(TimeSpan.FromSeconds(20));
    Console.WriteLine("Desktop: screen exchange, rotated edge, explicit input consent, pointer, text, take back and port release passed");
    int[]? landing=null;
    await pa.Run(e=> {
        if(e.Event!="layout") return;
        Check(e.Usable is [8,92] && e.LayoutCaption().Contains("可交接"), "usable range");
        landing=e.Entry;
    },"layout",b.Fingerprint,
        """{"source":{"width":1440,"height":900,"scale":2},"side":"right","dead":8,"position":50}""");
    Check(landing is [0,450],"display layout");
    var autoAddress = Signal();
    var autoReady = Signal();
    var autoApplied = Signal();
    var autoReceipt = Signal();
    var receiver = new TextSync(pb, a.Fingerprint, true, true);
    var sender = new TextSync(pa, b.Fingerprint, false, true);
    var incoming = receiver.Run("127.0.0.1:0", text => autoApplied.TrySetResult(text), ev => {
        if (ev.Event == "listening") autoAddress.TrySetResult(ev.Address);
    });
    var outgoing = sender.Run(await autoAddress.Task.WaitAsync(TimeSpan.FromSeconds(8)), _ => false, ev => {
        if (ev.Event == "sync_ready") autoReady.TrySetResult("");
        if (ev.Event == "sync_receipt" && ev.Applied) autoReceipt.TrySetResult("");
    });
    await autoReady.Task.WaitAsync(TimeSpan.FromSeconds(8));
    sender.Changed("synthetic text");
    Check(await autoApplied.Task.WaitAsync(TimeSpan.FromSeconds(8)) == "synthetic text", "auto sync");
    await autoReceipt.Task.WaitAsync(TimeSpan.FromSeconds(8));
    receiver.Stop();
    sender.Stop();
    try { await Task.WhenAll(incoming, outgoing); } catch (IOException) { }
    Check(!receiver.Ready && !sender.Ready, "sync cleanup");
    Console.WriteLine("Desktop: temporary text sync and shutdown passed");
    await b.Forget(a.Fingerprint);
    var revoked = new Draft(path, "revoked.bin");
    var skipped = new Draft(path, "skipped.bin");
    int attempted = 0;
    await a.Send(addr, target, [revoked, skipped], (_, e) => { if (e?.Event == "identity") attempted++; });
    Check(attempted == 1 && !skipped.Saved && a.Restore(target.Fingerprint).Count == 2,
        "stop the batch on loss of trust and retain unconfirmed files");
    Check(!revoked.Saved && b.Trusted.Count == 0 && !File.Exists(Path.Combine(sb.Inbox, revoked.Filename)), "revoke");
    await pb.DisposeAsync();
    await Failed(listen);
    using var port = new UdpClient(IPEndPoint.Parse(addr));
    Console.WriteLine("Desktop: pairing, queue, conflict, receipts, retry, restart, cancel, revoke and shutdown passed");
}
finally { temp.Delete(true); }
