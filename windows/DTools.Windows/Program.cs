using System;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace DTools;

/// Entry point.
///
///   D-Tools.exe                         start the tray app (installs itself first when run from Downloads)
///   D-Tools.exe --tool &lt;id&gt; &lt;files…&gt;   run a file tool (Explorer right-click menu)
///   D-Tools.exe --send &lt;files…&gt;        send to FlexDrop (Send to menu)
///   D-Tools.exe dtools://auth?…         Google sign-in hand-back
///   D-Tools.exe --uninstall
///
/// Only one copy runs. Later launches hand their arguments to it over a named pipe, so selecting
/// 30 photos and choosing a tool still becomes one job.
public static class Program
{
    public const string MutexName = @"Local\DeweysWorld.DTools.Primary";
    public const string PipeName = "DeweysWorld.DTools.Pipe";

    [STAThread]
    public static int Main(string[] args)
    {
        // After a self-update the new copy waits for the old one to quit.
        var wait = Array.IndexOf(args, "--wait-pid");
        if (wait >= 0 && wait + 1 < args.Length && int.TryParse(args[wait + 1], out var pid))
        {
            try { Process.GetProcessById(pid).WaitForExit(15000); } catch { }
            args = args.Where((_, i) => i != wait && i != wait + 1).ToArray();
        }

        if (args.Contains("--uninstall"))
        {
            Installer.Uninstall(interactive: !args.Contains("--quiet"));
            return 0;
        }

        // Running the downloaded .exe: install into %LOCALAPPDATA%\Programs\D-Tools and hand over.
        if (!AppInfo.IsInstalledCopy && !args.Contains("--portable") && args.Length == 0)
        {
            return Installer.InstallFromDownload() ? 0 : 1;
        }

        using var mutex = new Mutex(true, MutexName, out bool primary);
        if (!primary)
        {
            // Let the running copy bring its window to the front for us.
            AllowSetForegroundWindow(-1);
            Forward(args.Length == 0 ? ["--show"] : args, tries: 25);
            return 0;
        }
        return RunApp(args);
    }

    // Separate method so forwarding launches never load WPF.
    [System.Runtime.CompilerServices.MethodImpl(System.Runtime.CompilerServices.MethodImplOptions.NoInlining)]
    static int RunApp(string[] args)
    {
        var app = new App();
        app.InitializeComponent();
        app.StartupArgs = args;
        return app.Run();
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    static extern bool AllowSetForegroundWindow(int processId);

    /// Sends arguments to the running copy. Retries while it is still starting up.
    public static bool Forward(string[] args, int tries)
    {
        var payload = JsonSerializer.Serialize(new { cwd = Environment.CurrentDirectory, args });
        for (int i = 0; i < tries; i++)
        {
            try
            {
                using var pipe = new NamedPipeClientStream(".", PipeName, PipeDirection.Out);
                pipe.Connect(400);
                var bytes = Encoding.UTF8.GetBytes(payload);
                pipe.Write(bytes, 0, bytes.Length);
                pipe.Flush();
                return true;
            }
            catch { Thread.Sleep(200); }
        }
        return false;
    }

    /// Listens for forwarded launches; calls `onArgs` on a background thread.
    public static void Listen(Action<string, string[]> onArgs, CancellationToken ct)
    {
        Task.Run(async () =>
        {
            while (!ct.IsCancellationRequested)
            {
                try
                {
                    await using var server = new NamedPipeServerStream(PipeName, PipeDirection.In,
                        NamedPipeServerStream.MaxAllowedServerInstances, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
                    await server.WaitForConnectionAsync(ct);
                    using var ms = new MemoryStream();
                    await server.CopyToAsync(ms, ct);
                    var doc = JsonDocument.Parse(ms.ToArray());
                    var cwd = doc.RootElement.GetProperty("cwd").GetString() ?? "";
                    var a = doc.RootElement.GetProperty("args").EnumerateArray().Select(e => e.GetString() ?? "").ToArray();
                    onArgs(cwd, a);
                }
                catch (OperationCanceledException) { return; }
                catch { await Task.Delay(100); }
            }
        }, ct);
    }
}
