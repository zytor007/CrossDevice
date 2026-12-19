using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Threading;
using Microsoft.Win32;

namespace CrossDevice;

public partial class MainWindow
{
    private TextSync? autoText;

    private async void StartAutoText(object sender, RoutedEventArgs args)
    {
        if (ClipDevices.SelectedItem is not Device device || autoText != null) return;
        var host = sender == HostText;
        var both = BothText.IsChecked == true;
        var label = $"{device} · {(both ? I18n.T("ui.two_way_2") : host ? I18n.T("ui.receive_only") : I18n.T("ui.send_only_2"))}";
        if (MessageBox.Show(this, I18n.T("ui.sync_new_copies_for_seconds_sync", $"{label}", $"{device.Fingerprint}"),
            I18n.T("ui.temporary_sync"), MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        if (closing || !ClipboardPage.IsVisible || ClipDevices.SelectedItem as Device != device) return;
        var session = new TextSync(peer,device.Fingerprint,host,both);
        autoText = session;
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(250) };
        uint sequence = 0;
        ClipForm.IsEnabled = false;
        CancelText.Visibility = Visibility.Visible;
        ClipState.Text = I18n.T("ui.connecting");
        void SessionChanged(object? _, SessionSwitchEventArgs e) => Dispatcher.InvokeAsync(session.Stop);
        void PowerChanged(object? _, PowerModeChangedEventArgs e) => Dispatcher.InvokeAsync(session.Stop);
        bool Apply(string text)
        {
            if (closing || !session.Ready || sequence != GetClipboardSequenceNumber()) return false;
            try
            {
                Clipboard.SetText(text,TextDataFormat.UnicodeText);
                sequence = GetClipboardSequenceNumber();
                ClipState.Text = I18n.T("ui.received_4", $"{label}");
                return true;
            }
            catch (ExternalException) { return false; }
        }
        timer.Tick += (_,_) =>
        {
            if (!session.Ready || closing || GetClipboardSequenceNumber() == sequence) return;
            sequence = GetClipboardSequenceNumber();
            if (host && !both) return;
            try
            {
                var data = Clipboard.GetDataObject();
                if (data == null || !data.GetDataPresent(DataFormats.UnicodeText,false) ||
                    data.GetDataPresent("ExcludeClipboardContentFromMonitorProcessing") ||
                    data.GetDataPresent("CanIncludeInClipboardHistory") ||
                    data.GetDataPresent("CanUploadToCloudClipboard") ||
                    data.GetDataPresent("Clipboard Viewer Ignore")) return;
                if (data.GetData(DataFormats.UnicodeText,false) is string text && sequence == GetClipboardSequenceNumber())
                    session.Changed(text);
            }
            catch (ExternalException) { ClipState.Text = I18n.T("ui.clipboard_busy_skipped", $"{label}"); }
        };
        try
        {
            SystemEvents.SessionSwitch += SessionChanged;
            SystemEvents.PowerModeChanged += PowerChanged;
            await session.Run(host ? "0.0.0.0:49183" : ClipAddress.Text.Trim(),Apply,e =>
            {
                if (e.Event == "listening") ClipState.Text = label + I18n.T("ui.waiting_for_connection_2") + LocalEndpoint(e.Address);
                if (e.Event == "sync_ready")
                {
                    sequence = GetClipboardSequenceNumber();
                    timer.Start();
                    ClipState.Text = label + I18n.T("ui.connected_new_copies_only_2");
                }
                if (e.Event == "sync_receipt") ClipState.Text = label + (e.Applied ? I18n.T("ui.applied_by_peer_3") : I18n.T("ui.peer_did_not_apply_2"));
                if (e.Event == "sync_skipped") ClipState.Text = label + I18n.T("ui.skipped_2");
            });
        }
        catch (Exception) { ClipState.Text = I18n.T("ui.sync_incomplete"); }
        finally
        {
            SystemEvents.SessionSwitch -= SessionChanged;
            SystemEvents.PowerModeChanged -= PowerChanged;
            timer.Stop();
            autoText = null;
            ClipForm.IsEnabled = true;
            CancelText.Visibility = Visibility.Collapsed;
            ClipState.Text = I18n.T("ui.sync_ended_grant_permission_again_to");
        }
    }
}
