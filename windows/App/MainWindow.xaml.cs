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
        InitializeComponent();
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
        Ip.Text = addresses.FirstOrDefault() ?? "暂无局域网地址";
        Ip.ToolTip = string.Join("\n", addresses);
        if (pairBind != null) PairState.Text = "等待配对   " + Workspace.ListeningAddress(pairBind, addresses);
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
        catch (Exception ex) { Notice.Text = ex.Message; started.TrySetException(ex); }
    }

    private void Save()
    {
        History.Items.Refresh();
        try { settings.Save(metadata); }
        catch (Exception ex) { Notice.Text = "无法保存本机设置。 " + ex.Message; }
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
        Count.Text = list.Count == 0 ? "尚未配对设备" : $"已配对设备   {list.Count}";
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
        RecipientId.Text = d?.Fingerprint ?? "请先配对设备";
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
        SendState.Text = "请核对设备、地址和文件后发送。";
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
        if (MessageBox.Show(this, $"清理 {selected.Label}？这部分进度将无法恢复。", "清理检查点",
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
                var kind = ev.Id.StartsWith("inc-") ? "接收暂存" : "发送记录";
                CheckpointList.Items.Add(new Checkpoint($"{kind} · {ev.Id[4..14]} · {ev.Bytes:N0} B",ev.Id,ev.Revision));
            }, "partials");
            if (CheckpointList.Items.Count == 0) CheckpointHint.Text = "暂无检查点";
            else CheckpointList.SelectedIndex = 0;
        }
        catch (Exception) { CheckpointHint.Text = "检查点正在使用、已变化或不可用，请刷新。"; }
        finally { checking = false; }
    }

    private void SetLabel(object sender, RoutedEventArgs e)
    {
        settings.LocalLabel = LocalName.Text.Trim();
        MyName.Text = settings.LocalLabel == "" ? desk.Name : settings.LocalLabel;
        Notice.Text = "已更新本机显示名";
        Save();
    }

    private void Rename(object sender, RoutedEventArgs e)
    {
        if (Devices.SelectedItem is not Device d) return;
        settings.Devices[d.Fingerprint] = d with { Alias = Alias.Text.Trim() };
        RefreshDevices(d.Fingerprint);
        Notice.Text = "已更新设备备注";
        Save();
    }

    private async void Forget(object sender, RoutedEventArgs e)
    {
        if (Devices.SelectedItem is not Device d || pairing) return;
        if (MessageBox.Show(this, $"撤销 {d} 的信任？\n{d.Fingerprint}\n再次连接前需要重新配对。",
            "撤销信任", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        DeviceInfo.IsEnabled = PairForm.IsEnabled = false;
        try
        {
            if (desk.Sending && d == Recipient.SelectedItem as Device) desk.Cancel();
            await desk.Forget(d.Fingerprint);
            RefreshDevices();
            Notice.Text = "已撤销信任";
            Save();
        }
        catch (Exception ex) { Notice.Text = ex.Message; }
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
        PairState.Text = "正在连接…";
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
            PairState.Text = "已配对，可在「发送文件」中选择此设备。";
            RefreshDevices(current);
            Save();
        }
        catch (Exception ex) { PairState.Text = CancelPair.IsEnabled ? ex.Message : "已取消配对"; }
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
        try { peer.Confirm(Digits.Text); PairState.Text = "等待对方确认…"; }
        catch (Exception ex) { PairState.Text = ex.Message; }
        ClearCode();
    }

    private void Decline(object sender, RoutedEventArgs e)
    {
        CancelPair.IsEnabled = false;
        ClearCode();
        peer.Stop("pair");
    }

    private static OpenFolderDialog FolderPicker() => new() { Title = "收件目录" };
    private static OpenFileDialog FilePicker() => new() { Multiselect = true, Title = "选择发送文件" };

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
        catch (Exception ex) { Notice.Text = ex.Message; }
    }

    private static string Progress(PeerEvent ev, ProgressBar bar)
    {
        bar.Value = ev.Total > 0 ? (double)ev.Bytes / ev.Total : 0;
        var rate = ev.Rate > 0 && ev.Eta > 0 ? $"   ·   {ev.Rate / 1048576.0:F1} MiB/s   ·   剩余约 {ev.Eta} 秒" : "";
        return $"{ev.Bytes:N0} / {ev.Total:N0} B" + rate +
            (ev.Total == ev.Bytes ? "   ·   等待保存回执" : "");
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
        ? "本机空间不足，请检查资料目录和收件目录所在磁盘。" : message;

    private async Task ReceiveInbox(string bind, Action<IPEndPoint>? listening = null)
    {
        receiving = true;
        stopping = Browse.IsEnabled = false;
        Receive.Content = "停止收件";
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
                        InboxLight.Text = $"正在收件 · UDP {endpoint.Port}";
                        listening?.Invoke(endpoint);
                        break;
                    case "receiving":
                        InboxState.Text = $"{Path.GetFileName(ev.Path)}   ·   {Progress(ev, Incoming)}";
                        break;
                    case "reconfirmed":
                        InboxState.Text = "已补发保存回执，未新增文件";
                        break;
                    case "received":
                        if (NotifyInbox.IsChecked == true)
                            tray?.ShowBalloonTip(3500, "CrossDevice 已收到文件", "文件已校验并保存。打开收件目录查看。", System.Windows.Forms.ToolTipIcon.Info);
                        Incoming.Value = 1;
                        Notice.Text = $"本机已保存   ·   {Path.GetFileName(ev.Path)}   ·   {ev.Bytes:N0} B";
                        InboxState.Text = Notice.Text + "\n" + ev.Fingerprint;
                        Save();
                        break;
                    case "error":
                        if (!stopping) InboxState.Text = InboxError(ev.Message);
                        break;
                }
            });
        }
        catch (Exception ex) { InboxState.Text = stopping ? "已停止收件" : InboxError(ex.Message); }
        finally
        {
            inboxBind = null;
            Publish("files");
            receiving = false;
            InboxLight.Text = "已关闭";
            Listening.Text = "尚未监听";
            Receive.Content = "开启收件";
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
            Notice.Text = "请先处理当前设备的发送队列。";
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
        if (target == null || !File.Exists(item.Source)) { Notice.Text = "设备已移除或源文件已不存在。"; return; }
        if (files.Any(f => !f.Saved) && target != Recipient.SelectedItem as Device)
        {
            Notice.Text = "请先处理当前设备的发送队列。";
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
            if (left > 0) BatchCaption.Text += $" · 队列传输约剩 {(left - 1) / progress.Rate + 1} 秒";
        }
    }

    private async Task SendFiles(IEnumerable<Draft> batch)
    {
        if (pairing)
        {
            SendState.Text = "请先完成或取消配对。";
            return;
        }
        if (Recipient.SelectedItem is not Device d || !batch.Any(x => !x.Saved))
        {
            SendState.Text = "请先选择设备并添加文件。";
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
                            ? "等待超过 5 秒。请检查网络和对方收件箱，或暂停后再继续。"
                            : "读取较慢。请检查源文件所在磁盘，或暂停后再继续。";
                if (ev?.Event == "waiting")
                    SendState.Text = ev.Bytes == ev.Total
                        ? "仍在等待保存回执。重试前请先核对对方收件箱。"
                        : "发送进度暂未更新。请检查网络和对方收件箱。可以继续等待，或暂停后再继续。";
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
            Notice.Text = $"对方已保存 {files.Count(f => f.Saved)} / {files.Count} 份文件";
            Save();
        }
        catch (Exception ex) { SendState.Text = ex.Message; }
        finally
        {
            ShowBatch();
            SendForm.IsEnabled = Devices.IsEnabled = PairForm.IsEnabled = true;
            DeviceInfo.IsEnabled = !pairing;
            Send.Visibility = Visibility.Visible;
            UpdateSuggestion();
            Send.Content = desk.Paused ? "继续队列" : "发送队列";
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
