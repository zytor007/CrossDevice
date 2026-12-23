using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace CrossDevice;

public partial class MainWindow
{
    private void CapturePage(string path)
    {
        // Only render the visible client of this temporary, unpaired workspace.
        // Never capture the desktop, other windows, or an actual host/address.
        if (!IsVisible || desk.Trusted.Count != 0 || Code.Text.Length != 0 ||
            Nav.SelectedIndex is not (0 or 3) || Notice.Text.Length != 0)
            throw new InvalidOperationException("Unexpected contents for test capture");
        var (name, address) = (MyName.Text, Ip.Text);
        try
        {
            MyName.Text = "Studio A";
            Ip.Text = "192.0.2.10";
            UpdateLayout();
            var client = (FrameworkElement)Content;
            var dpi = VisualTreeHelper.GetDpi(client);
            var image = new RenderTargetBitmap((int)Math.Ceiling(client.ActualWidth * dpi.DpiScaleX),
                (int)Math.Ceiling(client.ActualHeight * dpi.DpiScaleY), dpi.PixelsPerInchX, dpi.PixelsPerInchY,
                PixelFormats.Pbgra32);
            image.Render(client);
            var encoder = new PngBitmapEncoder();
            encoder.Frames.Add(BitmapFrame.Create(image));
            using var file = new FileStream(path, FileMode.CreateNew, FileAccess.Write);
            encoder.Save(file);
        }
        finally { (MyName.Text, Ip.Text) = (name, address); }
    }

    internal async Task<string> SmokeTest(bool interactivePickers, bool exitFromTray, string? snapshots)
    {
        await started.Task;
        var initial = I18n.Choice;
        var identity = desk.Fingerprint;
        var profile = Path.GetDirectoryName(metadata)!;
        settings.History.Clear();
        var timestamp = new DateTimeOffset(2026, 12, 19, 12, 34, 56, TimeSpan.Zero);
        settings.Record(new("", "A-报告.txt", "fixture-a", false, true, "✓", timestamp));
        settings.Record(new("", "B-résumé.txt", "fixture-b", true, true, "✓", timestamp));
        History.Items.Refresh();
        foreach (var tag in I18n.Choices.Skip(1).Append(initial))
        {
            LanguagePicker.SelectedIndex = Array.IndexOf(I18n.Choices, tag);
            if (I18n.Choice != tag || File.ReadAllText(Path.Combine(profile, "language.txt")).Trim() != tag ||
                desk.Fingerprint != identity)
                throw new InvalidOperationException("Profile language did not round-trip");
            foreach (var width in new[] { 800, 1180 })
            {
                Width = width;
                for (var i = 0; i < Nav.Items.Count; i++)
                {
                    Nav.SelectedIndex = i;
                    if (i == 3)
                    {
                        foreach (var direction in new[] { 1, 2 })
                        {
                            HistoryFilter.SelectedIndex = direction;
                            if (History.Items.Count != 1 || History.Items[0] is not Transfer row ||
                                row.Incoming != (direction == 2))
                                throw new InvalidOperationException("History direction filter failed");
                        }
                        HistoryFilter.SelectedIndex = 0;
                        HistorySearch.Text = "résumé";
                        if (History.Items.Count != 1 || History.Items[0] is not Transfer { Incoming: true })
                            throw new InvalidOperationException("History search failed");
                        HistorySearch.Clear();
                    }
                    UpdateLayout();
                    if (snapshots != null && tag != "system" && i is 0 or 3)
                    {
                        await Dispatcher.Yield(DispatcherPriority.ApplicationIdle);
                        if (Math.Abs(ActualWidth - width) > 1)
                            throw new InvalidOperationException("Unexpected window width");
                        var page = i == 0 ? "devices" : "history";
                        CapturePage(Path.Combine(snapshots, $"{tag}-{width}-{page}.png"));
                    }
                    if (!Pages.Children[i].IsVisible || Pages.ActualWidth <= 0)
                        throw new InvalidOperationException("Page not visible");
                }
                if (Nav.Items[0] is not System.Windows.Controls.ListBoxItem firstItem ||
                    !Equals(firstItem.Content, I18n.T("ui.devices")) ||
                    !Equals(TrayMode.Content, I18n.T("ui.keep_transfers_running_in_the_tray")))
                    throw new InvalidOperationException("Translated navigation or settings missing");
            }
        }
        if (string.IsNullOrEmpty(desk.Fingerprint)) throw new InvalidOperationException("Missing identity");
        var dpi = System.Windows.Media.VisualTreeHelper.GetDpi(this);
        if (!(dpi.DpiScaleX > 0 && dpi.DpiScaleY > 0) || MonitorList.Items.Count == 0)
            throw new InvalidOperationException("No usable display or DPI");
        if (displays.Any(s => s.scale <= 0 || s.width <= 0 || s.height <= 0 ||
            Math.Abs(s.pixels_w / s.scale - s.width) > 0.51 || Math.Abs(s.pixels_h / s.scale - s.height) > 0.51))
            throw new InvalidOperationException("DPI and logical monitor bounds disagree");

        var first = new Device("fixture-a", "A", Address: "192.0.2.10:49181");
        var second = new Device("fixture-b", "B", Address: "192.0.2.11:49181");
        UpdateRecipients([first, second], second.Fingerprint);
        Destination.Text = "[fe80::5%3]:49181";
        UpdateRecipients([first, second with { Alias = "备注" }], second.Fingerprint);
        if (!manualRoute || Destination.Text != "[fe80::5%3]:49181") throw new InvalidOperationException("Manual address lost");
        UpdateRecipients([first], first.Fingerprint);
        if (manualRoute || Destination.Text != first.Address) throw new InvalidOperationException("Address crossed recipients");
        var route = new NearbyDevice("1", "A", "Linux", "files", first.Fingerprint, "192.0.2.17:49190", ["192.0.2.17:49190"]);
        ShowNearby([route]);
        if (Destination.Text != route.Address || manualRoute) throw new InvalidOperationException("New suggestion missed");
        Destination.Text = "[fe80::5%3]:49181";
        ShowNearby([]);
        ShowNearby([route]);
        if (Destination.Text != "[fe80::5%3]:49181") throw new InvalidOperationException("Suggestion overwrote manual choice");
        ShowNearby([]);
        RefreshDevices();

        var root = Directory.CreateDirectory(Path.ChangeExtension(metadata, "test-data")).FullName;
        settings.Inbox = Directory.CreateDirectory(Path.Combine(root, "收件箱")).FullName;
        var picker = FilePicker();
        var folder = FolderPicker();
        if (!picker.Multiselect || folder.Multiselect) throw new InvalidOperationException("Picker options");
        if (interactivePickers)
        {
            var samples = new[] { "测试 A.txt", "测试 B.txt" }.Select(n => Path.Combine(root, n)).ToArray();
            foreach (var file in samples) File.WriteAllText(file, "CrossDevice");
            picker.InitialDirectory = folder.InitialDirectory = root;
            picker.Title = "请选择 测试 A.txt 和 测试 B.txt";
            folder.Title = "请选择测试目录中的 收件箱";
            if (picker.ShowDialog(this) != true || !samples.ToHashSet().SetEquals(picker.FileNames) ||
                folder.ShowDialog(this) != true || folder.FolderName != settings.Inbox)
                throw new InvalidOperationException("Picker selection did not match the test files or inbox");
            AddFiles(picker.FileNames);
            if (files.Count != 2) throw new InvalidOperationException("Picker queue");
        }

        // Use the production inbox and closing handlers, restricted to a temporary loopback profile.
        var ready = new TaskCompletionSource<IPEndPoint>(TaskCreationOptions.RunContinuationsAsynchronously);
        var receiver = ReceiveInbox("127.0.0.1:0", address => ready.TrySetResult(address));
        if (await Task.WhenAny(ready.Task, receiver) == receiver)
            throw new InvalidOperationException("Inbox exited early. " + InboxState.Text);
        var endpoint = await ready.Task;
        TrayMode.IsChecked = true;
        foreach (var tag in I18n.Choices.Skip(1).Append(initial))
        {
            LanguagePicker.SelectedIndex = Array.IndexOf(I18n.Choices, tag);
            if (tray?.ContextMenuStrip is not { } currentMenu ||
                currentMenu.Items.Count != 4 ||
                currentMenu.Items[0].Text != I18n.T("ui.show_workspace") ||
                currentMenu.Items[3].Text != I18n.T("ui.quit_crossdevice") ||
                receiver.IsCompleted || !receiving)
                throw new InvalidOperationException("Tray language change interrupted reception or lost a menu item");
        }
        if (tray is not { Visible: true, ContextMenuStrip: { } menu })
            throw new InvalidOperationException("Tray creation failed. " + Notice.Text);
        Close();
        if (IsVisible || receiver.IsCompleted || !receiving || closing)
            throw new InvalidOperationException("Closing to tray did not preserve the inbox");
        menu.Items[0].PerformClick();
        if (!IsVisible || receiver.IsCompleted) throw new InvalidOperationException("Tray restore failed");

        var closed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        Closed += (_, _) => closed.TrySetResult();
        if (exitFromTray) menu.Items[menu.Items.Count - 1].PerformClick();
        else
        {
            TrayMode.IsChecked = false;
            Close();
        }
        await closed.Task;
        await receiver;
        if (!stopped || tray != null || receiving) throw new InvalidOperationException("Shutdown incomplete");
        using var socket = new UdpClient();
        socket.ExclusiveAddressUse = true;
        socket.Client.Bind(endpoint);
        return desk.Fingerprint;
    }
}
