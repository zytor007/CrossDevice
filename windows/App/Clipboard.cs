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
        ClipFingerprint.Text = device?.Fingerprint ?? "请先配对设备。";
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
        if (ClipDevices.SelectedItem is not Device device) { ClipState.Text = "请先配对设备。"; return; }
        var reason = receive ? "允许此设备覆盖本机剪贴板一次？" : "向此设备发送当前剪贴板文本一次？";
        if (MessageBox.Show(this, $"{reason}\n{device}\n{device.Fingerprint}\n请确认内容不含敏感信息。",
            "单次授权", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        ClipForm.IsEnabled = false;
        textCancelled = false;
        CancelText.Visibility = Visibility.Visible;
        ClipState.Text = "正在连接…";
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
                    throw new InvalidOperationException("只能发送未标记为敏感内容的纯文本。");
                content = data.GetData(DataFormats.UnicodeText, false) as string;
                if (content == null || sequence != GetClipboardSequenceNumber())
                    throw new InvalidOperationException("剪贴板内容已变更，请重新确认。");
            }
            await peer.ClipboardOnce(device.Fingerprint, receive ? "0.0.0.0:49183" : ClipAddress.Text.Trim(),
                content, address => ClipState.Text = "等待一次接收   ·   " + LocalEndpoint(address),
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
            ClipState.Text = receive ? "已写入本机剪贴板" : "对方已写入剪贴板";
        }
        catch (Exception ex)
        {
            ClipState.Text = textCancelled ? "本次授权已取消" : ex.Message;
        }
        finally
        {
            ClipForm.IsEnabled = true;
            CancelText.Visibility = Visibility.Collapsed;
        }
    }
}
