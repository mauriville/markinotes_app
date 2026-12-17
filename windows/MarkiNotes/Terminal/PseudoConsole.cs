using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace MarkiNotes.Terminal;

internal sealed partial class PseudoConsole : IDisposable
{
    private readonly SafeFileHandle job;
    private readonly FileStream input;
    private readonly StreamReader output;
    private readonly Process process;
    private nint console;
    private volatile bool closed;

    private PseudoConsole(nint console, SafeFileHandle job, Process process, SafeFileHandle input, SafeFileHandle output)
    {
        this.console = console;
        this.job = job;
        this.process = process;
        this.input = new FileStream(input, FileAccess.Write);
        this.output = new StreamReader(new FileStream(output, FileAccess.Read), Encoding.UTF8, false);
    }

    public static PseudoConsole Start(string executable, string arguments, string directory, short columns, short rows)
    {
        Check(CreatePipe(out var nativeInput, out var input, 0, 0));
        using (nativeInput)
        {
            try
            {
                Check(CreatePipe(out var output, out var nativeOutput, 0, 0));
                using (nativeOutput)
                {
                    try { return StartProcess(nativeInput, nativeOutput, input, output); }
                    catch { output.Dispose(); throw; }
                }
            }
            catch { input.Dispose(); throw; }
        }

        PseudoConsole StartProcess(SafeFileHandle nativeInput, SafeFileHandle nativeOutput,
            SafeFileHandle input, SafeFileHandle output)
        {
            Marshal.ThrowExceptionForHR(CreatePseudoConsole(new(columns, rows), nativeInput, nativeOutput, 0, out var console));
            var job = CreateJobObject(0, null);
            try
            {
                Check(!job.IsInvalid);
                var limits = new JobLimits { Basic = new BasicLimits { Flags = 0x2000 } }; // KILL_ON_JOB_CLOSE
                Check(SetInformationJobObject(job, 9, ref limits, (uint)Marshal.SizeOf<JobLimits>()));
                nuint bytes = 0;
                InitializeProcThreadAttributeList(0, 1, 0, ref bytes);
                var list = Marshal.AllocHGlobal(checked((nint)bytes));
                try
                {
                    Check(InitializeProcThreadAttributeList(list, 1, 0, ref bytes));
                    try
                    {
                        Check(UpdateProcThreadAttribute(list, 0, 0x00020016, console, (nuint)nint.Size, 0, 0));
                        var startup = new StartupInfoEx
                        {
                            // Leave standard handles null so a redirected parent cannot bypass ConPTY.
                            Info = new StartupInfo { Size = (uint)Marshal.SizeOf<StartupInfoEx>(), Flags = 0x100 },
                            Attributes = list
                        };
                        const uint extendedStartupAndSuspended = 0x00080004;
                        Check(CreateProcess(executable, new StringBuilder($"\"{executable}\" {arguments}"), 0, 0, false,
                            extendedStartupAndSuspended, 0, directory, ref startup, out var child));
                        using var handle = new SafeFileHandle(child.Process, true);
                        using var thread = new SafeFileHandle(child.Thread, true);
                        Process? process = null;
                        try
                        {
                            Check(AssignProcessToJobObject(job, handle));
                            process = Process.GetProcessById(child.ProcessId);
                            // Take a process handle before resuming, including for short-lived commands.
                            _ = process.Handle;
                            Check(ResumeThread(thread) != uint.MaxValue);
                            return new PseudoConsole(console, job, process, input, output);
                        }
                        catch
                        {
                            TerminateProcess(handle, 1);
                            process?.Dispose();
                            throw;
                        }
                    }
                    finally { DeleteProcThreadAttributeList(list); }
                }
                finally { Marshal.FreeHGlobal(list); }
            }
            catch
            {
                job.Dispose();
                // A failure must not leave the output reader paired with a closing console.
                output.Dispose();
                ClosePseudoConsole(console);
                throw;
            }
        }
    }

    public async Task<int> ReadToExitAsync(Func<string, Task> write)
    {
        // ConPTY pipes are synchronous. Drain output while the process and pseudo-console close.
        var drain = Task.Run(async () =>
        {
            var buffer = new char[4096];
            try
            {
                int count;
                while ((count = output.Read(buffer, 0, buffer.Length)) != 0)
                {
                    var text = new string(buffer, 0, count);
                    if (char.IsHighSurrogate(buffer[count - 1]))
                    {
                        var low = output.Read();
                        if (low != -1) text += (char)low;
                    }
                    await write(text).ConfigureAwait(false);
                }
            }
            catch (Exception error) when (closed && error is IOException or ObjectDisposedException) { }
        });
        try
        {
            await process.WaitForExitAsync().ConfigureAwait(false);
            var exitCode = process.ExitCode;
            CloseSession();
            await drain.ConfigureAwait(false);
            return exitCode;
        }
        finally
        {
            output.Dispose();
            process.Dispose();
        }
    }

    public void Write(string text)
    {
        if (closed) return;
        var bytes = Encoding.UTF8.GetBytes(text);
        input.Write(bytes);
        input.Flush();
    }

    public void Resize(short columns, short rows)
    {
        lock (job)
        {
            if (closed) return;
            Marshal.ThrowExceptionForHR(ResizePseudoConsole(console, new(columns, rows)));
        }
    }

    public void Dispose() => CloseSession();

    private void CloseSession()
    {
        lock (job)
        {
            if (closed) return;
            closed = true;
            job.Dispose();
            var handle = console;
            console = 0;
            _ = Task.Run(() =>
            {
                try { input.Dispose(); }
                catch (IOException) { }
                ClosePseudoConsole(handle);
            });
        }
    }

    private static void Check(bool success)
    {
        if (!success) throw new Win32Exception(Marshal.GetLastWin32Error());
    }

    [StructLayout(LayoutKind.Sequential)]
    private readonly record struct Coord(short Columns, short Rows);

    [StructLayout(LayoutKind.Sequential)]
    private struct StartupInfo
    {
        public uint Size;
        public nint Reserved, Desktop, Title;
        public uint X, Y, XSize, YSize, XChars, YChars, Fill, Flags;
        public ushort ShowWindow, ReservedBytes;
        public nint ReservedPointer, StdIn, StdOut, StdErr;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct StartupInfoEx { public StartupInfo Info; public nint Attributes; }

    [StructLayout(LayoutKind.Sequential)]
    private struct ChildProcess { public nint Process, Thread; public int ProcessId, ThreadId; }

    [StructLayout(LayoutKind.Sequential)]
    private struct BasicLimits
    {
        public long ProcessTime, JobTime;
        public uint Flags;
        public nuint MinimumWorkingSet, MaximumWorkingSet;
        public uint Processes;
        public nuint Affinity;
        public uint Priority, Scheduling;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JobLimits
    {
        public BasicLimits Basic;
        public ulong Reads, Writes, OtherOps, ReadBytes, WrittenBytes, OtherBytes;
        public nuint ProcessMemory, JobMemory, PeakProcessMemory, PeakJobMemory;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CreatePipe(out SafeFileHandle read, out SafeFileHandle write, nint attributes, uint size);
    [DllImport("kernel32.dll")]
    private static extern int CreatePseudoConsole(Coord size, SafeFileHandle input, SafeFileHandle output, uint flags, out nint console);
    [DllImport("kernel32.dll")]
    private static extern int ResizePseudoConsole(nint console, Coord size);
    [DllImport("kernel32.dll")]
    private static extern void ClosePseudoConsole(nint console);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool InitializeProcThreadAttributeList(nint list, int count, int flags, ref nuint size);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool UpdateProcThreadAttribute(nint list, uint flags, nuint attribute, nint value, nuint size, nint previous, nint returned);
    [DllImport("kernel32.dll")]
    private static extern void DeleteProcThreadAttributeList(nint list);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateProcess(string application, StringBuilder command, nint processAttributes, nint threadAttributes,
        bool inheritHandles, uint flags, nint environment, string directory, ref StartupInfoEx info, out ChildProcess process);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateJobObject(nint attributes, string? name);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetInformationJobObject(SafeFileHandle job, int type, ref JobLimits limits, uint size);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool AssignProcessToJobObject(SafeFileHandle job, SafeFileHandle process);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint ResumeThread(SafeFileHandle thread);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool TerminateProcess(SafeFileHandle process, uint exitCode);
}
