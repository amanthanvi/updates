Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:RegisteredCases = [System.Collections.Generic.List[object]]::new()
$script:SelectedCase = ''
$script:SelectedPart = 0
$script:SelectedParts = 1
$script:PassedCase = ''
$script:WindowsTestHelpersRoot = $PSScriptRoot

function New-TestRoot {
    param(
        [string]$Prefix = 'updates-windows-test'
    )

    $root = Join-Path ([System.IO.Path]::GetTempPath()) ('{0}-{1}' -f $Prefix, [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $root -Force
    return $root
}

function Remove-TestRoot {
    param(
        [string]$Path
    )

    # Windows can keep the files of a killed program locked for a moment. A
    # program that is still running after 10 seconds fails the case.
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    while (Test-Path -LiteralPath $Path) {
        try {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        } catch {
            if ($stopwatch.Elapsed.TotalSeconds -gt 10) { throw }
            Start-Sleep -Milliseconds 100
        }
    }
}

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Content
    )

    $dir = Split-Path -Parent $Path
    if ($dir) {
        $null = New-Item -ItemType Directory -Path $dir -Force
    }

    $encoding = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($Path, $Content, $encoding)
}

function Write-CmdStub {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [AllowEmptyCollection()]
        [string[]]$Lines
    )

    $bodyLines = @()
    if ($null -ne $Lines) {
        $bodyLines = @($Lines)
    }
    $content = "@echo off`r`nsetlocal EnableExtensions`r`n" + (($bodyLines + 'exit /b 0') -join "`r`n") + "`r`n"
    Write-Utf8NoBom -Path $Path -Content $content
}

function Write-JsonFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        $Data
    )

    $json = $Data | ConvertTo-Json -Depth 10
    Write-Utf8NoBom -Path $Path -Content $json
}

function Quote-PowerShellLiteral {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Value
    )

    return "'" + ($Value -replace "'", "''") + "'"
}

function Assert-True {
    param(
        [Parameter(Mandatory = $true)]
        [bool]$Condition,
        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    if (-not $Condition) {
        throw $Message
    }
}

function Assert-Equal {
    param(
        [Parameter(Mandatory = $true)]
        $Expected,
        [Parameter(Mandatory = $true)]
        $Actual,
        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    if ($Expected -cne $Actual) {
        throw "{0}`nExpected: {1}`nActual:   {2}" -f $Message, $Expected, $Actual
    }
}

function Assert-Match {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Text,
        [Parameter(Mandatory = $true)]
        [string]$Pattern,
        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    if ($Text -notmatch $Pattern) {
        throw "{0}`nPattern: {1}`nText:`n{2}" -f $Message, $Pattern, $Text
    }
}

function Assert-NotMatch {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Text,
        [Parameter(Mandatory = $true)]
        [string]$Pattern,
        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    if ($Text -match $Pattern) {
        throw "{0}`nPattern: {1}`nText:`n{2}" -f $Message, $Pattern, $Text
    }
}

function Assert-FileExists {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "{0}: {1}" -f $Message, $Path
    }
}

function Get-PwshPath {
    $candidate = Join-Path $PSHOME 'pwsh.exe'
    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
        return $candidate
    }

    $command = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($command) {
        return $command.Source
    }

    throw 'pwsh is required to run Windows-native tests.'
}

function Get-CmdPath {
    $candidate = Join-Path $env:SystemRoot 'System32\cmd.exe'
    if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
        throw 'cmd.exe is required to run Windows-native tests.'
    }

    return $candidate
}

function Ensure-ConsoleSignalTestSupport {
    if ('UpdatesWindowsSignalTestSupport' -as [type]) {
        return
    }

    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

public sealed class UpdatesWindowsSpawnedProcess
{
    public IntPtr ProcessHandle { get; set; }
    public int ProcessId { get; set; }
}

public static class UpdatesWindowsSignalTestSupport
{
    private const uint CTRL_C_EVENT = 0;
    private const uint CTRL_BREAK_EVENT = 1;
    private const uint CREATE_NEW_PROCESS_GROUP = 0x00000200;
    private const uint WAIT_OBJECT_0 = 0x00000000;
    private const uint WAIT_TIMEOUT = 0x00000102;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct STARTUPINFO
    {
        public int cb;
        public string lpReserved;
        public string lpDesktop;
        public string lpTitle;
        public int dwX;
        public int dwY;
        public int dwXSize;
        public int dwYSize;
        public int dwXCountChars;
        public int dwYCountChars;
        public int dwFillAttribute;
        public int dwFlags;
        public short wShowWindow;
        public short cbReserved2;
        public IntPtr lpReserved2;
        public IntPtr hStdInput;
        public IntPtr hStdOutput;
        public IntPtr hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PROCESS_INFORMATION
    {
        public IntPtr hProcess;
        public IntPtr hThread;
        public int dwProcessId;
        public int dwThreadId;
    }

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool CreateProcessW(
        string lpApplicationName,
        string lpCommandLine,
        IntPtr lpProcessAttributes,
        IntPtr lpThreadAttributes,
        bool bInheritHandles,
        uint dwCreationFlags,
        IntPtr lpEnvironment,
        string lpCurrentDirectory,
        ref STARTUPINFO lpStartupInfo,
        out PROCESS_INFORMATION lpProcessInformation);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr handle);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint WaitForSingleObject(IntPtr handle, uint milliseconds);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetExitCodeProcess(IntPtr handle, out uint exitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool TerminateProcess(IntPtr handle, uint exitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GenerateConsoleCtrlEvent(uint dwCtrlEvent, uint dwProcessGroupId);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetConsoleCtrlHandler(IntPtr handlerRoutine, bool add);

    private static string QuoteArgument(string arg)
    {
        if (string.IsNullOrEmpty(arg))
        {
            return "\"\"";
        }

        bool needsQuotes = arg.IndexOfAny(new[] { ' ', '\t', '"' }) >= 0;
        if (!needsQuotes)
        {
            return arg;
        }

        var sb = new StringBuilder();
        sb.Append('"');
        int backslashCount = 0;

        foreach (char c in arg)
        {
            if (c == '\\')
            {
                backslashCount++;
                continue;
            }

            if (c == '"')
            {
                sb.Append('\\', backslashCount * 2 + 1);
                sb.Append('"');
                backslashCount = 0;
                continue;
            }

            if (backslashCount > 0)
            {
                sb.Append('\\', backslashCount);
                backslashCount = 0;
            }

            sb.Append(c);
        }

        if (backslashCount > 0)
        {
            sb.Append('\\', backslashCount * 2);
        }

        sb.Append('"');
        return sb.ToString();
    }

    private static string BuildCommandLine(string applicationPath, string[] arguments)
    {
        var sb = new StringBuilder();
        sb.Append(QuoteArgument(applicationPath));
        if (arguments != null)
        {
            foreach (string arg in arguments)
            {
                sb.Append(' ');
                sb.Append(QuoteArgument(arg ?? string.Empty));
            }
        }
        return sb.ToString();
    }

    public static UpdatesWindowsSpawnedProcess StartInNewProcessGroup(string applicationPath, string workingDirectory, string[] arguments)
    {
        STARTUPINFO startupInfo = new STARTUPINFO();
        startupInfo.cb = Marshal.SizeOf<STARTUPINFO>();
        PROCESS_INFORMATION processInformation;
        string commandLine = BuildCommandLine(applicationPath, arguments);

        bool ok = CreateProcessW(
            null,
            commandLine,
            IntPtr.Zero,
            IntPtr.Zero,
            false,
            CREATE_NEW_PROCESS_GROUP,
            IntPtr.Zero,
            workingDirectory,
            ref startupInfo,
            out processInformation);

        if (!ok)
        {
            throw new Win32Exception(Marshal.GetLastWin32Error());
        }

        try
        {
            return new UpdatesWindowsSpawnedProcess
            {
                ProcessHandle = processInformation.hProcess,
                ProcessId = processInformation.dwProcessId
            };
        }
        finally
        {
            if (processInformation.hThread != IntPtr.Zero)
            {
                CloseHandle(processInformation.hThread);
            }
        }
    }

    public static bool WaitForExit(UpdatesWindowsSpawnedProcess process, int timeoutMs)
    {
        if (process == null || process.ProcessHandle == IntPtr.Zero)
        {
            throw new InvalidOperationException("Process handle is not available.");
        }

        uint waitResult = WaitForSingleObject(process.ProcessHandle, unchecked((uint)timeoutMs));
        if (waitResult == WAIT_OBJECT_0)
        {
            return true;
        }
        if (waitResult == WAIT_TIMEOUT)
        {
            return false;
        }

        throw new Win32Exception(Marshal.GetLastWin32Error());
    }

    public static int GetExitCode(UpdatesWindowsSpawnedProcess process)
    {
        if (process == null || process.ProcessHandle == IntPtr.Zero)
        {
            throw new InvalidOperationException("Process handle is not available.");
        }

        uint exitCode;
        if (!GetExitCodeProcess(process.ProcessHandle, out exitCode))
        {
            throw new Win32Exception(Marshal.GetLastWin32Error());
        }

        return unchecked((int)exitCode);
    }

    public static void Kill(UpdatesWindowsSpawnedProcess process)
    {
        if (process == null || process.ProcessHandle == IntPtr.Zero)
        {
            return;
        }

        if (!TerminateProcess(process.ProcessHandle, 1))
        {
            throw new Win32Exception(Marshal.GetLastWin32Error());
        }
    }

    public static void Close(UpdatesWindowsSpawnedProcess process)
    {
        if (process == null || process.ProcessHandle == IntPtr.Zero)
        {
            return;
        }

        IntPtr handle = process.ProcessHandle;
        process.ProcessHandle = IntPtr.Zero;
        CloseHandle(handle);
    }

    public static void SendCtrlC()
    {
        if (!GenerateConsoleCtrlEvent(CTRL_C_EVENT, 0))
        {
            throw new Win32Exception(Marshal.GetLastWin32Error());
        }
    }

    public static void SendCtrlBreak(int processGroupId)
    {
        if (!GenerateConsoleCtrlEvent(CTRL_BREAK_EVENT, (uint)processGroupId))
        {
            throw new Win32Exception(Marshal.GetLastWin32Error());
        }
    }

    public static void SetIgnoreCtrlC(bool ignore)
    {
        if (!SetConsoleCtrlHandler(IntPtr.Zero, ignore))
        {
            throw new Win32Exception(Marshal.GetLastWin32Error());
        }
    }
}
'@
}

function Start-ProcessInstance {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string]$WorkingDirectory = (Get-Location).Path,
        [hashtable]$Environment = @{}
    )

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $FilePath
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false

    foreach ($arg in $ArgumentList) {
        $null = $psi.ArgumentList.Add($arg)
    }

    foreach ($entry in $Environment.GetEnumerator()) {
        if ($null -eq $entry.Value) {
            $null = $psi.Environment.Remove([string]$entry.Key)
            continue
        }

        $psi.Environment[[string]$entry.Key] = [string]$entry.Value
    }

    return [System.Diagnostics.Process]::Start($psi)
}

function Invoke-ProcessCapture {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string]$WorkingDirectory = (Get-Location).Path,
        [hashtable]$Environment = @{}
    )

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $FilePath
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    foreach ($arg in $ArgumentList) {
        $null = $psi.ArgumentList.Add($arg)
    }

    foreach ($entry in $Environment.GetEnumerator()) {
        if ($null -eq $entry.Value) {
            $null = $psi.Environment.Remove([string]$entry.Key)
            continue
        }

        $psi.Environment[[string]$entry.Key] = [string]$entry.Value
    }

    $process = [System.Diagnostics.Process]::Start($psi)
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    $process.WaitForExit()
    [System.Threading.Tasks.Task]::WaitAll(@($stdoutTask, $stderrTask))
    $stdout = $stdoutTask.GetAwaiter().GetResult()
    $stderr = $stderrTask.GetAwaiter().GetResult()

    return [pscustomobject]@{
        ExitCode = $process.ExitCode
        Stdout   = $stdout
        Stderr   = $stderr
        Output   = $stdout + $stderr
    }
}

function Invoke-CmdScript {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,
        [string[]]$ArgumentList = @(),
        [string]$WorkingDirectory = (Get-Location).Path,
        [hashtable]$Environment = @{}
    )

    return Invoke-ProcessCapture `
        -FilePath (Get-CmdPath) `
        -ArgumentList (@('/d', '/c', 'call', $ScriptPath) + $ArgumentList) `
        -WorkingDirectory $WorkingDirectory `
        -Environment $Environment
}

function Copy-RequiredFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$SourcePath,
        [Parameter(Mandatory = $true)]
        [string]$DestinationPath,
        [Parameter(Mandatory = $true)]
        [string]$MissingMessage
    )

    Assert-FileExists -Path $SourcePath -Message $MissingMessage
    $dir = Split-Path -Parent $DestinationPath
    if ($dir) {
        $null = New-Item -ItemType Directory -Path $dir -Force
    }
    Copy-Item -LiteralPath $SourcePath -Destination $DestinationPath -Force
}

function Copy-RepoWindowsCmd {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepoRoot,
        [Parameter(Mandatory = $true)]
        [string]$InstallRoot
    )

    Copy-RequiredFile `
        -SourcePath (Join-Path $RepoRoot 'updates.cmd') `
        -DestinationPath (Join-Path $InstallRoot 'updates.cmd') `
        -MissingMessage 'Missing native Windows launcher'
}

function Copy-RepoWindowsBootstrap {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepoRoot,
        [Parameter(Mandatory = $true)]
        [string]$InstallRoot
    )

    Copy-RequiredFile `
        -SourcePath (Join-Path $RepoRoot 'updates.ps1') `
        -DestinationPath (Join-Path $InstallRoot 'updates.ps1') `
        -MissingMessage 'Missing native Windows bootstrap'
}

function Resolve-RepoWindowsPayloadSource {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepoRoot
    )

    $candidates = @()
    if ($env:UPDATES_WINDOWS_PAYLOAD_UNDER_TEST) {
        $candidates += $env:UPDATES_WINDOWS_PAYLOAD_UNDER_TEST
    }
    $candidates += (Join-Path $RepoRoot 'updates-main.ps1')

    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }

    throw 'Missing Windows payload source. Set UPDATES_WINDOWS_PAYLOAD_UNDER_TEST or add updates-main.ps1.'
}

function Install-RepoWindowsRuntime {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepoRoot,
        [Parameter(Mandatory = $true)]
        [string]$InstallRoot,
        [string]$Version = '2.6.0',
        [switch]$WithReceipt
    )

    Copy-RepoWindowsCmd -RepoRoot $RepoRoot -InstallRoot $InstallRoot
    Copy-RepoWindowsBootstrap -RepoRoot $RepoRoot -InstallRoot $InstallRoot
    New-VersionedPayload -InstallRoot $InstallRoot -Version $Version -PayloadPath (Resolve-RepoWindowsPayloadSource -RepoRoot $RepoRoot)
    Set-VersionPointers -InstallRoot $InstallRoot -CurrentVersion $Version
    if ($WithReceipt) {
        Write-InstallReceipt -InstallRoot $InstallRoot -InstalledVersion $Version
    } else {
        $receiptPath = Join-Path $InstallRoot 'install-source.json'
        if (Test-Path -LiteralPath $receiptPath -PathType Leaf) {
            Remove-Item -LiteralPath $receiptPath -Force
        }
    }
}

function New-VersionedPayload {
    param(
        [Parameter(Mandatory = $true)]
        [string]$InstallRoot,
        [Parameter(Mandatory = $true)]
        [string]$Version,
        [string]$PayloadPath,
        [string]$PayloadContent,
        [string]$EntryScript = 'updates-main.ps1',
        [int]$BootstrapMin = 1
    )

    $versionRoot = Join-Path $InstallRoot (Join-Path 'versions' $Version)
    $null = New-Item -ItemType Directory -Path $versionRoot -Force

    $manifest = [ordered]@{
        version       = $Version
        bootstrap_min = $BootstrapMin
        entry_script  = $EntryScript
    }
    Write-JsonFile -Path (Join-Path $versionRoot 'manifest.json') -Data $manifest

    if ($PayloadPath) {
        Copy-Item -LiteralPath $PayloadPath -Destination (Join-Path $versionRoot $EntryScript) -Force
    } elseif ($null -ne $PayloadContent) {
        Write-Utf8NoBom -Path (Join-Path $versionRoot $EntryScript) -Content $PayloadContent
    }
}

function Set-VersionPointers {
    param(
        [Parameter(Mandatory = $true)]
        [string]$InstallRoot,
        [Parameter(Mandatory = $true)]
        [string]$CurrentVersion,
        [string]$PreviousVersion
    )

    Write-Utf8NoBom -Path (Join-Path $InstallRoot 'current.txt') -Content ($CurrentVersion + "`n")
    if ($PreviousVersion) {
        Write-Utf8NoBom -Path (Join-Path $InstallRoot 'previous.txt') -Content ($PreviousVersion + "`n")
    } else {
        $previousPath = Join-Path $InstallRoot 'previous.txt'
        if (Test-Path -LiteralPath $previousPath -PathType Leaf) {
            Remove-Item -LiteralPath $previousPath -Force
        }
    }
}

function Write-InstallReceipt {
    param(
        [Parameter(Mandatory = $true)]
        [string]$InstallRoot,
        [Parameter(Mandatory = $true)]
        [string]$InstalledVersion,
        [string]$SourceRepo = 'amanthanvi/updates',
        [string]$Kind = 'standalone',
        [string]$Channel = 'github-release',
        [string]$Scope = 'user'
    )

    $receipt = [ordered]@{
        kind              = $Kind
        channel           = $Channel
        source_repo       = $SourceRepo
        scope             = $Scope
        installed_version = $InstalledVersion
    }
    Write-JsonFile -Path (Join-Path $InstallRoot 'install-source.json') -Data $receipt
}

function Invoke-Bootstrap {
    param(
        [Parameter(Mandatory = $true)]
        [string]$InstallRoot,
        [string[]]$ArgumentList = @(),
        [hashtable]$Environment = @{}
    )

    return Invoke-ProcessCapture `
        -FilePath (Get-PwshPath) `
        -ArgumentList (@('-NoLogo', '-NoProfile', '-File', (Join-Path $InstallRoot 'updates.ps1')) + $ArgumentList) `
        -WorkingDirectory $InstallRoot `
        -Environment $Environment
}

function Invoke-Launcher {
    param(
        [Parameter(Mandatory = $true)]
        [string]$InstallRoot,
        [string[]]$ArgumentList = @(),
        [hashtable]$Environment = @{}
    )

    return Invoke-CmdScript `
        -ScriptPath (Join-Path $InstallRoot 'updates.cmd') `
        -ArgumentList $ArgumentList `
        -WorkingDirectory $InstallRoot `
        -Environment $Environment
}

function Start-BootstrapProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$InstallRoot,
        [string[]]$ArgumentList = @(),
        [hashtable]$Environment = @{}
    )

    return Start-ProcessInstance `
        -FilePath (Get-PwshPath) `
        -ArgumentList (@('-NoLogo', '-NoProfile', '-File', (Join-Path $InstallRoot 'updates.ps1')) + $ArgumentList) `
        -WorkingDirectory $InstallRoot `
        -Environment $Environment
}

function Start-BootstrapProcessInNewGroup {
    param(
        [Parameter(Mandatory = $true)]
        [string]$InstallRoot,
        [string[]]$ArgumentList = @()
    )

    Ensure-ConsoleSignalTestSupport
    return [UpdatesWindowsSignalTestSupport]::StartInNewProcessGroup(
        (Get-PwshPath),
        $InstallRoot,
        (@('-NoLogo', '-NoProfile', '-File', (Join-Path $InstallRoot 'updates.ps1')) + $ArgumentList)
    )
}

function Set-IgnoreCtrlC {
    param([bool]$Ignore)

    Ensure-ConsoleSignalTestSupport
    [UpdatesWindowsSignalTestSupport]::SetIgnoreCtrlC($Ignore)
}

function Send-CtrlC {
    Ensure-ConsoleSignalTestSupport
    [UpdatesWindowsSignalTestSupport]::SendCtrlC()
}

function Send-CtrlBreak {
    param(
        [Parameter(Mandatory = $true)]
        [int]$ProcessGroupId
    )

    Ensure-ConsoleSignalTestSupport
    [UpdatesWindowsSignalTestSupport]::SendCtrlBreak($ProcessGroupId)
}

function Wait-ForCondition {
    param(
        [Parameter(Mandatory = $true)]
        [scriptblock]$Predicate,
        [int]$TimeoutMs = 10000,
        [int]$PollMs = 50,
        [string]$FailureMessage = 'Timed out waiting for condition.'
    )

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($stopwatch.ElapsedMilliseconds -lt $TimeoutMs) {
        if (& $Predicate) {
            return
        }
        Start-Sleep -Milliseconds $PollMs
    }

    throw $FailureMessage
}

function Wait-ForProcessExit {
    param(
        [Parameter(Mandatory = $true)]
        [System.Diagnostics.Process]$Process,
        [int]$TimeoutMs = 10000,
        [string]$FailureMessage = 'Timed out waiting for process exit.'
    )

    if ($Process.WaitForExit($TimeoutMs)) {
        return
    }

    try {
        if (-not $Process.HasExited) {
            $Process.Kill($true)
        }
    } catch {
        Write-Verbose ("best-effort process kill failed for pid {0}: {1}" -f $Process.Id, $_.Exception.Message)
    }

    throw $FailureMessage
}

function Test-NativeProcessExited {
    param(
        [Parameter(Mandatory = $true)]
        [UpdatesWindowsSpawnedProcess]$Process
    )

    Ensure-ConsoleSignalTestSupport
    return [UpdatesWindowsSignalTestSupport]::WaitForExit($Process, 0)
}

function Wait-ForNativeProcessExit {
    param(
        [Parameter(Mandatory = $true)]
        [UpdatesWindowsSpawnedProcess]$Process,
        [int]$TimeoutMs = 10000,
        [string]$FailureMessage = 'Timed out waiting for native process exit.'
    )

    Ensure-ConsoleSignalTestSupport
    if ([UpdatesWindowsSignalTestSupport]::WaitForExit($Process, $TimeoutMs)) {
        return
    }

    try {
        [UpdatesWindowsSignalTestSupport]::Kill($Process)
    } catch {
        Write-Verbose ("best-effort native process kill failed: {0}" -f $_.Exception.Message)
    }

    throw $FailureMessage
}

function Get-NativeProcessExitCode {
    param(
        [Parameter(Mandatory = $true)]
        [UpdatesWindowsSpawnedProcess]$Process
    )

    Ensure-ConsoleSignalTestSupport
    return [UpdatesWindowsSignalTestSupport]::GetExitCode($Process)
}

function Stop-NativeProcess {
    param(
        [Parameter(Mandatory = $true)]
        [UpdatesWindowsSpawnedProcess]$Process
    )

    Ensure-ConsoleSignalTestSupport
    try {
        [UpdatesWindowsSignalTestSupport]::Kill($Process)
    } catch {
        Write-Verbose ("best-effort native process stop failed: {0}" -f $_.Exception.Message)
    } finally {
        [UpdatesWindowsSignalTestSupport]::Close($Process)
    }
}

function Invoke-WindowsSignalCase {
    param(
        [Parameter(Mandatory = $true)]
        [string]$InstallRoot,
        [Parameter(Mandatory = $true)]
        [ValidateSet('CtrlC', 'CtrlBreak')]
        [string]$SignalType,
        [Parameter(Mandatory = $true)]
        [string]$ReadyPath,
        [string]$BootstrapArguments = '--no-emoji',
        # Only ends a helper that hangs. It has limits of its own.
        [int]$TimeoutMs = 180000
    )

    $helperPath = Join-Path $script:WindowsTestHelpersRoot 'run_windows_signal_case.ps1'
    $resultPath = Join-Path $InstallRoot ("signal-{0}-result.json" -f $SignalType.ToLowerInvariant())
    if (Test-Path -LiteralPath $resultPath) {
        Remove-Item -LiteralPath $resultPath -Force
    }

    $process = Start-Process `
        -FilePath (Get-PwshPath) `
        -ArgumentList @(
            '-NoLogo',
            '-NoProfile',
            '-File', ('"{0}"' -f $helperPath),
            '-InstallRoot', ('"{0}"' -f $InstallRoot),
            '-SignalType', $SignalType,
            '-ReadyPath', ('"{0}"' -f $ReadyPath),
            '-ResultPath', ('"{0}"' -f $resultPath),
            '-BootstrapArguments', ('"{0}"' -f $BootstrapArguments)
        ) `
        -WorkingDirectory $InstallRoot `
        -WindowStyle Hidden `
        -PassThru

    if (-not $process.WaitForExit($TimeoutMs)) {
        try {
            $process.Kill($true)
        } catch {
            Write-Verbose ("best-effort signal helper kill failed for pid {0}: {1}" -f $process.Id, $_.Exception.Message)
        }
        throw ("signal helper timed out for {0}" -f $SignalType)
    }

    if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
        throw ("signal helper did not write a result file for {0} (helper exit {1})" -f $SignalType, $process.ExitCode)
    }

    $result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json -AsHashtable
    $result.helper_exit = $process.ExitCode
    return [pscustomobject]$result
}

# The test script runs in two ways. Without a selected case, it only registers
# its cases, and Invoke-RegisteredCases then starts workers that take them. A
# worker calls the script again for each case it takes, with that case selected.
#
# A case made of independent steps can be registered in parts, which different
# workers may take. Its body asks Select-CasePart for the steps of its part. It
# is still one case, and it passes only if every part passes.
function Register-TestCase {
    param(
        [string]$Name,
        # A case without parts would never run.
        [ValidateRange(1, 100)]
        [int]$Parts = 1
    )

    $script:RegisteredCases.Add([pscustomobject]@{ Name = $Name; Parts = $Parts })
}

function Select-TestCase {
    param([string]$Name, [int]$Part, [int]$Parts)

    $script:SelectedCase = $Name
    $script:SelectedPart = $Part
    $script:SelectedParts = $Parts
}

function Select-CasePart {
    param([object[]]$Steps)

    for ($index = $script:SelectedPart; $index -lt $Steps.Count; $index += $script:SelectedParts) {
        $Steps[$index]
    }
}

function Invoke-TestCase {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,
        [Parameter(Mandatory = $true)]
        [scriptblock]$Body
    )

    if ($Name -cne $script:SelectedCase) {
        throw ("'{0}' was not selected; check the name its Should-RunTest uses" -f $Name)
    }
    if ($script:PassedCase) {
        throw ("two cases are named '{0}'" -f $Name)
    }
    & $Body
    $script:PassedCase = $Name
}

# The last step of a selected case. A script that stops before it has not passed.
function Complete-TestCase {
    param([string]$DoneFile)

    if ($script:PassedCase -cne $script:SelectedCase) {
        throw ("no case is named '{0}'" -f $script:SelectedCase)
    }
    [System.IO.File]::WriteAllText($DoneFile, $script:PassedCase)
}

function Get-TestJobCount {
    param([int]$Jobs)

    if ($Jobs -eq 0 -and $env:UPDATES_TEST_JOBS) {
        $Jobs = [int]$env:UPDATES_TEST_JOBS
    } elseif ($Jobs -eq 0) {
        $Jobs = [Environment]::ProcessorCount
    }
    if ($Jobs -lt 1) {
        throw 'The number of jobs must be at least 1.'
    }
    return $Jobs
}

# A job holds all that a worker and its cases start, even what has lost its
# parent, and can end it together.
function New-WorkerJob {
    param([Parameter(Mandatory)]$Worker)

    if (-not ('UpdatesTests.Job' -as [type])) {
        Add-Type -Namespace UpdatesTests -Name Job -MemberDefinition @'
[DllImport("kernel32.dll")]
public static extern IntPtr CreateJobObject(IntPtr attributes, IntPtr name);
[DllImport("kernel32.dll")]
public static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
[DllImport("kernel32.dll")]
public static extern bool TerminateJobObject(IntPtr job, uint exitCode);
[DllImport("kernel32.dll")]
public static extern uint WaitForSingleObject(IntPtr handle, uint milliseconds);
[DllImport("kernel32.dll")]
public static extern bool CloseHandle(IntPtr handle);
'@
    }
    # The caller's finally owns the handle even if assignment is interrupted.
    $Worker.Job = [UpdatesTests.Job]::CreateJobObject([IntPtr]::Zero, [IntPtr]::Zero)
    if ($Worker.Job -eq [IntPtr]::Zero) { throw 'Windows could not create a worker job.' }
    if (-not [UpdatesTests.Job]::AssignProcessToJobObject($Worker.Job, $Worker.Process.Handle)) {
        throw 'Windows did not let this script control its worker.'
    }
}

# Ends a worker, and whatever its cases left running.
function Stop-TestWorker {
    param([Parameter(Mandatory = $true)]$Worker)

    $jobStopped = $true
    if ($Worker.Job -and $Worker.Job -ne [IntPtr]::Zero) {
        try {
            # The worker may have exited while its children still hold resources.
            $jobStopped = [UpdatesTests.Job]::TerminateJobObject($Worker.Job, 1) -and
                [UpdatesTests.Job]::WaitForSingleObject($Worker.Job, 10000) -eq 0
        } finally {
            $null = [UpdatesTests.Job]::CloseHandle($Worker.Job)
            $Worker.Job = $null
        }
    }
    # Cancellation or assignment failure can leave the process outside its job.
    try {
        if (-not $Worker.Process.HasExited) { $Worker.Process.Kill($true) }
        if (-not $Worker.Process.WaitForExit(10000)) { throw 'A test worker did not stop.' }
    } catch [System.InvalidOperationException] {
        # The pipeline stopped before the process started.
    }
    if (-not $jobStopped) { throw 'Windows did not finish stopping a worker job.' }
}

function Start-TestWorker {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Workers,
        [string]$ScriptPath, [string]$RunRoot, [switch]$KeepTemp
    )

    $psi = [System.Diagnostics.ProcessStartInfo]::new((Get-PwshPath))
    foreach ($argument in @('-NoLogo', '-NoProfile', '-File', (Join-Path $script:WindowsTestHelpersRoot 'run_windows_worker.ps1'), '-ScriptPath', $ScriptPath, '-RunRoot', $RunRoot)) {
        $null = $psi.ArgumentList.Add($argument)
    }
    if ($KeepTemp) { $null = $psi.ArgumentList.Add('-KeepTemp') }
    $psi.WorkingDirectory = (Get-Location).Path
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    # PowerShell searches every installed module for each command it cannot find.
    # With the few hundred modules of a hosted runner, one run without any tools
    # took 8 seconds instead of 2. The tests need only PowerShell's own modules.
    $psi.Environment['PSModulePath'] = Join-Path $PSHOME 'Modules'
    $psi.RedirectStandardInput = $IsWindows
    # PowerShell cancellation can bypass catch. The caller's finally must
    # own the process even if the pipeline stops inside this function.
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $psi
    $worker = [pscustomobject]@{ Process = $process; Job = $null; Output = $null }
    $Workers.Add($worker)
    if (-not $process.Start()) { throw 'Could not start test worker.' }
    $worker.Output = @($process.StandardOutput.ReadToEndAsync(), $process.StandardError.ReadToEndAsync())
    if ($IsWindows) {
        New-WorkerJob -Worker $worker
        $process.StandardInput.WriteLine('start')
        $process.StandardInput.Close()
    }
}

function Write-CaseReport {
    param([int]$Number, $Case, [object[]]$Units, [string]$Problem)

    $seconds = ($Units | Measure-Object -Property Seconds -Sum).Sum
    Write-Host ('{0} {1} - {2} ({3:n1}s){4}' -f $(if ($Problem) { 'not ok' } else { 'ok' }), $Number, $Case.Name, $seconds, $(if ($Problem) { ": $Problem" }))
    foreach ($unit in $Units) {
        $path = Join-Path $unit.Root 'output'
        if (Test-Path -LiteralPath $path) {
            foreach ($line in [System.IO.File]::ReadAllLines($path)) {
                Write-Host ('    | {0}' -f $line)
            }
        }
    }
}

# Run the registered cases, at most $Jobs at a time, and throw unless every one
# of them ran and passed.
function Invoke-RegisteredCases {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,
        [string[]]$LongestFirst = @(),
        [int]$Jobs = 0,
        # Only ends a case that hangs.
        [int]$CaseLimitSeconds = 300,
        [switch]$KeepTemp
    )

    $cases = @($script:RegisteredCases)
    if ($cases.Count -eq 0) {
        throw 'No case matched the filter.'
    }
    $repeated = @($cases | Group-Object -Property Name -CaseSensitive | Where-Object Count -GT 1 | ForEach-Object Name)
    if ($repeated.Count -gt 0) {
        throw ('Two cases have one name: {0}' -f ($repeated -join ', '))
    }
    $Jobs = Get-TestJobCount -Jobs $Jobs

    # Short, because some programs reject paths of more than 260 characters.
    $runRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('ut-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $null = New-Item -ItemType Directory -Path $runRoot
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    # Each worker is added as it starts, so that the cleanup below knows it.
    $workers = [System.Collections.Generic.List[object]]::new()
    try {
        $units = @(foreach ($case in $cases) {
            for ($part = 0; $part -lt $case.Parts; $part++) {
                [pscustomobject]@{ Name = $case.Name; Part = $part; Parts = $case.Parts; Root = ''; Worker = $null; Ended = $false; Seconds = 0.0; Problem = '' }
            }
        })
        # A stable order: the long ones first, the rest as registered.
        $units = @(@($units | Where-Object { $_.Name -cin $LongestFirst }) + @($units | Where-Object { $_.Name -cnotin $LongestFirst }))
        for ($index = 0; $index -lt $units.Count; $index++) {
            $units[$index].Root = Join-Path $runRoot $index
            $null = New-Item -ItemType Directory -Path $units[$index].Root
        }
        Write-JsonFile -Path (Join-Path $runRoot 'cases.json') -Data @($units | Select-Object Name, Part, Parts)
        for ($count = [Math]::Min($Jobs, $units.Count); $count -gt 0; $count--) {
            Start-TestWorker -Workers $workers -ScriptPath $ScriptPath -RunRoot $runRoot -KeepTemp:$KeepTemp
        }

        $waiting = [System.Collections.Generic.List[object]]::new()
        for ($number = 1; $number -le $cases.Count; $number++) {
            $waiting.Add([pscustomobject]@{ Number = $number; Case = $cases[$number - 1]; Units = @($units | Where-Object Name -CEQ $cases[$number - 1].Name) })
        }
        $failed = @()
        $ran = 0
        # The time since a worker last took a case or ended one.
        $quiet = [System.Diagnostics.Stopwatch]::StartNew()
        do {
            Start-Sleep -Milliseconds 250
            # Look at the workers first: what they wrote before they ended counts.
            $isOver = @($workers | Where-Object { -not $_.Process.HasExited }).Count -eq 0
            foreach ($unit in $units) {
                if ($unit.Ended) { continue }
                $endedPath = Join-Path $unit.Root 'ended'
                $claimPath = Join-Path $unit.Root 'claimed'
                if ([System.IO.File]::Exists($endedPath)) {
                    $unit.Ended = $true
                    $quiet.Restart()
                    $unit.Seconds = [double]::Parse([System.IO.File]::ReadAllText((Join-Path $unit.Root 'seconds')), [cultureinfo]::InvariantCulture)
                    $donePath = Join-Path $unit.Root 'done'
                    if (-not [System.IO.File]::Exists($donePath) -or [System.IO.File]::ReadAllText($donePath) -cne $unit.Name) {
                        $unit.Problem = 'failed'
                    }
                } elseif ([System.IO.File]::Exists($claimPath)) {
                    if (-not $unit.Worker) {
                        # Windows refuses this while the worker still writes it.
                        try { $holder = [System.IO.File]::ReadAllText($claimPath) } catch [System.IO.IOException] { $holder = '' }
                        $unit.Worker = $workers | Where-Object { [string]$_.Process.Id -eq $holder } | Select-Object -First 1
                        if ($unit.Worker) { $quiet.Restart() }
                    }
                    # A worker that crashed as it took the case never gave its name.
                    # Its case then waits for the limit, or for the last worker.
                    $hasCrashed = if ($unit.Worker) { $unit.Worker.Process.HasExited } else { $isOver }
                    $age = ([DateTime]::UtcNow - [System.IO.File]::GetCreationTimeUtc($claimPath)).TotalSeconds
                    if (-not $hasCrashed -and $age -le $CaseLimitSeconds) { continue }
                    # Whoever creates this file ends the case. If that is the worker,
                    # it may have another case by now and must be left alone.
                    $isOver = $false
                    try { [System.IO.FileStream]::new($endedPath, 'CreateNew', 'Write').Dispose() } catch [System.IO.IOException] { continue }
                    $unit.Ended = $true
                    $unit.Seconds = $age
                    $quiet.Restart()
                    if ($hasCrashed -or -not $unit.Worker) {
                        # Without an end marker, seconds may be only partly written.
                        # Use the claim's age, even if the file already exists.
                        if ([System.IO.File]::Exists((Join-Path $unit.Root 'seconds'))) {
                            $unit.Problem = 'failed'
                        } else {
                            $unit.Problem = 'its worker ended before the case did'
                        }
                    } else {
                        $unit.Problem = 'still running after {0} seconds' -f $CaseLimitSeconds
                    }
                    # An exited worker can still have live children in its job.
                    if ($unit.Worker) { Stop-TestWorker -Worker $unit.Worker }
                    if ($units.Where({ -not [System.IO.File]::Exists((Join-Path $_.Root 'claimed')) }, 'First').Count) {
                        Start-TestWorker -Workers $workers -ScriptPath $ScriptPath -RunRoot $runRoot -KeepTemp:$KeepTemp
                    }
                } elseif ($isOver) {
                    $unit.Problem = 'never started'
                }
            }
            foreach ($entry in @($waiting)) {
                $open = @($entry.Units | Where-Object { -not $_.Ended })
                if ($open.Count -gt 0 -and -not $isOver) { continue }
                $null = $waiting.Remove($entry)
                if ($open.Count -eq 0) { $ran++ }
                $problem = @($entry.Units | ForEach-Object Problem | Where-Object { $_ } | Select-Object -Unique) -join '; '
                Write-CaseReport -Number $entry.Number -Case $entry.Case -Units $entry.Units -Problem $problem
                if ($problem) { $failed += '{0} ({1})' -f $entry.Case.Name, $problem }
            }
            # Every case in progress ends within its limit. A worker that is still
            # there after more than that hangs without having taken a case.
            if (-not $isOver -and $quiet.Elapsed.TotalSeconds -gt $CaseLimitSeconds + 30) {
                Write-Host 'Stopping the workers: they do not take the cases that are left.'
                $workers | Where-Object { -not $_.Process.HasExited } | ForEach-Object { Stop-TestWorker -Worker $_ }
            }
        } until ($isOver)

        # Programs that a case starts without capturing them write here.
        foreach ($worker in $workers) {
            foreach ($task in $worker.Output) {
                # A program left running can hold the pipe open; do not wait for it.
                if ($task.Wait(2000) -and $task.Result.Trim()) {
                    Write-Host ('Other output of worker {0} (exit {1}):' -f $worker.Process.Id, $worker.Process.ExitCode)
                    $task.Result.TrimEnd() -split "`r?`n" | ForEach-Object { Write-Host ('    | {0}' -f $_) }
                }
            }
        }
        $summary = '{0} of {1} registered cases ran in {2:n1}s (jobs: {3}): {4} passed, {5} failed' -f $ran, $cases.Count, $stopwatch.Elapsed.TotalSeconds, $Jobs, ($cases.Count - $failed.Count), $failed.Count
        Write-Host $summary
        foreach ($name in $failed) {
            Write-Host ('FAILED {0}' -f $name)
        }
        if ($failed.Count -gt 0 -or $ran -ne $cases.Count) {
            throw $summary
        }
    } finally {
        $stopError = $null
        foreach ($worker in $workers) {
            try { Stop-TestWorker -Worker $worker } catch { $stopError = $_ }
        }
        if ($KeepTemp) {
            Write-Host ('Kept {0}' -f $runRoot)
        } else {
            try { Remove-TestRoot -Path $runRoot } catch { Write-Host ('Could not remove {0}: {1}' -f $runRoot, $_.Exception.Message) }
        }
        if ($stopError) { throw $stopError }
    }
}
