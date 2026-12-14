using System.IO;
using System.Windows;

namespace CrossDevice;

public partial class App : Application
{
    private Mutex? instance;

    private async void Launch(object sender, StartupEventArgs e)
    {
        if (e.Args is ["--smoke-test"])
        {
            var temp = Directory.CreateTempSubdirectory("CrossDevice-WPF-");
            try
            {
                var test = new MainWindow(temp.FullName);
                ShutdownMode = ShutdownMode.OnExplicitShutdown;
                test.Show();
                await test.SmokeTest().WaitAsync(TimeSpan.FromSeconds(25));
                await test.Shutdown();
                test.Close();
                temp.Delete(true);
                Shutdown(0);
            }
            catch (Exception error)
            {
                Console.Error.WriteLine(error);
                Shutdown(1);
            }
            return;
        }
        instance = new Mutex(true, @"Local\CrossDevice.Desktop", out var first);
        if (!first)
        {
            MessageBox.Show("CrossDevice 已在运行。", "CrossDevice");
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
            MessageBox.Show(error.Message, "无法启动 CrossDevice", MessageBoxButton.OK, MessageBoxImage.Error);
            Shutdown(1);
        }
    }
}
