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
        InboxRoutes.Content = I18n.T("ui.nearby_addresses", $"{options.Length}");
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
        catch (Exception ex) { if (settings.Discovery) Notice.Text = I18n.T("ui.discovery_unavailable_connect_manually", $"{I18n.Advice(ex.Message)}"); }
        finally
        {
            browsing = false;
            ShowNearby([]);
            if (settings.Discovery && !closing) ScanHint.Text = I18n.T("ui.discovery_stopped_refresh_to_retry");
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
        ScanHint.Text = !settings.Discovery ? I18n.T("ui.when_enabled_share_name_and_os") :
            items.Length == 0 ? I18n.T("ui.no_active_services_found_enter_an") : I18n.T("ui.broadcast_finds_addresses_identity_is_verified");
        foreach (var item in items.Take(12))
        {
            var device = desk.Trusted.FirstOrDefault(d => d.Fingerprint == item.Fingerprint);
            var label = $"{item.Name}   ·   {item.Platform}   ·   {(device == null ? I18n.T("ui.unpaired") : I18n.T("ui.paired"))}";
            var button = new Button { Content = label + (item.Service == "pair" ? I18n.T("ui.use_pairing_address_2") :
                device == null ? I18n.T("ui.inbox_online_3") : I18n.T("ui.send_files_3")), ToolTip = string.Join("   ",item.Addresses),
                IsEnabled = item.Service == "pair" || device != null, Margin = new Thickness(0,6,0,0) };
            button.Click += (_, _) =>
            {
                if (!sightings.Contains(item)) return;
                if (item.Service == "pair") Target.Text = item.Address;
                else if (!desk.Sending && Recipient.Items.OfType<Device>().FirstOrDefault(d => d.Fingerprint == item.Fingerprint) is { } selected)
                {
                    if (files.Any(f => !f.Saved) && selected != Recipient.SelectedItem as Device)
                    {
                        Notice.Text = I18n.T("ui.finish_the_current_queue_first_2");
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
            ? I18n.T("ui.inbox_online") : I18n.T("ui.inbox_not_detected");
        var recent = settings.History.FirstOrDefault(x => x.Fingerprint == device.Fingerprint);
        Fingerprint.Text = device.Name + (settings.Discovery ? "   ·   " + state : "") +
            (recent == null ? "" : I18n.T("ui.last_active_2", $"{recent.Time.LocalDateTime:MM/dd HH:mm}")) + "\n" + device.Fingerprint;
    }
}
