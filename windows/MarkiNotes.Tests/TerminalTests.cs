using System.Diagnostics;
using System.Text;
using System.Text.RegularExpressions;
using MarkiNotes.Terminal;
using Xunit;

namespace MarkiNotes;

public sealed class TerminalTests
{
    [Fact]
    public async Task ReadsOutputAndExitCode()
    {
        if (!OperatingSystem.IsWindows()) return;
        using var shell = PseudoConsole.Start(Path.Combine(Environment.SystemDirectory, "cmd.exe"),
            "/d /c \"echo markinotes-ok & exit /b 7\"", Path.GetTempPath(), 80, 24);
        var output = new StringBuilder();
        var exit = await shell.ReadToExitAsync(text =>
        {
            output.Append(text);
            return Task.CompletedTask;
        }).WaitAsync(TimeSpan.FromSeconds(10));
        Assert.Equal(7, exit);
        Assert.Contains("markinotes-ok", output.ToString());
    }

    [Fact]
    public async Task AcceptsInputAndClosesTheProcessTree()
    {
        if (!OperatingSystem.IsWindows()) return;
        var executable = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
        using var shell = PseudoConsole.Start(executable, "-NoLogo -NoProfile", Path.GetTempPath(), 80, 24);
        var childId = new TaskCompletionSource<int>(TaskCreationOptions.RunContinuationsAsynchronously);
        var prompt = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var output = new StringBuilder();
        var exit = shell.ReadToExitAsync(text =>
        {
            output.Append(text);
            if (output.ToString().Contains(">")) prompt.TrySetResult();
            var match = Regex.Match(output.ToString(), @"child-id:(\d+)");
            if (match.Success) childId.TrySetResult(int.Parse(match.Groups[1].Value));
            return Task.CompletedTask;
        });
        try { await prompt.Task.WaitAsync(TimeSpan.FromSeconds(8)); }
        catch (TimeoutException) { throw new InvalidOperationException($"PowerShell prompt never arrived: {output}"); }
        shell.Resize(110, 32);
        shell.Write("$p = Start-Process powershell.exe -NoNewWindow -PassThru -ArgumentList '-NoProfile','-Command','Start-Sleep -Seconds 120'; Write-Output ('child-id:' + $p.Id)\r");
        int id;
        try { id = await childId.Task.WaitAsync(TimeSpan.FromSeconds(8)); }
        catch (TimeoutException) { throw new InvalidOperationException($"PowerShell child did not start: {output}"); }
        using var child = Process.GetProcessById(id);
        shell.Dispose();
        await exit.WaitAsync(TimeSpan.FromSeconds(10));
        await child.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(10));
        Assert.True(child.HasExited);
    }
}
