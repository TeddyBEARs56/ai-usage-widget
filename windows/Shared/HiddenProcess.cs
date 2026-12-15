// 보이지 않게 띄우는 CLI(claude·codex·agy) — 값을 묻거나 업데이트할 때 쓴다.
// Windows 에서는 화면에 없는 데스크톱(AIUsageHidden)에서 띄운다. CreateNoWindow 만으로는 그 CLI 가 다시 띄우는
// 프로그램(MCP 서버·셸·업데이트 도우미 등)이 새 콘솔 창을 열 수 있어, 순간 반짝이며 초점을 가져가는 일이 생긴다.
// 다른 데스크톱에 만든 창은 지금 화면에 나오지 않고 초점도 가져가지 못한다. 데스크톱을 못 만들면 예전처럼(CreateNoWindow) 띄운다.
// 맥(시험용 dotnet 실행)에서는 늘 System.Diagnostics.Process 로 띄운다.

using System.ComponentModel;
using System.Diagnostics;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace AIUsage;

public sealed class HiddenProcess : IDisposable
{
    public StreamWriter StandardInput { get; }
    public StreamReader StandardOutput { get; }
    /// 오류 출력(끝까지 모아 둔다 — 쌓여서 멈추지 않게 늘 읽는다)
    public Task<string> StandardError { get; }
    readonly Process process;
    readonly IDisposable[] owned;
    // 숨긴 데스크톱에서 띄운 것은 Process 가 직접 띄운 게 아니라 끝 코드를 이 핸들로 읽는다
    readonly SafeProcessHandle? handle;
    /// 화면에 없는 데스크톱에서 띄웠는지(기록·시험용)
    public bool OnHiddenDesktop { get; }

    HiddenProcess(Process process, StreamWriter input, StreamReader output, StreamReader error, SafeProcessHandle? handle,
                  params IDisposable[] owned)
    {
        this.process = process;
        this.handle = handle;
        StandardInput = input;
        StandardOutput = output;
        StandardError = error.ReadToEndAsync();
        OnHiddenDesktop = handle is not null;
        this.owned = owned;
    }

    public int Id => process.Id;
    public bool HasExited => process.HasExited;
    public int ExitCode => handle is null ? process.ExitCode
        : GetExitCodeProcess(handle, out var code) ? code : throw new InvalidOperationException("exit code");
    public Task WaitForExitAsync(CancellationToken token = default) => process.WaitForExitAsync(token);

    /// 끝나지 않았으면 그 CLI 가 띄운 것까지 모두 끈다
    public void KillTree()
    {
        try { if (!process.HasExited) process.Kill(entireProcessTree: true); }
        catch (Exception e) when (e is InvalidOperationException or Win32Exception or NotSupportedException) { }
    }

    public void Dispose()
    {
        try { StandardInput.Dispose(); } catch (IOException) { }
        StandardOutput.Dispose();
        foreach (var item in owned) item.Dispose();
        process.Dispose();
    }

    /// 띄운다. 못 띄우면 Win32Exception·InvalidOperationException(Process.Start 와 같다).
    /// start 의 FileName·Arguments(또는 ArgumentList)·WorkingDirectory·Environment·StandardOutputEncoding·StandardInputEncoding 만 쓴다.
    public static HiddenProcess Start(ProcessStartInfo start)
    {
        if (OperatingSystem.IsWindows() && HiddenDesktop.Name is { } desktop && !ForceVisible)
        {
            try { return StartOnDesktop(start, desktop); }
            catch (Win32Exception e) { HiddenDesktop.Failed($"띄우지 못함({e.NativeErrorCode}): {start.FileName}"); }
        }
        return StartPlain(start);
    }

    /// 시험: AIUSAGE_HIDDEN_DESKTOP=0 이면 예전처럼 띄운다
    static bool ForceVisible => Environment.GetEnvironmentVariable("AIUSAGE_HIDDEN_DESKTOP") == "0";

    static HiddenProcess StartPlain(ProcessStartInfo template)
    {
        var start = new ProcessStartInfo
        {
            FileName = template.FileName,
            WorkingDirectory = template.WorkingDirectory,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true,
            StandardOutputEncoding = template.StandardOutputEncoding,
            StandardErrorEncoding = template.StandardOutputEncoding,
            StandardInputEncoding = template.StandardInputEncoding,
        };
        if (template.ArgumentList.Count > 0) foreach (var arg in template.ArgumentList) start.ArgumentList.Add(arg);
        else start.Arguments = template.Arguments;
        foreach (var (key, value) in template.Environment) start.Environment[key] = value;
        var process = new Process { StartInfo = start };
        try
        {
            if (!process.Start()) throw new InvalidOperationException("not started");
        }
        catch
        {
            process.Dispose();
            throw;
        }
        return new HiddenProcess(process, process.StandardInput, process.StandardOutput, process.StandardError, handle: null);
    }

    static HiddenProcess StartOnDesktop(ProcessStartInfo start, string desktop)
    {
        var commandLine = new StringBuilder(Quote(start.FileName));
        if (start.ArgumentList.Count > 0) foreach (var arg in start.ArgumentList) commandLine.Append(' ').Append(Quote(arg));
        else if (!string.IsNullOrEmpty(start.Arguments)) commandLine.Append(' ').Append(start.Arguments);

        // 아이 쪽 끝만 물려줄 수 있는 파이프 셋(입력·출력·오류)
        var stdin = new AnonymousPipeServerStream(PipeDirection.Out, HandleInheritability.Inheritable);
        var stdout = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable);
        var stderr = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable);
        var attributes = IntPtr.Zero;
        var handles = IntPtr.Zero;
        var environment = IntPtr.Zero;
        Process? process = null;
        var info = new PROCESS_INFORMATION();
        try
        {
            // 이 세 핸들만 물려준다(동시에 띄우는 다른 CLI 의 파이프가 섞여 들어가 그 파이프가 닫히지 않는 일이 없게)
            handles = Marshal.AllocHGlobal(IntPtr.Size * 3);
            Marshal.WriteIntPtr(handles, 0, stdin.ClientSafePipeHandle.DangerousGetHandle());
            Marshal.WriteIntPtr(handles, IntPtr.Size, stdout.ClientSafePipeHandle.DangerousGetHandle());
            Marshal.WriteIntPtr(handles, IntPtr.Size * 2, stderr.ClientSafePipeHandle.DangerousGetHandle());
            var size = IntPtr.Zero;
            InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref size);
            attributes = Marshal.AllocHGlobal(size);
            if (!InitializeProcThreadAttributeList(attributes, 1, 0, ref size)) throw new Win32Exception();
            if (!UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, handles, IntPtr.Size * 3, IntPtr.Zero, IntPtr.Zero))
                throw new Win32Exception();

            var startup = new STARTUPINFOEX();
            startup.StartupInfo.cb = Marshal.SizeOf<STARTUPINFOEX>();
            startup.StartupInfo.lpDesktop = desktop;
            startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
            startup.StartupInfo.wShowWindow = 0;  // SW_HIDE
            startup.StartupInfo.hStdInput = stdin.ClientSafePipeHandle.DangerousGetHandle();
            startup.StartupInfo.hStdOutput = stdout.ClientSafePipeHandle.DangerousGetHandle();
            startup.StartupInfo.hStdError = stderr.ClientSafePipeHandle.DangerousGetHandle();
            startup.lpAttributeList = attributes;

            // 환경 변수(넘겨준 값을 더한 지금 프로세스의 것) — 이름 순, 「이름=값\0…\0\0」
            var block = new StringBuilder();
            foreach (var (key, value) in start.Environment.OrderBy(p => p.Key, StringComparer.OrdinalIgnoreCase))
                if (value is not null) block.Append(key).Append('=').Append(value).Append('\0');
            environment = Marshal.StringToHGlobalUni(block.Append('\0').ToString());
            var workingDirectory = string.IsNullOrEmpty(start.WorkingDirectory) ? null : start.WorkingDirectory;
            if (!CreateProcessW(null, commandLine, IntPtr.Zero, IntPtr.Zero, true,
                                CREATE_NO_WINDOW | EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT, environment, workingDirectory,
                                ref startup, out info))
                throw new Win32Exception();
            // 프로세스 핸들을 쥐고 있는 동안에는 pid 가 다른 프로세스에 다시 쓰이지 않는다
            process = Process.GetProcessById(info.dwProcessId);
        }
        catch
        {
            stdin.Dispose();
            stdout.Dispose();
            stderr.Dispose();
            if (info.hProcess != IntPtr.Zero)
            {
                TerminateProcess(info.hProcess, 1);
                CloseHandle(info.hProcess);
            }
            throw;
        }
        finally
        {
            if (info.hThread != IntPtr.Zero) CloseHandle(info.hThread);
            if (attributes != IntPtr.Zero)
            {
                DeleteProcThreadAttributeList(attributes);
                Marshal.FreeHGlobal(attributes);
            }
            if (handles != IntPtr.Zero) Marshal.FreeHGlobal(handles);
            if (environment != IntPtr.Zero) Marshal.FreeHGlobal(environment);
            // 아이 쪽 끝은 아이에게 넘어갔으니 이쪽 것은 닫는다(아이가 끝나면 읽기가 끝나게)
            try
            {
                stdin.DisposeLocalCopyOfClientHandle();
                stdout.DisposeLocalCopyOfClientHandle();
                stderr.DisposeLocalCopyOfClientHandle();
            }
            catch (ObjectDisposedException) { }  // 못 띄워서 이미 닫았다
        }
        var processHandle = new SafeProcessHandle(info.hProcess, ownsHandle: true);
        var outputEncoding = start.StandardOutputEncoding ?? Encoding.UTF8;
        var input = new StreamWriter(stdin, start.StandardInputEncoding ?? new UTF8Encoding(false)) { AutoFlush = true };
        return new HiddenProcess(process, input, new StreamReader(stdout, outputEncoding), new StreamReader(stderr, outputEncoding),
                                 processHandle, stderr, processHandle);
    }

    /// Windows 명령줄 규칙대로 감싼다(CommandLineToArgvW 가 다시 같은 인자로 나눈다)
    internal static string Quote(string arg)
    {
        if (arg.Length > 0 && arg.IndexOfAny([' ', '\t', '\n', '\v', '"']) < 0) return arg;
        var result = new StringBuilder("\"");
        for (var i = 0; ; i++)
        {
            var backslashes = 0;
            while (i < arg.Length && arg[i] == '\\') { backslashes++; i++; }
            if (i == arg.Length)
            {
                result.Append('\\', backslashes * 2);
                break;
            }
            if (arg[i] == '"') result.Append('\\', backslashes * 2 + 1).Append('"');
            else result.Append('\\', backslashes).Append(arg[i]);
        }
        return result.Append('"').ToString();
    }

    const int CREATE_NO_WINDOW = 0x08000000;
    const int EXTENDED_STARTUPINFO_PRESENT = 0x00080000;
    const int CREATE_UNICODE_ENVIRONMENT = 0x00000400;
    const int STARTF_USESHOWWINDOW = 0x00000001;
    const int STARTF_USESTDHANDLES = 0x00000100;
    static readonly IntPtr PROC_THREAD_ATTRIBUTE_HANDLE_LIST = 0x00020002;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct STARTUPINFO
    {
        public int cb;
        public string? lpReserved;
        public string? lpDesktop;
        public string? lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2;
        public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct STARTUPINFOEX
    {
        public STARTUPINFO StartupInfo;
        public IntPtr lpAttributeList;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PROCESS_INFORMATION
    {
        public IntPtr hProcess, hThread;
        public int dwProcessId, dwThreadId;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateProcessW(string? application, StringBuilder commandLine, IntPtr processAttributes, IntPtr threadAttributes,
                                      bool inheritHandles, int flags, IntPtr environment, string? currentDirectory,
                                      ref STARTUPINFOEX startup, out PROCESS_INFORMATION info);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool InitializeProcThreadAttributeList(IntPtr list, int count, int flags, ref IntPtr size);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool UpdateProcThreadAttribute(IntPtr list, int flags, IntPtr attribute, IntPtr value, IntPtr size,
                                                 IntPtr previous, IntPtr returnSize);

    [DllImport("kernel32.dll")]
    static extern void DeleteProcThreadAttributeList(IntPtr list);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool CloseHandle(IntPtr handle);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetExitCodeProcess(SafeProcessHandle process, out int exitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool TerminateProcess(IntPtr process, int exitCode);
}

/// 화면에 없는 데스크톱 하나(이 앱이 켜져 있는 동안 핸들을 쥐고 있는다 — 마지막 핸들이 닫히면 Windows 가 없앤다)
static class HiddenDesktop
{
    const string DesktopName = "AIUsageHidden";
    static readonly object Gate = new();
    static bool tried;
    static string? name;
    static IntPtr handle;

    /// 「WinSta0\AIUsageHidden」처럼 STARTUPINFO.lpDesktop 에 넣을 이름. 만들지 못하면 null
    public static string? Name
    {
        get
        {
            if (!OperatingSystem.IsWindows()) return null;
            lock (Gate)
            {
                if (tried) return name;
                tried = true;
                try
                {
                    // 이미 있으면(상태 표시줄 프로그램 등 다른 프로세스가 만들었으면) 그것을 연다
                    handle = CreateDesktopW(DesktopName, IntPtr.Zero, IntPtr.Zero, 0, DESKTOP_ACCESS, IntPtr.Zero);
                    if (handle == IntPtr.Zero)
                    {
                        Log($"데스크톱을 만들지 못함({Marshal.GetLastWin32Error()}) — 예전처럼 띄운다");
                        return null;
                    }
                    var station = StationName();
                    if (station is null)
                    {
                        Log("창 스테이션 이름을 읽지 못함 — 예전처럼 띄운다");
                        return null;
                    }
                    name = $@"{station}\{DesktopName}";
                }
                catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException)
                {
                    return null;
                }
                return name;
            }
        }
    }

    /// 이 데스크톱에서 띄우지 못했다: 이번 실행 동안은 예전처럼 띄운다
    public static void Failed(string reason)
    {
        lock (Gate) name = null;
        Log(reason + " — 예전처럼 띄운다");
    }

    static string? StationName()
    {
        var station = GetProcessWindowStation();
        if (station == IntPtr.Zero) return null;
        var buffer = new StringBuilder(256);
        return GetUserObjectInformationW(station, 2 /* UOI_NAME */, buffer, buffer.Capacity * 2, out _) ? buffer.ToString() : null;
    }

    static void Log(string line)
    {
        try
        {
            var file = Path.Combine(Paths.Home, ".cache", "ai-usage", "hidden-desktop.log");
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            if (File.Exists(file) && new FileInfo(file).Length > 50_000) File.Delete(file);
            File.AppendAllText(file, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss} {line}{Environment.NewLine}");
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    // 읽기·창 만들기·들어가기 등 이 데스크톱에 필요한 권한(GENERIC_ALL 대신 필요한 만큼)
    const int DESKTOP_ACCESS = 0x0001 /* READOBJECTS */ | 0x0002 /* CREATEWINDOW */ | 0x0004 /* CREATEMENU */ | 0x0008 /* HOOKCONTROL */
                               | 0x0040 /* WRITEOBJECTS */ | 0x0080 /* SWITCHDESKTOP */ | 0x0100 /* ENUMERATE */
                               | 0x0010 /* JOURNALRECORD */ | 0x0020 /* JOURNALPLAYBACK */ | 0x000F0000 /* STANDARD_RIGHTS_REQUIRED */;

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CreateDesktopW(string name, IntPtr device, IntPtr devmode, int flags, int access, IntPtr attributes);

    [DllImport("user32.dll", SetLastError = true)]
    static extern IntPtr GetProcessWindowStation();

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool GetUserObjectInformationW(IntPtr obj, int index, StringBuilder info, int length, out int needed);
}
