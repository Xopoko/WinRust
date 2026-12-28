// Windowless entry point for Task Scheduler and the user's shortcut.
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;

internal static class CheckHost
{
    [DllImport("shell32.dll")]
    private static extern int SHQueryUserNotificationState(out int state);

    [STAThread]
    private static int Main(string[] args)
    {
        var dir = AppDomain.CurrentDomain.BaseDirectory;
        string mode = "";
        if (args.Length != 0)
        {
            if (args.Length != 1 || (args[0] != "-Manual" && args[0] != "-CheckOnly")) return 2;
            mode = " " + args[0];
        }
        try
        {
            // Defer background notifications while locked, presenting or gaming.
            int state;
            if (mode == "" && SHQueryUserNotificationState(out state) == 0 &&
                (state == 1 || state == 3 || state == 4 || state == 6)) return 0;

            var host = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                                    "PowerShell", "7", "pwsh.exe");
            var script = Path.Combine(dir, "Check.ps1");
            var options = new ProcessStartInfo {
                FileName = host,
                Arguments = "-NoLogo -NoProfile -NonInteractive -STA -File \"" + script + "\"" + mode,
                WorkingDirectory = dir, UseShellExecute = false, CreateNoWindow = true,
                WindowStyle = ProcessWindowStyle.Hidden
            };
            using (var child = Process.Start(options))
            {
                child.WaitForExit();
                return child.ExitCode;
            }
        }
        catch (Exception ex)
        {
            File.AppendAllText(Path.Combine(dir, "updates.log"),
                DateTime.Now.ToString("s") + "  " + ex.Message + Environment.NewLine);
            return 1;
        }
    }
}
