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
        var label = $"{device} · {(both ? "双向" : host ? "仅接收" : "仅发送")}";
        if (MessageBox.Show(this, $"允许自动同步新复制的文本 60 秒？\n{label}\n{device.Fingerprint}\n会读取或覆盖剪贴板。过滤无法识别全部秘密。",
            "临时同步", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        if (closing || !ClipboardPage.IsVisible || ClipDevices.SelectedItem as Device != device) return;
        var session = new TextSync(peer,device.Fingerprint,host,both);
        autoText = session;
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(250) };
        uint sequence = 0;
        ClipForm.IsEnabled = false;
        CancelText.Visibility = Visibility.Visible;
        ClipState.Text = "正在连接…";
        void SessionChanged(object? _, SessionSwitchEventArgs e) => Dispatcher.InvokeAsync(session.Stop);
        void PowerChanged(object? _, PowerModeChangedEventArgs e) => Dispatcher.InvokeAsync(session.Stop);
        bool Apply(string text)
        {
            if (closing || !session.Ready || sequence != GetClipboardSequenceNumber()) return false;
            try
            {
                Clipboard.SetText(text,TextDataFormat.UnicodeText);
                sequence = GetClipboardSequenceNumber();
                ClipState.Text = $"{label} · 已接收";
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
            catch (ExternalException) { ClipState.Text = $"{label} · 已跳过占用中的剪贴板"; }
        };
        try
        {
            SystemEvents.SessionSwitch += SessionChanged;
            SystemEvents.PowerModeChanged += PowerChanged;
            await session.Run(host ? "0.0.0.0:49183" : ClipAddress.Text.Trim(),Apply,e =>
            {
                if (e.Event == "listening") ClipState.Text = label + " · 等待连接 " + LocalEndpoint(e.Address);
                if (e.Event == "sync_ready")
                {
                    sequence = GetClipboardSequenceNumber();
                    timer.Start();
                    ClipState.Text = label + " · 已连接，仅同步新复制的文本";
                }
                if (e.Event == "sync_receipt") ClipState.Text = label + (e.Applied ? " · 对方已写入" : " · 对方未应用");
                if (e.Event == "sync_skipped") ClipState.Text = label + " · 已跳过";
            });
        }
        catch (Exception) { ClipState.Text = "同步未完成。"; }
        finally
        {
            SystemEvents.SessionSwitch -= SessionChanged;
            SystemEvents.PowerModeChanged -= PowerChanged;
            timer.Stop();
            autoText = null;
            ClipForm.IsEnabled = true;
            CancelText.Visibility = Visibility.Collapsed;
            ClipState.Text = "自动同步已结束，重连需重新授权。";
        }
    }
}
