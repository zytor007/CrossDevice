using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text;
using System.Text.Json;

namespace CrossDevice;

public record PeerEvent(string Event, string Fingerprint = "", string Name = "",
    string Address = "", string Code = "", string Path = "", long Bytes = 0,
    long Total = 0, string Message = "");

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

    public void Stop(string slot)
    {
        if (!running.TryGetValue(slot, out var p)) return;
        try { p.StandardInput.Close(); }
        catch (Exception e) when (e is IOException or InvalidOperationException) { }
    }

    public async Task Run(Action<PeerEvent> publish, string operation, params string[] args)
    {
        ObjectDisposedException.ThrowIf(closed, this);
        var slot = operation == "pair-listen" ? "pair" : operation;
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
