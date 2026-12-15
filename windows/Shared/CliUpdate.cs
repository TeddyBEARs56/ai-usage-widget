// CLI 자동 업데이트 — Claude Code(`claude update`)·Codex(`codex update`)·Antigravity(`agy update`).
// 맥 판 CLIUpdater 와 같은 규칙:
//   · 켠 뒤 10분, 그 뒤 도구마다 6시간마다 확인한다(Claude Code 는 거의 매일 새 판이 나와서 하루 몇 번이면 충분하다)
//   · 그 도구의 세션이 「작업 중」·「입력 필요」(모르는 상태 포함)가 아닌 채로 5분이 지났을 때만 한다 — 아니면 미뤘다가 쉬는 틈에
//   · 데스크톱 앱이 품은 CLI(Claude·Codex 앱 안의 것)는 그 앱이 업데이트하므로 건드리지 않는다
//   · 보이지 않게(HiddenProcess) 띄우고, 결과는 ~/.cache/ai-usage/cli-update.log 에 남긴다
// 순서를 정하는 것(언제·무엇을)은 창 프로그램이, 실제로 돌리는 것은 여기가 맡는다.

using System.Diagnostics;
using System.Text;

namespace AIUsage;

public static class CliUpdate
{
    public static readonly SessionTool[] Tools = [SessionTool.Claude, SessionTool.Codex, SessionTool.Gemini];

    /// 시험할 때는 AIUSAGE_CLI_UPDATE_DELAY·AIUSAGE_CLI_IDLE 로 초를 바꾼다
    public static TimeSpan FirstDelay => Seconds("AIUSAGE_CLI_UPDATE_DELAY", 600);
    public static readonly TimeSpan Interval = TimeSpan.FromHours(6);
    public static TimeSpan IdleFor => Seconds("AIUSAGE_CLI_IDLE", 300);
    static readonly TimeSpan UpdateTimeout = TimeSpan.FromMinutes(10);
    static readonly TimeSpan VersionTimeout = TimeSpan.FromSeconds(30);

    public static string LogFile => Path.Combine(Paths.Home, ".cache", "ai-usage", "cli-update.log");

    /// 도구마다 마지막 결과 한 줄(메뉴에 보인다)
    public static readonly Dictionary<SessionTool, string> LastResults = [];

    static TimeSpan Seconds(string name, int fallback) =>
        TimeSpan.FromSeconds(int.TryParse(Environment.GetEnvironmentVariable(name), out var seconds) && seconds >= 0 ? seconds : fallback);

    public static string Name(SessionTool tool) => tool switch
    {
        SessionTool.Codex => "Codex",
        SessionTool.Gemini => "agy",
        _ => "Claude Code",
    };

    /// 그 세션이 업데이트를 미룰 상태인지: 작업 중·입력 필요, 그리고 무슨 상태인지 모르는 것
    public static bool Busy(AgentSession session) => session.State != SessionState.Done;

    /// 업데이트할 실행 파일. 없거나 앱이 관리하면 null 과 그 이유
    public static (string? Exe, string? Skip) Target(SessionTool tool)
    {
        switch (tool)
        {
            case SessionTool.Claude:
                return ClaudeUsageCommand.FindClaudeCli() is { } claude ? (claude, null) : (null, "따로 깐 claude 없음(데스크톱 앱 것은 앱이 업데이트)");
            case SessionTool.Codex:
                if (CodexReader.FindCodex() is not { } codex) return (null, "codex 없음");
                return AppManaged(codex) ? (null, $"Codex 앱이 관리({codex})") : (codex, null);
            default:
                return GeminiQuota.FindAgy() is { } agy ? (agy, null) : (null, "agy 없음");
        }
    }

    /// 앱 안에 들어 있는 codex(Microsoft Store 판, 맥 Codex.app 안) — 그 앱이 업데이트한다.
    /// (%LOCALAPPDATA%\Programs\OpenAI\Codex\bin 은 Codex CLI 설치 스크립트가 까는 곳이라 `codex update` 로 바꾼다)
    static bool AppManaged(string path) =>
        path.Contains("WindowsApps", StringComparison.OrdinalIgnoreCase)
        || path.Contains(".app/", StringComparison.Ordinal);

    /// `<exe> update` 를 돌리고 결과 한 줄을 남긴다(기록·메뉴). 앞뒤로 --version 을 물어 무엇에서 무엇으로 바뀌었는지 적는다
    public static async Task<string> RunAsync(SessionTool tool, string exe)
    {
        var watch = Stopwatch.StartNew();
        var before = await VersionAsync(exe);
        var (exit, output) = await RunAsync(exe, ["update"], UpdateTimeout);
        var after = await VersionAsync(exe);
        string summary;
        if (exit is null) summary = $"실패: {output}";
        else if (before is not null && after is not null && before != after) summary = $"{before} → {after}";
        else if (exit == 0) summary = $"최신 {after ?? before ?? "?"}";
        else summary = $"실패(끝 코드 {exit}): {Tail(output)}";
        var line = $"{Name(tool)} {summary} ({watch.Elapsed.TotalSeconds:0.0}초)";
        Log(line);
        lock (LastResults) LastResults[tool] = $"{DateTime.Now:MM-dd HH:mm} {summary}";
        return line;
    }

    public static void Log(string line)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(LogFile)!);
            if (File.Exists(LogFile) && new FileInfo(LogFile).Length > 100_000) File.Delete(LogFile);
            File.AppendAllText(LogFile, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss} {line}{Environment.NewLine}");
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    /// `--version` 출력에서 버전 숫자(예: 2.1.347). 못 읽으면 null
    static async Task<string?> VersionAsync(string exe)
    {
        var (exit, output) = await RunAsync(exe, ["--version"], VersionTimeout);
        if (exit != 0) return null;
        var match = System.Text.RegularExpressions.Regex.Match(output, @"\d+\.\d+(\.\d+)*");
        return match.Success ? match.Value : null;
    }

    /// 실패했을 때 기록할 출력 끝(여러 줄을 「 | 」로 — 원인 줄은 흔히 마지막 줄보다 앞에 있다)
    static string Tail(string output)
    {
        var lines = output.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        var tail = string.Join(" | ", lines.TakeLast(8));
        return tail.Length > 800 ? "…" + tail[^800..] : tail;
    }

    /// 끝 코드와 출력(표준 출력 + 오류 출력). 띄우지 못했거나 시간이 지나 끊었으면 끝 코드 null 과 그 이유
    static async Task<(int? Exit, string Output)> RunAsync(string exe, string[] arguments, TimeSpan limit)
    {
        var start = new ProcessStartInfo
        {
            WorkingDirectory = Paths.Home,
            StandardOutputEncoding = Encoding.UTF8,
        };
        if (exe.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase))
        {
            start.FileName = Environment.GetEnvironmentVariable("ComSpec") ?? "cmd.exe";
            start.Arguments = $"/d /s /c \"\"{exe}\" {string.Join(' ', arguments)}\"";
        }
        else
        {
            start.FileName = exe;
            foreach (var arg in arguments) start.ArgumentList.Add(arg);
        }
        HiddenProcess started;
        try
        {
            started = HiddenProcess.Start(start);
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            return (null, $"실행하지 못함({e.Message})");
        }
        using var process = started;
        process.StandardInput.Close();  // 묻는 말이 있어도 기다리지 않게
        using var timeout = new CancellationTokenSource(limit);
        try
        {
            var output = await process.StandardOutput.ReadToEndAsync(timeout.Token);
            await process.WaitForExitAsync(timeout.Token);
            var error = await process.StandardError.WaitAsync(timeout.Token);
            return (process.ExitCode, (output + "\n" + error).Trim());
        }
        catch (Exception e) when (e is OperationCanceledException or IOException or InvalidOperationException)
        {
            return (null, e is OperationCanceledException ? $"{limit.TotalMinutes:0.#}분 안에 끝나지 않음" : e.Message);
        }
        finally
        {
            process.KillTree();
        }
    }
}
