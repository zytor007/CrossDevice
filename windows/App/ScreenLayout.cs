using Microsoft.Win32;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;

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
        var found = new List<MonitorBounds>();
        EnumDisplayMonitors(IntPtr.Zero,IntPtr.Zero,(IntPtr monitor,IntPtr dc,ref Bounds rect,IntPtr data) =>
        {
            int w = rect.Right - rect.Left, h = rect.Bottom - rect.Top;
            var scale = GetDpiForMonitor(monitor,0,out var dpi,out _) == 0 && dpi > 0 ? dpi / 96.0 : 1;
            var raw = GetDpiForMonitor(monitor,2,out var x,out var y) == 0 && x > 0 && y > 0;
            var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>(), Device = "" };
            var mode = new DisplayMode { Size = (ushort)Marshal.SizeOf<DisplayMode>() };
            int? angle = GetMonitorInfo(monitor, ref info) && EnumDisplaySettings(info.Device,-1,ref mode)
                && (mode.Fields & 0x80) != 0 && mode.Orientation < 4 ? (int)mode.Orientation * 90 : null;
            found.Add(new(rect.Left, rect.Top, w, h, scale,
                raw ? w*25.4/x : null, raw ? h*25.4/y : null, angle));
            return true;
        },IntPtr.Zero);
        displays = MonitorBounds.Logical(found);
        MonitorList.ItemsSource = displays;
        MonitorList.SelectedIndex = 0;
        LayoutHint.Text = "";
    }

    private void ScreenSnapshot(PeerEvent? ev)
    {
        revision = ev?.Revision ?? "";
        RemoteList.ItemsSource = ev?.Screens;
        RemoteList.Visibility = revision == "" ? Visibility.Collapsed : Visibility.Visible;
        ScreenMode.Text = revision == "" ? I18n.T("ui.assuming_equal_sizes_layout_unavailable_or") : I18n.T("ui.drag_the_peer_display_to_adjust");
        LoadPlacement(InputDevices.SelectedItem as Device);
    }

    private void LoadPlacement(Device? device)
    {
        PreviewBox.Visibility = device == null ? Visibility.Collapsed : Visibility.Visible;
        if (device == null) return;
        device = settings.Devices.GetValueOrDefault(device.Fingerprint) ?? device;
        TileName.Text = device.Alias != "" ? device.Alias : device.Name;
        RemoteTile.ToolTip = TileName.Text;
        var route = device.Route?.revision == revision ? device.Route : null;
        ScreenSide.SelectedIndex = route == null ? 2 : Math.Clamp(device.Side,0,3);
        DeadZone.Value = route?.dead ?? 8;
        ScreenOffset.Value = route?.offset ?? 0;
        AlongEdge.Value = route?.position ?? 50;
        if (MonitorList.Items.Count > 0) MonitorList.SelectedIndex = Math.Clamp(route?.source ?? 0,0,MonitorList.Items.Count-1);
        if (RemoteList.Items.Count > 0) RemoteList.SelectedIndex = Math.Clamp(route?.target ?? 0,0,RemoteList.Items.Count-1);
        PlaceTile();
    }

    private LayoutPreview? preview;
    private Point grab;
    private LayoutPreview? dragOrigin;

    private void PlaceTile()
    {
        if (ScreenSide.SelectedIndex < 0) return;
        ClearEdge();
        preview = new(MonitorList.SelectedItem as MonitorSample, RemoteList.SelectedItem as MonitorSample,
            ScreenGrid.Width, ScreenGrid.Height, ScreenSide.SelectedIndex, ScreenOffset.Value);
        static void Place(Border tile, LayoutPreview.Tile rect)
        {
            tile.Width = rect.Width;
            tile.Height = rect.Height;
            Canvas.SetLeft(tile, rect.X);
            Canvas.SetTop(tile, rect.Y);
        }
        Place(LocalTile, preview.Local);
        Place(RemoteTile, preview.Other);
        LocalTileName.Text = I18n.T("ui.local_2", $"{Math.Max(0, MonitorList.SelectedIndex) + 1}");
        TileName.Text = $"{Math.Max(0, RemoteList.SelectedIndex) + 1} · {RemoteTile.ToolTip}";
        DrawMarks(preview);
    }

    private void DrawMarks(LayoutPreview layout)
    {
        EdgeMarks.Children.Clear();
        var edge = layout.Edge(DeadZone.Value, AlongEdge.Value);
        PreviewRange.Text = edge.Hint;
        var local = layout.Local;
        int side = ScreenSide.SelectedIndex;
        bool vertical = side % 2 == 0;
        double Along(double t) => vertical ? local.Y + t * local.Height : local.X + t * local.Width;
        foreach (var remote in new[] { false, true })
        {
            var tile = remote ? layout.Other : local;
            bool far = (side >= 2) != remote;
            double normal = vertical ? tile.X + (far ? tile.Width : 0) : tile.Y + (far ? tile.Height : 0);
            Point At(double t) => vertical ? new(normal, t) : new(t, normal);
            void Segment(double a, double b, Brush brush)
            {
                if (b <= a) return;
                var start = At(a);
                var end = At(b);
                EdgeMarks.Children.Add(new Line { X1 = start.X, Y1 = start.Y, X2 = end.X, Y2 = end.Y,
                    Stroke = brush, StrokeThickness = 4 });
            }
            Segment(vertical ? tile.Y : tile.X, vertical ? tile.Y + tile.Height : tile.X + tile.Width, Brushes.Gray);
            Segment(Along(edge.Lo), Along(edge.Hi), Brushes.Chocolate);
            if (edge.Valid) Segment(Along(edge.UsableLo), Along(edge.UsableHi), Brushes.SeaGreen);
            if (!remote || !edge.Lands) continue;
            var location = At(Along(edge.Point));
            var dot = new Ellipse { Width = 11, Height = 11, Fill = Brushes.DodgerBlue, Stroke = Brushes.White, StrokeThickness = 1.5 };
            Canvas.SetLeft(dot, location.X - 5.5);
            Canvas.SetTop(dot, location.Y - 5.5);
            EdgeMarks.Children.Add(dot);
        }
    }

    private void CenterScreen(object sender, RoutedEventArgs e) => ScreenOffset.Value = 0;
    private void ResetScreen(object sender, RoutedEventArgs e)
    {
        ClearEdge();
        if (MonitorList.Items.Count > 0) MonitorList.SelectedIndex = 0;
        if (RemoteList.Items.Count > 0) RemoteList.SelectedIndex = 0;
        ScreenSide.SelectedIndex = 2;
        DeadZone.Value = 8;
        AlongEdge.Value = 50;
        ScreenOffset.Value = 0;
    }

    private void InvalidateSample(object sender, RoutedEventArgs e)
    {
        if (IsLoaded) PlaceTile();
    }

    private void GrabScreen(object sender, MouseButtonEventArgs e)
    {
        dragOrigin = preview;
        grab = e.GetPosition(ScreenGrid);
        RemoteTile.CaptureMouse();
    }

    private void DragScreen(object sender, MouseEventArgs e)
    {
        if (!RemoteTile.IsMouseCaptured || dragOrigin == null) return;
        var delta = e.GetPosition(ScreenGrid) - grab;
        if (delta.Length < 2 && preview == dragOrigin) return;
        var (side, offset) = dragOrigin.Snap(delta.X, delta.Y, ScreenSide.SelectedIndex);
        ScreenSide.SelectedIndex = side;
        ScreenOffset.Value = offset;
    }

    private void ReleaseScreen(object sender, MouseEventArgs e) => dragOrigin = null;

    private void PositionScreen(object sender, MouseButtonEventArgs e)
    {
        if (!RemoteTile.IsMouseCaptured) return;
        DragScreen(sender, e);
        RemoteTile.ReleaseMouseCapture();
    }

    private void DisableEdge(object sender, RoutedEventArgs e) => ClearEdge();

    private void ClearEdge()
    {
        InputAction(s => s.DisableEdge());
        mappedSide = null;
        armed = false;
        EdgeHint.Text = I18n.T("ui.pointer_area_esc_takes_back_control");
        LayoutHint.Text = "";
        if (preview != null) PreviewRange.Text = preview.Edge(DeadZone.Value, AlongEdge.Value).Hint;
    }

    private void ShowMapping(PeerEvent ev)
    {
        mappedSide = ev.Side;
        armed = false;
        if (!ev.Valid) { ClearEdge(); return; }
        if (mappedSide != null)
        {
            string label = mappedSide switch { "left" => I18n.T("ui.left_2"), "top" => I18n.T("ui.above_2"), "right" => I18n.T("ui.right_2"), _ => I18n.T("ui.below_2") };
            EdgeHint.Text = I18n.T("ui.move_to_the_edge_to_request", $"{label}");
        }
        PreviewRange.Text = "";
        LayoutHint.Text = ev.LayoutCaption();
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
            EdgeHint.Text = I18n.T("ui.pointer_area_esc_takes_back_control");
            LayoutHint.Text = I18n.T("ui.checking_layout");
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
                PreviewRange.Text = "";
                LayoutHint.Text = ev.LayoutCaption();
            }, "layout",d.Fingerprint,sample);
        }
        catch (Exception ex) { LayoutHint.Text = I18n.Advice(ex.Message); }
        finally { PreviewBox.IsEnabled = true; }
    }
}
