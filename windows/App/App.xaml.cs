using System.IO;
using System.Windows;

namespace CrossDevice;

public partial class App : Application
{
    private Mutex? instance;

    private async void Launch(object sender, StartupEventArgs e)
    {
        if (e.Args is ["--smoke-test"] or ["--smoke-test", "--pickers"])
        {
            var temp = Directory.CreateTempSubdirectory("CrossDevice-WPF-");
            try
            {
                ShutdownMode = ShutdownMode.OnExplicitShutdown;
                var pickers = e.Args.Length == 2;
                var snapshots = Environment.GetEnvironmentVariable("CROSSDEVICE_SMOKE_SNAPSHOTS");
                string? previous = null;
                foreach (var name in new[] { "first", "second", "first" })
                {
                    var test = new MainWindow(Path.Combine(temp.FullName, name));
                    try
                    {
                        test.Show();
                        var id = await test.SmokeTest(pickers && previous == null, name == "second", previous == null ? snapshots : null)
                            .WaitAsync(TimeSpan.FromSeconds(pickers ? 150 : snapshots != null ? 40 : 18));
                        if (previous == null) previous = id;
                        else if ((id == previous) != (name == "first"))
                            throw new InvalidOperationException("Profile isolation or reopen failed");
                    }
                    catch
                    {
                        await test.Shutdown();
                        throw;
                    }
                }
                Shutdown(0);
            }
            catch (Exception error)
            {
                Console.Error.WriteLine(error);
                Shutdown(1);
            }
            finally { temp.Delete(true); }
            return;
        }
        instance = new Mutex(true, @"Local\CrossDevice.Desktop", out var first);
        if (!first)
        {
            MessageBox.Show(I18n.T("ui.crossdevice_is_already_running"), "CrossDevice");
            Shutdown();
            return;
        }
        try
        {
            var root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "CrossDevice", "Desktop");
            new MainWindow(root).Show();
        }
        catch (Exception error)
        {
            MessageBox.Show(I18n.Advice(error.Message), I18n.T("ui.cannot_start_crossdevice"), MessageBoxButton.OK, MessageBoxImage.Error);
            Shutdown(1);
        }
    }
}
