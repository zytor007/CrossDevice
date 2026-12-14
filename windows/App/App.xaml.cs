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
                ShutdownMode = ShutdownMode.OnExplicitShutdown;
                string? previous = null;
                foreach (var name in new[] { "first", "second", "first" })
                {
                    var test = new MainWindow(Path.Combine(temp.FullName, name));
                    try
                    {
                        test.Show();
                        var id = await test.SmokeTest().WaitAsync(TimeSpan.FromSeconds(15));
                        if (previous == null) previous = id;
                        else if ((id == previous) != (name == "first"))
                            throw new InvalidOperationException("Profile isolation or reopen failed");
                    }
                    finally
                    {
                        await test.Shutdown();
                        test.Close();
                    }
                    await test.VerifyPortReleased();
                }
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
