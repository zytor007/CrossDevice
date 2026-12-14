using System.Windows;
using Forms = System.Windows.Forms;

namespace CrossDevice;

public partial class MainWindow
{
    private Forms.NotifyIcon? tray;
    private bool exitRequested, trayFailed;

    private void RestoreWindow()
    {
        Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
    }

    private void RemoveTray()
    {
        if (tray == null) return;
        tray.Visible = false;
        tray.ContextMenuStrip?.Dispose();
        tray.Icon?.Dispose();
        tray.Dispose();
        tray = null;
    }

    private void RefreshTray(object sender, RoutedEventArgs e)
    {
        if (trayFailed) return;
        if (TrayMode.IsChecked != true && NotifyInbox.IsChecked != true)
        {
            RemoveTray();
            return;
        }
        if (tray != null) return;
        try
        {
            var menu = new Forms.ContextMenuStrip();
            menu.Items.Add("显示工作台", null, (_, _) => RestoreWindow());
            menu.Items.Add("打开收件目录", null, (_, _) => OpenFolder(this, new RoutedEventArgs()));
            var stop = menu.Items.Add("停止收件", null, (_, _) =>
            {
                if (receiving && !stopping) ToggleInbox(this, new RoutedEventArgs());
            });
            menu.Opening += (_, _) => stop.Enabled = receiving && !stopping;
            menu.Items.Add("退出 CrossDevice", null, (_, _) => { exitRequested = true; Close(); });
            tray = new Forms.NotifyIcon { ContextMenuStrip = menu, Text = "CrossDevice" };
            using var icon = Application.GetResourceStream(new Uri("pack://application:,,,/CrossDevice.ico")).Stream;
            using var resource = new System.Drawing.Icon(icon);
            tray.Icon = (System.Drawing.Icon)resource.Clone();
            tray.DoubleClick += (_, _) => RestoreWindow();
            tray.BalloonTipClicked += (_, _) => RestoreWindow();
            tray.Visible = true;
        }
        catch (Exception error)
        {
            RemoveTray();
            trayFailed = true;
            TrayMode.IsChecked = NotifyInbox.IsChecked = false;
            trayFailed = false;
            Notice.Text = "系统托盘不可用。 " + error.Message;
        }
    }
}
