using System.IO;
using System.Windows;
using System.Windows.Controls;

namespace CrossDevice;

public partial class MainWindow
{
    private NearbyDevice[] sightings = [];
    private readonly Dictionary<string, string> publications = [];
    private bool browsing;
    private bool manualRoute
    {
        get => RestoreRoute.Visibility == Visibility.Visible;
        set => RestoreRoute.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
    }

    private void RestoreAddress(object sender, RoutedEventArgs e)
    {
        if (!desk.Sending) SuggestDestination(Recipient.SelectedItem as Device);
    }

    private void SuggestDestination(Device? d)
    {
        Destination.Text = NearbyDevice.Suggest(sightings, d);
        manualRoute = false;
    }

    private void RefreshRoutes(Device? d)
    {
        if (InboxRoutes.ContextMenu is { } menu) menu.IsOpen = false;
        InboxRoutes.ContextMenu = null;
        var options = NearbyDevice.Inboxes(sightings, d?.Fingerprint);
        InboxRoutes.Visibility = options.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        InboxRoutes.Content = $"附近收件地址 · {options.Length}";
    }

    private void PickRoute(object sender, RoutedEventArgs e)
    {
        if (Recipient.SelectedItem is not Device d) return;
        var menu = new ContextMenu { PlacementTarget = InboxRoutes, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        foreach (var route in NearbyDevice.Inboxes(sightings, d.Fingerprint))
        {
            var item = new MenuItem { Header = route, IsChecked = Destination.Text == route };
            item.Click += (_, _) =>
            {
                if (desk.Sending || Recipient.SelectedItem as Device != d ||
                    !NearbyDevice.Inboxes(sightings, d.Fingerprint).Contains(route)) return;
                Destination.Text = route;
                manualRoute = true;
            };
            menu.Items.Add(item);
        }
        InboxRoutes.ContextMenu = menu;
        menu.IsOpen = true;
    }

    private void Publish(string kind, string address = "off")
    {
        publications[kind] = address;
        peer.DiscoveryCommand($"{kind} {address}");
    }

    private void DiscoveryToggle(object sender, RoutedEventArgs e)
    {
        settings.Discovery = Scan.IsChecked == true;
        Save();
        Discover();
    }

    private void RefreshNearby(object sender, RoutedEventArgs e) => Discover();

    private async void Discover()
    {
        Scan.IsChecked = settings.Discovery;
        Rescan.IsEnabled = settings.Discovery;
        if (!settings.Discovery)
        {
            ShowNearby([]);
            peer.Stop("discover");
            return;
        }
        if (browsing) { peer.DiscoveryCommand("refresh"); return; }
        browsing = true;
        try
        {
            await peer.Run(e =>
            {
                if (!settings.Discovery || closing) return;
                if (e.Event == "identity")
                    foreach (var (kind, value) in publications) peer.DiscoveryCommand($"{kind} {value}");
                if (e.Event == "nearby") ShowNearby(e.Devices ?? []);
            }, "discover");
        }
        catch (Exception ex) { if (settings.Discovery) Notice.Text = $"搜索不可用，可手动连接。{ex.Message}"; }
        finally
        {
            browsing = false;
            ShowNearby([]);
            if (settings.Discovery && !closing) ScanHint.Text = "发现已停止，可刷新重试。";
        }
    }

    private void UpdateSuggestion()
    {
        if (!closing && !manualRoute && !desk.Sending && !Destination.IsKeyboardFocusWithin)
            SuggestDestination(Recipient.SelectedItem as Device);
    }

    private void ShowNearby(NearbyDevice[] items)
    {
        var target = Recipient.SelectedItem as Device;
        sightings = items;
        UpdateSuggestion();
        RefreshRoutes(target);
        NearbyRows.Children.Clear();
        ScanHint.Text = !settings.Discovery ? "开启后在等待配对和收件时广播本机名称及平台。" :
            items.Length == 0 ? "未发现在线服务，可手动输入地址。" : "局域网广播仅用于查找地址，连接时会验证身份。";
        foreach (var item in items.Take(12))
        {
            var device = desk.Trusted.FirstOrDefault(d => d.Fingerprint == item.Fingerprint);
            var label = $"{item.Name}   ·   {item.Platform}   ·   {(device == null ? "未配对" : "已配对")}";
            var button = new Button { Content = label + (item.Service == "pair" ? "   填入配对地址" :
                device == null ? "   收件在线" : "   发送文件"), ToolTip = string.Join("   ",item.Addresses),
                IsEnabled = item.Service == "pair" || device != null, Margin = new Thickness(0,6,0,0) };
            button.Click += (_, _) =>
            {
                if (!sightings.Contains(item)) return;
                if (item.Service == "pair") Target.Text = item.Address;
                else if (!desk.Sending && Recipient.Items.OfType<Device>().FirstOrDefault(d => d.Fingerprint == item.Fingerprint) is { } selected)
                {
                    if (files.Any(f => !f.Saved) && selected != Recipient.SelectedItem as Device)
                    {
                        Notice.Text = "请先处理当前设备的发送队列。";
                        return;
                    }
                    Recipient.SelectedItem = selected;
                    UpdateSuggestion();
                    Nav.SelectedIndex = 1;
                }
            };
            NearbyRows.Children.Add(button);
        }
        ShowPresence();
    }

    private void ShowPresence()
    {
        if (Devices.SelectedItem is not Device device) return;
        var state = sightings.Any(x => x.Service == "files" && x.Fingerprint == device.Fingerprint)
            ? "收件在线" : "未发现收件服务";
        var recent = settings.History.FirstOrDefault(x => x.Fingerprint == device.Fingerprint);
        Fingerprint.Text = device.Name + (settings.Discovery ? "   ·   " + state : "") +
            (recent == null ? "" : $"   ·   最近活动 {recent.Time.LocalDateTime:MM/dd HH:mm}") + "\n" + device.Fingerprint;
    }
}
