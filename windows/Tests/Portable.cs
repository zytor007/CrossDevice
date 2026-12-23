using System.IO.Compression;
using System.Security.Cryptography;

namespace CrossDevice;

// Never use the installed desktop or its profile. Only run explicitly verified test builds.
internal static class Portable
{
    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidDataException(message);
    }

    private static void Extract(string archive, string digest, string directory)
    {
        using var file = File.OpenRead(archive);
        Require(Convert.ToHexString(SHA256.HashData(file)).Equals(digest, StringComparison.OrdinalIgnoreCase),
            "Desktop ZIP checksum mismatch");
        file.Position = 0;
        using var zip = new ZipArchive(file, ZipArchiveMode.Read);
        string[] names = ["CrossDevice.exe", "cd-peer.exe"];
        Require(zip.Entries.Count == names.Length && names.All(name => zip.GetEntry(name) is { Length: > 0 }),
            "Expected exactly the two desktop executables");
        Directory.CreateDirectory(directory);
        foreach (var name in names) zip.GetEntry(name)!.ExtractToFile(Path.Combine(directory, name));
    }

    public static async Task Run(string[] args)
    {
        var temp = Directory.CreateTempSubdirectory("CrossDevice-portable-");
        try
        {
            var root = temp.FullName;
            var old = Path.Combine(root, "before");
            var next = Path.Combine(root, "after");
            if (args is ["--upgrade-helpers", var first, var second])
            {
                Directory.CreateDirectory(old);
                Directory.CreateDirectory(next);
                File.Copy(first, Path.Combine(old, "cd-peer.exe"));
                File.Copy(second, Path.Combine(next, "cd-peer.exe"));
            }
            else if (args is [var mode, var oldZip, var oldHash, var newZip, var newHash])
            {
                Extract(oldZip, oldHash, old);
                Extract(newZip, newHash, next);
                Require(!oldHash.Equals(newHash, StringComparison.OrdinalIgnoreCase), "Identical ZIPs");
                if (mode == "--check-archives")
                {
                    Console.WriteLine("Both ZIPs verified and extracted. No Windows executable launched.");
                    return;
                }
                if (mode != "--portable" || !OperatingSystem.IsWindows())
                    throw new PlatformNotSupportedException("--portable requires Windows");
            }
            else throw new ArgumentException("Provide two helpers or two ZIP paths with their SHA-256 values");

            var install = Path.Combine(root, "便携 工作台");
            var profile = Path.Combine(root, "设备 A");
            var opposite = Path.Combine(root, "设备 B");
            var metadata = Path.Combine(profile, "desktop.json");
            var inbox = Directory.CreateDirectory(Path.Combine(root, "收件箱")).FullName;
            var marker = Path.Combine(inbox, "保留.txt");
            File.WriteAllText(marker, "fixture");
            string? local = null, remote = null;
            void Verify()
            {
                I18n.Load(profile);
                var prefs = Preferences.Load(metadata);
                Require(I18n.Choice == "en-US" && prefs.Inbox == inbox && File.ReadAllText(marker) == "fixture" &&
                    prefs.Devices[remote!].Alias == "工作站" && prefs.History.Single().Filename == "保留.txt" &&
                    prefs.History.Single().Saved, "Lost language, inbox, alias or activity");
            }

            foreach (var source in new[] { old, next, old, next })
            {
                Directory.CreateDirectory(install);
                foreach (var file in Directory.GetFiles(source))
                    File.Copy(file, Path.Combine(install, Path.GetFileName(file)));
                var binary = Path.Combine(install, "cd-peer.exe");
                {
                    await using var pa = new Peer(binary, profile, "A");
                    await using var pb = new Peer(binary, opposite, "B");
                    var prefs = Preferences.Load(metadata);
                    var a = new Workspace(pa, prefs);
                    var b = new Workspace(pb, new());
                    await Task.WhenAll(a.Refresh(), b.Refresh());
                    if (local == null)
                    {
                        (local, remote) = (a.Fingerprint, b.Fingerprint);
                        Require(local != remote, "Expected two different identities");
                        var (wait, connect) = await ConfirmPair(pa, pb, a, b, false)
                            .WaitAsync(TimeSpan.FromSeconds(30));
                        await Task.WhenAll(wait, connect).WaitAsync(TimeSpan.FromSeconds(30));
                        prefs.Devices[remote] = a.Trusted.Single() with { Alias = "工作站" };
                        prefs.Inbox = inbox;
                        prefs.Record(new(marker, Path.GetFileName(marker), remote, true, true, "saved", DateTimeOffset.Now));
                        I18n.Save(profile, "en-US");
                    }
                    else
                    {
                        Verify();
                        Require(local == a.Fingerprint && remote == b.Fingerprint &&
                            a.Trusted.Single().Fingerprint == remote && b.Trusted.Single().Fingerprint == local,
                            "Identity or trust changed");
                    }
                    prefs.Save(metadata);
                }
                // All helper processes must have exited before the whole directory can be removed.
                Directory.Delete(install, true);
                Verify();
            }
            Console.WriteLine("Isolated install, upgrade, rollback, reinstall and removal passed with the current C# settings writer. WPF is tested separately.");
        }
        finally { temp.Delete(true); }
    }

    internal static async Task<(Task Wait, Task Connect)> ConfirmPair(
        Peer pa, Peer pb, Workspace a, Workspace b, bool reject)
    {
        var ready = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        var x = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        var y = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        var wait = b.Pair(true, "127.0.0.1:0", e =>
        {
            if (e.Event == "listening") ready.TrySetResult(e.Address);
            if (e.Event == "compare") y.TrySetResult(e.Code);
        });
        var connect = a.Pair(false, await ready.Task, e =>
        {
            if (e.Event == "compare") x.TrySetResult(e.Code);
        });
        Require(await x.Task == await y.Task && Peer.SixDigits(await x.Task), "Pairing comparison failed");
        pb.Confirm(await x.Task);
        pa.Confirm(reject ? ((int.Parse(await y.Task) + 1) % 1000000).ToString("D6") : await y.Task);
        return (wait, connect);
    }
}
