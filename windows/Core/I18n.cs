using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace CrossDevice;

public static class I18n
{
    private static readonly Dictionary<string, Dictionary<string,string>> Messages = ReadMessages();
    public static readonly string[] Choices = ["system", "zh-CN", "en-US", "qps-ploc"];
    public static IEnumerable<string> Keys => Messages.Keys;
    public static string Choice { get; private set; } = "system";
    public static string Language => Choice == "system"
        ? (CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "zh" ? "zh-CN" : "en-US") : Choice;
    public static CultureInfo Culture => CultureInfo.GetCultureInfo(Language == "zh-CN" ? "zh-CN" : "en-US");

    private static Dictionary<string, Dictionary<string,string>> ReadMessages()
    {
        using var stream = typeof(I18n).Assembly.GetManifestResourceStream("CrossDevice.messages.json");
        return JsonSerializer.Deserialize<Dictionary<string, Dictionary<string,string>>>(stream!)!;
    }

    public static void Load(string profile)
    {
        var file = Path.Combine(profile, "language.txt");
        string? saved = null;
        try
        {
            if (File.Exists(file) && new FileInfo(file).Length < 32)
                saved = File.ReadAllText(file).Trim();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        Choice = Choices.Contains(saved) ? saved! : "system";
    }

    public static void Save(string profile, string choice)
    {
        if (!Choices.Contains(choice)) throw new ArgumentOutOfRangeException(nameof(choice));
        Directory.CreateDirectory(profile);
        var temp = Path.Combine(profile, Path.GetRandomFileName());
        try
        {
            using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write))
                stream.Write(Encoding.ASCII.GetBytes(choice + "\n"));
            File.Move(temp, Path.Combine(profile, "language.txt"), true);
            Choice = choice;
        }
        finally { File.Delete(temp); }
    }

    public static string Name(string choice) => choice switch
    {
        "en-US" => Messages["language.english"][choice],
        "zh-CN" => Messages["language.chinese"][choice],
        "qps-ploc" => T("language.test"),
        _ => T("language.system")
    };

    // Do not display private paths or raw helper errors in alerts and history.
    public static string Advice(string reason)
    {
        var detail = reason.ToLowerInvariant();
        if (detail.Contains("already exists")) return T("ui.a_file_already_exists_retry_with");
        if (detail.Contains("source changed")) return T("ui.source_changed_check_the_file_before");
        if (detail.Contains("missing saved receipt")) return T("ui.no_receipt_check_the_inbox_then");
        if (detail.Contains("permission") || detail.Contains("access to the path"))
            return T("ui.cannot_access_this_file_or_folder");
        if (detail.Contains("disk space") || detail.Contains("space left"))
            return T("ui.not_enough_disk_space_free_space");
        if (detail.Contains("address already in use")) return T("ui.port_in_use_choose_another_port");
        if (detail.Contains("denied") || detail.Contains("revoked")) return T("ui.authorization_lost_check_pairing_on_both");
        if (detail.Contains("timed out") || detail.Contains("connection lost") || detail.Contains("elapsed"))
            return T("cli.disconnected");
        if (detail.Contains("4 gib")) return T("cli.too_large");
        if (detail.Contains("invalid")) return T("cli.invalid");
        // Keep an existing, trusted static translation intact.
        return Keys.Any(key => T(key) == reason) ? reason : T("ui.could_not_finish_check_the_device");
    }

    public static string T(string key, params string[] values)
    {
        if (!Messages.TryGetValue(key, out var pair)) return key;
        string template = pair.GetValueOrDefault(Language) ?? pair["en-US"];
        if (Language == "qps-ploc")
        {
            var core = template.Trim();
            if (core.Length > 0)
                template = template.Replace(core, "⟦" + Regex.Replace(core, "[aeiou]", "$0$0") + "⟧");
        }
        return values.Length == 0 ? template : string.Format(Culture, template, values);
    }
}
