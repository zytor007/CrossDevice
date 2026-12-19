using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;

namespace CrossDevice;

public partial class MainWindow : Window
{
    private readonly Peer peer;
    private readonly Workspace desk;
    private readonly Preferences settings;
    private readonly string metadata;
    private readonly ObservableCollection<Draft> files = [];
    private readonly TaskCompletionSource started = new();
    private bool receiving, stopping, pairing, closing, stopped;
    private string[] addresses = [];
    private string? pairBind, inboxBind;

    public MainWindow(string profile)
    {
        I18n.Load(profile);
        InitializeComponent();
        ApplyLanguage();
        metadata = Path.Combine(profile, "desktop.json");
        settings = Preferences.Load(metadata);
        if (settings.Inbox == "")
            settings.Inbox = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
                "Downloads", "CrossDevice");
        peer = new Peer(Path.Combine(AppContext.BaseDirectory, "cd-peer.exe"), profile, Environment.MachineName);
        desk = new Workspace(peer, settings);
        Destination.TextChanged += (_, _) => manualRoute = true;
        Destination.LostKeyboardFocus += (_, _) => UpdateSuggestion();
        Queue.ItemsSource = files;
        files.CollectionChanged += async (_, change) =>
        {
            ShowRecovery();
            ShowBatch();
            if (change.NewItems == null) return;
            foreach (Draft item in change.NewItems) await item.ReadSize();
            if (!closing && !desk.Sending) ShowBatch();
        };
        History.ItemsSource = settings.History;
        Folder.Text = settings.Inbox;
        Retry.IsEnabled = OfferedName.IsEnabled = false;
    }

    private bool applyingLanguage;

    private void ApplyLanguage()
    {
        applyingLanguage = true;
        try
        {
            foreach (var key in I18n.Keys) Resources[key] = I18n.T(key);
            Language = System.Windows.Markup.XmlLanguage.GetLanguage(I18n.Culture.Name);
            LanguagePicker.ItemsSource = I18n.Choices.Select(I18n.Name).ToArray();
            LanguagePicker.SelectedIndex = Array.IndexOf(I18n.Choices, I18n.Choice);
        }
        finally { applyingLanguage = false; }
    }

    private void ChangeLanguage(object sender, SelectionChangedEventArgs e)
    {
        if (applyingLanguage || LanguagePicker.SelectedIndex < 0 || !IsLoaded) return;
        try
        {
            I18n.Save(Path.GetDirectoryName(metadata)!, I18n.Choices[LanguagePicker.SelectedIndex]);
            ApplyLanguage();
            RemoveTray();
            RefreshTray(this, new RoutedEventArgs());
            LocalAddresses();
            if (!desk.Sending) ShowBatch();
            History.Items.Refresh();
            Queue.Items.Refresh();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            ApplyLanguage();
            Notice.Text = I18n.T("language.write_failed");
        }
    }

    private void AddressesChanged(object? sender, EventArgs e) => Dispatcher.InvokeAsync(() =>
    {
        if (!closing) LocalAddresses();
    });

    private void LocalAddresses()
    {
        try
        {
            addresses = NetworkInterface.GetAllNetworkInterfaces()
                .Where(n => n.OperationalStatus == OperationalStatus.Up && n.NetworkInterfaceType != NetworkInterfaceType.Loopback)
                .SelectMany(n => n.GetIPProperties().UnicastAddresses).Select(a => a.Address)
                .Where(a => a.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(a))
                .Select(a => a.ToString()).Distinct().ToArray();
        }
        catch (NetworkInformationException) { addresses = []; }
        Ip.Text = addresses.FirstOrDefault() ?? I18n.T("ui.no_lan_address");
        Ip.ToolTip = string.Join("\n", addresses);
        if (pairBind != null) PairState.Text = I18n.T("ui.waiting_to_pair") + Workspace.ListeningAddress(pairBind, addresses);
        if (inboxBind != null) Listening.Text = Workspace.ListeningAddress(inboxBind, addresses);
    }

    private string LocalEndpoint(string bind)
    {
        LocalAddresses();
        return Workspace.ListeningAddress(bind, addresses);
    }

    private async void Start(object sender, RoutedEventArgs args)
    {
        try
        {
            await desk.Refresh();
            SystemEvents.DisplaySettingsChanged += DisplaysChanged;
            NetworkChange.NetworkAddressChanged += AddressesChanged;
            EnumerateScreens();
            LocalAddresses();
            Identity.Text = $"{desk.Name}\n{desk.Fingerprint}";
            MyName.Text = settings.LocalLabel == "" ? desk.Name : settings.LocalLabel;
            LocalName.Text = settings.LocalLabel;
            Pages.IsEnabled = Nav.IsEnabled = true;
            RefreshDevices();
            Nav.SelectedIndex = desk.Trusted.Count > 0 ? 1 : 0;
            Notice.Text = "";
            Discover();
            started.TrySetResult();
        }
        catch (Exception ex) { Notice.Text = I18n.Advice(ex.Message); started.TrySetException(ex); }
    }

    private void Save()
    {
        History.Items.Refresh();
        try { settings.Save(metadata); }
        catch (Exception ex) { Notice.Text = I18n.T("ui.could_not_save_local_settings") + I18n.Advice(ex.Message); }
    }

    private void Navigate(object sender, SelectionChangedEventArgs args)
    {
        for (var i = 0; i < Pages.Children.Count; i++)
            Pages.Children[i].Visibility = i == Nav.SelectedIndex ? Visibility.Visible : Visibility.Collapsed;
        if (ClipboardPage.Visibility != Visibility.Visible) CancelPermission();
        if (InputPage.Visibility != Visibility.Visible) FinishInput();
        Viewport.ScrollToTop();
    }

    private void RefreshDevices(string? current = null)
    {
        current ??= (Recipient.SelectedItem as Device)?.Fingerprint;
        var list = desk.Trusted.Select(d =>
        {
            var stored = settings.Devices.GetValueOrDefault(d.Fingerprint);
            return stored?.Fingerprint == d.Fingerprint ? stored : d;
        }).ToList();
        Count.Text = list.Count == 0 ? I18n.T("ui.no_paired_devices") : I18n.T("ui.paired_devices", $"{list.Count}");
        if (session == null)
        {
            InputDevices.ItemsSource = list;
            InputDevices.SelectedItem = list.Find(d => d.Fingerprint == current) ?? list.FirstOrDefault();
        }
        ClipDevices.ItemsSource = list;
        ClipDevices.SelectedItem = list.Find(d => d.Fingerprint == current) ?? list.FirstOrDefault();
        UpdateRecipients(list, current);
    }

    private void UpdateRecipients(List<Device> list, string? current)
    {
        var selected = list.Find(d => d.Fingerprint == current) ?? list.FirstOrDefault();
        var keepAddress = manualRoute && selected != null &&
            selected.Fingerprint == (Recipient.SelectedItem as Device)?.Fingerprint;
        var address = Destination.Text;
        Devices.ItemsSource = Recipient.ItemsSource = list;
        Devices.SelectedItem = Recipient.SelectedItem = selected;
        if (keepAddress)
        {
            Destination.Text = address;
            manualRoute = true;
        }
    }

    private void SelectDevice(object sender, SelectionChangedEventArgs e)
    {
        DeviceInfo.Visibility = Devices.SelectedItem == null ? Visibility.Collapsed : Visibility.Visible;
        if (Devices.SelectedItem is not Device d) return;
        ShowPresence();
        Alias.Text = d.Alias;
        Recipient.SelectedItem = d;
    }

    private void SelectRecipient(object sender, SelectionChangedEventArgs e)
    {
        var d = Recipient.SelectedItem as Device;
        SuggestDestination(d);
        RefreshRoutes(d);
        RecipientId.Text = d?.Fingerprint ?? I18n.T("ui.pair_a_device_first");
        ShowRecovery();
    }

    private void ShowRecovery()
    {
        Recovery.Visibility = files.Count == 0 && Recipient.SelectedItem is Device device &&
            settings.Pending.ContainsKey(device.Fingerprint) ? Visibility.Visible : Visibility.Collapsed;
    }

    private void RestoreQueue(object sender, RoutedEventArgs args)
    {
        if (files.Count != 0 || Recipient.SelectedItem is not Device device) return;
        foreach (var draft in desk.Restore(device.Fingerprint)) files.Add(draft);
        Queue.SelectedItem = files.FirstOrDefault();
        SendState.Text = I18n.T("ui.review_before_sending");
    }

    private void DismissQueue(object sender, RoutedEventArgs args)
    {
        if (Recipient.SelectedItem is Device device) settings.Pending.Remove(device.Fingerprint);
        Save();
        ShowRecovery();
    }

    private sealed record Checkpoint(string Label, string Id, string Revision);
    private bool checking;
    private async void LoadCheckpoints(object sender, RoutedEventArgs e) => await Checkpoints(null);
    private async void DiscardCheckpoint(object sender, RoutedEventArgs e)
    {
        if (CheckpointList.SelectedItem is not Checkpoint selected || checking) return;
        if (MessageBox.Show(this, I18n.T("ui.clear_this_progress_cannot_be_recovered", $"{selected.Label}"), I18n.T("ui.clear_checkpoint"),
            MessageBoxButton.YesNo, MessageBoxImage.Warning,MessageBoxResult.No) == MessageBoxResult.Yes)
            await Checkpoints(selected);
    }

    private async Task Checkpoints(Checkpoint? discard)
    {
        if (checking || closing) return;
        checking = true;
        CheckpointList.Items.Clear();
        CheckpointHint.Text = "";
        try
        {
            if (discard != null) await peer.Run(_ => { }, "discard",discard.Id,discard.Revision);
            await peer.Run(ev =>
            {
                if (ev.Event != "partial" || ev.Id.Length != 68 || ev.Revision.Length == 0) return;
                var kind = ev.Id.StartsWith("inc-") ? I18n.T("ui.incoming") : I18n.T("ui.outgoing_record");
                CheckpointList.Items.Add(new Checkpoint($"{kind} · {ev.Id[4..14]} · {ev.Bytes:N0} B",ev.Id,ev.Revision));
            }, "partials");
            if (CheckpointList.Items.Count == 0) CheckpointHint.Text = I18n.T("ui.no_checkpoints");
            else CheckpointList.SelectedIndex = 0;
        }
        catch (Exception) { CheckpointHint.Text = I18n.T("ui.in_use_or_changed_refresh_and"); }
        finally { checking = false; }
    }

    private void SetLabel(object sender, RoutedEventArgs e)
    {
        settings.LocalLabel = LocalName.Text.Trim();
        MyName.Text = settings.LocalLabel == "" ? desk.Name : settings.LocalLabel;
        Notice.Text = I18n.T("ui.local_display_name_updated");
        Save();
    }

    private void Rename(object sender, RoutedEventArgs e)
    {
        if (Devices.SelectedItem is not Device d) return;
        settings.Devices[d.Fingerprint] = d with { Alias = Alias.Text.Trim() };
        RefreshDevices(d.Fingerprint);
        Notice.Text = I18n.T("ui.alias_updated");
        Save();
    }

    private async void Forget(object sender, RoutedEventArgs e)
    {
        if (Devices.SelectedItem is not Device d || pairing) return;
        if (MessageBox.Show(this, I18n.T("ui.revoke_trust_for_pair_again_before", $"{d}", $"{d.Fingerprint}"),
            I18n.T("ui.revoke"), MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        DeviceInfo.IsEnabled = PairForm.IsEnabled = false;
        try
        {
            if (desk.Sending && d == Recipient.SelectedItem as Device) desk.Cancel();
            await desk.Forget(d.Fingerprint);
            RefreshDevices();
            Notice.Text = I18n.T("ui.trust_revoked");
            Save();
        }
        catch (Exception ex) { Notice.Text = I18n.Advice(ex.Message); }
        finally { DeviceInfo.IsEnabled = PairForm.IsEnabled = true; }
    }

    private async void WaitHere(object sender, RoutedEventArgs e) => await Pair(true);
    private async void Connect(object sender, RoutedEventArgs e) => await Pair(false);

    private void ClearCode()
    {
        Code.Text = Digits.Text = "";
        Challenge.Visibility = Visibility.Collapsed;
    }

    private async Task Pair(bool listen)
    {
        if (pairing || desk.Sending) return;
        pairing = true;
        string? current = null;
        PairForm.Visibility = Visibility.Collapsed;
        CancelPair.Visibility = Visibility.Visible;
        CancelPair.IsEnabled = true;
        DeviceInfo.IsEnabled = false;
        PairState.Text = I18n.T("ui.connecting");
        try
        {
            await desk.Pair(listen, listen ? "0.0.0.0:49180" : Target.Text.Trim(), ev =>
            {
                if (ev.Event == "listening")
                {
                    pairBind = ev.Address;
                    LocalAddresses();
                    Publish("pair", ev.Address);
                }
                if (ev.Event == "compare")
                {
                    pairBind = null;
                    Publish("pair");
                    PairState.Text = $"{ev.Name}   ·   {ev.Address}\n{ev.Fingerprint}";
                    Code.Text = ev.Code;
                    Nav.SelectedIndex = 0;
                    Challenge.Visibility = Visibility.Visible;
                    Digits.Focus();
                }
                if (ev.Event == "paired") current = ev.Fingerprint;
            });
            PairState.Text = I18n.T("ui.paired_choose_this_device_under_send");
            RefreshDevices(current);
            Save();
        }
        catch (Exception ex) { PairState.Text = CancelPair.IsEnabled ? I18n.Advice(ex.Message) : I18n.T("ui.pairing_cancelled"); }
        finally
        {
            pairBind = null;
            Publish("pair");
            pairing = false;
            ClearCode();
            PairForm.Visibility = Visibility.Visible;
            CancelPair.Visibility = Visibility.Collapsed;
            DeviceInfo.IsEnabled = true;
        }
    }

    private void CheckCode(object sender, TextChangedEventArgs e) => Approve.IsEnabled = Peer.SixDigits(Digits.Text);
    private void Confirm(object sender, RoutedEventArgs e)
    {
        try { peer.Confirm(Digits.Text); PairState.Text = I18n.T("ui.waiting_for_confirmation"); }
        catch (Exception ex) { PairState.Text = I18n.Advice(ex.Message); }
        ClearCode();
    }

    private void Decline(object sender, RoutedEventArgs e)
    {
        CancelPair.IsEnabled = false;
        ClearCode();
        peer.Stop("pair");
    }

    private static OpenFolderDialog FolderPicker() => new() { Title = I18n.T("ui.inbox_folder") };
    private static OpenFileDialog FilePicker() => new() { Multiselect = true, Title = I18n.T("ui.choose_files_3") };

    private void PickFolder(object sender, RoutedEventArgs e)
    {
        var dialog = FolderPicker();
        if (dialog.ShowDialog(this) != true) return;
        Folder.Text = settings.Inbox = dialog.FolderName;
        Save();
    }

    private void OpenFolder(object sender, RoutedEventArgs e)
    {
        try
        {
            Directory.CreateDirectory(settings.Inbox);
            Process.Start(new ProcessStartInfo(settings.Inbox) { UseShellExecute = true });
        }
        catch (Exception ex) { Notice.Text = I18n.Advice(ex.Message); }
    }

    private static string Progress(PeerEvent ev, ProgressBar bar)
    {
        bar.Value = ev.Total > 0 ? (double)ev.Bytes / ev.Total : 0;
        var rate = ev.Rate > 0 && ev.Eta > 0 ? I18n.T("ui.mib_s_about_s_left", $"{ev.Rate / 1048576.0:F1}", $"{ev.Eta}") : "";
        return $"{ev.Bytes:N0} / {ev.Total:N0} B" + rate +
            (ev.Total == ev.Bytes ? I18n.T("ui.waiting_for_save_receipt_3") : "");
    }

    private async void ToggleInbox(object sender, RoutedEventArgs e)
    {
        if (receiving)
        {
            stopping = true;
            Receive.IsEnabled = false;
            peer.Stop("serve");
            return;
        }
        await ReceiveInbox("0.0.0.0:49181");
    }

    private static string InboxError(string message) => message.Contains("insufficient disk space")
        ? I18n.T("ui.free_space_for_the_checkpoint_and") : I18n.Advice(message);

    private async Task ReceiveInbox(string bind, Action<IPEndPoint>? listening = null)
    {
        receiving = true;
        stopping = Browse.IsEnabled = false;
        Receive.Content = I18n.T("ui.stop_receiving");
        InboxState.Text = "";
        Incoming.Value = 0;
        try
        {
            await desk.Receive(bind, ev =>
            {
                switch (ev.Event)
                {
                    case "listening":
                        Publish("files",ev.Address);
                        inboxBind = ev.Address;
                        LocalAddresses();
                        var endpoint = IPEndPoint.Parse(ev.Address);
                        InboxLight.Text = I18n.T("ui.receiving_udp", $"{endpoint.Port}");
                        listening?.Invoke(endpoint);
                        break;
                    case "receiving":
                        InboxState.Text = $"{Path.GetFileName(ev.Path)}   ·   {Progress(ev, Incoming)}";
                        break;
                    case "reconfirmed":
                        InboxState.Text = I18n.T("ui.receipt_confirmed_again_no_new_file");
                        break;
                    case "received":
                        if (NotifyInbox.IsChecked == true)
                            tray?.ShowBalloonTip(3500, I18n.T("ui.crossdevice_received_a_file"), I18n.T("ui.verified_and_saved_open_the_inbox"), System.Windows.Forms.ToolTipIcon.Info);
                        Incoming.Value = 1;
                        Notice.Text = I18n.T("ui.saved_locally_b", $"{Path.GetFileName(ev.Path)}", $"{ev.Bytes:N0}");
                        InboxState.Text = Notice.Text + "\n" + ev.Fingerprint;
                        Save();
                        break;
                    case "error":
                        if (!stopping) InboxState.Text = InboxError(ev.Message);
                        break;
                }
            });
        }
        catch (Exception ex) { InboxState.Text = stopping ? I18n.T("ui.inbox_stopped") : InboxError(ex.Message); }
        finally
        {
            inboxBind = null;
            Publish("files");
            receiving = false;
            InboxLight.Text = I18n.T("ui.off");
            Listening.Text = I18n.T("ui.not_listening");
            Receive.Content = I18n.T("ui.start_receiving");
            Browse.IsEnabled = Receive.IsEnabled = true;
            Incoming.Value = 0;
        }
    }

    private void AddFiles(IEnumerable<string> paths)
    {
        if (desk.Sending) return;
        foreach (var path in paths.Where(File.Exists))
            files.Add(new Draft(path, Path.GetFileName(path)));
        Queue.SelectedItem = files.LastOrDefault();
    }

    private void PickFiles(object sender, RoutedEventArgs e)
    {
        var dialog = FilePicker();
        if (dialog.ShowDialog(this) == true) AddFiles(dialog.FileNames);
    }
    private void DragFiles(object sender, DragEventArgs e)
    {
        e.Effects = e.Data.GetDataPresent(DataFormats.FileDrop) ? DragDropEffects.Copy : DragDropEffects.None;
        e.Handled = true;
    }
    private void DropOnDevice(object sender, DragEventArgs e)
    {
        if (desk.Sending || pairing || e.OriginalSource is not DependencyObject obj ||
            ItemsControl.ContainerFromElement(Devices,obj) is not ListBoxItem { Content: Device target } ||
            e.Data.GetData(DataFormats.FileDrop) is not string[] paths) return;
        if (files.Any(f => !f.Saved) && target != Recipient.SelectedItem as Device)
        {
            Notice.Text = I18n.T("ui.finish_the_current_queue_first_2");
            return;
        }
        Recipient.SelectedItem = target;
        AddFiles(paths);
        Nav.SelectedIndex = 1;
    }
    private void DropFiles(object sender, DragEventArgs e)
    {
        if (e.Data.GetData(DataFormats.FileDrop) is string[] paths) AddFiles(paths);
    }
    private void Clear(object sender, RoutedEventArgs e)
    {
        files.Clear();
        Outgoing.Value = 0;
        SendState.Text = "";
    }

    private void SelectFile(object sender, SelectionChangedEventArgs e)
    {
        var file = Queue.SelectedItem as Draft;
        Retry.IsEnabled = OfferedName.IsEnabled = file is { Saved: false };
        OfferedName.Text = file?.Filename ?? "";
        OfferedName.ToolTip = file?.Source;
    }

    private void ChangeName(object sender, TextChangedEventArgs e)
    {
        if (Queue.SelectedItem is Draft { Saved: false } item) item.Filename = OfferedName.Text;
    }

    private void FilterHistory(object sender, RoutedEventArgs args)
    {
        if (History?.ItemsSource == null) return;
        string query = HistorySearch.Text.Trim();
        int direction = HistoryFilter.SelectedIndex;
        History.Items.Filter = item => item is Transfer t &&
            (direction <= 0 || (direction == 2) == t.Incoming) &&
            $"{t.Filename} {t.Status} {t.Fingerprint}".Contains(query, StringComparison.OrdinalIgnoreCase);
    }
    private void SelectHistory(object sender, SelectionChangedEventArgs e)
    {
        var item = History.SelectedItem as Transfer;
        Details.Text = item is null ? "" : $"{item.Source}\n{item.Fingerprint}\n{item.Status}";
        Resend.IsEnabled = item is { Incoming: false } && !desk.Sending;
    }

    private void Requeue(object sender, RoutedEventArgs e)
    {
        if (History.SelectedItem is not Transfer item || desk.Sending) return;
        var target = Recipient.Items.OfType<Device>().FirstOrDefault(d => d.Fingerprint == item.Fingerprint);
        if (target == null || !File.Exists(item.Source)) { Notice.Text = I18n.T("ui.device_removed_or_source_file_missing"); return; }
        if (files.Any(f => !f.Saved) && target != Recipient.SelectedItem as Device)
        {
            Notice.Text = I18n.T("ui.finish_the_current_queue_first_2");
            return;
        }
        Recipient.SelectedItem = target;
        files.Add(new Draft(item.Source, item.Filename));
        Queue.SelectedIndex = files.Count - 1;
        Nav.SelectedIndex = 1;
    }

    private async void SendBatch(object sender, RoutedEventArgs e) => await SendFiles(files);
    private async void RetryFile(object sender, RoutedEventArgs e)
    {
        if (Queue.SelectedItem is Draft item) await SendFiles([item]);
    }

    private void ShowBatch(PeerEvent? progress = null, bool fullQueue = false)
    {
        BatchSummary.Visibility = files.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        if (files.Count < 2) return;
        var batch = BatchProgress.From(files);
        SavedProgress.Value = batch.Fraction;
        BatchCaption.Text = batch.Caption;
        if (fullQueue && batch.Total != null && progress is { Event: "progress", Rate: > 0 })
        {
            long left = files.Where(f => !f.Saved).Sum(f => f.Size ?? 0) - progress.Bytes;
            if (left > 0) BatchCaption.Text += I18n.T("ui.queue_s", $"{(left - 1) / progress.Rate + 1}");
        }
    }

    private async Task SendFiles(IEnumerable<Draft> batch)
    {
        if (pairing)
        {
            SendState.Text = I18n.T("ui.finish_or_cancel_pairing_first");
            return;
        }
        if (Recipient.SelectedItem is not Device d || !batch.Any(x => !x.Saved))
        {
            SendState.Text = I18n.T("ui.choose_a_device_and_add_files");
            return;
        }
        SendForm.IsEnabled = Devices.IsEnabled = PairForm.IsEnabled = DeviceInfo.IsEnabled = false;
        Send.Visibility = Visibility.Collapsed;
        PauseSend.Visibility = StopSend.Visibility = Visibility.Visible;
        try
        {
            string? shownStatus = null;
            bool fullQueue = ReferenceEquals(batch, files);
            Draft? last = null;
            await desk.Send(Destination.Text.Trim(), d, batch, (file, ev) =>
            {
                if (last != file && last is { Saved: false }) fullQueue = false;
                last = file;
                ShowBatch(ev, fullQueue);
                if (ev?.Event is "preparing" or "waiting" or "progress" && shownStatus != file.Status)
                {
                    shownStatus = file.Status;
                    Queue.Items.Refresh();
                }
                if (ev?.Event == "preparing")
                    SendState.Text = !ev.Delayed ? file.Filename + "   ·   " + file.Status :
                        ev.Phase is "connecting" or "negotiating"
                            ? I18n.T("ui.still_waiting_check_the_network_and")
                            : I18n.T("ui.slow_read_check_the_source_drive");
                if (ev?.Event == "waiting")
                    SendState.Text = ev.Bytes == ev.Total
                        ? I18n.T("ui.still_waiting_for_a_save_receipt")
                        : I18n.T("ui.no_new_progress_check_the_network");
                if (ev?.Event == "progress") SendState.Text = file.Filename + "   ·   " + Progress(ev, Outgoing);
                if (ev is not null) return;
                shownStatus = file.Status;
                Outgoing.Value = file.Saved ? 1 : 0;
                SendState.Text = file.Filename + "   ·   " + file.Status;
                Queue.Items.Refresh();
                Queue.SelectedItem = file;
                Queue.ScrollIntoView(file);
                Retry.IsEnabled = OfferedName.IsEnabled = !file.Saved;
                Save();
            }, files);
            if (settings.Devices.TryGetValue(d.Fingerprint, out var latest) && latest != d)
                RefreshDevices(d.Fingerprint);
            Notice.Text = I18n.T("ui.saved_by_peer", $"{files.Count(f => f.Saved)}", $"{files.Count}");
            Save();
        }
        catch (Exception ex) { SendState.Text = I18n.Advice(ex.Message); }
        finally
        {
            ShowBatch();
            SendForm.IsEnabled = Devices.IsEnabled = PairForm.IsEnabled = true;
            DeviceInfo.IsEnabled = !pairing;
            Send.Visibility = Visibility.Visible;
            UpdateSuggestion();
            Send.Content = desk.Paused ? I18n.T("ui.resume_queue") : I18n.T("ui.send_queue");
            PauseSend.Visibility = StopSend.Visibility = Visibility.Collapsed;
        }
    }

    private void PauseBatch(object sender, RoutedEventArgs e) => desk.Cancel(true);
    private void CancelBatch(object sender, RoutedEventArgs e) => desk.Cancel();

    internal async Task Shutdown()
    {
        closing = true;
        RemoveTray();
        SystemEvents.DisplaySettingsChanged -= DisplaysChanged;
        NetworkChange.NetworkAddressChanged -= AddressesChanged;
        FinishInput();
        desk.Cancel(true);
        await peer.DisposeAsync();
        stopped = true;
    }

    private async void OnClosing(object? sender, CancelEventArgs args)
    {
        if (stopped) return;
        args.Cancel = true;
        if (closing) return;
        if (TrayMode.IsChecked == true && tray != null && !exitRequested)
        {
            FinishInput();
            CancelPermission();
            if (pairing) peer.Stop("pair");
            Hide();
            return;
        }
        IsEnabled = false;
        await Shutdown();
        await Dispatcher.InvokeAsync(Close);
    }
}
