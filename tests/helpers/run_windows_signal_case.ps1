param(
    [Parameter(Mandatory = $true)]
    [string]$InstallRoot,
    [Parameter(Mandatory = $true)]
    [ValidateSet('CtrlC', 'CtrlBreak')]
    [string]$SignalType,
    [Parameter(Mandatory = $true)]
    [string]$ReadyPath,
    [Parameter(Mandatory = $true)]
    [string]$ResultPath,
    [string]$BootstrapArguments = '--no-emoji'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'windows_test_lib.ps1')

$bootstrapArgs = @('--no-self-update', '--no-color') + $BootstrapArguments.Split(' ')
$process = $null
$nativeProcess = $null
$result = [ordered]@{
    signal_type = $SignalType
    status = 'error'
    helper_exit = $null
    child_exit = $null
    message = ''
}

try {
    # A program inherits that Ctrl+C is ignored, for example from a shell without
    # a terminal that started the tests. The one under test must not.
    Set-IgnoreCtrlC $false
    if ($SignalType -eq 'CtrlBreak') {
        $nativeProcess = Start-BootstrapProcessInNewGroup -InstallRoot $InstallRoot -ArgumentList $bootstrapArgs
    } else {
        $process = Start-BootstrapProcess -InstallRoot $InstallRoot -ArgumentList $bootstrapArgs
    }

    Wait-ForCondition -Predicate {
        if ($SignalType -eq 'CtrlBreak') {
            if (Test-NativeProcessExited -Process $nativeProcess) {
                throw ("bootstrap exited before {0} readiness with code {1}" -f $SignalType, (Get-NativeProcessExitCode -Process $nativeProcess))
            }
        } elseif ($process.HasExited) {
            throw ("bootstrap exited before {0} readiness with code {1}" -f $SignalType, $process.ExitCode)
        }
        Test-Path -LiteralPath $ReadyPath
        # Only ends a hang: how soon it starts is not what these cases check. The
        # limits on how soon it exits, below, are.
    } -TimeoutMs 120000 -FailureMessage ("bootstrap never became ready for {0}" -f $SignalType)

    if ($SignalType -eq 'CtrlBreak') {
        Send-CtrlBreak -ProcessGroupId $nativeProcess.ProcessId
        Wait-ForNativeProcessExit -Process $nativeProcess -FailureMessage ("bootstrap did not exit after {0}" -f $SignalType)
        $result.child_exit = Get-NativeProcessExitCode -Process $nativeProcess
    } else {
        # Windows sends this to every program on the console, this one included,
        # and may deliver it only later. So this one ignores it until its end.
        Set-IgnoreCtrlC $true
        Send-CtrlC

        Wait-ForProcessExit -Process $process -FailureMessage ("bootstrap did not exit after {0}" -f $SignalType)
        $result.child_exit = $process.ExitCode
    }
    if ($result.child_exit -ne 130) {
        throw ("bootstrap exit code after {0} was {1}, expected 130" -f $SignalType, $result.child_exit)
    }

    $result.status = 'ok'
}
catch {
    if ($SignalType -eq 'CtrlBreak' -and $nativeProcess) {
        try {
            if (Test-NativeProcessExited -Process $nativeProcess) {
                $result.child_exit = Get-NativeProcessExitCode -Process $nativeProcess
            }
        } catch {
            # Best-effort: exit code retrieval failure is non-fatal cleanup noise.
        }
    } elseif ($process -and $process.HasExited) {
        $result.child_exit = $process.ExitCode
    }
    $result.message = $_.Exception.Message
}
finally {
    if ($result.status -eq 'ok') {
        $result.helper_exit = 0
    } else {
        $result.helper_exit = 1
    }

    if ($nativeProcess) {
        try {
            Stop-NativeProcess -Process $nativeProcess
        } catch {
            # Best-effort: process stop failure must not block result emission.
        }
    } elseif ($process -and -not $process.HasExited) {
        try {
            $process.Kill($true)
        } catch {
            # Best-effort: forced kill failure is non-fatal cleanup noise.
        }
    }

    Write-JsonFile -Path $ResultPath -Data $result
}

if ($result.status -eq 'ok') {
    exit 0
}

[Console]::Error.WriteLine($result.message)
exit 1
