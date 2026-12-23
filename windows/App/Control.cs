using System.Net;
using Microsoft.Win32;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace CrossDevice;

public partial class MainWindow
{
    private InputSession? session;
    private long lastMove;
    private bool ending;

    private void SelectInputPeer(object sender, SelectionChangedEventArgs e)
    {
        var device = InputDevices.SelectedItem as Device;
        ExchangeScreens.IsChecked = false;
        ScreenSnapshot(null);
        InputFingerprint.Text = device?.Fingerprint ?? I18n.T("ui.pair_a_device_first_4");
        InputAddress.Text = IPEndPoint.TryParse(device?.Address ?? "", out var endpoint)
            ? new IPEndPoint(endpoint.Address, 49182).ToString() : "";
    }

    private void ShowInput()
    {
        var current = session;
        armed = false;
        InputForm.IsEnabled = current == null;
        PreviewBox.IsEnabled = current == null || current.Phase == "local";
        EndInput.Visibility = current == null ? Visibility.Collapsed : Visibility.Visible;
        Request.Visibility = current is { Hosting: false, Phase: "local" } ? Visibility.Visible : Visibility.Collapsed;
        Accept.Visibility = Reject.Visibility = current is { Hosting: true, Phase: "pending" } ?
            Visibility.Visible : Visibility.Collapsed;
        Take.Visibility = current is { Phase: "remote" } or { Hosting: false, Phase: "pending" }
            ? Visibility.Visible : Visibility.Collapsed;
        InputLine.IsEnabled = SendLine.IsEnabled = current?.Sending == true;
        Editor.IsReadOnly = current?.Hosting == false;
        if (current?.Phase != "remote") Marker.Visibility = Visibility.Collapsed;
        InputState.Text = current?.Phase switch
        {
            "pending" => I18n.T("ui.awaiting_consent"),
            "remote" => current.Hosting ? I18n.T("ui.peer_controls_this_area_edit_locally") : I18n.T("ui.controlling_the_peer_area"),
            "local" => I18n.T("ui.local_control"),
            "suspended" => I18n.T("ui.session_suspended"),
            "withdrawing" => I18n.T("ui.withdrawing"),
            "deciding" => I18n.T("ui.confirming"),
            null => I18n.T("ui.session_ended"),
            _ => I18n.T("ui.connecting")
        };
    }

    private async void Host(object sender, RoutedEventArgs e) => await StartInput(true);
    private async void Join(object sender, RoutedEventArgs e) => await StartInput(false);

    private async Task StartInput(bool host)
    {
        if (session != null) return;
        if (InputDevices.SelectedItem is not Device d) { InputState.Text = I18n.T("ui.pair_a_device_first_4"); return; }
        ending = false;
        var screens = ExchangeScreens.IsChecked == true ? displays : null;
        ExchangeScreens.IsChecked = false;
        session = new InputSession(peer, host);
        SystemEvents.SessionSwitch += SessionChanged;
        SystemEvents.PowerModeChanged += PowerChanged;
        ShowInput();
        string? error = null;
        try
        {
            await session.Run(host ? "0.0.0.0:49182" : InputAddress.Text.Trim(), d.Fingerprint, ev =>
            {
                if (ending || closing) return;
                if (ev.Event == "listening") InputState.Text = I18n.T("ui.waiting_for_peer_2") + LocalEndpoint(ev.Address);
                if (ev.Event == "state") ShowInput();
                if (ev.Event == "screens") ScreenSnapshot(ev);
                if (ev.Event == "mapped") ShowMapping(ev);
                if (ev.Event != "input") return;
                if (ev.Input.TryGetProperty("Text", out var text))
                {
                    var caret = Editor.CaretIndex;
                    Editor.Select(caret, 0);
                    var value = text.GetString()!;
                    Editor.SelectedText = value;
                    Editor.CaretIndex = caret + value.Length;
                }
                if (ev.Input.TryGetProperty("Move", out var move))
                {
                    Canvas.SetLeft(Marker, move.GetProperty("x").GetDouble() / 65535 * Math.Max(0, Pad.ActualWidth - Marker.Width));
                    Canvas.SetTop(Marker, move.GetProperty("y").GetDouble() / 65535 * Math.Max(0, Pad.ActualHeight - Marker.Height));
                    Marker.Visibility = Visibility.Visible;
                }
            },screens);
        }
        catch (Exception ex) { if (!ending) error = I18n.Advice(ex.Message); }
        finally
        {
            SystemEvents.SessionSwitch -= SessionChanged;
            SystemEvents.PowerModeChanged -= PowerChanged;
            session = null;
            ScreenSnapshot(null);
            InputLine.Clear();
            ShowInput();
            if (error != null) InputState.Text = error;
        }
    }

    private void SessionChanged(object? sender,SessionSwitchEventArgs args) =>
        Dispatcher.InvokeAsync(FinishInput,System.Windows.Threading.DispatcherPriority.Send);
    private void PowerChanged(object? sender,PowerModeChangedEventArgs args)
    {
        if (args.Mode is PowerModes.Suspend or PowerModes.Resume)
            Dispatcher.InvokeAsync(FinishInput,System.Windows.Threading.DispatcherPriority.Send);
    }
    private void EscapeControl(object sender, KeyEventArgs e)
    {
        if (session == null || e.Key != Key.Escape) return;
        TakeControl(sender,e);
        e.Handled = true;
    }

    private void FinishInput()
    {
        ending = true;
        session?.End();
        Marker.Visibility = Visibility.Collapsed;
    }

    private void InputAction(Action<InputSession> action)
    {
        if (session == null || ending) return;
        try { action(session); }
        catch (ArgumentException e) { InputState.Text = I18n.Advice(e.Message); }
        catch (Exception e) { FinishInput(); InputState.Text = I18n.Advice(e.Message); }
    }

    private void RequestControl(object sender, RoutedEventArgs e) => InputAction(s => s.Request());
    private void DecideControl(object sender, RoutedEventArgs e) => InputAction(s => { s.Decide(sender == Accept); ShowInput(); });
    private void TakeControl(object? sender, EventArgs e) => InputAction(s => { s.Take(); ShowInput(); });
    private void EndSession(object sender, RoutedEventArgs e) => FinishInput();
    private void SendInput(object sender, RoutedEventArgs e) => InputAction(s => { s.Send(InputLine.Text); InputLine.Clear(); });

    private void MovePointer(object sender, MouseEventArgs e)
    {
        var p = e.GetPosition(Pad);
        static ushort Scale(double p, double size) => (ushort)Math.Round(Math.Clamp(p / Math.Max(1, size), 0, 1) * 65535);
        var x = Scale(p.X, Pad.ActualWidth);
        var y = Scale(p.Y, Pad.ActualHeight);
        if (session is { Hosting: false, Phase: "local" } && mappedSide is { } side && IsActive
            && WindowStyle != WindowStyle.None && e.LeftButton == MouseButtonState.Released
            && e.MiddleButton == MouseButtonState.Released && e.RightButton == MouseButtonState.Released)
        {
            var distance = side switch { "left" => p.X, "top" => p.Y, "right" => Pad.ActualWidth-p.X, _ => Pad.ActualHeight-p.Y };
            if (distance > 12) armed = true;
            if (armed && distance is >= 0 and <= 5)
            {
                armed = false;
                InputAction(s => s.Border(side, x, y));
            }
        }
        if (session is { Hosting: false, Phase: "pending" } pending
            && Environment.TickCount64 - lastMove >= 16)
        {
            lastMove = Environment.TickCount64;
            pending.PreviewPosition(x, y);
        }
        if (session?.Sending != true || Environment.TickCount64 - lastMove < 16) return;
        lastMove = Environment.TickCount64;
        InputAction(s => s.Move(x, y));
    }
}
