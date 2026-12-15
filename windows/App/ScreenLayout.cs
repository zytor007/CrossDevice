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
    // MONITORINFOEXW and the display fields of DEVMODEW, as defined by WinGDI.
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct MonitorInfo
    {
        public int Size;
        public Bounds Display, Work;
        public uint Flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Device;
    }
    [StructLayout(LayoutKind.Explicit, Size = 220)]
    private struct DisplayMode
    {
        [FieldOffset(68)] public ushort Size;
        [FieldOffset(72)] public uint Fields;
        [FieldOffset(84)] public uint Orientation;
    }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern bool EnumDisplaySettings(string device, int mode, ref DisplayMode settings);

    private string revision = "";
    private string? mappedSide;
    private bool armed;
    private MonitorSample[] displays = [];
    private static readonly string[] Sides = ["left","top","right","bottom"];
    private void DisplaysChanged(object? sender, EventArgs e) => Dispatcher.InvokeAsync(() =>
    {
        if (closing) return;
        FinishInput();
        EnumerateScreens();
    });

    private void EnumerateScreens()
    {
        var found = new List<MonitorSample>();
        EnumDisplayMonitors(IntPtr.Zero,IntPtr.Zero,(IntPtr monitor,IntPtr dc,ref Bounds rect,IntPtr data) =>
        {
            int w = rect.Right - rect.Left, h = rect.Bottom - rect.Top;
            var scale = GetDpiForMonitor(monitor,0,out var dpi,out _) == 0 && dpi > 0 ? dpi / 96.0 : 1;
            var raw = GetDpiForMonitor(monitor,2,out var x,out var y) == 0 && x > 0 && y > 0;
            var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>(), Device = "" };
            var mode = new DisplayMode { Size = (ushort)Marshal.SizeOf<DisplayMode>() };
            int? angle = GetMonitorInfo(monitor, ref info) && EnumDisplaySettings(info.Device,-1,ref mode)
                && (mode.Fields & 0x80) != 0 && mode.Orientation < 4 ? (int)mode.Orientation * 90 : null;
            found.Add(new((int)Math.Round(rect.Left/scale),(int)Math.Round(rect.Top/scale),
                (int)Math.Round(w/scale),(int)Math.Round(h/scale),w,h,scale,
                raw ? w*25.4/x : null, raw ? h*25.4/y : null, angle));
            return true;
        },IntPtr.Zero);
        displays = found.ToArray();
        MonitorList.ItemsSource = displays;
        MonitorList.SelectedIndex = 0;
        LayoutHint.Text = "";
    }

    private void ScreenSnapshot(PeerEvent? ev)
    {
        revision = ev?.Revision ?? "";
        RemoteList.ItemsSource = ev?.Screens;
        RemoteList.Visibility = revision == "" ? Visibility.Collapsed : Visibility.Visible;
        ScreenMode.Text = revision == "" ? "未交换布局或对方为旧版，按同尺寸估算。" : "拖动对方屏幕调整方向与偏移。保存后启用加入方指针区边缘。";
        LoadPlacement(InputDevices.SelectedItem as Device);
    }

    private void LoadPlacement(Device? device)
    {
        PreviewBox.Visibility = device == null ? Visibility.Collapsed : Visibility.Visible;
        if (device == null) return;
        device = settings.Devices.GetValueOrDefault(device.Fingerprint) ?? device;
        RemoteTile.Text = device.Alias != "" ? device.Alias : device.Name;
        var route = device.Route?.revision == revision ? device.Route : null;
        ScreenSide.SelectedIndex = Math.Clamp(device.Side,0,3);
        DeadZone.Value = device.Dead;
        ScreenOffset.Value = route?.offset ?? 0;
        AlongEdge.Value = route?.position ?? 50;
        if (MonitorList.Items.Count > 0) MonitorList.SelectedIndex = Math.Clamp(route?.source ?? 0,0,MonitorList.Items.Count-1);
        if (RemoteList.Items.Count > 0) RemoteList.SelectedIndex = Math.Clamp(route?.target ?? 0,0,RemoteList.Items.Count-1);
        PlaceTile();
    }

    private void PlaceTile()
    {
        if (ScreenSide.SelectedIndex < 0) return;
        ClearEdge();
        RemoteTile.RenderTransform = ScreenSide.SelectedIndex % 2 == 0
            ? new System.Windows.Media.TranslateTransform(0, ScreenOffset.Value * 0.48)
            : new System.Windows.Media.TranslateTransform(ScreenOffset.Value * 1.34, 0);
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
        var vertical = Math.Abs(x / 140) > Math.Abs(y / 54);
        ScreenSide.SelectedIndex = vertical ? (x<0 ? 0 : 2) : (y<0 ? 1 : 3);
        ScreenOffset.Value = Math.Clamp(Math.Round(vertical ? y / 0.48 : x / 1.34),-100,100);
    }

    private void DisableEdge(object sender, RoutedEventArgs e) => ClearEdge();

    private void ClearEdge()
    {
        InputAction(s => s.DisableEdge());
        mappedSide = null;
        armed = false;
        EdgeHint.Text = "指针区 · Esc 立即收回";
        LayoutHint.Text = "";
    }

    private void ShowMapping(PeerEvent ev)
    {
        mappedSide = ev.Side;
        armed = false;
        if (!ev.Valid) { ClearEdge(); return; }
        if (mappedSide != null)
        {
            string label = mappedSide switch { "left" => "左", "top" => "上", "right" => "右", _ => "下" };
            EdgeHint.Text = $"移到{label}侧边缘申请交接 · Esc 立即收回";
        }
        LayoutHint.Text = ev.Entry is { Length: 2 } xy ?
            $"落点 ({xy[0]}, {xy[1]})" + (ev.Estimated ? " · 估算" : "") : "死区或无重叠，不交接";
    }

    private async void PreviewEdge(object sender,RoutedEventArgs e)
    {
        if (InputDevices.SelectedItem is not Device d || MonitorList.SelectedItem is not MonitorSample source) return;
        int side = ScreenSide.SelectedIndex;
        var route = new ScreenRoute(revision,MonitorList.SelectedIndex,Math.Max(0,RemoteList.SelectedIndex),Sides[side],
            (int)DeadZone.Value,(int)ScreenOffset.Value,(int)AlongEdge.Value);
        var saved = (settings.Devices.GetValueOrDefault(d.Fingerprint) ?? d) with { Side=side, Dead=route.dead, Route=route };
        settings.Devices[d.Fingerprint] = saved;
        Save();
        if (revision.Length != 0)
        {
            mappedSide = null;
            armed = false;
            EdgeHint.Text = "指针区 · Esc 立即收回";
            LayoutHint.Text = "正在确认布局…";
            InputAction(s => s.Map(route));
            return;
        }
        var sample = JsonSerializer.Serialize(new { source, route.side, route.dead, route.position, route.offset });
        PreviewBox.IsEnabled = false;
        try
        {
            await peer.Run(ev =>
            {
                if (ev.Event != "layout" || ev.Fingerprint != d.Fingerprint || (InputDevices.SelectedItem as Device) != d || revision.Length != 0 || MonitorList.SelectedItem as MonitorSample != source) return;
                LayoutHint.Text = ev.Entry is {Length:2} xy ? $"预计落点 ({xy[0]}, {xy[1]})" : "死区内，不交接";
            }, "layout",d.Fingerprint,sample);
        }
        catch (Exception ex) { LayoutHint.Text = ex.Message; }
        finally { PreviewBox.IsEnabled = true; }
    }
}
