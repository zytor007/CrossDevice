using Microsoft.Win32;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace CrossDevice;

public partial class MainWindow
{
    [StructLayout(LayoutKind.Sequential)]
    private struct Bounds { public int Left, Top, Right, Bottom; }
    private delegate bool MonitorCallback(IntPtr monitor, IntPtr hdc, ref Bounds bounds, IntPtr data);
    [DllImport("user32.dll")]
    private static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr clip, MonitorCallback callback, IntPtr data);
    [DllImport("shcore.dll")]
    private static extern int GetDpiForMonitor(IntPtr monitor, int type, out uint x, out uint y);
    private record MonitorSample(int width, int height, double scale, double? mm_w, double? mm_h)
    {
        public override string ToString() => $"{width} × {height} DIP   ·   {scale:P0}" +
            (mm_w == null ? "" : $"   ·   约 {mm_w:F0} × {mm_h:F0} mm");
    }
    private static readonly string[] Sides = ["left","top","right","bottom"];
    private void DisplaysChanged(object? sender, EventArgs e) => Dispatcher.InvokeAsync(EnumerateScreens);
    private void EnumerateScreens()
    {
        var displays = new List<MonitorSample>();
        EnumDisplayMonitors(IntPtr.Zero,IntPtr.Zero,(IntPtr monitor,IntPtr dc,ref Bounds rect,IntPtr data) =>
        {
            int w = rect.Right - rect.Left, h = rect.Bottom - rect.Top;
            var scale = GetDpiForMonitor(monitor,0,out var dpi,out _) == 0 && dpi > 0 ? dpi / 96.0 : 1;
            var raw = GetDpiForMonitor(monitor,2,out var x,out var y) == 0 && x > 0 && y > 0;
            displays.Add(new((int)Math.Round(w/scale),(int)Math.Round(h/scale),scale,
                raw ? w*25.4/x : null, raw ? h*25.4/y : null));
            return true;
        },IntPtr.Zero);
        MonitorList.ItemsSource = displays;
        MonitorList.SelectedIndex = 0;
        LayoutHint.Text = "";
    }

    private void LoadPlacement(Device? device)
    {
        PreviewBox.Visibility = device == null ? Visibility.Collapsed : Visibility.Visible;
        if (device == null) return;
        RemoteTile.Text = device.Alias != "" ? device.Alias : device.Name;
        ScreenSide.SelectedIndex = Math.Clamp(device.Side,0,3);
        DeadZone.Value = device.Dead;
        PlaceTile();
    }

    private void PlaceTile()
    {
        if (ScreenSide.SelectedIndex < 0) return;
        Grid.SetColumn(RemoteTile, new[]{0,1,2,1}[ScreenSide.SelectedIndex]);
        Grid.SetRow(RemoteTile, new[]{1,0,1,2}[ScreenSide.SelectedIndex]);
        LayoutHint.Text = "";
    }

    private void InvalidateSample(object sender, RoutedEventArgs e)
    {
        if (IsLoaded) PlaceTile();
    }

    private void GrabScreen(object sender,MouseButtonEventArgs e) => RemoteTile.CaptureMouse();

    private void PositionScreen(object sender, MouseButtonEventArgs e)
    {
        if (!RemoteTile.IsMouseCaptured) return;
        RemoteTile.ReleaseMouseCapture();
        var p = e.GetPosition(ScreenGrid);
        var x = p.X-ScreenGrid.ActualWidth/2;
        var y = p.Y-ScreenGrid.ActualHeight/2;
        ScreenSide.SelectedIndex = Math.Abs(x)>Math.Abs(y) ? (x<0 ? 0 : 2) : (y<0 ? 1 : 3);
    }

    private async void PreviewEdge(object sender,RoutedEventArgs e)
    {
        if (Recipient.SelectedItem is not Device d || MonitorList.SelectedItem is not MonitorSample source) return;
        int side = ScreenSide.SelectedIndex;
        var saved = (settings.Devices.GetValueOrDefault(d.Fingerprint) ?? d) with { Side=side, Dead=(int)DeadZone.Value };
        settings.Devices[d.Fingerprint] = saved;
        Save();
        var sample = JsonSerializer.Serialize(new { source, side=Sides[side], dead=saved.Dead, position=(int)AlongEdge.Value });
        PreviewBox.IsEnabled = false;
        try
        {
            await peer.Run(ev =>
            {
                if (ev.Event != "layout" || ev.Fingerprint != d.Fingerprint || MonitorList.SelectedItem as MonitorSample != source) return;
                LayoutHint.Text = ev.Entry is {Length:2} xy ? $"预计落点 ({xy[0]}, {xy[1]})" : "死区内，不交接";
            }, "layout",d.Fingerprint,sample);
        }
        catch (Exception ex) { LayoutHint.Text = ex.Message; }
        finally { PreviewBox.IsEnabled = true; }
    }
}
