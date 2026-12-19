using System.Net;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;

namespace CrossDevice;

public partial class MainWindow
{
    [DllImport("user32.dll")]
    private static extern uint GetClipboardSequenceNumber();

    private bool textCancelled;

    private void SelectClipboardPeer(object sender, SelectionChangedEventArgs e)
    {
        var device = ClipDevices.SelectedItem as Device;
        ClipFingerprint.Text = device?.Fingerprint ?? I18n.T("ui.pair_a_device_first_4");
        ClipAddress.Text = IPEndPoint.TryParse(device?.Address ?? "", out var endpoint)
            ? new IPEndPoint(endpoint.Address, 49183).ToString() : "";
    }

    private async void SendText(object sender, RoutedEventArgs e) => await ShareText(false);
    private async void ReceiveText(object sender, RoutedEventArgs e) => await ShareText(true);
    private void StopText(object sender, RoutedEventArgs e) => CancelPermission();

    private void CancelPermission()
    {
        if (ClipForm.IsEnabled) return;
        autoText?.Stop();
        textCancelled = true;
        peer.CancelClipboard();
    }

    private async Task ShareText(bool receive)
    {
        if (ClipDevices.SelectedItem is not Device device) { ClipState.Text = I18n.T("ui.pair_a_device_first_4"); return; }
        var reason = receive ? I18n.T("ui.allow_this_device_to_replace_your") : I18n.T("ui.send_current_clipboard_text_to_this_2");
        if (MessageBox.Show(this, I18n.T("ui.check_for_sensitive_information", $"{reason}", $"{device}", $"{device.Fingerprint}"),
            I18n.T("ui.one_time_permission"), MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        ClipForm.IsEnabled = false;
        textCancelled = false;
        CancelText.Visibility = Visibility.Visible;
        ClipState.Text = I18n.T("ui.connecting");
        try
        {
            var sequence = GetClipboardSequenceNumber();
            string? content = null;
            if (!receive)
            {
                var data = Clipboard.GetDataObject();
                if (data == null || !data.GetDataPresent(DataFormats.UnicodeText, false) ||
                    data.GetDataPresent("ExcludeClipboardContentFromMonitorProcessing") ||
                    data.GetDataPresent("CanIncludeInClipboardHistory") ||
                    data.GetDataPresent("CanUploadToCloudClipboard") ||
                    data.GetDataPresent("Clipboard Viewer Ignore"))
                    throw new InvalidOperationException(I18n.T("ui.only_plain_text_without_a_sensitive"));
                content = data.GetData(DataFormats.UnicodeText, false) as string;
                if (content == null || sequence != GetClipboardSequenceNumber())
                    throw new InvalidOperationException(I18n.T("ui.clipboard_changed_confirm_again"));
            }
            await peer.ClipboardOnce(device.Fingerprint, receive ? "0.0.0.0:49183" : ClipAddress.Text.Trim(),
                content, address => ClipState.Text = I18n.T("ui.waiting_to_receive_once_2") + LocalEndpoint(address),
                text =>
                {
                    if (!receive || textCancelled || closing || GetClipboardSequenceNumber() != sequence) return false;
                    try
                    {
                        Clipboard.SetText(text, TextDataFormat.UnicodeText);
                        return true;
                    }
                    catch (ExternalException) { return false; }
                });
            ClipState.Text = receive ? I18n.T("ui.applied_locally") : I18n.T("ui.applied_by_peer");
        }
        catch (Exception ex)
        {
            ClipState.Text = textCancelled ? I18n.T("ui.permission_cancelled") : I18n.Advice(ex.Message);
        }
        finally
        {
            ClipForm.IsEnabled = true;
            CancelText.Visibility = Visibility.Collapsed;
        }
    }
}
