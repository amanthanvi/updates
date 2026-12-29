# Takes the cases in RunRoot that no other worker has, one after another, and
# runs each of them. Started by Invoke-RegisteredCases in windows_test_lib.ps1.
param(
    [Parameter(Mandatory = $true)]
    [string]$ScriptPath,
    [Parameter(Mandatory = $true)]
    [string]$RunRoot,
    # Tells the cases to leave the files they made in their temp folders.
    [switch]$KeepTemp
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The parent releases this worker only after Windows has accepted its job.
# A refusal or a parent that exits during startup closes the pipe instead.
if ($IsWindows -and [Console]::In.ReadLine() -cne 'start') {
    throw 'Worker started without a job assignment.'
}

function Restore-Environment {
    param([System.Collections.IDictionary]$Saved)

    foreach ($name in @([Environment]::GetEnvironmentVariables().Keys)) {
        if (-not $Saved.Contains($name)) { [Environment]::SetEnvironmentVariable($name, $null) }
    }
    foreach ($name in $Saved.Keys) {
        [Environment]::SetEnvironmentVariable($name, $Saved[$name])
    }
}

$savedEnvironment = [Environment]::GetEnvironmentVariables()
$savedOut = [Console]::Out
$savedError = [Console]::Error
$startFolder = (Get-Location).Path
$cases = @([System.IO.File]::ReadAllText((Join-Path $RunRoot 'cases.json')) | ConvertFrom-Json)

for ($index = 0; $index -lt $cases.Count; $index++) {
    $case = $cases[$index]
    $caseRoot = Join-Path $RunRoot $index
    $claimPath = Join-Path $caseRoot 'claimed'
    if ([System.IO.File]::Exists($claimPath)) { continue }
    try {
        # Only one worker can create the file.
        $claim = [System.IO.FileStream]::new($claimPath, 'CreateNew', 'Write', 'Read')
    } catch [System.IO.IOException] {
        continue
    }
    $claimedBy = [System.Text.Encoding]::ASCII.GetBytes([string]$PID)
    $claim.Write($claimedBy, 0, $claimedBy.Length)
    $claim.Dispose()

    # Nothing that updates or a case writes may be shared with another case. The
    # lock and the self-update cache of updates are in LOCALAPPDATA.
    foreach ($folder in @(@('t', 'TEMP'), @('t', 'TMP'), @('l', 'LOCALAPPDATA'), @('h', 'USERPROFILE'))) {
        $path = Join-Path $caseRoot $folder[0]
        $null = New-Item -ItemType Directory -Path $path -Force
        [Environment]::SetEnvironmentVariable($folder[1], $path)
    }
    if ($env:HOME) { $env:HOME = $env:USERPROFILE }

    $output = [System.IO.StreamWriter]::new((Join-Path $caseRoot 'output'), $false, [System.Text.UTF8Encoding]::new($false))
    $output.AutoFlush = $true
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $passed = $false
    try {
        [Console]::SetOut($output)
        [Console]::SetError($output)
        $donePath = Join-Path $caseRoot 'done'
        & $ScriptPath -RunCase $case.Name -RunPart $case.Part -RunParts $case.Parts -DoneFile $donePath -KeepTemp:$KeepTemp *>&1 |
            ForEach-Object { $output.WriteLine([string]$_) }
        if (-not [System.IO.File]::Exists($donePath)) {
            $output.WriteLine('The script stopped before the end of the case.')
        } else {
            $passed = [System.IO.File]::ReadAllText($donePath) -ceq $case.Name
        }
    } catch {
        $output.WriteLine($_.Exception.Message)
        $output.WriteLine($_.ScriptStackTrace)
    } finally {
        [Console]::SetOut($savedOut)
        [Console]::SetError($savedError)
        $output.Dispose()
        Restore-Environment -Saved $savedEnvironment
        Set-Location -LiteralPath $startFolder
    }

    [System.IO.File]::WriteAllText((Join-Path $caseRoot 'seconds'), $stopwatch.Elapsed.TotalSeconds.ToString([cultureinfo]::InvariantCulture))
    # Leave a failed claim for the parent. It ends this worker's job, including
    # children left by the case, before giving the rest to a new worker.
    if (-not $passed) { break }
    try {
        [System.IO.FileStream]::new((Join-Path $caseRoot 'ended'), 'CreateNew', 'Write').Dispose()
    } catch [System.IO.IOException] {
        # The case took too long, and its end has been recorded. This worker is
        # about to be stopped, so it must not take another case.
        break
    }
}
