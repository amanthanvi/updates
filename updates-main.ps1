#requires -Version 7.0
[CmdletBinding(PositionalBinding = $false)]
param(
    [string[]]$CliArgs
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:EffectiveCliArgs = @()
# Empty arguments are kept: like Bash, `--only ""` must fail rather than vanish.
if ($null -ne $CliArgs -and $CliArgs.Count -gt 0) {
    $script:EffectiveCliArgs = @($CliArgs | Where-Object { $null -ne $_ })
} elseif ($null -ne $MyInvocation.UnboundArguments -and $MyInvocation.UnboundArguments.Count -gt 0) {
    $script:EffectiveCliArgs = @($MyInvocation.UnboundArguments | Where-Object { $null -ne $_ })
} else {
    $fallbackArgs = Get-Variable -Name args -Scope Local -ErrorAction SilentlyContinue
    if ($fallbackArgs -and $null -ne $fallbackArgs.Value -and $fallbackArgs.Value.Count -gt 0) {
        $script:EffectiveCliArgs = @($fallbackArgs.Value | Where-Object { $null -ne $_ })
    }
}

$script:UpdatesVersion = '2.6.0'
$script:CanonicalRepo = 'amanthanvi/updates'
$script:ReleaseChannel = 'github-release'
$script:ReleaseManifestName = 'updates-release.json'
$script:WindowsAssetName = 'updates-windows.zip'
$script:ChecksumAssetName = 'SHA256SUMS'
$script:SelfUpdateCacheTtl = 86400
$script:SelfUpdateCacheFileName = 'self-update-amanthanvi_updates.cache'
$script:InstallRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$script:CurrentModule = 'main'
$script:OnlyModules = New-Object System.Collections.Generic.List[string]
$script:SkipModules = New-Object System.Collections.Generic.List[string]
$script:ConfigSkipModules = New-Object System.Collections.Generic.List[string]
$script:RequiredModules = New-Object System.Collections.Generic.List[string]
$script:ConfigRequiredModules = New-Object System.Collections.Generic.List[string]
$script:RunLock = $null
$script:ConsoleGuarded = $false
$script:Successes = New-Object System.Collections.Generic.List[string]
$script:Skipped = New-Object System.Collections.Generic.List[string]
$script:Failures = New-Object System.Collections.Generic.List[string]
# Failed modules that running again could fix. A required module that was
# skipped is not one: its reason needs fixing first.
$script:Retryable = New-Object System.Collections.Generic.List[string]
$script:ModuleResults = New-Object System.Collections.Generic.List[object]
$script:RunWarnings = New-Object System.Collections.Generic.List[object]
$script:ModuleSkipReason = ''
$script:ModuleLastError = ''
$script:ModuleLastWarning = ''
$script:ModuleWarningCount = 0
$script:StrictStopped = $false
$script:LogLevelMap = @{
    error = 0
    warn  = 1
    info  = 2
    debug = 3
}
$script:LogLevel = 'info'
$script:LogLevelNum = 2
$script:DryRun = $false
$script:Strict = $false
$script:JsonMode = $false
$script:NoEmoji = $false
$script:NoColor = $false
$script:NonInteractive = $false
$script:NoConfig = $false
$script:SelfUpdate = $true
$script:ForceSelfUpdate = $false
$script:DoctorMode = $false
$script:CheckMode = $false
# Filled by the check functions: rows of Package, From, To, and a remark.
$script:CheckRows = New-Object System.Collections.Generic.List[object]
$script:CheckNote = ''
# Module, Package, From, To of everything this run changed.
$script:Changes = New-Object System.Collections.Generic.List[object]
# How many versions the running module changed; $null when nothing can tell.
$script:ModuleChanged = $null
# Skipped modules whose tool this machine does not have.
$script:AbsentModules = New-Object System.Collections.Generic.List[string]
$script:PythonTarget = $null
$script:PythonUseUser = $false
$script:PythonVirtualEnvironment = ''
$script:PipForce = $false
$script:Parallel = $null
$script:FullMode = $false
$script:LogFile = $null
$script:GoBinaries = ''
$script:ReposDir = ''
$script:NodeNpmInstallFlags = ''
$script:NcuResolutionReason = ''
$script:ClaudeChannel = ''
$script:SkillsProject = $false
$script:SkillsNpx = $false
$script:MasUpgrade = $false
$script:MacosUpdates = $false

$script:ModuleRegistry = @(
    [ordered]@{ Name = 'brew';   Platforms = @('macos', 'linux'); Default = $true;  Description = 'Update Homebrew formulae (+ optional casks)' },
    [ordered]@{ Name = 'shell';  Platforms = @('macos', 'linux'); Default = $true;  Description = 'Update Oh My Zsh and custom git plugins/themes' },
    [ordered]@{ Name = 'repos';  Platforms = @('macos', 'linux'); Default = $true;  Description = 'Update Git repos under ~/GitRepos (aman-*-setup by default)' },
    [ordered]@{ Name = 'linux';  Platforms = @('linux');          Default = $true;  Description = 'Upgrade Linux system packages' },
    [ordered]@{ Name = 'winget'; Platforms = @('windows'); Default = $true; Handler = 'Invoke-ModuleWinget'; Description = 'Upgrade Windows packages via winget' },
    [ordered]@{ Name = 'node'; Platforms = @('macos', 'linux', 'windows'); Default = $true; Handler = 'Invoke-ModuleNode'; Description = 'Upgrade global npm packages via npm-check-updates' },
    [ordered]@{ Name = 'bun'; Platforms = @('macos', 'linux', 'windows'); Default = $true; Handler = 'Invoke-ModuleBun'; Description = 'Update Bun globals (and Bun itself when standalone-installed)' },
    [ordered]@{ Name = 'python'; Platforms = @('macos', 'linux', 'windows'); Default = $true; Handler = 'Invoke-ModulePython'; Description = 'Upgrade global Python packages via pip' },
    [ordered]@{ Name = 'uv'; Platforms = @('macos', 'linux', 'windows'); Default = $true; Handler = 'Invoke-ModuleUv'; Description = 'Update uv and uv-managed tools' },
    [ordered]@{ Name = 'mas';    Platforms = @('macos');          Default = $false; Description = 'Upgrade Mac App Store apps via mas (opt-in)' },
    [ordered]@{ Name = 'pipx'; Platforms = @('macos', 'linux', 'windows'); Default = $true; Handler = 'Invoke-ModulePipx'; Description = 'Upgrade pipx-managed apps via pipx' },
    [ordered]@{ Name = 'rustup'; Platforms = @('macos', 'linux', 'windows'); Default = $true; Handler = 'Invoke-ModuleRustup'; Description = 'Update Rust toolchains via rustup' },
    [ordered]@{ Name = 'gh'; Platforms = @('macos', 'linux', 'windows'); Default = $true; Handler = 'Invoke-ModuleGh'; Description = 'Upgrade GitHub CLI extensions' },
    [ordered]@{ Name = 'claude'; Platforms = @('macos', 'linux', 'windows'); Default = $true; Handler = 'Invoke-ModuleClaude'; Description = 'Update Claude Code CLI' },
    [ordered]@{ Name = 'codex'; Platforms = @('macos', 'linux', 'windows'); Default = $true; Handler = 'Invoke-ModuleCodex'; Description = 'Update Codex CLI' },
    [ordered]@{ Name = 'opencode'; Platforms = @('macos', 'linux', 'windows'); Default = $true; Handler = 'Invoke-ModuleOpenCode'; Description = 'Update OpenCode CLI' },
    [ordered]@{ Name = 'cursor'; Platforms = @('macos', 'linux', 'windows'); Default = $true; Handler = 'Invoke-ModuleCursor'; Description = 'Update Cursor CLI (cursor-agent)' },
    [ordered]@{ Name = 'pi'; Platforms = @('macos', 'linux', 'windows'); Default = $true; Handler = 'Invoke-ModulePi'; Description = 'Update pi AI CLI and extensions via pi update --all' },
    [ordered]@{ Name = 'skills'; Platforms = @('macos', 'linux', 'windows'); Default = $true; Handler = 'Invoke-ModuleSkills'; Description = 'Update global agent skills via the skills CLI' },
    [ordered]@{ Name = 'mise';   Platforms = @('macos', 'linux'); Default = $true; Description = 'Update mise and upgrade installed tools' },
    [ordered]@{ Name = 'go'; Platforms = @('macos', 'linux', 'windows'); Default = $true; Handler = 'Invoke-ModuleGo'; Description = 'Update binaries installed with go install (or listed in GO_BINARIES)' },
    [ordered]@{ Name = 'macos';  Platforms = @('macos');          Default = $false; Description = 'List available macOS software updates (opt-in)' }
)

function Get-Timestamp {
    return (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [cultureinfo]::InvariantCulture)
}

function Write-HumanLine {
    param([string]$Message, [switch]$Problem)

    if ($script:JsonMode -or $Problem) {
        [Console]::Error.WriteLine($Message)
    } else {
        [Console]::Out.WriteLine($Message)
    }

    if ($script:LogFile) {
        Add-Content -LiteralPath $script:LogFile -Value $Message -Encoding utf8NoBOM
    }
}

function Write-JsonEvent {
    param([hashtable]$Data)

    if (-not $script:JsonMode) {
        return
    }

    if (-not $Data.ContainsKey('timestamp')) {
        $Data.timestamp = Get-Timestamp
    }

    [Console]::Out.WriteLine(($Data | ConvertTo-Json -Compress -EscapeHandling EscapeNonAscii))
}

function Write-ProgressLine {
    param([string]$Message)

    if ($script:LogLevelNum -ge 1) {
        Write-HumanLine $Message
    }
}

function Write-LogLine {
    param([string]$Message)

    Write-JsonEvent @{
        event   = 'log'
        module  = $script:CurrentModule
        message = $Message
    }

    if ($script:LogLevelNum -ge 2) {
        Write-HumanLine $Message
    }
}

function Write-DebugLine {
    param([string]$Message)

    Write-JsonEvent @{
        event   = 'log'
        module  = $script:CurrentModule
        message = $Message
    }

    if ($script:LogLevelNum -ge 3) {
        Write-HumanLine $Message
    }
}

function Write-WarnLine {
    param([string]$Message)

    Write-JsonEvent @{
        event   = 'warn'
        module  = $script:CurrentModule
        message = $Message
    }
    $script:RunWarnings.Add([pscustomobject]@{ Module = $script:CurrentModule; Message = $Message })
    $script:ModuleWarningCount++
    $script:ModuleLastWarning = $Message

    if ($script:LogLevelNum -ge 1) {
        Write-HumanLine ("WARN: {0}" -f $Message) -Problem
    }
}

function Write-ErrorLine {
    param([string]$Message)

    Write-JsonEvent @{
        event   = 'error'
        module  = $script:CurrentModule
        message = $Message
    }
    $script:ModuleLastError = $Message

    Write-HumanLine ("ERROR: {0}" -f $Message) -Problem
}

function Fail-Usage {
    param([string]$Message)

    # The folder of the log file may not exist yet.
    try { Write-ErrorLine $Message } catch { }
    exit 2
}

function Set-LogLevel {
    param([string]$Value)

    if (-not $script:LogLevelMap.ContainsKey($Value)) {
        Fail-Usage '--log-level must be one of: error, warn, info, debug'
    }

    $script:LogLevel = $Value
    $script:LogLevelNum = [int]$script:LogLevelMap[$Value]
}

function Get-HomeDir {
    if ($env:HOME) {
        return $env:HOME
    }
    if ($env:USERPROFILE) {
        return $env:USERPROFILE
    }
    return $null
}

function Get-ConfigPath {
    $homeDir = Get-HomeDir
    if (-not $homeDir) {
        return $null
    }
    return (Join-Path $homeDir '.updatesrc')
}

function Split-ModuleList {
    param([string]$Value)

    $normalized = ($Value -replace ',', ' ')
    return @(
        [regex]::Split($normalized, '\s+') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    )
}

function Get-ModuleInfo {
    param([string]$Name)

    foreach ($module in $script:ModuleRegistry) {
        if ($module.Name -eq $Name) {
            return $module
        }
    }
    return $null
}

# Lookups ignore case, but the lists are compared by exact name later.
function Get-CanonicalModuleName {
    param([string]$Name)

    return (Get-ModuleInfo -Name $Name).Name
}

function Test-ModuleKnown {
    param([string]$Name)

    return $null -ne (Get-ModuleInfo -Name $Name)
}

function Test-ModuleSupported {
    param([string]$Name)

    $module = Get-ModuleInfo -Name $Name
    if ($null -eq $module) {
        return $false
    }
    return $module.Platforms -contains 'windows'
}

function Validate-OnlyModulesSupported {
    foreach ($moduleName in $script:OnlyModules) {
        if (-not (Test-ModuleSupported -Name $moduleName)) {
            Fail-Usage ("{0}: module is not supported on this platform" -f $moduleName)
        }
    }
}

function Validate-RequiredModules {
    $selected = Get-SelectedModules
    foreach ($moduleName in $script:RequiredModules) {
        if (-not (Test-ModuleSupported -Name $moduleName)) {
            Fail-Usage ("{0}: module is not supported on this platform" -f $moduleName)
        }
        if ($selected -notcontains $moduleName) {
            Fail-Usage ("--require names a module that this run does not select: {0}" -f $moduleName)
        }
    }
}

# A required module must run: --require asks for this run, REQUIRE_MODULES for
# every run that selects the module.
function Test-ModuleRequired {
    param([string]$Name)

    return ($script:RequiredModules.Contains($Name) -or $script:ConfigRequiredModules.Contains($Name))
}

function List-Modules {
    foreach ($module in $script:ModuleRegistry) {
        '{0,-8} {1}' -f $module.Name, $module.Description
    }
}

function Show-Usage {
    @"
updates v$($script:UpdatesVersion)

Updates common tooling on native Windows using PowerShell 7.

Usage:
  updates [options]

Options:
  -h, --help               Show this help
      --version            Print version
      --list-modules       List available modules
      --doctor             Check local install integrity; make no changes or network requests
      --check              List available updates; install nothing (exit 3 if there are any)
      --dry-run            Print what would run; make no changes
      --only <list>        Run only these modules (CSV or quoted list; the last --only wins)
      --skip <list>        Skip these modules (CSV; or quote a space-separated list)
      --require <list>     Fail if one of these modules is skipped, e.g. a missing tool
      --strict             Stop on first failure
      --log-level <level>  Output level: error, warn, info, debug (default: info)
      --json               Emit JSONL events to stdout (human output to stderr)
      --[no-]self-update   Check GitHub for a newer version and update this install (default: enabled)
  -n, --non-interactive    Avoid interactive prompts when possible
      --no-config          Ignore ~/.updatesrc
      --no-emoji           Disable emoji in output
      --no-color           Disable ANSI colors in output
      --log-file <path>    Append human output to a log file
      --parallel <N>       Reserved for Bash pip upgrades; unsupported on native Windows
      --pip-force          Pass --break-system-packages to pip when supported
      --full               Enable all supported Windows modules
"@
}

function PreScan-NoConfig {
    param([string[]]$CliInput)

    $CliInput = @($CliInput | Where-Object { $null -ne $_ })
    foreach ($arg in $CliInput) {
        switch ($arg) {
            '--no-config' { $script:NoConfig = $true }
            '--json' { $script:JsonMode = $true }
            '-h' { $script:NoConfig = $true }
            '--help' { $script:NoConfig = $true }
            '--version' { $script:NoConfig = $true }
            '--list-modules' { $script:NoConfig = $true }
            '--doctor' { $script:NoConfig = $true; $script:DoctorMode = $true }
        }
    }
}

function Add-ConfigModules {
    param([string]$Key, [string]$Value, [System.Collections.Generic.List[string]]$List)

    $List.Clear()
    foreach ($name in (Split-ModuleList -Value $Value)) {
        if (-not (Test-ModuleKnown -Name $name)) {
            Write-WarnLine ("config: unknown module in {0}: {1}" -f $Key, $name)
            continue
        }
        $List.Add((Get-CanonicalModuleName -Name $name))
    }
}

function Set-ConfigBool {
    param(
        [string]$Name,
        [string]$Value,
        [scriptblock]$Apply
    )

    switch ($Value) {
        '0' { & $Apply $false }
        '1' { & $Apply $true }
        default { Write-WarnLine ("config: {0} must be 0 or 1 (got: {1})" -f $Name, $Value) }
    }
}

function Try-ParsePositiveInt32 {
    param(
        [string]$Value,
        [ref]$Parsed
    )

    $parsedValue = 0
    if (-not [int]::TryParse($Value, [ref]$parsedValue)) {
        return $false
    }
    if ($parsedValue -lt 1) {
        return $false
    }

    $Parsed.Value = $parsedValue
    return $true
}

function Read-Config {
    if ($script:NoConfig) {
        return
    }

    $configPath = Get-ConfigPath
    if (-not $configPath -or -not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
        return
    }

    $lines = [System.IO.File]::ReadAllLines($configPath)
    for ($i = 0; $i -lt $lines.Length; $i++) {
        $line = $lines[$i]
        if ($i -eq 0) {
            $line = $line.TrimStart([char]0xFEFF)
        }
        $line = $line.Trim()
        if (-not $line -or $line.StartsWith('#')) {
            continue
        }

        if ($line -notmatch '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$') {
            continue
        }

        $key = $Matches[1]
        $value = $Matches[2].Trim()
        if ($value.Length -ge 2 -and (($value.StartsWith('"') -and $value.EndsWith('"')) -or ($value.StartsWith("'") -and $value.EndsWith("'")))) {
            $value = $value.Substring(1, $value.Length - 2)
        }

        switch ($key) {
            'SKIP_MODULES' { Add-ConfigModules -Key $key -Value $value -List $script:ConfigSkipModules }
            'REQUIRE_MODULES' { Add-ConfigModules -Key $key -Value $value -List $script:ConfigRequiredModules }
            'LOG_LEVEL' {
                if ($script:LogLevelMap.ContainsKey($value)) {
                    Set-LogLevel $value
                } else {
                    Write-WarnLine ("config: LOG_LEVEL must be error, warn, info, or debug (got: {0})" -f $value)
                }
            }
            'PARALLEL' {
                $parallelValue = 0
                if (Try-ParsePositiveInt32 -Value $value -Parsed ([ref]$parallelValue)) {
                    Write-WarnLine 'config: PARALLEL is ignored on native Windows.'
                } else {
                    Write-WarnLine ("config: PARALLEL must be >= 1 (got: {0})" -f $value)
                }
            }
            'PIP_FORCE' { Set-ConfigBool -Name $key -Value $value -Apply { param($v) $script:PipForce = $v } }
            'SELF_UPDATE' { Set-ConfigBool -Name $key -Value $value -Apply { param($v) $script:SelfUpdate = $v } }
            'NO_EMOJI' { Set-ConfigBool -Name $key -Value $value -Apply { param($v) $script:NoEmoji = $v } }
            'NO_COLOR' { Set-ConfigBool -Name $key -Value $value -Apply { param($v) $script:NoColor = $v } }
            'GO_BINARIES' { $script:GoBinaries = $value }
            'REPOS_DIR' { $script:ReposDir = $value }
            'NODE_NPM_INSTALL_FLAGS' { $script:NodeNpmInstallFlags = $value }
            'CLAUDE_CHANNEL' {
                if ($value -in @('latest', 'stable')) {
                    $script:ClaudeChannel = $value.ToLowerInvariant()
                } else {
                    Write-WarnLine ("config: CLAUDE_CHANNEL must be latest or stable (got: {0})" -f $value)
                }
            }
            'SKILLS_PROJECT' { Set-ConfigBool -Name $key -Value $value -Apply { param($v) $script:SkillsProject = $v } }
            'SKILLS_NPX' { Set-ConfigBool -Name $key -Value $value -Apply { param($v) $script:SkillsNpx = $v } }
            'MAS_UPGRADE' { Set-ConfigBool -Name $key -Value $value -Apply { param($v) $script:MasUpgrade = $v } }
            'MACOS_UPDATES' { Set-ConfigBool -Name $key -Value $value -Apply { param($v) $script:MacosUpdates = $v } }
            default { }
        }
    }
}

function Parse-Args {
    param([string[]]$CliInput)

    $CliInput = @($CliInput | Where-Object { $null -ne $_ })
    $i = 0
    while ($i -lt $CliInput.Length) {
        $arg = $CliInput[$i]
        switch ($arg) {
            '-h' { Show-Usage; exit 0 }
            '--help' { Show-Usage; exit 0 }
            '--version' { [Console]::Out.WriteLine($script:UpdatesVersion); exit 0 }
            '--list-modules' { List-Modules | ForEach-Object { [Console]::Out.WriteLine($_) }; exit 0 }
            '--doctor' { $script:DoctorMode = $true; $script:SelfUpdate = $false }
            '--dry-run' { $script:DryRun = $true }
            '--check' { $script:CheckMode = $true }
            '--strict' { $script:Strict = $true }
            '--json' { $script:JsonMode = $true }
            '--self-update' { $script:SelfUpdate = $true; $script:ForceSelfUpdate = $true }
            '--no-self-update' { $script:SelfUpdate = $false }
            '--no-emoji' { $script:NoEmoji = $true }
            '--no-color' { $script:NoColor = $true }
            '--no-config' { $script:NoConfig = $true }
            '-n' { $script:NonInteractive = $true }
            '--non-interactive' { $script:NonInteractive = $true }
            '--pip-force' { $script:PipForce = $true }
            '--full' {
                $script:MasUpgrade = $true
                $script:MacosUpdates = $true
                $script:FullMode = $true
            }
            '--log-level' {
                $i++
                if ($i -ge $CliInput.Length) { Fail-Usage '--log-level requires a value' }
                Set-LogLevel $CliInput[$i]
            }
            '--log-file' {
                $i++
                if ($i -ge $CliInput.Length -or -not $CliInput[$i]) { Fail-Usage '--log-file requires a path' }
                # A forgotten path must not turn --dry-run into a file name.
                if ($CliInput[$i] -match '^(?:--|-n$|-h$)') {
                    Fail-Usage ("--log-file requires a path (got the option {0}; for a file with that name, use .\{0})" -f $CliInput[$i])
                }
                $script:LogFile = $CliInput[$i]
            }
            '--parallel' {
                $i++
                if ($i -ge $CliInput.Length) { Fail-Usage '--parallel requires a number' }
                $parallelValue = 0
                if (-not (Try-ParsePositiveInt32 -Value $CliInput[$i] -Parsed ([ref]$parallelValue))) {
                    Fail-Usage '--parallel must be >= 1'
                }
                Fail-Usage '--parallel is not supported on native Windows.'
            }
            '--only' {
                $i++
                if ($i -ge $CliInput.Length) { Fail-Usage '--only requires a module list' }
                # The last --only wins, so appending one narrows an existing command.
                $script:OnlyModules.Clear()
                foreach ($moduleName in (Split-ModuleList -Value $CliInput[$i])) {
                    if (-not (Test-ModuleKnown -Name $moduleName)) {
                        Fail-Usage ("Unknown module in --only: {0}" -f $moduleName)
                    }
                    $script:OnlyModules.Add((Get-CanonicalModuleName -Name $moduleName))
                }
                if ($script:OnlyModules.Count -eq 0) { Fail-Usage '--only requires a module list' }
            }
            '--skip' {
                $i++
                if ($i -ge $CliInput.Length) { Fail-Usage '--skip requires a module list' }
                $skipModules = @(Split-ModuleList -Value $CliInput[$i])
                if ($skipModules.Count -eq 0) { Fail-Usage '--skip requires a module list' }
                foreach ($moduleName in $skipModules) {
                    if (-not (Test-ModuleKnown -Name $moduleName)) {
                        Fail-Usage ("Unknown module in --skip: {0}" -f $moduleName)
                    }
                    $script:SkipModules.Add((Get-CanonicalModuleName -Name $moduleName))
                }
            }
            '--require' {
                $i++
                if ($i -ge $CliInput.Length) { Fail-Usage '--require requires a module list' }
                $requiredModules = @(Split-ModuleList -Value $CliInput[$i])
                if ($requiredModules.Count -eq 0) { Fail-Usage '--require requires a module list' }
                foreach ($moduleName in $requiredModules) {
                    if (-not (Test-ModuleKnown -Name $moduleName)) {
                        Fail-Usage ("Unknown module in --require: {0}" -f $moduleName)
                    }
                    $script:RequiredModules.Add((Get-CanonicalModuleName -Name $moduleName))
                }
            }
            '--' {
                if ($i -ne $CliInput.Length - 1) {
                    Fail-Usage ("Unexpected argument: {0}" -f $CliInput[$i + 1])
                }
            }
            default {
                if ($arg.StartsWith('-')) {
                    Fail-Usage ("Unknown option: {0}" -f $arg)
                }
                Fail-Usage ("Unexpected argument: {0}" -f $arg)
            }
        }
        $i++
    }
    if ($script:CheckMode -and ($script:DryRun -or $script:DoctorMode)) {
        Fail-Usage '--check cannot be combined with --dry-run or --doctor'
    }
}

function Ensure-LogFileReady {
    if (-not $script:LogFile) {
        return
    }
    # .NET resolves a relative path against the folder this process started in,
    # not against PowerShell's current location.
    $script:LogFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($script:LogFile)
    $parent = Split-Path -Parent $script:LogFile
    if ($parent) {
        $null = New-Item -ItemType Directory -Path $parent -Force
    }
    if (-not (Test-Path -LiteralPath $script:LogFile)) {
        New-Item -ItemType File -Path $script:LogFile -Force | Out-Null
    }
}

function Format-BoundaryStart {
    param([string]$ModuleName)

    return "==> $ModuleName START"
}

function Format-BoundaryEnd {
    param(
        [string]$ModuleName,
        [string]$Status,
        [int]$Seconds
    )

    return "==> $ModuleName END ($Status) (${Seconds}s)"
}

function Format-Summary {
    param(
        [int]$Ok,
        [int]$Skip,
        [int]$Fail,
        [int]$TotalSeconds
    )

    $line = "==> SUMMARY ok=$Ok skip=$Skip fail=$Fail total=${TotalSeconds}s"
    if ($script:Failures.Count -gt 0) {
        $line += (' failures=' + (($script:Failures | ForEach-Object { $_ }) -join ','))
    }
    return $line
}

function Write-ModuleStartEvent {
    param([string]$ModuleName)

    Write-JsonEvent @{
        event  = 'module_start'
        module = $ModuleName
    }
}

function Write-ModuleEndEvent {
    param(
        [string]$ModuleName,
        [string]$Status,
        [int]$Seconds
    )

    Write-JsonEvent @{
        event   = 'module_end'
        module  = $ModuleName
        status  = $Status
        seconds = $Seconds
    }
}

function Write-SummaryEvent {
    param([int]$TotalSeconds)

    Write-JsonEvent @{
        event         = 'summary'
        ok            = $script:Successes.Count
        skip          = $script:Skipped.Count
        fail          = $script:Failures.Count
        total_seconds = $TotalSeconds
        failures      = @($script:Failures)
    }
}

# False only when no file on PATH can match this name. For such a name,
# Get-Command would search every installed module, which takes 70-90 ms.
function Test-FileOnPath {
    param([string]$Name)

    foreach ($directory in "$env:PATH".Split([System.IO.Path]::PathSeparator)) {
        $directory = $directory.Trim().Trim('"')
        if (-not $directory) { continue }
        # Get-Command knows what entries such as ~\bin or . stand for.
        if (-not [System.IO.Path]::IsPathFullyQualified($directory)) { return $true }
        if (-not [System.IO.Directory]::Exists($directory)) { continue }
        try {
            # "name.*" also finds a file without an extension.
            if ([System.IO.Directory]::GetFiles($directory, "$Name.*").Length -gt 0) { return $true }
        }
        catch {
            # Cannot list this directory, so let Get-Command decide.
            return $true
        }
    }
    return $false
}

function Resolve-ApplicationCommand {
    param([string[]]$Candidates)

    foreach ($candidate in $Candidates) {
        if (-not (Test-FileOnPath -Name $candidate)) { continue }
        $command = Get-Command $candidate -ErrorAction SilentlyContinue | Where-Object {
            $_.CommandType -in @('Application', 'ExternalScript')
        } | Select-Object -First 1
        if ($command) {
            if ($command.Source) {
                return $command.Source
            }
            if ($command.Path) {
                return $command.Path
            }
        }
    }
    return $null
}

function Format-Command {
    param([string[]]$Command)

    return (($Command | ForEach-Object {
        if ($_ -match '\s') { '"' + $_ + '"' } else { $_ }
    }) -join ' ')
}

# Keep Windows from showing a dialog, which blocks until someone clicks it, for
# a program it cannot run. On Ctrl+C, end a batch file such as npm.cmd: its
# cmd.exe would stay behind at a hidden "Terminate batch job (Y/N)?" question
# and take the next line typed in the terminal. A job object ends it even when
# this process is killed, as PowerShell does on Ctrl+C when it captures output.
function Enter-ConsoleGuard {
    if (-not $IsWindows) { return }
    try {
        if (-not ('UpdatesConsoleGuard' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

public static class UpdatesConsoleGuard
{
    private const uint SEM_FAILCRITICALERRORS = 1;
    private const int JobObjectExtendedLimitInformation = 9;
    // For a program that asks to leave the job, which would otherwise not start.
    private const uint JOB_OBJECT_LIMIT_BREAKAWAY_OK = 0x800;
    private const uint JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x2000;

    [StructLayout(LayoutKind.Sequential)]
    private struct BasicLimits
    {
        public long PerProcessUserTimeLimit;
        public long PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize;
        public UIntPtr MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass;
        public uint SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ExtendedLimits
    {
        public BasicLimits Basic;
        public ulong ReadOperationCount;
        public ulong WriteOperationCount;
        public ulong OtherOperationCount;
        public ulong ReadTransferCount;
        public ulong WriteTransferCount;
        public ulong OtherTransferCount;
        public UIntPtr ProcessMemoryLimit;
        public UIntPtr JobMemoryLimit;
        public UIntPtr PeakProcessMemoryUsed;
        public UIntPtr PeakJobMemoryUsed;
    }

    private delegate bool HandlerRoutine(int ctrlType);
    private static readonly HandlerRoutine s_handler = HandleSignal;
    private static uint s_errorMode;
    private static volatile bool s_cancelled;
    private static volatile Process s_batch;
    private static IntPtr s_job;

    [DllImport("kernel32")]
    private static extern uint GetErrorMode();

    [DllImport("kernel32")]
    private static extern uint SetErrorMode(uint mode);

    [DllImport("kernel32")]
    private static extern bool SetConsoleCtrlHandler(HandlerRoutine handler, bool add);

    [DllImport("kernel32", CharSet = CharSet.Unicode)]
    private static extern IntPtr CreateJobObjectW(IntPtr attributes, string name);

    [DllImport("kernel32")]
    private static extern bool SetInformationJobObject(IntPtr job, int informationClass, ref ExtendedLimits limits, int size);

    [DllImport("kernel32")]
    private static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);

    [DllImport("kernel32")]
    private static extern bool CloseHandle(IntPtr handle);

    private static void LimitJob(uint flags)
    {
        var limits = new ExtendedLimits();
        limits.Basic.LimitFlags = flags | JOB_OBJECT_LIMIT_BREAKAWAY_OK;
        SetInformationJobObject(s_job, JobObjectExtendedLimitInformation, ref limits, Marshal.SizeOf<ExtendedLimits>());
    }

    public static void Enter()
    {
        s_errorMode = GetErrorMode();
        SetErrorMode(s_errorMode | SEM_FAILCRITICALERRORS);
        SetConsoleCtrlHandler(s_handler, true);
    }

    public static void Leave()
    {
        SetConsoleCtrlHandler(s_handler, false);
        SetErrorMode(s_errorMode);
    }

    public static void BatchStarted(Process process)
    {
        s_batch = process;
        s_job = CreateJobObjectW(IntPtr.Zero, null);
        if (s_job == IntPtr.Zero) return;
        LimitJob(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE);
        try
        {
            AssignProcessToJobObject(s_job, process.Handle);
        }
        catch (InvalidOperationException)
        {
            // It has already exited.
        }
    }

    public static void BatchFinished()
    {
        s_batch = null;
        // The handler is about to end this process; start nothing more.
        if (s_cancelled) Thread.Sleep(Timeout.Infinite);
        if (s_job == IntPtr.Zero) return;
        // The tool finished. What it left running on purpose may go on.
        LimitJob(0);
        CloseHandle(s_job);
        s_job = IntPtr.Zero;
    }

    private static bool HandleSignal(int ctrlType)
    {
        Process batch = s_batch;
        if ((ctrlType == 0 || ctrlType == 1) && batch != null)
        {
            s_cancelled = true;
            // cmd.exe now asks "Terminate batch job (Y/N)?", which needs no answer.
            Console.SetOut(System.IO.TextWriter.Null);
            try
            {
                // The program in the batch file got Ctrl+C too. Let it clean up.
                if (!batch.WaitForExit(2000)) batch.Kill(true);
            }
            catch
            {
            }
        }

        // Let the bootstrap's handler report the interruption and exit.
        return false;
    }
}
'@
        }
        [UpdatesConsoleGuard]::Enter()
        $script:ConsoleGuarded = $true
    } catch {
        Write-DebugLine ('console guard: {0}' -f $_.Exception.GetBaseException().Message)
    }
}

function Exit-ConsoleGuard {
    if (-not $script:ConsoleGuarded) { return }
    [UpdatesConsoleGuard]::Leave()
    $script:ConsoleGuarded = $false
}

function Invoke-CapturedProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string]$WorkingDirectory = $script:InstallRoot,
        [switch]$NoInput,
        [switch]$Show
    )

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $FilePath
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = [bool]$NoInput
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    foreach ($arg in $ArgumentList) {
        $null = $psi.ArgumentList.Add([string]$arg)
    }

    $isGuardedBatch = $script:ConsoleGuarded -and [System.IO.Path]::GetExtension($FilePath) -in @('.cmd', '.bat')
    $process = [System.Diagnostics.Process]::Start($psi)
    if ($NoInput) { $process.StandardInput.Close() }
    if ($isGuardedBatch) { [UpdatesConsoleGuard]::BatchStarted($process) }
    $streams = @(foreach ($reader in $process.StandardOutput, $process.StandardError) {
        $buffer = [char[]]::new(4096)
        @{ Reader = $reader; Buffer = $buffer; Read = $reader.ReadAsync($buffer, 0, 4096); Text = [System.Text.StringBuilder]::new() }
    })
    $open = $streams
    while ($open) {
        # What the tool left running can hold the streams open after it exited.
        if ($isGuardedBatch -and $process.HasExited) {
            [UpdatesConsoleGuard]::BatchFinished()
            $isGuardedBatch = $false
        }
        $index = [System.Threading.Tasks.Task]::WaitAny([System.Threading.Tasks.Task[]]@($open.Read), 200)
        if ($index -lt 0) { continue }
        $stream = $open[$index]
        $count = $stream.Read.GetAwaiter().GetResult()
        if ($count -eq 0) {
            $open = @($open | Where-Object { $_ -ne $stream })
            continue
        }
        $text = [string]::new($stream.Buffer, 0, $count)
        $null = $stream.Text.Append($text)
        if ($Show) {
            # The tool must not be cut off when its output cannot be shown.
            try { Write-ProcessText -Text $text -IsError:($stream -eq $streams[1]) } catch { $Show = $false }
        }
        $stream.Read = $stream.Reader.ReadAsync($stream.Buffer, 0, 4096)
    }
    $process.WaitForExit()
    if ($isGuardedBatch) { [UpdatesConsoleGuard]::BatchFinished() }
    $stdout = $streams[0].Text.ToString()
    $stderr = $streams[1].Text.ToString()

    return [pscustomobject]@{
        ExitCode = $process.ExitCode
        Stdout   = $stdout
        Stderr   = $stderr
        Output   = $stdout + $stderr
    }
}

function Write-ProcessText {
    param([string]$Text, [switch]$IsError)

    if ($IsError -or $script:JsonMode) {
        [Console]::Error.Write($Text)
    } else {
        [Console]::Out.Write($Text)
    }
}

function Write-ProcessResultOutput {
    param($Result)

    Write-ProcessText -Text $Result.Stdout
    Write-ProcessText -Text $Result.Stderr -IsError
    Add-ProcessLog -Result $Result
}

function Add-ProcessLog {
    param($Result)

    if ($script:LogFile) {
        [System.IO.File]::AppendAllText($script:LogFile, $Result.Output, [System.Text.UTF8Encoding]::new($false))
    }
}

# The line of a failed tool's output that says why: the first one marked as an
# error, or else the last. At most 200 characters.
function Get-FailureReason {
    param($Result)

    $text = if ([string]::IsNullOrWhiteSpace($Result.Stderr)) { [string]$Result.Stdout } else { [string]$Result.Stderr }
    $lines = @(($text -replace '\x1b\[[0-9;:?]*[ -/]*[@-~]', '') -split '[\r\n]+' | ForEach-Object { ($_ -replace '[\x00-\x1f\x7f]', '').Trim() } | Where-Object { $_ })
    $marked = @($lines | Where-Object { $_ -match '^(error|fatal):' -or ($_ -match '^npm err(or|!) ' -and $_ -notmatch '^npm err(or|!) (code|errno|syscall|path) ') })
    $line = if ($marked.Count -gt 0) { $marked[0] } elseif ($lines.Count -gt 0) { $lines[-1] } else { '' }
    if ($line.Length -gt 200) { $line = $line.Substring(0, 200) }
    return $line
}

# Report a failed command with the tool's own reason.
function Write-CommandError {
    param([string]$Message, $Result)

    $reason = Get-FailureReason -Result $Result
    Write-ErrorLine $(if ($reason) { '{0}: {1}' -f $Message, $reason } else { $Message })
}

function Invoke-LoggedProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string]$WorkingDirectory = $script:InstallRoot,
        [switch]$Capture,
        [switch]$NoInput
    )

    $commandText = Format-Command (@($FilePath) + $ArgumentList)
    Write-DebugLine ("+ {0}" -f $commandText)
    if ($script:DryRun) {
        Write-LogLine ("DRY RUN: {0}" -f $commandText)
        return [pscustomobject]@{ ExitCode = 0; Stdout = ''; Stderr = ''; Output = '' }
    }

    $result = Invoke-CapturedProcess -FilePath $FilePath -ArgumentList $ArgumentList -WorkingDirectory $WorkingDirectory -NoInput:$NoInput -Show:(-not $Capture)
    if (-not $Capture) {
        Add-ProcessLog -Result $result
    }
    return $result
}

function Resolve-PythonLauncher {
    $py = Resolve-ApplicationCommand @('py.exe', 'py')
    if ($py) {
        $probe = Invoke-CapturedProcess -FilePath $py -ArgumentList @('-3', '-c', 'import sys')
        if ($probe.ExitCode -eq 0) {
            return [pscustomobject]@{ FilePath = $py; Prefix = @('-3'); Label = 'py -3' }
        }
    }

    foreach ($candidate in @('python.exe', 'python', 'python3.exe', 'python3')) {
        $path = Resolve-ApplicationCommand @($candidate)
        if ($path) {
            return [pscustomobject]@{ FilePath = $path; Prefix = @(); Label = (Split-Path -Leaf $path) }
        }
    }

    return $null
}

function Test-ExternallyManagedPython {
    param($Python)

    if (-not $Python) {
        return $false
    }

    $probe = Invoke-CapturedProcess -FilePath $Python.FilePath -ArgumentList (
        $Python.Prefix + @(
            '-c',
            'import sysconfig, pathlib; paths=sysconfig.get_paths(); c=[pathlib.Path(paths[k])/"EXTERNALLY-MANAGED" for k in ("stdlib","platstdlib","purelib","platlib") if paths.get(k)]; print("1" if any(p.exists() for p in c) else "0")'
        )
    )
    return ($probe.ExitCode -eq 0 -and $probe.Stdout.Trim() -eq '1')
}

# The environment's path when the interpreter runs in one, otherwise ''.
function Get-PythonVirtualEnvironment {
    param($Python)

    $probe = Invoke-CapturedProcess -FilePath $Python.FilePath -ArgumentList (
        $Python.Prefix + @('-c', "import sys; print('' if sys.prefix == sys.base_prefix else 'venv:' + sys.prefix)")
    )
    if ($probe.ExitCode -eq 0 -and $probe.Stdout.Trim() -match '^venv:(.+)$') {
        return $Matches[1]
    }
    return ''
}

function Skip-Module {
    param([string]$ModuleName, [string]$Reason)

    $script:ModuleSkipReason = $Reason
    if (-not $script:CheckMode) {
        Write-LogLine ("Skipping {0}: {1}" -f $ModuleName, $Reason)
    }
    return 2
}

function Resolve-MissingDependency {
    param(
        [string]$ModuleName,
        [string]$Detail
    )

    if ($script:OnlyModules.Count -gt 0 -and $script:OnlyModules.Contains($ModuleName)) {
        Write-ErrorLine ("{0}: {1}" -f $ModuleName, $Detail)
        return 1
    }

    return (Skip-Module -ModuleName $ModuleName -Reason $Detail)
}

# Without --packageManager, an ncu that Bun or pnpm installed lists that manager's
# packages, which would then be installed into npm.
$script:NcuArguments = @('-g', '--enginesNode', '--jsonUpgraded', '--packageManager', 'npm')

function Resolve-NcuRunner {
    $script:NcuResolutionReason = 'missing'
    foreach ($candidate in @('ncu.cmd', 'ncu')) {
        $path = Resolve-ApplicationCommand @($candidate)
        if (-not $path) {
            continue
        }

        # A bare ncu can be npm's ncu.ps1, which cannot be started as a process.
        $probe = Invoke-Query -FilePath $path -ArgumentList @('--help', 'enginesNode')
        if ($probe.ExitCode -eq 0 -and $probe.Output -match '--enginesNode') {
            return [pscustomobject]@{
                FilePath = $path
                Prefix   = $script:NcuArguments
                Label    = ((Split-Path -Leaf $path) + ' ' + ($script:NcuArguments -join ' '))
            }
        }
        $script:NcuResolutionReason = 'incompatible'
        Write-DebugLine ("node: {0} lacks --enginesNode; trying the next adapter" -f (Split-Path -Leaf $path))
    }

    $npx = Resolve-ApplicationCommand @('npx.cmd', 'npx')
    if ($npx) {
        return [pscustomobject]@{
            FilePath = $npx
            Prefix   = @('--yes', 'npm-check-updates') + $script:NcuArguments
            Label    = 'npx --yes npm-check-updates ' + ($script:NcuArguments -join ' ')
        }
    }

    return $null
}

function New-NpmInstallArguments {
    param(
        [AllowEmptyCollection()]
        [string[]]$Options = @(),
        [Parameter(Mandatory = $true)]
        [string[]]$Packages
    )

    return (@('install', '-g') + @($Options) + @('--') + @($Packages))
}

function Get-NpmInstallExtraFlags {
    if ([string]::IsNullOrWhiteSpace($script:NodeNpmInstallFlags)) {
        return
    }

    return (($script:NodeNpmInstallFlags -split '\s+') | Where-Object { $_ -ne '' })
}

function Get-NpmInstallRetryOptions {
    param(
        [AllowEmptyCollection()]
        [string[]]$Options = @()
    )

    return (@($Options | Where-Object { $_ -ne '--legacy-peer-deps' }) + @('--legacy-peer-deps'))
}

function Get-NpmAllowScriptsArgument {
    param(
        [AllowEmptyString()]
        [string]$Output
    )

    $match = [regex]::Match($Output, '--allow-scripts=[^`\s]+')
    if ($match.Success) {
        return $match.Value
    }
    return ''
}

function Test-NpmAllowScriptsWarning {
    param(
        [AllowEmptyString()]
        [string]$Output
    )

    return ($Output -match 'npm warn allow-scripts')
}

function ConvertTo-CommandOutcome {
    param(
        [ValidateSet('ok', 'skip', 'retry', 'fail')]
        [string]$Status,
        [string]$Reason,
        [string]$Message,
        [string]$RetryArgument = ''
    )

    return [pscustomobject]@{
        Status        = $Status
        Reason        = $Reason
        Message       = $Message
        RetryArgument = $RetryArgument
    }
}

function Resolve-NpmInstallOutcome {
    param(
        [Parameter(Mandatory = $true)]
        $Result
    )

    if ($Result.Output -match 'EBADENGINE') {
        return (ConvertTo-CommandOutcome -Status fail -Reason incompatible-engine -Message 'package is incompatible with the active Node runtime')
    }

    if ($Result.ExitCode -eq 0) {
        $allowScriptsArg = Get-NpmAllowScriptsArgument -Output $Result.Output
        if ($allowScriptsArg) {
            return (ConvertTo-CommandOutcome -Status retry -Reason install-scripts -Message 'npm install scripts need approval' -RetryArgument $allowScriptsArg)
        }
        return (ConvertTo-CommandOutcome -Status ok -Reason command-succeeded -Message '')
    }

    if ($Result.Output -match 'ERESOLVE') {
        return (ConvertTo-CommandOutcome -Status retry -Reason peer-resolution -Message 'npm peer dependency resolution failed' -RetryArgument '--legacy-peer-deps')
    }
    return (ConvertTo-CommandOutcome -Status fail -Reason command-failed -Message 'npm install failed')
}

function Test-NpmCandidateEngine {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Npm,
        [Parameter(Mandatory = $true)]
        [string]$Package,
        [AllowEmptyCollection()]
        [string[]]$Options = @()
    )

    $preflightOptionList = [System.Collections.Generic.List[string]]::new()
    for ($index = 0; $index -lt $Options.Count; $index++) {
        $option = $Options[$index]
        if ($option -eq '--loglevel') {
            if ($index + 1 -lt $Options.Count -and $Options[$index + 1] -match '^(?:silent|error|warn|notice|http|verbose|silly)$') {
                $index++
            }
            continue
        }
        if ($option -in @('-f', '-s', '--force', '--silent', '--dry-run', '--ignore-scripts', '--engine-strict')) {
            if ($index + 1 -lt $Options.Count -and $Options[$index + 1] -match '^(?:0|1|true|false)$') {
                $index++
            }
            continue
        }
        if (
            $option -match '^-[^-]*[fs]' -or
            $option -like '--force=*' -or
            $option -like '--silent=*' -or
            $option -like '--loglevel=*' -or
            $option -like '--dry-run=*' -or
            $option -like '--ignore-scripts=*' -or
            $option -like '--engine-strict=*' -or
            $option -eq '--no-engine-strict'
        ) {
            continue
        }
        $preflightOptionList.Add($option)
    }
    $preflightOptions = @($preflightOptionList)
    $preflightOptions += @('--dry-run', '--ignore-scripts', '--engine-strict', '--loglevel=error')
    $preflightArgs = New-NpmInstallArguments -Options $preflightOptions -Packages @($Package)
    $forceWasSet = Test-Path Env:NPM_CONFIG_FORCE
    $engineStrictWasSet = Test-Path Env:NPM_CONFIG_ENGINE_STRICT
    $loglevelWasSet = Test-Path Env:NPM_CONFIG_LOGLEVEL
    $previousForce = $env:NPM_CONFIG_FORCE
    $previousEngineStrict = $env:NPM_CONFIG_ENGINE_STRICT
    $previousLoglevel = $env:NPM_CONFIG_LOGLEVEL
    try {
        $env:NPM_CONFIG_FORCE = 'false'
        $env:NPM_CONFIG_ENGINE_STRICT = 'true'
        $env:NPM_CONFIG_LOGLEVEL = 'error'
        $result = Invoke-LoggedProcess -FilePath $Npm -ArgumentList $preflightArgs -Capture
    } finally {
        if ($forceWasSet) {
            $env:NPM_CONFIG_FORCE = $previousForce
        } else {
            Remove-Item Env:NPM_CONFIG_FORCE -ErrorAction SilentlyContinue
        }
        if ($engineStrictWasSet) {
            $env:NPM_CONFIG_ENGINE_STRICT = $previousEngineStrict
        } else {
            Remove-Item Env:NPM_CONFIG_ENGINE_STRICT -ErrorAction SilentlyContinue
        }
        if ($loglevelWasSet) {
            $env:NPM_CONFIG_LOGLEVEL = $previousLoglevel
        } else {
            Remove-Item Env:NPM_CONFIG_LOGLEVEL -ErrorAction SilentlyContinue
        }
    }
    if ($result.Output -match 'EBADENGINE') {
        return (ConvertTo-CommandOutcome -Status skip -Reason incompatible-engine -Message 'package is incompatible with the active Node runtime')
    }
    return (ConvertTo-CommandOutcome -Status ok -Reason command-succeeded -Message '')
}

function Invoke-NpmGlobalInstallOne {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Npm,
        [Parameter(Mandatory = $true)]
        [string]$Package,
        [AllowEmptyCollection()]
        [string[]]$InitialOptions = @()
    )

    $options = @($InitialOptions)
    $preflightOutcome = Test-NpmCandidateEngine -Npm $Npm -Package $Package -Options $options
    if ($preflightOutcome.Status -eq 'skip' -and $preflightOutcome.Reason -eq 'incompatible-engine') {
        Write-WarnLine ("node: skipping {0} because it is incompatible with the active Node runtime" -f $Package)
        return 0
    }

    $peerRetried = $false
    $scriptsRetried = $false
    while ($true) {
        $installArgs = New-NpmInstallArguments -Options $options -Packages @($Package)
        $result = Invoke-LoggedProcess -FilePath $Npm -ArgumentList $installArgs -Capture
        $outcome = Resolve-NpmInstallOutcome -Result $result

        if ($outcome.Status -eq 'ok') {
            if (Test-NpmAllowScriptsWarning -Output $result.Output) {
                Write-WarnLine ("node: npm reported install scripts needing approval for {0}, but no allow-scripts list could be parsed" -f $Package)
            }
            Write-ProcessResultOutput -Result $result
            return 0
        }

        if ($outcome.Status -eq 'retry' -and $outcome.Reason -eq 'peer-resolution') {
            if ($peerRetried) {
                Write-CommandError ("node: npm install failed for {0} after peer dependency retry" -f $Package) -Result $result
                Write-ProcessResultOutput -Result $result
                return 1
            }
            Write-WarnLine ("node: npm peer dependency resolution failed for {0}; retrying with --legacy-peer-deps" -f $Package)
            $options = @(Get-NpmInstallRetryOptions -Options $options)
            $peerRetried = $true
            continue
        }

        if ($outcome.Status -eq 'retry' -and $outcome.Reason -eq 'install-scripts') {
            if ($scriptsRetried) {
                Write-WarnLine ("node: npm install completed for {0}, but npm still reports install scripts needing approval after retry" -f $Package)
                Write-ProcessResultOutput -Result $result
                return 0
            }
            Write-WarnLine ("node: npm install scripts need approval for {0}; retrying once with npm-provided allow-scripts list" -f $Package)
            $options = @($outcome.RetryArgument) + @($options)
            $scriptsRetried = $true
            continue
        }

        if ($outcome.Reason -eq 'incompatible-engine') {
            Write-ErrorLine ("node: {0} is incompatible with the active Node runtime" -f $Package)
        } else {
            Write-CommandError ("node: npm install failed for {0}" -f $Package) -Result $result
        }
        Write-ProcessResultOutput -Result $result
        return 1
    }
}

function Invoke-NpmGlobalInstall {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Npm,
        [Parameter(Mandatory = $true)]
        [string[]]$Packages
    )

    $extraFlags = @(Get-NpmInstallExtraFlags)
    $failed = $false
    foreach ($package in $Packages) {
        if ((Invoke-NpmGlobalInstallOne -Npm $Npm -Package $package -InitialOptions $extraFlags) -ne 0) {
            $failed = $true
        }
    }
    if ($failed) {
        return 1
    }
    return 0
}

function Test-BunStandaloneInstall {
    param([string]$BunPath)

    $homeDir = Get-HomeDir
    foreach ($root in @($env:BUN_INSTALL, $(if ($homeDir) { "$homeDir\.bun" }))) {
        if ($root -and [System.IO.Path]::GetFullPath($BunPath).Equals([System.IO.Path]::GetFullPath("$root\bin\bun.exe"), [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function Test-UvStandaloneInstall {
    param([string]$UvPath)

    $homeDir = Get-HomeDir
    if (-not $homeDir) {
        return $false
    }
    foreach ($candidate in @(
        (Join-Path $homeDir '.local\bin\uv.exe'),
        (Join-Path $homeDir '.cargo\bin\uv.exe')
    )) {
        if ([System.IO.Path]::GetFullPath($UvPath).Equals([System.IO.Path]::GetFullPath($candidate), [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function Emit-PackageEvent {
    param(
        [string]$EventName,
        [string]$ModuleName,
        [string]$Package,
        [string]$From,
        [string]$To
    )

    Write-JsonEvent @{
        event   = $EventName
        module  = $ModuleName
        package = $Package
        from    = $From
        to      = $To
    }
}

function Invoke-ModuleWinget {
    $winget = Resolve-ApplicationCommand @('winget.exe', 'winget')
    if (-not $winget) {
        return (Resolve-MissingDependency -ModuleName 'winget' -Detail 'winget not found.')
    }

    $wingetArgs = @('upgrade', '--all', '--silent', '--accept-source-agreements', '--accept-package-agreements')
    if ($script:DryRun) {
        Write-LogLine ("DRY RUN: {0}" -f (Format-Command (@($winget) + $wingetArgs)))
        return 0
    }

    $result = Invoke-LoggedProcess -FilePath $winget -ArgumentList $wingetArgs
    # https://github.com/microsoft/winget-cli/blob/master/doc/windows/package-manager/winget/returnCodes.md
    switch ($result.ExitCode) {
        0 { return 0 }
        { $_ -in @(-1978335212, -1978335189) } {
            # NO_APPLICATIONS_FOUND, UPDATE_NOT_APPLICABLE
            Write-LogLine 'winget: nothing to upgrade.'
            return 0
        }
        { $_ -in @(-1978334967, -1978334965) } {
            # INSTALL_REBOOT_REQUIRED_TO_FINISH, INSTALL_REBOOT_INITIATED
            Write-WarnLine 'winget: upgrades installed; restart Windows to finish them'
            return 0
        }
    }
    Write-ErrorLine ('winget: upgrade failed (exit code 0x{0:X8})' -f $result.ExitCode)
    return 1
}

# npm-check-updates exits without a word when it finds Volta's settings.
$script:VoltaDetail = 'Volta manages global npm packages; update them with volta install.'

function Test-VoltaInUse {
    if (-not $env:VOLTA_HOME -and $env:PATH -notmatch '\\Volta') { return $false }
    return [bool](Resolve-ApplicationCommand @('volta.exe', 'volta'))
}

# Run something without the settings that an uninstalled Volta left behind.
function Invoke-WithoutVolta {
    param([scriptblock]$Body)

    $savedHome = $env:VOLTA_HOME
    $savedPath = $env:PATH
    try {
        $env:VOLTA_HOME = $null
        $env:PATH = @($savedPath -split ';' | Where-Object { $_ -notmatch '\\Volta' }) -join ';'
        return (& $Body)
    } finally {
        $env:VOLTA_HOME = $savedHome
        $env:PATH = $savedPath
    }
}

function Get-NcuMissingDetail {
    if ($script:NcuResolutionReason -eq 'incompatible') {
        return 'no npm-check-updates adapter supports --enginesNode; upgrade ncu or install npx.'
    }
    return 'npm-check-updates not available (need ncu or npx).'
}

function Invoke-ModuleNode {
    if (Test-VoltaInUse) { return (Resolve-MissingDependency -ModuleName 'node' -Detail $script:VoltaDetail) }
    $runner = Resolve-NcuRunner
    if (-not $runner) {
        $detail = Get-NcuMissingDetail
        if ($script:OnlyModules.Count -gt 0 -and $script:OnlyModules.Contains('node')) {
            Write-ErrorLine ("node: {0}" -f $detail)
            return 1
        }
        Write-WarnLine ("node: {0} Skipping." -f $detail)
        return 2
    }

    $npm = Resolve-ApplicationCommand @('npm.cmd', 'npm')
    if (-not $npm) {
        return (Resolve-MissingDependency -ModuleName 'node' -Detail 'npm not found.')
    }

    if ($script:DryRun) {
        Write-LogLine ("DRY RUN: {0}" -f $runner.Label)
        $dryRunInstallArgs = New-NpmInstallArguments -Options @(Get-NpmInstallExtraFlags) -Packages @('<packages...>')
        Write-LogLine ("DRY RUN: {0}" -f (Format-Command (@($npm) + $dryRunInstallArgs)))
        return 0
    }

    $result = Invoke-WithoutVolta { Invoke-LoggedProcess -FilePath $runner.FilePath -ArgumentList $runner.Prefix -Capture }
    if ($result.ExitCode -ne 0) {
        Write-CommandError 'node: npm-check-updates failed' -Result $result
        return 1
    }

    try {
        $data = $result.Stdout | ConvertFrom-Json -AsHashtable
    } catch {
        Write-ErrorLine 'node: failed to parse npm-check-updates output'
        return 1
    }

    $packages = New-Object System.Collections.Generic.List[string]
    $linked = if ($data.Count -gt 0) { Get-InventoryNode -Options '--link' }
    foreach ($entry in $data.GetEnumerator()) {
        if ($linked -and $linked.Contains($entry.Key)) {
            Write-LogLine ('node: leaving {0} alone, because npm link ties it to a local folder.' -f $entry.Key)
            continue
        }
        $packages.Add(('{0}@{1}' -f $entry.Key, $entry.Value))
    }

    if ($packages.Count -eq 0) {
        Write-LogLine 'All global npm packages are up-to-date for the active Node runtime.'
        return 0
    }

    # Each package that fails has already said why.
    if ((Invoke-NpmGlobalInstall -Npm $npm -Packages @($packages)) -ne 0) {
        return 1
    }
    return 0
}

function Invoke-ModuleBun {
    $bun = Resolve-ApplicationCommand @('bun.exe', 'bun.cmd', 'bun')
    if (-not $bun) {
        return (Resolve-MissingDependency -ModuleName 'bun' -Detail 'bun not found.')
    }

    if ($script:DryRun) {
        Write-LogLine ("DRY RUN: {0}" -f (Format-Command @($bun, 'update', '-g')))
        if (Test-BunStandaloneInstall -BunPath $bun) {
            Write-LogLine ("DRY RUN: {0}" -f (Format-Command @($bun, 'upgrade')))
        } else {
            Write-LogLine 'bun: skipping bun upgrade because Bun does not appear to be standalone-installed.'
        }
        return 0
    }

    $result = Invoke-LoggedProcess -FilePath $bun -ArgumentList @('update', '-g')
    if ($result.ExitCode -ne 0 -and $result.Output -match 'No package\.json, so nothing to update') {
        Write-LogLine 'bun: no Bun global packages installed; nothing to update.'
    } elseif ($result.ExitCode -ne 0) {
        Write-CommandError 'bun: global upgrade failed' -Result $result
        return 1
    }

    if (Test-BunStandaloneInstall -BunPath $bun) {
        $upgrade = Invoke-LoggedProcess -FilePath $bun -ArgumentList @('upgrade')
        if ($upgrade.ExitCode -ne 0) {
            Write-CommandError 'bun: bun upgrade failed' -Result $upgrade
            return 1
        }
    } else {
        Write-LogLine 'bun: skipping bun upgrade because Bun does not appear to be standalone-installed.'
    }

    return 0
}

# Find the interpreter whose packages to manage, and decide whether that means
# its user site or an active virtual environment. Returns 0 when PythonTarget is
# ready.
function Resolve-PythonTarget {
    $script:PythonUseUser = $false
    $script:PythonVirtualEnvironment = ''
    $script:PythonTarget = Resolve-PythonLauncher
    $python = $script:PythonTarget
    if (-not $python) {
        return (Resolve-MissingDependency -ModuleName 'python' -Detail 'no supported Python launcher found.')
    }

    # A project's virtual environment is not a global install, and upgrading
    # everything in it can break the project's pinned versions. Only --only python
    # asks for that.
    $script:PythonVirtualEnvironment = Get-PythonVirtualEnvironment -Python $python
    if ($script:PythonVirtualEnvironment -and $script:OnlyModules.Count -eq 0) {
        return (Skip-Module -ModuleName 'python' -Reason ('a virtual environment is active ({0}); deactivate it to upgrade global packages, or use --only python to upgrade this environment.' -f $script:PythonVirtualEnvironment))
    }

    $pipVersion = Invoke-CapturedProcess -FilePath $python.FilePath -ArgumentList ($python.Prefix + @('-m', 'pip', '--version'))
    if ($pipVersion.ExitCode -ne 0) {
        return (Resolve-MissingDependency -ModuleName 'python' -Detail ("pip not available ({0} -m pip)." -f $python.Label))
    }
    # The marker belongs to the base interpreter, so it does not apply in a
    # virtual environment, which has no user site either.
    $script:PythonUseUser = (-not $script:PythonVirtualEnvironment -and -not $script:PipForce -and (Test-ExternallyManagedPython -Python $python))
    return 0
}

# Say which environment --only python is about to change.
function Write-PythonEnvironmentWarning {
    if ($script:PythonVirtualEnvironment) {
        Write-WarnLine ('python: using the active virtual environment ({0}), not global packages' -f $script:PythonVirtualEnvironment)
    }
}

# pip lists nothing as outdated, and succeeds, when it cannot read its package
# index. So ask the index for pip itself. Returns why that failed, and whether
# another index did answer, or nothing. Found says that pip listed something.
# --no-input also makes pip ignore a login from keyring, so NoInput has to match
# the list. Nobody would see pip ask for a login, so its input is always closed.
function Get-PipIndexProblem {
    param([switch]$NoInput, [bool]$Found)

    $arguments = $script:PythonTarget.Prefix + @('-m', 'pip', '--disable-pip-version-check', 'index', 'versions', 'pip', '-vv')
    if ($NoInput) { $arguments += '--no-input' }
    $result = Invoke-Query -FilePath $script:PythonTarget.FilePath -ArgumentList $arguments -NoInput
    # An index answers 403 or 404 for a package that it does not have.
    if ($result.Stdout -match '(?m)Could not fetch URL \S+: (?!40[34] Client Error)(.+?)(?: - skipping)?\r?$') {
        $partial = $Found -or $result.ExitCode -eq 0
        return [pscustomobject]@{
            Partial = $partial
            Message = 'pip could not read {0}: {1}' -f $(if ($partial) { 'one of its package indexes' } else { 'its package index' }), $Matches[1]
        }
    }
}

function Invoke-ModulePython {
    $ready = Resolve-PythonTarget
    if ($ready -ne 0) {
        return $ready
    }
    Write-PythonEnvironmentWarning
    $python = $script:PythonTarget
    $useUser = $script:PythonUseUser
    # An editable install is a checkout someone works in; upgrading it would
    # replace the checkout with a published release.
    $listArgs = $python.Prefix + @('-m', 'pip', '--disable-pip-version-check', 'list', '--outdated', '--format=json', '--exclude-editable')
    $installPrefix = $python.Prefix + @('-m', 'pip', '--disable-pip-version-check', 'install', '-U')
    if ($useUser) {
        Write-LogLine 'python: another package manager controls this Python, so only packages installed with pip install --user are upgraded.'
    }
    if ($script:NonInteractive) {
        $listArgs += '--no-input'
        $installPrefix += '--no-input'
    }
    if ($useUser) {
        $listArgs += '--user'
        $installPrefix += '--user'
        # pip refuses an externally managed Python even for the user site.
        $help = Invoke-CapturedProcess -FilePath $python.FilePath -ArgumentList ($python.Prefix + @('-m', 'pip', 'install', '--help'))
        if ($help.Stdout -match '--break-system-packages') { $installPrefix += '--break-system-packages' }
    }
    if ($script:PipForce) {
        $installPrefix += '--break-system-packages'
    }

    if ($script:DryRun) {
        Write-LogLine ("DRY RUN: {0}" -f (Format-Command (@($python.FilePath) + $listArgs)))
        Write-LogLine ("DRY RUN: {0} <package>" -f (Format-Command (@($python.FilePath) + $installPrefix)))
        return 0
    }

    $result = Invoke-LoggedProcess -FilePath $python.FilePath -ArgumentList $listArgs -Capture
    if ($result.ExitCode -ne 0) {
        Write-CommandError 'python: failed to query outdated packages' -Result $result
        return 1
    }

    try {
        $packages = @($result.Stdout | ConvertFrom-Json)
    } catch {
        Write-ErrorLine 'python: failed to parse pip output'
        return 1
    }

    $problem = Get-PipIndexProblem -NoInput:$script:NonInteractive -Found ($packages.Count -gt 0)
    if ($problem -and -not $problem.Partial) {
        Write-ErrorLine ('python: {0}' -f $problem.Message)
        return 1
    }
    if ($problem) {
        # Not a failure: a private index may be reachable only at work.
        Write-WarnLine ('python: {0}' -f $problem.Message)
    }
    if ($packages.Count -eq 0) {
        if (-not $problem) { Write-LogLine 'All Python packages are up-to-date.' }
        return 0
    }

    # pip would also replace an editable install when another package's new release
    # needs a newer version of it, so hold each one at the version it has. The
    # minimums stop pip from going back to older releases that fit it instead.
    # A newer copy in the user site would hide a package of the distribution from
    # every program that uses this Python, so hold those as well.
    $constraints = @()
    $userPackages = @()
    $kinds = @('--editable', '--exclude-editable')
    if ($useUser) { $kinds = @('--user') + $kinds }
    try {
        foreach ($kind in $kinds) {
            $result = Invoke-LoggedProcess -FilePath $python.FilePath -ArgumentList ($python.Prefix + @('-m', 'pip', '--disable-pip-version-check', 'list', $kind, '--format=json', '--no-input')) -Capture
            if ($result.ExitCode -ne 0) {
                Write-ProcessResultOutput -Result $result
                throw 'pip list failed'
            }
            foreach ($item in @($result.Stdout | ConvertFrom-Json)) {
                if ($kind -eq '--user') {
                    $userPackages += $item.name
                } elseif ($kind -eq '--editable') {
                    $constraints += '{0}=={1}' -f $item.name, $item.version
                } elseif ($useUser -and $item.name -notin $userPackages) {
                    # A distribution may use version numbers that pip accepts only after ===.
                    $constraints += '{0}==={1}' -f $item.name, $item.version
                } elseif ($item.version -match '^((\d+!)?\d+(\.\d+)*(\.post\d+)?)(\+|$)') {
                    # Not for a prerelease, which would allow others, or a version pip cannot compare.
                    $constraints += '{0}>={1}' -f $item.name, $Matches[1]
                }
            }
            if (-not $useUser -and $constraints.Count -eq 0) { break }
        }
    } catch {
        Write-ErrorLine 'python: failed to list installed packages'
        return 1
    }
    $constraintsFile = ''
    $failed = $false
    try {
        if ($constraints.Count -gt 0) {
            $constraintsFile = [System.IO.Path]::GetTempFileName()
            [System.IO.File]::WriteAllLines($constraintsFile, [string[]]$constraints)
            $installPrefix += @('-c', $constraintsFile)
        }
        foreach ($package in $packages) {
            if ($package.name) {
                $installResult = Invoke-LoggedProcess -FilePath $python.FilePath -ArgumentList ($installPrefix + @([string]$package.name))
                if ($installResult.ExitCode -ne 0) {
                    Write-CommandError ("python: pip upgrade failed: {0}" -f $package.name) -Result $installResult
                    $failed = $true
                }
            }
        }
    } finally {
        if ($constraintsFile) { Remove-Item -LiteralPath $constraintsFile -Force -ErrorAction SilentlyContinue }
    }
    return [int]$failed
}

# True when uv refused because a package manager installed it, and so updates it.
function Test-UvRefusal {
    param($Result)
    return ($Result.Output -match 'Self-update is only available for uv binaries installed via the standalone|installed through an external package manager')
}

function Invoke-ModuleUv {
    $uv = Resolve-ApplicationCommand @('uv.exe', 'uv')
    if (-not $uv) {
        return (Resolve-MissingDependency -ModuleName 'uv' -Detail 'uv not found.')
    }

    if ($script:DryRun) {
        if (Test-UvStandaloneInstall -UvPath $uv) {
            Write-LogLine ("DRY RUN: {0}" -f (Format-Command @($uv, 'self', 'update')))
        } else {
            Write-LogLine 'uv: skipping uv self update because uv does not appear to be standalone-installed.'
        }
        Write-LogLine ("DRY RUN: {0}" -f (Format-Command @($uv, 'tool', 'upgrade', '--all')))
        return 0
    }

    $failed = $false
    if (Test-UvStandaloneInstall -UvPath $uv) {
        $selfUpdate = Invoke-LoggedProcess -FilePath $uv -ArgumentList @('self', 'update')
        if ($selfUpdate.ExitCode -ne 0 -and (Test-UvRefusal -Result $selfUpdate)) {
            Write-LogLine 'uv: installed by a package manager; skipping uv self update'
        } elseif ($selfUpdate.ExitCode -ne 0) {
            Write-CommandError 'uv: self update failed; still upgrading uv tools' -Result $selfUpdate
            $failed = $true
        }
    } else {
        Write-LogLine 'uv: skipping uv self update because uv does not appear to be standalone-installed.'
    }

    $upgrade = Invoke-LoggedProcess -FilePath $uv -ArgumentList @('tool', 'upgrade', '--all')
    if ($upgrade.ExitCode -ne 0) {
        Write-CommandError 'uv: tool upgrade failed' -Result $upgrade
        return 1
    }
    return [int]$failed
}

function Invoke-ModulePipx {
    $pipx = Resolve-ApplicationCommand @('pipx.exe', 'pipx')
    if (-not $pipx) {
        return (Resolve-MissingDependency -ModuleName 'pipx' -Detail 'pipx not found.')
    }

    $result = Invoke-LoggedProcess -FilePath $pipx -ArgumentList @('upgrade-all')
    if ($result.ExitCode -ne 0) {
        Write-CommandError 'pipx: upgrade-all failed' -Result $result
        return 1
    }
    return 0
}

function Invoke-ModuleRustup {
    $rustup = Resolve-ApplicationCommand @('rustup.exe', 'rustup')
    if (-not $rustup) {
        return (Resolve-MissingDependency -ModuleName 'rustup' -Detail 'rustup not found.')
    }

    $result = Invoke-LoggedProcess -FilePath $rustup -ArgumentList @('update')
    if ($result.ExitCode -ne 0) {
        Write-CommandError 'rustup: update failed' -Result $result
        return 1
    }
    return 0
}

# One object per binary in the Go bin directory that go install fetched. A
# checksum marks those; without one, the binary was built from local source. A
# version with a "-" is one chosen commit or prerelease, which @latest could
# downgrade.
function Get-GoInstalledBinaries {
    param([string]$Go)

    $binDir = (Invoke-CapturedProcess -FilePath $Go -ArgumentList @('env', 'GOBIN')).Stdout.Trim()
    if (-not $binDir) {
        $goPath = (Invoke-CapturedProcess -FilePath $Go -ArgumentList @('env', 'GOPATH')).Stdout.Trim()
        if (-not $goPath) { return }
        $binDir = Join-Path $goPath.Split([System.IO.Path]::PathSeparator)[0] 'bin'
    }
    if (-not (Test-Path -LiteralPath $binDir -PathType Container)) { return }

    $info = (Invoke-CapturedProcess -FilePath $Go -ArgumentList @('version', '-m', $binDir)).Stdout
    foreach ($block in [regex]::Split($info, '(?m)^(?=[^\t\r\n])')) {
        if ($block -notmatch '(?m)^\tpath\t(\S+)') { continue }
        $package = $Matches[1]
        if ($block -notmatch '(?m)^\tmod\t(\S+)\t(v[^\s-]+)\th1:') { continue }
        $module = $Matches[1]
        $version = $Matches[2]
        $tags = if ($block -match '(?m)^\tbuild\t-tags=(\S+)') { $Matches[1] } else { '' }
        # "C:\Users\me\go\bin\tool.exe: go1.25.7 X:nodwarf5"
        $name = (($block -split "`r?`n")[0] -replace ': .*$', '' -split '[\\/]')[-1] -replace '\.exe$', ''
        [pscustomobject]@{ Name = $name; Package = $package; Module = $module; Version = $version; Tags = $tags }
    }
}

# The newest version of each module, keyed by module path.
function Get-GoLatestVersions {
    param([string]$Go, [string[]]$Modules)

    $queries = @($Modules | Select-Object -Unique | ForEach-Object { '{0}@latest' -f $_ })
    # A workspace the user works in must not affect the answer. For a failed
    # lookup, .Version is the word "latest".
    $workspace = $env:GOWORK
    try {
        $env:GOWORK = 'off'
        $result = Invoke-CapturedProcess -FilePath $Go -ArgumentList (@('list', '-m', '-e', '-f', '{{.Path}} {{if not .Error}}{{.Version}}{{end}}') + $queries)
    } finally {
        $env:GOWORK = $workspace
    }
    $latest = @{}
    foreach ($line in ($result.Stdout -split "`r?`n")) {
        $parts = $line.Split(' ')
        if ($parts.Count -eq 2 -and $parts[1]) { $latest[$parts[0]] = $parts[1] }
    }
    return $latest
}

function Test-GoVersionNewer {
    param([string]$Installed, [string]$Latest)

    $pattern = '^v(\d+\.\d+\.\d+)(?:\+incompatible)?$'
    if ($Installed -notmatch $pattern) { return $false }
    $installedVersion = [version]$Matches[1]
    if ($Latest -notmatch $pattern) { return $false }
    return ([version]$Matches[1] -gt $installedVersion)
}

# Say why there is nothing to update: a broken Go, for example with a stale
# GOROOT, lists no binaries either.
function Resolve-NoGoBinaries {
    param([string]$Go)

    $result = Invoke-CapturedProcess -FilePath $Go -ArgumentList @('env', 'GOBIN')
    if ($result.ExitCode -eq 0) { return (Resolve-MissingDependency -ModuleName 'go' -Detail 'no binaries installed with go install found.') }
    return (Resolve-MissingDependency -ModuleName 'go' -Detail ('go env failed: {0}' -f (Get-FailureReason -Result $result)))
}

function Invoke-ModuleGo {
    $go = Resolve-ApplicationCommand @('go.exe', 'go')
    if (-not $go) {
        return (Resolve-MissingDependency -ModuleName 'go' -Detail 'go not found.')
    }

    $failed = $false
    if (-not [string]::IsNullOrWhiteSpace($script:GoBinaries)) {
        $specs = @(Split-ModuleList -Value $script:GoBinaries | ForEach-Object { if ($_ -match '@') { $_ } else { '{0}@latest' -f $_ } })
        if ($specs.Count -eq 0) {
            return (Resolve-MissingDependency -ModuleName 'go' -Detail 'GO_BINARIES is empty.')
        }
        foreach ($spec in $specs) {
            $result = Invoke-LoggedProcess -FilePath $go -ArgumentList @('install', $spec)
            if ($result.ExitCode -ne 0) {
                Write-CommandError ("go: install failed: {0}" -f $spec) -Result $result
                $failed = $true
            }
        }
        return [int]$failed
    }

    $binaries = @(Get-GoInstalledBinaries -Go $go)
    if ($binaries.Count -eq 0) { return (Resolve-NoGoBinaries -Go $go) }
    if ($script:DryRun) {
        foreach ($binary in $binaries) {
            Write-LogLine ('DRY RUN: go install {0}@latest (if newer than {1})' -f $binary.Package, $binary.Version)
        }
        return 0
    }
    $latest = Get-GoLatestVersions -Go $go -Modules @($binaries | ForEach-Object { $_.Module })
    foreach ($binary in $binaries) {
        if (-not $latest.ContainsKey($binary.Module)) {
            Write-ErrorLine ('go: could not find the latest version of {0}' -f $binary.Module)
            $failed = $true
            continue
        }
        if (-not (Test-GoVersionNewer -Installed $binary.Version -Latest $latest[$binary.Module])) { continue }
        $arguments = @('install')
        if ($binary.Tags) { $arguments += ('-tags={0}' -f $binary.Tags) }
        $arguments += ('{0}@latest' -f $binary.Package)
        $result = Invoke-LoggedProcess -FilePath $go -ArgumentList $arguments
        if ($result.ExitCode -ne 0) {
            Write-CommandError ('go: install failed: {0}@latest' -f $binary.Package) -Result $result
            $failed = $true
        }
    }
    return [int]$failed
}

function Invoke-ModuleGh {
    $gh = Resolve-ApplicationCommand @('gh.exe', 'gh')
    if (-not $gh) {
        return (Resolve-MissingDependency -ModuleName 'gh' -Detail 'gh not found.')
    }
    $list = Invoke-CapturedProcess -FilePath $gh -ArgumentList @('extension', 'list')
    if ($list.ExitCode -ne 0) {
        return (Resolve-MissingDependency -ModuleName 'gh' -Detail 'could not list extensions (gh auth status may explain why).')
    }
    if ([string]::IsNullOrWhiteSpace($list.Stdout)) {
        return (Skip-Module -ModuleName 'gh' -Reason 'no gh extensions installed.')
    }
    $result = Invoke-LoggedProcess -FilePath $gh -ArgumentList @('extension', 'upgrade', '--all')
    if ($result.ExitCode -ne 0) {
        Write-CommandError 'gh: extension upgrade failed' -Result $result
        return 1
    }
    return 0
}

# Name the package manager that owns a command, judged by its path, or ''. That
# manager updates it, so its own updater must not.
function Get-CommandManager {
    param([string]$Path)

    $managers = [ordered]@{
        '.bun' = 'Bun'; 'pnpm' = 'pnpm'; 'node_modules' = 'npm'; 'npm' = 'npm'; 'scoop' = 'Scoop'
        'WinGet' = 'winget'; 'chocolatey' = 'Chocolatey'; 'mise' = 'mise'
    }
    $folder = Split-Path -Parent $Path
    $names = $folder -split '[\\/]'
    # Follow a link to the real file: winget and others link to what they install.
    $target = try { (Get-Item -LiteralPath $Path -Force).ResolveLinkTarget($true) } catch { $null }
    if ($target) { $names += (Split-Path -Parent $target.FullName) -split '[\\/]' }
    foreach ($name in $managers.Keys) {
        if ($names -contains $name) { return $managers[$name] }
    }
    # npm puts its launchers next to the node_modules folder they start.
    if ([System.IO.Path]::GetExtension($Path) -in @('.cmd', '.ps1') -and (Test-Path -LiteralPath (Join-Path $folder 'node_modules') -PathType Container)) {
        return 'npm'
    }
    return ''
}

function Update-StandaloneCli {
    param([string]$ModuleName, [string]$Command, [string[]]$ArgumentList)

    $path = Resolve-ApplicationCommand @(($Command + '.exe'), ($Command + '.cmd'), $Command)
    if (-not $path) {
        return (Resolve-MissingDependency -ModuleName $ModuleName -Detail ('{0} not found.' -f $Command))
    }
    $manager = Get-CommandManager -Path $path
    if ($manager) {
        return (Skip-Module -ModuleName $ModuleName -Reason ('installed by {0}, which updates it.' -f $manager))
    }
    $result = Invoke-LoggedProcess -FilePath $path -ArgumentList $ArgumentList
    if ($result.ExitCode -ne 0) {
        if ($result.Output -match 'Could not detect the Codex installation method') {
            return (Skip-Module -ModuleName $ModuleName -Reason 'Codex cannot tell how it was installed; update it the same way.')
        }
        Write-CommandError ('{0}: update failed' -f $ModuleName) -Result $result
        return 1
    }
    return 0
}

function Invoke-ModuleCodex {
    return (Update-StandaloneCli -ModuleName 'codex' -Command 'codex' -ArgumentList @('update'))
}

function Invoke-ModuleOpenCode {
    return (Update-StandaloneCli -ModuleName 'opencode' -Command 'opencode' -ArgumentList @('upgrade'))
}

function Invoke-ModuleCursor {
    return (Update-StandaloneCli -ModuleName 'cursor' -Command 'cursor-agent' -ArgumentList @('update'))
}

function Invoke-ModuleClaude {
    $claude = Resolve-ApplicationCommand @('claude.exe', 'claude.cmd', 'claude')
    if (-not $claude) {
        return (Resolve-MissingDependency -ModuleName 'claude' -Detail 'claude not found.')
    }
    # claude update follows the release channel set in Claude Code and uses the
    # package manager when one installed it.
    $arguments = if ($script:ClaudeChannel) { @('install', $script:ClaudeChannel) } else { @('update') }
    $result = Invoke-LoggedProcess -FilePath $claude -ArgumentList $arguments
    if ($result.ExitCode -ne 0) {
        Write-CommandError 'claude: update failed' -Result $result
        return 1
    }
    return 0
}

function Invoke-ModulePi {
    $pi = Resolve-ApplicationCommand @('pi.exe', 'pi.cmd', 'pi')
    if (-not $pi) {
        return (Resolve-MissingDependency -ModuleName 'pi' -Detail 'pi not found.')
    }
    $result = Invoke-LoggedProcess -FilePath $pi -ArgumentList @('update', '--all')
    if ($result.ExitCode -ne 0) {
        Write-CommandError 'pi: update failed' -Result $result
        return 1
    }
    return 0
}

function Invoke-ModuleSkills {
    $filePath = Resolve-ApplicationCommand @('skills.exe', 'skills.cmd', 'skills')
    $arguments = @()
    if (-not $filePath) {
        if (-not $script:SkillsNpx) {
            return (Resolve-MissingDependency -ModuleName 'skills' -Detail 'skills not found (set SKILLS_NPX=1 in ~/.updatesrc to run it through npx).')
        }
        $filePath = Resolve-ApplicationCommand @('npx.exe', 'npx.cmd', 'npx')
        if (-not $filePath) {
            return (Resolve-MissingDependency -ModuleName 'skills' -Detail 'neither skills nor npx found.')
        }
        $arguments = @('--yes', 'skills')
    }
    $arguments += 'update'
    # Only the project needs the current folder. npx would run a copy of skills
    # that this folder brings along.
    $location = @{}
    if ($script:SkillsProject) {
        $folder = (Get-Location -PSProvider FileSystem).ProviderPath
        if ($folder.StartsWith('\\') -and $filePath -notlike '*.exe') {
            # cmd.exe cannot start there, and would use the Windows folder.
            Write-WarnLine 'skills: leaving out the project, because it is in a network folder'
        } else {
            $location.WorkingDirectory = $folder
            $arguments += '--project'
        }
    }
    $arguments += '--global'

    # Without input, skills asks nothing and refuses updates with critical security
    # findings, which --yes would install.
    $result = Invoke-LoggedProcess -FilePath $filePath -ArgumentList $arguments @location -NoInput
    if ($result.ExitCode -ne 0) {
        Write-CommandError 'skills: update failed' -Result $result
        return 1
    }
    return 0
}

# ---------------------------------------------------------------------------
# Available updates (--check) and what a run changed
# ---------------------------------------------------------------------------

# Run a read-only command and return its result.
function Invoke-Query {
    param([string]$FilePath, [string[]]$ArgumentList = @(), [switch]$NoInput)

    Write-DebugLine ('+ {0}' -f (Format-Command (@($FilePath) + $ArgumentList)))
    try {
        return (Invoke-CapturedProcess -FilePath $FilePath -ArgumentList $ArgumentList -NoInput:$NoInput)
    } catch {
        return [pscustomobject]@{ ExitCode = -1; Stdout = ''; Stderr = $_.Exception.GetBaseException().Message; Output = '' }
    }
}

# Explain a failed query with the last line of its error output.
function Set-CheckFailure {
    param($Result)

    $text = if ([string]::IsNullOrWhiteSpace($Result.Stderr)) { [string]$Result.Stdout } else { $Result.Stderr }
    $line = @(($text -replace '\x1b\[[0-9;]*m', '') -split "`r?`n" | Where-Object { $_.Trim() }) | Select-Object -Last 1
    $script:CheckNote = if ($line) { $line.Trim() } else { 'the query failed without an error message' }
    return 1
}

function Add-CheckRow {
    param([string]$Package, [string]$From, [string]$To)

    $script:CheckRows.Add([pscustomobject]@{ Package = $Package; From = $From; To = $To })
}

# Add a row for each line of text that matches a pattern with the groups
# package, from, and to.
function Add-CheckRows {
    param([string]$Text, [string]$Pattern)

    foreach ($line in ($Text -split "`r?`n")) {
        $match = [regex]::Match($line, $Pattern)
        if ($match.Success) {
            Add-CheckRow -Package $match.Groups['package'].Value.Trim() -From $match.Groups['from'].Value -To $match.Groups['to'].Value
        }
    }
}

# Each check function fills CheckRows and returns 0, or 1 when the query
# failed, 2 to skip, or 3 when the tool cannot tell. CheckNote explains.

# winget prints a table whose column names are translated, so read it by
# position: Name, Id, Version, Available, Source. Return $false when it cannot
# be read with certainty.
function Read-WingetTable {
    param([string]$Text)

    # Columns are padded by display width, where East Asian characters take two
    # cells. A NUL after each makes a string index equal to a column.
    $wide = '[\u1100-\u115F\u2E80-\u303E\u3041-\uA4CF\uA960-\uA97F\uAC00-\uD7A3\uF900-\uFAFF\uFE30-\uFE6F\uFF00-\uFF60\uFFE0-\uFFE6]'
    $lines = @($Text -split "`r?`n" | ForEach-Object { ($_ -split "`r")[-1].TrimEnd() -replace $wide, "`$0`0" })
    $main = $null
    $expected = 0
    $total = 0
    for ($rule = 1; $rule -lt $lines.Count; $rule++) {
        if ($lines[$rule] -notmatch '^-{10,}$') { continue }
        $starts = @([regex]::Matches($lines[$rule - 1], '\S+') | ForEach-Object { $_.Index })
        # A translated column name with a space in it hides where columns start.
        if ($starts.Count -notin 4, 5) { return $false }
        $end = if ($starts.Count -gt 4) { $starts[4] } else { 0 }
        $rows = @()
        for ($row = $rule + 1; $row -lt $lines.Count; $row++) {
            $line = $lines[$row]
            if ($line.Length -le $starts[3] -or $line[$starts[1] - 1] -ne ' ') { break }
            $to = if ($end -and $line.Length -gt $end) { $line.Substring($starts[3], $end - $starts[3]) } else { $line.Substring($starts[3]) }
            $rows += , @($line.Substring($starts[1], $starts[2] - $starts[1]), $line.Substring($starts[2], $starts[3] - $starts[2]), $to)
        }
        $after = if ($row -lt $lines.Count) { $lines[$row] } else { '' }
        # A blank line and a sentence precede the tables of packages that winget
        # upgrade --all leaves alone, such as those that need explicit targeting.
        $isOther = $rule -ge 3 -and $lines[$rule - 2] -and -not $lines[$rule - 3]
        if (-not $isOther) {
            # "3 upgrades available." follows the table of the others.
            if ($null -ne $main -or $after -notmatch '^\D*(\d{1,6})\D*$') { return $false }
            $main = $rows
            $expected = [int]$Matches[1]
        } elseif ($null -eq $main -and $after -and $after -notmatch '--include-(unknown|pinned)') {
            # On its own, such a table ends with nothing or with a note about
            # unknown versions or pins, which names an option in any language.
            return $false
        }
        $total += $rows.Count
        $rule = $row
    }
    if ($null -eq $main) { return $true }
    # winget counts all of its tables. A different number means that a row was
    # not understood.
    if ($expected -ne $total -and $expected -ne $main.Count) { return $false }
    foreach ($cells in $main) {
        $id, $from, $to = $cells | ForEach-Object { $_.Replace("`0", '').Trim() }
        Add-CheckRow -Package $id -From $from -To $to
    }
    return $true
}

function Get-CheckWinget {
    $winget = Resolve-ApplicationCommand @('winget.exe', 'winget')
    if (-not $winget) { return (Resolve-MissingDependency -ModuleName 'winget' -Detail 'winget not found.') }
    $result = Invoke-Query -FilePath $winget -ArgumentList @('upgrade', '--accept-source-agreements')
    if ($result.ExitCode -in @(-1978335212, -1978335189)) { return 0 }
    if ($result.ExitCode -eq -1) { return (Set-CheckFailure -Result $result) }
    if ($result.ExitCode -ne 0) {
        $script:CheckNote = 'winget upgrade exited 0x{0:X8}' -f $result.ExitCode
        return 1
    }
    if (-not (Read-WingetTable -Text $result.Stdout)) {
        $script:CheckNote = 'could not read the table winget printed'
        return 3
    }
    if ($script:CheckRows | Where-Object { "$_".Contains([char]0x2026) }) {
        $script:CheckNote = 'winget cut off what ends in an ellipsis; winget 1.29 and later do not'
    }
    return 0
}

function Get-CheckNode {
    if (Test-VoltaInUse) { return (Resolve-MissingDependency -ModuleName 'node' -Detail $script:VoltaDetail) }
    $runner = Resolve-NcuRunner
    if (-not $runner) { return (Resolve-MissingDependency -ModuleName 'node' -Detail (Get-NcuMissingDetail)) }
    $npm = Resolve-ApplicationCommand @('npm.cmd', 'npm')
    if (-not $npm) { return (Resolve-MissingDependency -ModuleName 'node' -Detail 'npm not found.') }
    $result = Invoke-WithoutVolta { Invoke-Query -FilePath $runner.FilePath -ArgumentList $runner.Prefix }
    if ($result.ExitCode -ne 0) { return (Set-CheckFailure -Result $result) }
    try {
        $latest = $result.Stdout | ConvertFrom-Json -AsHashtable
    } catch {
        $script:CheckNote = 'could not parse the npm-check-updates output'
        return 1
    }
    $installed = Get-InventoryNode
    $linked = if ($latest.Count -gt 0) { Get-InventoryNode -Options '--link' }
    foreach ($name in $latest.Keys) {
        if ($linked -and $linked.Contains($name)) { continue }
        Add-CheckRow -Package $name -From $(if ($installed -and $installed.Contains($name)) { $installed[$name] } else { '' }) -To ([string]$latest[$name])
    }
    return 0
}

function Get-CheckBun {
    $bun = Resolve-ApplicationCommand @('bun.exe', 'bun.cmd', 'bun')
    if (-not $bun) { return (Resolve-MissingDependency -ModuleName 'bun' -Detail 'bun not found.') }
    $result = Invoke-Query -FilePath $bun -ArgumentList @('outdated', '-g')
    if ($result.ExitCode -ne 0 -and $result.Stderr -notmatch 'missing package\.json|MissingPackageJSON') {
        return (Set-CheckFailure -Result $result)
    }
    # "| Package | Current | Update | Latest |"; bun update -g installs Update.
    foreach ($line in ($result.Stdout -split "`r?`n")) {
        $cells = @($line -split '\s*[|\u2502]\s*')
        if ($cells.Count -ge 6 -and $cells[1] -and $cells[1] -ne 'Package' -and $cells[1] -notmatch '^-+$' -and $cells[2] -ne $cells[3]) {
            Add-CheckRow -Package ($cells[1] -split ' ')[0] -From $cells[2] -To $cells[3]
        }
    }
    if (Test-BunStandaloneInstall -BunPath $bun) {
        $script:CheckNote = 'bun cannot check for its own update'
        if ($script:CheckRows.Count -eq 0) { return 3 }
    }
    return 0
}

function Get-CheckPython {
    $ready = Resolve-PythonTarget
    if ($ready -ne 0) { return $ready }
    Write-PythonEnvironmentWarning
    $arguments = $script:PythonTarget.Prefix + @('-m', 'pip', '--disable-pip-version-check', 'list', '--outdated', '--format=json', '--exclude-editable', '--no-input')
    if ($script:PythonUseUser) { $arguments += '--user' }
    $result = Invoke-Query -FilePath $script:PythonTarget.FilePath -ArgumentList $arguments
    if ($result.ExitCode -ne 0) { return (Set-CheckFailure -Result $result) }
    try {
        foreach ($package in @($result.Stdout | ConvertFrom-Json)) {
            Add-CheckRow -Package ([string]$package.name) -From ([string]$package.version) -To ([string]$package.latest_version)
        }
    } catch {
        $script:CheckNote = 'could not parse the pip output'
        return 1
    }
    $problem = Get-PipIndexProblem -NoInput -Found ($script:CheckRows.Count -gt 0)
    if ($problem) {
        $script:CheckNote = $problem.Message
        if (-not $problem.Partial) { return 1 }
        if ($script:CheckRows.Count -eq 0) { return 3 }
    }
    return 0
}

function Get-CheckUv {
    $uv = Resolve-ApplicationCommand @('uv.exe', 'uv')
    if (-not $uv) { return (Resolve-MissingDependency -ModuleName 'uv' -Detail 'uv not found.') }
    $result = Invoke-Query -FilePath $uv -ArgumentList @('tool', 'list', '--outdated')
    if ($result.ExitCode -ne 0) {
        if ($result.Stderr -notmatch 'unexpected argument') { return (Set-CheckFailure -Result $result) }
        $script:CheckNote = 'this uv has no uv tool list --outdated'
    }
    Add-CheckRows -Text $result.Stdout -Pattern '^(?<package>\S+) v(?<from>\S+) .*\[latest: (?<to>[^\]]+)\]'
    if (Test-UvStandaloneInstall -UvPath $uv) {
        $self = Invoke-Query -FilePath $uv -ArgumentList @('self', 'update', '--dry-run')
        if ($self.ExitCode -eq 0) {
            # "Would update uv from v0.13.0 to v0.14.0", or "to the latest version"
            Add-CheckRows -Text $self.Output -Pattern '^Would update (?<package>uv) from v(?<from>\S+) to (?:the |v)?(?<to>\S+)'
        } elseif (-not (Test-UvRefusal -Result $self) -and $self.Stderr -notmatch 'unexpected argument') {
            return (Set-CheckFailure -Result $self)
        }
    }
    if ($script:CheckNote -and $script:CheckRows.Count -eq 0) { return 3 }
    return 0
}

function Get-CheckPipx {
    $pipx = Resolve-ApplicationCommand @('pipx.exe', 'pipx')
    if (-not $pipx) { return (Resolve-MissingDependency -ModuleName 'pipx' -Detail 'pipx not found.') }
    $result = Invoke-Query -FilePath $pipx -ArgumentList @('list', '--outdated')
    if ($result.ExitCode -ne 0 -and $result.Stderr -match 'unrecognized arguments') {
        $script:CheckNote = 'this pipx has no pipx list --outdated'
        return 3
    }
    Add-CheckRows -Text $result.Stdout -Pattern '^(?<package>\S+): (?<from>\S+) -> (?<to>\S+)'
    # It fails when it cannot check one app, but still lists the others.
    if ($result.ExitCode -ne 0) { return (Set-CheckFailure -Result $result) }
    return 0
}

function Get-CheckRustup {
    $rustup = Resolve-ApplicationCommand @('rustup.exe', 'rustup')
    if (-not $rustup) { return (Resolve-MissingDependency -ModuleName 'rustup' -Detail 'rustup not found.') }
    $result = Invoke-Query -FilePath $rustup -ArgumentList @('check')
    # Newer rustup exits 100 when something can be updated.
    if ($result.ExitCode -notin @(0, 100)) { return (Set-CheckFailure -Result $result) }
    Add-CheckRows -Text $result.Stdout -Pattern '(?i)^(?<package>\S+) - update available\s*: (?<from>\S+).* -> (?<to>\S+)'
    return 0
}

function Get-CheckGh {
    $gh = Resolve-ApplicationCommand @('gh.exe', 'gh')
    if (-not $gh) { return (Resolve-MissingDependency -ModuleName 'gh' -Detail 'gh not found.') }
    $list = Invoke-Query -FilePath $gh -ArgumentList @('extension', 'list')
    if ($list.ExitCode -ne 0) {
        return (Resolve-MissingDependency -ModuleName 'gh' -Detail 'could not list extensions (gh auth status may explain why).')
    }
    if ([string]::IsNullOrWhiteSpace($list.Stdout)) { return (Skip-Module -ModuleName 'gh' -Reason 'no gh extensions installed.') }
    $result = Invoke-Query -FilePath $gh -ArgumentList @('extension', 'upgrade', '--all', '--dry-run')
    Add-CheckRows -Text $result.Output -Pattern '^\s*\[(?<package>[^\]]*)\]: would have upgraded from (?<from>\S+) to (?<to>\S+)'
    # It fails when it cannot check one extension, but still lists the others.
    if ($result.ExitCode -ne 0) { return (Set-CheckFailure -Result $result) }
    return 0
}

function Get-CheckGo {
    $go = Resolve-ApplicationCommand @('go.exe', 'go')
    if (-not $go) { return (Resolve-MissingDependency -ModuleName 'go' -Detail 'go not found.') }
    $binaries = @(Get-GoInstalledBinaries -Go $go)
    if ($binaries.Count -eq 0 -and [string]::IsNullOrWhiteSpace($script:GoBinaries)) { return (Resolve-NoGoBinaries -Go $go) }
    # With GO_BINARIES, check only what it lists without a pinned version.
    if (-not [string]::IsNullOrWhiteSpace($script:GoBinaries)) {
        $listed = @(Split-ModuleList -Value $script:GoBinaries | ForEach-Object { $_ -replace '@latest$', '' })
        $known = @($binaries | ForEach-Object { $_.Package; '{0}@{1}' -f $_.Package, $_.Version })
        $unchecked = @($listed | Where-Object { $_ -cnotin $known })
        if ($unchecked.Count -gt 0) { $script:CheckNote = 'cannot compare {0}' -f ($unchecked -join ', ') }
        $binaries = @($binaries | Where-Object { $_.Package -cin $listed })
        if ($binaries.Count -eq 0) { return $(if ($unchecked.Count -gt 0) { 3 } else { 0 }) }
    }
    $latest = Get-GoLatestVersions -Go $go -Modules @($binaries | ForEach-Object { $_.Module })
    $missing = @()
    foreach ($binary in $binaries) {
        if (-not $latest.ContainsKey($binary.Module)) {
            $missing += $binary.Name
        } elseif (Test-GoVersionNewer -Installed $binary.Version -Latest $latest[$binary.Module]) {
            Add-CheckRow -Package $binary.Name -From $binary.Version -To $latest[$binary.Module]
        }
    }
    if ($missing.Count -eq 0) { return $(if ($script:CheckNote -and $script:CheckRows.Count -eq 0) { 3 } else { 0 }) }
    $script:CheckNote = 'could not find the newest version of {0}' -f ($missing -join ', ')
    return 1
}

function Get-CheckSkills {
    # A run would use npx here, but asking npx could download the tool.
    if ($script:SkillsNpx -and -not (Resolve-ApplicationCommand @('skills.exe', 'skills.cmd', 'skills')) -and (Resolve-ApplicationCommand @('npx.exe', 'npx.cmd', 'npx'))) {
        $script:CheckNote = 'skills has no command that only checks'
        return 3
    }
    return (Get-CheckCannotTell -ModuleName 'skills' -Command 'skills')
}

# Tools that can only update, not say whether an update exists.
function Get-CheckCannotTell {
    param([string]$ModuleName, [string]$Command, [switch]$Standalone)

    $path = Resolve-ApplicationCommand @(($Command + '.exe'), ($Command + '.cmd'), $Command)
    if (-not $path) { return (Resolve-MissingDependency -ModuleName $ModuleName -Detail ('{0} not found.' -f $Command)) }
    $manager = if ($Standalone) { Get-CommandManager -Path $path } else { '' }
    if ($manager) { return (Skip-Module -ModuleName $ModuleName -Reason ('installed by {0}, which updates it.' -f $manager)) }
    $script:CheckNote = '{0} has no command that only checks' -f $Command
    return 3
}

function Invoke-ModuleCheck {
    param([string]$ModuleName)

    switch ($ModuleName) {
        'winget' { return (Get-CheckWinget) }
        'node' { return (Get-CheckNode) }
        'bun' { return (Get-CheckBun) }
        'python' { return (Get-CheckPython) }
        'uv' { return (Get-CheckUv) }
        'pipx' { return (Get-CheckPipx) }
        'rustup' { return (Get-CheckRustup) }
        'gh' { return (Get-CheckGh) }
        'go' { return (Get-CheckGo) }
        'skills' { return (Get-CheckSkills) }
        'cursor' { return (Get-CheckCannotTell -ModuleName 'cursor' -Command 'cursor-agent' -Standalone) }
        { $_ -in @('codex', 'opencode') } { return (Get-CheckCannotTell -ModuleName $ModuleName -Command $ModuleName -Standalone) }
        default { return (Get-CheckCannotTell -ModuleName $ModuleName -Command $ModuleName) }
    }
}

# --check: say what a run would update. Returns 3 when something is outdated.
function Invoke-Check {
    $counts = @{ outdated = 0; current = 0; unknown = 0; skip = 0; fail = 0 }
    $packages = 0
    Write-LogLine 'Checking for updates. Nothing will be installed.'
    foreach ($moduleName in (Get-SelectedModules)) {
        $script:CurrentModule = $moduleName
        $script:ModuleSkipReason = ''
        $script:ModuleLastError = ''
        $script:CheckRows.Clear()
        $script:CheckNote = ''
        try {
            $rc = Invoke-ModuleCheck -ModuleName $moduleName
        } catch {
            $script:CheckNote = $_.Exception.GetBaseException().Message
            $rc = 1
        }
        if ($rc -eq 2 -and (Test-ModuleRequired -Name $moduleName)) {
            $script:CheckNote = 'required, but skipped: {0}' -f $script:ModuleSkipReason
            $rc = 1
        }
        $note = $script:CheckNote
        switch ($rc) {
            0 {
                $status = if ($script:CheckRows.Count -gt 0) { 'outdated' } else { 'current' }
                $text = if ($script:CheckRows.Count -gt 0) { '{0} outdated' -f $script:CheckRows.Count } else { 'up to date' }
            }
            2 { $status = 'skip'; $text = 'skipped'; $note = $script:ModuleSkipReason }
            3 { $status = 'unknown'; $text = "can't tell" }
            default {
                $status = 'fail'
                $text = 'failed'
                if (-not $note) { $note = $script:ModuleLastError }
            }
        }
        $counts[$status]++
        # A check that failed partway still lists what it found.
        $packages += $script:CheckRows.Count
        if ($note) { $note = Format-RecapNote -ModuleName $moduleName -Note $note }
        foreach ($row in $script:CheckRows) {
            Emit-PackageEvent -EventName 'outdated' -ModuleName $moduleName -Package $row.Package -From $row.From -To $row.To
        }
        Write-JsonEvent @{ event = 'check_result'; module = $moduleName; status = $status; count = $script:CheckRows.Count; message = $note }
        if ($note) { $text = '{0} ({1})' -f $text, $note }
        Write-ProgressLine ('  {0,-9} {1}' -f $moduleName, $text)
        $shown = 0
        foreach ($row in $script:CheckRows) {
            $shown++
            if ($shown -gt 20 -and $script:LogLevelNum -lt 3) {
                Write-ProgressLine ('              ... and {0} more (--log-level debug lists all)' -f ($script:CheckRows.Count - 20))
                break
            }
            $from = if ($row.From) { '{0} -> ' -f $row.From } else { '' }
            Write-ProgressLine ('              {0} {1}{2}' -f $row.Package, $from, $row.To)
        }
    }
    $script:CurrentModule = 'main'
    Write-JsonEvent @{ event = 'check_summary'; packages = $packages; outdated = $counts.outdated; current = $counts.current; unknown = $counts.unknown; skip = $counts.skip; fail = $counts.fail }
    Write-ProgressLine ('==> CHECK packages={0} outdated={1} current={2} unknown={3} skip={4} fail={5}' -f $packages, $counts.outdated, $counts.current, $counts.unknown, $counts.skip, $counts.fail)
    if ($counts.fail -gt 0) { return 1 }
    if ($counts.outdated -gt 0) { return 3 }
    return 0
}

# Installed versions by package, without using the network, or $null. A module
# without an inventory, such as winget, has no change list.
function ConvertTo-Inventory {
    param([string]$Text, [string]$Pattern)

    $inventory = [ordered]@{}
    foreach ($line in ($Text -split "`r?`n")) {
        $match = [regex]::Match($line, $Pattern)
        if ($match.Success) { $inventory[$match.Groups['package'].Value] = $match.Groups['version'].Value }
    }
    return $inventory
}

function Get-InventoryNode {
    param([string[]]$Options = @())

    $npm = Resolve-ApplicationCommand @('npm.cmd', 'npm')
    if (-not $npm) { return $null }
    $result = Invoke-Query -FilePath $npm -ArgumentList (@('ls', '-g', '--depth=0', '--parseable', '--long') + $Options)
    # npm exits 1 after a complete list when a package has a problem, such as a
    # missing peer dependency.
    if ($result.ExitCode -ne 0 -and -not $result.Stdout) { return $null }
    # "C:\npm\node_modules\@scope\name:@scope/name@1.2.3", and then perhaps
    # ":C:\the\real\path" and ":INVALID" or similar.
    return (ConvertTo-Inventory -Text $result.Stdout -Pattern ':(?<package>(?:@[^/\\:@]+/)?[^/\\:@]+)@(?<version>[^:\s]+)')
}

# The first word of a tool's version output that starts with a digit after an
# optional "v": "2.1.357 (Claude Code)", "codex-cli 0.177.4", "opencode v2.6.7".
function Get-ToolVersion {
    param([string]$Command)

    $path = Resolve-ApplicationCommand @(($Command + '.exe'), ($Command + '.cmd'), $Command)
    if (-not $path) { return '' }
    $result = Invoke-Query -FilePath $path -ArgumentList @('--version')
    if ($result.ExitCode -eq 0 -and $result.Stdout -match '(?:^|\s)v?(\d\S*)') { return $Matches[1] }
    return ''
}

function Get-ModuleInventory {
    param([string]$ModuleName)

    if ($script:DryRun -or (-not $script:JsonMode -and $script:LogLevelNum -lt 2)) { return $null }
    $inventory = $null
    switch ($ModuleName) {
        'node' { return (Get-InventoryNode) }
        'python' {
            $python = Resolve-PythonLauncher
            if (-not $python) { return $null }
            $virtualEnvironment = Get-PythonVirtualEnvironment -Python $python
            if ($virtualEnvironment -and $script:OnlyModules.Count -eq 0) { return $null }
            $arguments = $python.Prefix + @('-m', 'pip', '--disable-pip-version-check', 'list', '--format=freeze', '--no-input')
            if (-not $virtualEnvironment -and -not $script:PipForce -and (Test-ExternallyManagedPython -Python $python)) { $arguments += '--user' }
            $result = Invoke-Query -FilePath $python.FilePath -ArgumentList $arguments
            if ($result.ExitCode -ne 0) { return $null }
            return (ConvertTo-Inventory -Text $result.Stdout -Pattern '^(?<package>[^=\s]+)==(?<version>\S+)$')
        }
        'go' {
            $go = Resolve-ApplicationCommand @('go.exe', 'go')
            if (-not $go) { return $null }
            $inventory = [ordered]@{}
            foreach ($binary in @(Get-GoInstalledBinaries -Go $go)) { $inventory[$binary.Name] = $binary.Version }
            return $inventory
        }
        'rustup' {
            $rustup = Resolve-ApplicationCommand @('rustup.exe', 'rustup')
            if (-not $rustup) { return $null }
            $inventory = [ordered]@{}
            foreach ($line in ((Invoke-Query -FilePath $rustup -ArgumentList @('toolchain', 'list')).Stdout -split "`r?`n")) {
                $toolchain = ($line.Trim() -split ' ')[0]
                if (-not $toolchain) { continue }
                $version = Invoke-Query -FilePath $rustup -ArgumentList @('run', $toolchain, 'rustc', '--version')
                if ($version.ExitCode -eq 0) { $inventory[$toolchain] = $version.Stdout.Trim() -replace '^rustc ', '' }
            }
            # The help begins with "rustup 1.29.3 (edbc831ce 2026-11-02)". Unlike it,
            # rustup --version can install a missing toolchain.
            if ((Invoke-Query -FilePath $rustup -ArgumentList @('--help')).Stdout -match '^rustup (\S+)') { $inventory['rustup'] = $Matches[1] }
            return $inventory
        }
        { $_ -in @('claude', 'codex', 'opencode', 'cursor', 'pi') } {
            $command = if ($ModuleName -eq 'cursor') { 'cursor-agent' } else { $ModuleName }
            $version = Get-ToolVersion -Command $command
            if (-not $version) { return $null }
            return [ordered]@{ $command = $version }
        }
    }

    # Modules that manage a list of packages and perhaps their own tool.
    $list = switch ($ModuleName) {
        'bun' { @{ Arguments = @('pm', 'ls', '-g'); Pattern = '\s(?<package>@?[^\s@]+)@(?<version>[^\s@]+)$'; Self = $true } }
        'uv' { @{ Arguments = @('tool', 'list'); Pattern = '^(?<package>[^\s-]\S*) v(?<version>\S+)'; Self = $true } }
        'pipx' { @{ Arguments = @('list', '--short'); Pattern = '^(?<package>\S+) (?<version>\S+)$'; Self = $false } }
        'gh' { @{ Arguments = @('extension', 'list'); Pattern = "^(?<package>[^`t]+)`t[^`t]*`t(?<version>\S+)"; Self = $false } }
        default { $null }
    }
    if ($null -eq $list) { return $null }
    $path = Resolve-ApplicationCommand @(($ModuleName + '.exe'), ($ModuleName + '.cmd'), $ModuleName)
    if (-not $path) { return $null }
    $result = Invoke-Query -FilePath $path -ArgumentList $list.Arguments
    if ($result.ExitCode -ne 0 -and -not $list.Self) { return $null }
    $inventory = ConvertTo-Inventory -Text $result.Stdout -Pattern $list.Pattern
    if ($list.Self) {
        $version = Get-ToolVersion -Command $ModuleName
        if (-not $version) { return $null }
        $inventory[$ModuleName] = $version
    }
    return $inventory
}

# Record every package whose version differs between two inventories.
function Add-InventoryChanges {
    param([string]$ModuleName, $Before, $After)

    foreach ($package in $After.Keys) {
        $from = if ($Before.Contains($package)) { [string]$Before[$package] } else { '' }
        $to = [string]$After[$package]
        if (-not $to -or $from -ceq $to) { continue }
        $script:Changes.Add([pscustomobject]@{ Module = $ModuleName; Package = $package; From = $from; To = $to })
        Emit-PackageEvent -EventName 'upgrade' -ModuleName $ModuleName -Package $package -From $from -To $to
    }
}

function Invoke-Module {
    param([string]$ModuleName)

    $module = Get-ModuleInfo -Name $ModuleName
    if ($null -eq $module -or -not ($module.Platforms -contains 'windows') -or -not $module.Handler) {
        $script:ModuleSkipReason = 'module is not implemented on native Windows.'
        Write-LogLine ("Skipping {0}: {1}" -f $ModuleName, $script:ModuleSkipReason)
        return 2
    }
    return (& $module.Handler)
}

function Get-SelectedModules {
    $selected = New-Object System.Collections.Generic.List[string]
    foreach ($module in $script:ModuleRegistry) {
        if ($script:SkipModules.Contains($module.Name)) {
            continue
        }
        if ($script:OnlyModules.Count -gt 0) {
            if ($script:OnlyModules.Contains($module.Name)) {
                $selected.Add($module.Name)
            }
            continue
        }
        if (-not (Test-ModuleSupported -Name $module.Name)) {
            continue
        }
        if ($script:FullMode) {
            $selected.Add($module.Name)
            continue
        }
        if ($script:ConfigSkipModules.Contains($module.Name)) {
            continue
        }
        if (-not $module.Default) {
            continue
        }
        $selected.Add($module.Name)
    }
    return $selected
}

function Download-ReleaseAsset {
    param(
        [string]$Uri,
        [string]$OutFile
    )

    $headers = @{ 'User-Agent' = 'updates' }
    $attempt = 0
    while ($attempt -lt 3) {
        $attempt++
        try {
            Invoke-WebRequest -Uri $Uri -Headers $headers -OutFile $OutFile -TimeoutSec 15
            return
        } catch {
            if ($attempt -ge 3) {
                throw
            }
            Start-Sleep -Seconds 1
        }
    }
}

function Test-InstallRootWritable {
    $probePath = Join-Path $script:InstallRoot ('.write-test-{0}.tmp' -f ([guid]::NewGuid().ToString('N')))
    try {
        [System.IO.File]::WriteAllText($probePath, 'ok')
        Remove-Item -LiteralPath $probePath -Force
        return $true
    } catch {
        return $false
    }
}

function Get-PathEffectiveWriteAccess {
    param([string]$Path)
    try {
        $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $principals = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        $null = $principals.Add($identity.User.Value)
        foreach ($group in @($identity.Groups)) { $null = $principals.Add($group.Value) }
        $rules = (Get-Acl -LiteralPath $Path -ErrorAction Stop).GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier])
        # Not Modify or FullControl: they contain the read rights, so a read-only entry would match.
        $writeMask = [System.Security.AccessControl.FileSystemRights]::CreateFiles -bor
            [System.Security.AccessControl.FileSystemRights]::CreateDirectories
        $allowed = $false
        foreach ($rule in $rules) {
            if (-not $principals.Contains($rule.IdentityReference.Value) -or (($rule.FileSystemRights -band $writeMask) -eq 0)) { continue }
            if ($rule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Deny) { return $false }
            if ($rule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Allow) { $allowed = $true }
        }
        return $allowed
    } catch {
        return $null
    }
}

function Get-InstallReceipt {
    $receiptPath = Join-Path $script:InstallRoot 'install-source.json'
    if (-not (Test-Path -LiteralPath $receiptPath -PathType Leaf)) {
        Write-WarnLine 'updates: self-update skipped because the standalone install receipt is missing.'
        return $null
    }

    try {
        $receipt = (Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json -AsHashtable)
        if ($receipt.kind -ne 'standalone') {
            Write-WarnLine 'updates: self-update skipped because install-source.json kind is not standalone.'
            return $null
        }
        if ($receipt.channel -ne $script:ReleaseChannel) {
            Write-WarnLine 'updates: self-update skipped because install-source.json channel does not match github-release.'
            return $null
        }
        if ($receipt.source_repo -ne $script:CanonicalRepo) {
            Write-WarnLine 'updates: self-update skipped because the install receipt source_repo does not match the official repo.'
            return $null
        }
        if ($receipt.scope -ne 'user') {
            Write-WarnLine 'updates: self-update skipped because install-source.json scope is not user.'
            return $null
        }
        return $receipt
    } catch {
        Write-WarnLine 'updates: self-update skipped because install-source.json is invalid.'
        return $null
    }
}

function Test-GitCheckout {
    $git = Resolve-ApplicationCommand @('git.exe', 'git')
    if (-not $git) {
        return $false
    }
    try {
        # The install may be below a home folder that is itself a repository.
        $result = Invoke-CapturedProcess -FilePath $git -ArgumentList @('-C', $script:InstallRoot, 'ls-files', '--error-unmatch', 'updates.ps1')
    } catch {
        return $false
    }
    return ($result.ExitCode -eq 0)
}

function Test-SymlinkedInstall {
    foreach ($path in @(
        (Join-Path $script:InstallRoot 'updates.cmd'),
        (Join-Path $script:InstallRoot 'updates.ps1')
    )) {
        if (Test-Path -LiteralPath $path) {
            $item = Get-Item -LiteralPath $path -Force
            if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                return $true
            }
        }
    }
    return $false
}

function Get-Sha256Digest {
    param([string]$Path)
    return ('sha256:' + ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()))
}

function Get-LatestReleaseMetadata {
    $headers = @{ 'User-Agent' = 'updates' }
    return Invoke-RestMethod -Uri ("https://api.github.com/repos/{0}/releases/latest" -f $script:CanonicalRepo) -Headers $headers -TimeoutSec 15
}

function Get-ReleaseAssetMap {
    param($Release)

    $map = @{}
    foreach ($asset in @($Release.assets)) {
        $map[[string]$asset.name] = $asset
    }
    return $map
}

function Test-ReleaseManifest {
    param(
        [string]$ManifestPath,
        [string]$ExpectedVersion
    )

    try {
        $manifest = (Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json -AsHashtable)
    } catch {
        return $false
    }

    return (
        $manifest.version -eq $ExpectedVersion -and
        $manifest.source_repo -eq $script:CanonicalRepo -and
        $manifest.channel -eq $script:ReleaseChannel -and
        [string]$manifest.bootstrap_min -match '^\d+$' -and
        $manifest.windows_asset -eq $script:WindowsAssetName -and
        $manifest.unix_asset -eq 'updates' -and
        $manifest.checksum_asset -eq $script:ChecksumAssetName
    )
}

function Test-VersionedPayloadManifest {
    param(
        [string]$VersionRoot,
        [string]$ExpectedVersion
    )

    $manifestPath = Join-Path $VersionRoot 'manifest.json'
    $payloadPath = Join-Path $VersionRoot 'updates-main.ps1'

    try {
        $rootFull = [System.IO.Path]::GetFullPath($VersionRoot).TrimEnd('\', '/')
        $rootItem = Get-Item -LiteralPath $rootFull -Force -ErrorAction Stop
        if (($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
        foreach ($trustedPath in @($manifestPath, $payloadPath)) {
            $full = [System.IO.Path]::GetFullPath($trustedPath)
            if (-not $full.StartsWith($rootFull + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
            $item = Get-Item -LiteralPath $full -Force -ErrorAction Stop
            if ($item.PSIsContainer -or ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
        }
        $manifest = (Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json -AsHashtable)
        if ($manifest.version -ne $ExpectedVersion) {
            return $false
        }

        if ([string]$manifest.bootstrap_min -notmatch '^\d+$') {
            return $false
        }

        if ([int]$manifest.bootstrap_min -gt 1) {
            return $false
        }

        if ($manifest.entry_script -ne 'updates-main.ps1') {
            return $false
        }

        $payloadText = [System.IO.File]::ReadAllText($payloadPath)
        $assignments = [regex]::Matches($payloadText, '(?m)^\s*\$script:UpdatesVersion\s*=.*$')
        $canonical = [regex]::Matches($payloadText, '(?m)^\$script:UpdatesVersion = ''(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?)''$')
        return $assignments.Count -eq 1 -and $canonical.Count -eq 1 -and $canonical[0].Groups[1].Value -eq $ExpectedVersion
    } catch {
        return $false
    }
}

# Run a staged payload the way the bootstrap does, so one that cannot start
# never becomes the active version.
function Test-PayloadRuns {
    param([string]$VersionRoot, [string]$ExpectedVersion)

    $entry = [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent((Join-Path $VersionRoot 'updates-main.ps1'))
    try {
        $result = Invoke-CapturedProcess -FilePath (Get-Process -Id $PID).Path -ArgumentList @(
            '-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', "& '$entry' -CliArgs '--version'; exit `$LASTEXITCODE"
        )
    } catch {
        return $false
    }
    return ($result.ExitCode -eq 0 -and $result.Stdout.Trim() -eq $ExpectedVersion)
}

# True when both folders hold the same payload, byte for byte.
function Test-SamePayload {
    param([string]$Left, [string]$Right)
    try {
        foreach ($name in @('manifest.json', 'updates-main.ps1')) {
            $hashes = @($Left, $Right) | ForEach-Object { (Get-FileHash -LiteralPath (Join-Path $_ $name) -Algorithm SHA256).Hash }
            if ($hashes[0] -ne $hashes[1]) { return $false }
        }
        return $true
    } catch {
        return $false
    }
}

# Move the old folder aside first, so a failed swap can put it back.
function Move-StagedPayload {
    param([string]$StagingRoot, [string]$TargetRoot)
    $aside = ''
    if (Test-Path -LiteralPath $TargetRoot) {
        $aside = '{0}.{1}.old.staging' -f $TargetRoot, [guid]::NewGuid().ToString('N')
        Move-Item -LiteralPath $TargetRoot -Destination $aside
    }
    try {
        Invoke-SelfUpdateCommitHook -Step 'payload-aside'
        Move-Item -LiteralPath $StagingRoot -Destination $TargetRoot
    } catch {
        if ($aside) { Move-Item -LiteralPath $aside -Destination $TargetRoot }
        throw
    }
    if ($aside) { Remove-Item -LiteralPath $aside -Recurse -Force -ErrorAction SilentlyContinue }
}

function Test-ContainedRegularFile {
    param([string]$RootPath, [string]$Path)
    try {
        $rootFull = [System.IO.Path]::GetFullPath($RootPath).TrimEnd('\', '/')
        $pathFull = [System.IO.Path]::GetFullPath($Path)
        if (-not $pathFull.StartsWith($rootFull + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
        $item = Get-Item -LiteralPath $pathFull -Force -ErrorAction Stop
        return (-not $item.PSIsContainer -and ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0)
    } catch {
        return $false
    }
}

function Test-SelfUpdateMutationRootsSafe {
    param(
        [string]$VersionsRoot,
        [string]$StagingRoot,
        [string]$TargetRoot
    )
    try {
        $installFull = [System.IO.Path]::GetFullPath($script:InstallRoot).TrimEnd('\', '/')
        $versionsFull = [System.IO.Path]::GetFullPath($VersionsRoot).TrimEnd('\', '/')
        if (-not $versionsFull.StartsWith($installFull + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
        foreach ($path in @($installFull, $versionsFull, $StagingRoot, $TargetRoot)) {
            $full = [System.IO.Path]::GetFullPath($path)
            if ($path -ne $installFull -and -not $full.StartsWith($installFull + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
            if (Test-Path -LiteralPath $full) {
                $item = Get-Item -LiteralPath $full -Force -ErrorAction Stop
                if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
            }
        }
        return $true
    } catch {
        return $false
    }
}

function Update-InstallReceiptVersion {
    param([string]$Version)

    $receiptPath = Join-Path $script:InstallRoot 'install-source.json'
    $receipt = (Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json -AsHashtable)
    $receipt.installed_version = $Version
    $temp = Join-Path $script:InstallRoot ('.install-source.{0}.tmp' -f [guid]::NewGuid().ToString('N'))
    try {
        [System.IO.File]::WriteAllText($temp, (($receipt | ConvertTo-Json -Depth 5) + "`n"), [System.Text.UTF8Encoding]::new($false))
        Invoke-SelfUpdateCommitHook -Step 'receipt-temp'
        Move-Item -LiteralPath $temp -Destination $receiptPath -Force
    } finally {
        if (Test-Path -LiteralPath $temp) {
            Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
        }
    }
}

function Invoke-SelfUpdateCommitHook {
    param([string]$Step)
    if ($env:UPDATES_SELF_UPDATE_TESTING -eq '1' -and $env:UPDATES_SELF_UPDATE_FAIL_AFTER -eq $Step) {
        throw "injected self-update failure after $Step"
    }
}

function Commit-SelfUpdateMetadata {
    param([string]$PreviousVersion, [string]$InstalledVersion)

    Write-VersionPointer -Name 'previous.txt' -Value $PreviousVersion
    Invoke-SelfUpdateCommitHook -Step 'previous'
    # Receipt records the newest fully installed valid payload, which may precede activation.
    Update-InstallReceiptVersion -Version $InstalledVersion
    Invoke-SelfUpdateCommitHook -Step 'receipt'
    # Activate last, after payload, rollback pointer, and receipt are durable.
    Write-VersionPointer -Name 'current.txt' -Value $InstalledVersion
    Invoke-SelfUpdateCommitHook -Step 'current'
}

function Write-VersionPointer {
    param(
        [string]$Name,
        [string]$Value
    )

    $target = Join-Path $script:InstallRoot $Name
    $temp = Join-Path $script:InstallRoot ('.{0}.{1}.tmp' -f $Name, [guid]::NewGuid().ToString('N'))
    try {
        [System.IO.File]::WriteAllText($temp, ($Value + "`n"), [System.Text.UTF8Encoding]::new($false))
        Invoke-SelfUpdateCommitHook -Step (($Name -replace '\.txt$', '') + '-temp')
        Move-Item -LiteralPath $temp -Destination $target -Force
    } finally {
        if (Test-Path -LiteralPath $temp) {
            Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
        }
    }
}

function Get-SelfUpdateEpoch {
    return [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
}

function Get-SelfUpdateCacheRoot {
    if ($env:LOCALAPPDATA) {
        return (Join-Path $env:LOCALAPPDATA 'updates')
    }

    $homeDir = Get-HomeDir
    if (-not $homeDir) {
        return $null
    }

    return (Join-Path $homeDir 'AppData\Local\updates')
}

function Get-SelfUpdateCachePath {
    $root = Get-SelfUpdateCacheRoot
    if (-not $root) {
        return $null
    }

    return (Join-Path $root $script:SelfUpdateCacheFileName)
}

function Read-SelfUpdateCache {
    param([string]$Path)

    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $null
    }

    try {
        $checkedAt = $null
        $latestTag = $null
        foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
            if ($line -match '^(checked_at|latest_tag)=(.*)$') {
                switch ($Matches[1]) {
                    'checked_at' { $checkedAt = $Matches[2] }
                    'latest_tag' { $latestTag = $Matches[2] }
                }
            }
        }

        if ($checkedAt -notmatch '^\d+$' -or [string]::IsNullOrWhiteSpace($latestTag)) {
            return $null
        }

        return [pscustomobject]@{
            CheckedAt = [int64]$checkedAt
            LatestTag = $latestTag
        }
    } catch {
        return $null
    }
}

function Test-SelfUpdateCacheFresh {
    param(
        [int64]$CurrentEpoch,
        [int64]$CheckedAt
    )

    if ($CheckedAt -lt 0 -or $CheckedAt -gt $CurrentEpoch) {
        return $false
    }

    return (($CurrentEpoch - $CheckedAt) -lt $script:SelfUpdateCacheTtl)
}

function Write-SelfUpdateCache {
    param(
        [string]$Path,
        [int64]$CheckedAt,
        [string]$LatestTag
    )

    if (-not $Path -or [string]::IsNullOrWhiteSpace($LatestTag)) {
        return $false
    }

    try {
        $dir = Split-Path -Parent $Path
        if ($dir) {
            $null = New-Item -ItemType Directory -Path $dir -Force
        }
        $temp = Join-Path $dir ('.cache-{0}.tmp' -f [guid]::NewGuid().ToString('N'))
        $content = @(
            ("checked_at={0}" -f $CheckedAt)
            ("latest_tag={0}" -f $LatestTag)
            ''
        ) -join "`n"
        [System.IO.File]::WriteAllText($temp, $content, [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temp -Destination $Path -Force
        return $true
    } catch {
        return $false
    }
}

function Invoke-SelfUpdatedRelaunch {
    param([string[]]$OriginalArgs)

    # Start the new bootstrap in pwsh directly, not through updates.cmd:
    # cmd.exe would reinterpret & ^ % and quotes in the arguments. ArgumentList
    # quotes each argument so it arrives unchanged, and the child writes to
    # this process's console and handles instead of into the return value.
    $pwsh = Get-Command -Name 'pwsh.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = if ($pwsh) { $pwsh.Source } else { (Get-Process -Id $PID).Path }
    $startInfo.UseShellExecute = $false
    $startInfo.Environment['UPDATES_SELF_UPDATED'] = '1'
    $startInfo.WorkingDirectory = (Get-Location -PSProvider FileSystem).ProviderPath
    foreach ($arg in @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $script:InstallRoot 'updates.ps1'))) {
        $startInfo.ArgumentList.Add($arg)
    }
    foreach ($arg in $OriginalArgs) {
        $startInfo.ArgumentList.Add($arg)
    }
    Invoke-SelfUpdateCommitHook -Step 'relaunch'
    $process = [System.Diagnostics.Process]::Start($startInfo)
    $process.WaitForExit()
    return $process.ExitCode
}

function Invoke-WindowsSelfUpdate {
    param([string[]]$OriginalArgs)

    if (-not $script:SelfUpdate) { return }
    if ($env:UPDATES_SELF_UPDATE -eq '0') { return }
    if ($env:CI) { return }
    if ($env:UPDATES_SELF_UPDATED -eq '1') { return }
    if ($script:DryRun -or $script:CheckMode) { return }
    if (-not (Test-InstallRootWritable)) {
        Write-WarnLine ("updates: self-update skipped because '{0}' is not user-writable." -f $script:InstallRoot)
        return
    }
    if (Test-GitCheckout) {
        Write-DebugLine 'self-update: running from a git checkout; skipping'
        return
    }
    if (Test-SymlinkedInstall) {
        Write-WarnLine 'updates: self-update skipped because the install uses symlinked entrypoints.'
        return
    }

    $receipt = Get-InstallReceipt
    if ($null -eq $receipt) {
        return
    }

    $cachePath = Get-SelfUpdateCachePath
    $currentEpoch = Get-SelfUpdateEpoch
    $latestTag = $null
    $latestVersion = $null
    $releaseDraft = $false
    $releasePrerelease = $false
    $releaseImmutable = $false
    $assets = @{}
    if (-not $script:ForceSelfUpdate) {
        $cache = Read-SelfUpdateCache -Path $cachePath
        if ($cache -and (Test-SelfUpdateCacheFresh -CurrentEpoch $currentEpoch -CheckedAt $cache.CheckedAt)) {
            $cachedTag = [string]$cache.LatestTag
            if ($cachedTag -match '^v?(\d+\.\d+\.\d+)$') {
                $cachedVersion = $Matches[1]
                if ([version]$cachedVersion -le [version]$script:UpdatesVersion) {
                    Write-DebugLine ("self-update: using cached release tag ({0}) from {1}" -f $cachedTag, $cachePath)
                    return
                }
                # A newer cached tag is only a hint. URLs, digests, and trust state must
                # always come from fresh canonical GitHub release metadata.
                Write-DebugLine ("self-update: cached release tag ({0}) is newer; fetching live metadata" -f $cachedTag)
            }
        }
    }

    if (-not $latestVersion) {
        $release = $null
        try {
            $release = Get-LatestReleaseMetadata
        } catch {
            Write-DebugLine ('self-update: metadata fetch failed: {0}' -f $_.Exception.Message)
            # Being offline is normal, so only a check that was asked for warns.
            if ($script:ForceSelfUpdate) {
                Write-WarnLine 'updates: self-update metadata fetch failed; continuing.'
            }
            return
        }

        $latestTag = [string]$release.tag_name
        if ($latestTag -notmatch '^v?(\d+\.\d+\.\d+)$') {
            Write-WarnLine 'updates: self-update metadata returned an invalid tag; continuing.'
            return
        }
        $latestVersion = $Matches[1]
        $releaseDraft = [bool]$release.draft
        $releasePrerelease = [bool]$release.prerelease
        $releaseImmutable = [bool]$release.immutable
        $assets = Get-ReleaseAssetMap -Release $release

        $windowsAsset = if ($assets.ContainsKey($script:WindowsAssetName)) { $assets[$script:WindowsAssetName] } else { $null }
        $manifestAsset = if ($assets.ContainsKey($script:ReleaseManifestName)) { $assets[$script:ReleaseManifestName] } else { $null }
        $sumsAsset = if ($assets.ContainsKey($script:ChecksumAssetName)) { $assets[$script:ChecksumAssetName] } else { $null }
        $windowsUrl = if ($null -ne $windowsAsset) { [string]$windowsAsset.browser_download_url } else { '' }
        $windowsDigest = if ($null -ne $windowsAsset) { [string]$windowsAsset.digest } else { '' }
        $manifestUrl = if ($null -ne $manifestAsset) { [string]$manifestAsset.browser_download_url } else { '' }
        $manifestDigest = if ($null -ne $manifestAsset) { [string]$manifestAsset.digest } else { '' }
        $sumsUrl = if ($null -ne $sumsAsset) { [string]$sumsAsset.browser_download_url } else { '' }
        $sumsDigest = if ($null -ne $sumsAsset) { [string]$sumsAsset.digest } else { '' }
        $null = Write-SelfUpdateCache `
            -Path $cachePath `
            -CheckedAt $currentEpoch `
            -LatestTag $latestTag

        if ([version]$latestVersion -le [version]$script:UpdatesVersion) {
            return
        }
    }

    if ($releaseDraft -or $releasePrerelease -or (-not $releaseImmutable)) {
        Write-WarnLine 'updates: self-update release metadata did not satisfy trust requirements; continuing.'
        return
    }

    foreach ($name in @($script:WindowsAssetName, $script:ReleaseManifestName, $script:ChecksumAssetName)) {
        if (-not $assets.ContainsKey($name)) {
            Write-WarnLine 'updates: self-update release assets are incomplete; continuing.'
            return
        }
        if (-not $assets[$name].digest) {
            Write-WarnLine 'updates: self-update release asset digests are incomplete; continuing.'
            return
        }
    }

    Write-WarnLine ("updates: self-update available ({0} -> {1})" -f $script:UpdatesVersion, $latestVersion)

    $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('updates-self-update-{0}' -f ([guid]::NewGuid().ToString('N')))
    $null = New-Item -ItemType Directory -Path $tempRoot -Force
    $ownedStagingRoot = $null
    try {
        $zipPath = Join-Path $tempRoot $script:WindowsAssetName
        $manifestPath = Join-Path $tempRoot $script:ReleaseManifestName
        $sumsPath = Join-Path $tempRoot $script:ChecksumAssetName
        Download-ReleaseAsset -Uri $assets[$script:WindowsAssetName].browser_download_url -OutFile $zipPath
        Download-ReleaseAsset -Uri $assets[$script:ReleaseManifestName].browser_download_url -OutFile $manifestPath
        Download-ReleaseAsset -Uri $assets[$script:ChecksumAssetName].browser_download_url -OutFile $sumsPath

        if ((Get-Sha256Digest -Path $zipPath) -ne [string]$assets[$script:WindowsAssetName].digest) {
            Write-WarnLine 'updates: self-update zip digest mismatch; continuing.'
            return
        }
        if ((Get-Sha256Digest -Path $manifestPath) -ne [string]$assets[$script:ReleaseManifestName].digest) {
            Write-WarnLine 'updates: self-update manifest digest mismatch; continuing.'
            return
        }
        if ((Get-Sha256Digest -Path $sumsPath) -ne [string]$assets[$script:ChecksumAssetName].digest) {
            Write-WarnLine 'updates: self-update checksum digest mismatch; continuing.'
            return
        }
        if (-not (Test-ReleaseManifest -ManifestPath $manifestPath -ExpectedVersion $latestVersion)) {
            Write-WarnLine 'updates: self-update manifest is invalid; continuing.'
            return
        }

        $sumPattern = ('^([0-9a-fA-F]{{64}})\s+{0}$' -f [regex]::Escape($script:WindowsAssetName))
        $sumEntry = Select-String -LiteralPath $sumsPath -Pattern $sumPattern | Select-Object -First 1
        if (-not $sumEntry) {
            Write-WarnLine 'updates: self-update checksum entry missing; continuing.'
            return
        }
        $expectedZipHash = $sumEntry.Matches[0].Groups[1].Value.ToLowerInvariant()
        $actualZipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($expectedZipHash -ne $actualZipHash) {
            Write-WarnLine 'updates: self-update checksum mismatch; continuing.'
            return
        }

        $extractRoot = Join-Path $tempRoot 'extract'
        Expand-Archive -LiteralPath $zipPath -DestinationPath $extractRoot -Force
        $newVersionRoot = Join-Path $extractRoot (Join-Path 'versions' $latestVersion)
        if (-not (Test-VersionedPayloadManifest -VersionRoot $newVersionRoot -ExpectedVersion $latestVersion)) {
            Write-WarnLine 'updates: self-update extracted manifest is invalid; continuing.'
            return
        }

        $versionsRoot = Join-Path $script:InstallRoot 'versions'
        $stagingRoot = Join-Path $versionsRoot ("{0}.{1}.staging" -f $latestVersion, [guid]::NewGuid().ToString('N'))
        $targetRoot = Join-Path $versionsRoot $latestVersion
        if (-not (Test-SelfUpdateMutationRootsSafe -VersionsRoot $versionsRoot -StagingRoot $stagingRoot -TargetRoot $targetRoot)) {
            Write-WarnLine 'updates: self-update install paths are redirected or unsafe; continuing.'
            return
        }
        $ownedStagingRoot = $stagingRoot
        if (Test-Path -LiteralPath $stagingRoot) {
            Remove-Item -LiteralPath $stagingRoot -Recurse -Force
        }
        Copy-Item -LiteralPath $newVersionRoot -Destination $stagingRoot -Recurse -Force
        Invoke-SelfUpdateCommitHook -Step 'payload-staged'
        if (-not (Test-VersionedPayloadManifest -VersionRoot $stagingRoot -ExpectedVersion $latestVersion)) {
            throw 'self-update staged payload failed validation'
        }
        if (-not (Test-PayloadRuns -VersionRoot $stagingRoot -ExpectedVersion $latestVersion)) {
            Write-WarnLine ('updates: self-update to {0} does not start; continuing with {1}' -f $latestVersion, $script:UpdatesVersion)
            return
        }
        Invoke-SelfUpdateCommitHook -Step 'payload-validated'
        if ((Test-VersionedPayloadManifest -VersionRoot $targetRoot -ExpectedVersion $latestVersion) -and (Test-SamePayload -Left $stagingRoot -Right $targetRoot)) {
            Remove-Item -LiteralPath $stagingRoot -Recurse -Force
        } else {
            Move-StagedPayload -StagingRoot $stagingRoot -TargetRoot $targetRoot
        }
        Invoke-SelfUpdateCommitHook -Step 'target-committed'

        $previousPath = Join-Path $script:InstallRoot 'previous.txt'
        $oldPreviousVersion = if (Test-Path -LiteralPath $previousPath -PathType Leaf) { [System.IO.File]::ReadAllText($previousPath).Trim() } else { '' }
        # Preserve the validated running payload version even if bootstrap recovered via previous.txt.
        Commit-SelfUpdateMetadata -PreviousVersion $script:UpdatesVersion -InstalledVersion $latestVersion

        Write-WarnLine ("updates: updated to {0}; restarting" -f $latestVersion)
        try {
            $relaunchExitCode = Invoke-SelfUpdatedRelaunch -OriginalArgs $OriginalArgs
        } catch {
            # Nothing ran yet, so go back to the version that is still working.
            Write-VersionPointer -Name 'current.txt' -Value $script:UpdatesVersion
            Write-VersionPointer -Name 'previous.txt' -Value $oldPreviousVersion
            Write-WarnLine ('updates: could not start {0} ({1}); continuing with {2}' -f $latestVersion, $_.Exception.GetBaseException().Message, $script:UpdatesVersion)
            return
        }
        return [pscustomobject]@{
            Relaunched = $true
            ExitCode   = $relaunchExitCode
        }
    }
    catch {
        Write-DebugLine ("self-update: non-fatal failure during asset download or staging: {0}" -f $_.Exception.Message)
        Write-WarnLine 'updates: self-update asset download or staging failed; continuing.'
        return
    }
    finally {
        try {
            if ($ownedStagingRoot -and (Test-Path -LiteralPath $ownedStagingRoot)) {
                $versionsRoot = Join-Path $script:InstallRoot 'versions'
                $targetRoot = Join-Path $versionsRoot $latestVersion
                $stagingItem = Get-Item -LiteralPath $ownedStagingRoot -Force -ErrorAction Stop
                if (
                    [System.IO.Path]::GetFileName($ownedStagingRoot) -match ('^{0}\.[0-9a-f]{{32}}\.staging$' -f [regex]::Escape($latestVersion)) -and
                    ($stagingItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0 -and
                    (Test-SelfUpdateMutationRootsSafe -VersionsRoot $versionsRoot -StagingRoot $ownedStagingRoot -TargetRoot $targetRoot)
                ) {
                    Remove-Item -LiteralPath $ownedStagingRoot -Recurse -Force -ErrorAction Stop
                }
            }
        } catch {
            # Preserve the original self-update result; never follow or broaden cleanup past the owned staging root.
        }
        if (Test-Path -LiteralPath $tempRoot) {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

# Strip a leading "<module>: ", a trailing "; skipping" or " Skipping.", and one
# trailing "." so recap notes stay short.
function Format-RecapNote {
    param(
        [string]$ModuleName,
        [string]$Note
    )

    $prefix = '{0}: ' -f $ModuleName
    if ($Note.StartsWith($prefix, [System.StringComparison]::Ordinal)) {
        $Note = $Note.Substring($prefix.Length)
    }
    $Note = $Note -creplace '(; skipping| Skipping\.)$', ''
    if ($Note.EndsWith('.')) {
        $Note = $Note.Substring(0, $Note.Length - 1)
    }
    return $Note
}

function Add-ModuleResult {
    param(
        [string]$ModuleName,
        [string]$Status,
        [int]$Seconds
    )

    $note = ''
    $folded = $false
    if ($Status -eq 'OK' -and $script:DryRun) {
        $note = 'would run'
    } elseif ($Status -eq 'OK' -and 0 -eq $script:ModuleChanged) {
        $note = 'no changes'
    } elseif ($Status -eq 'FAIL') {
        $note = $script:ModuleLastError
    } elseif ($Status -eq 'SKIP') {
        $note = $script:ModuleSkipReason
        # Tools this machine does not have share one line.
        if ($note -match '^(\S+) not found' -and $Matches[1] -in @($ModuleName, 'cursor-agent')) {
            $script:AbsentModules.Add($ModuleName)
            return
        }
        if (-not $note -and $script:ModuleWarningCount -eq 1) {
            # The lone warning is the skip reason: show it here, not under Warnings.
            $note = $script:ModuleLastWarning
            $folded = $true
            $script:RunWarnings.RemoveAt($script:RunWarnings.Count - 1)
        }
    }
    if ($note) {
        $note = Format-RecapNote -ModuleName $ModuleName -Note $note
    }
    if ($script:ModuleChanged) {
        $countNote = '{0} changed' -f $script:ModuleChanged
        $note = if ($note) { '{0}; {1}' -f $note, $countNote } else { $countNote }
    }
    if (-not $folded -and $script:ModuleWarningCount -gt 0) {
        $countNote = '{0} warning' -f $script:ModuleWarningCount
        if ($script:ModuleWarningCount -ne 1) {
            $countNote += 's'
        }
        $note = if ($note) { '{0}; {1}' -f $note, $countNote } else { $countNote }
    }
    $script:ModuleResults.Add([pscustomobject]@{
        Name    = $ModuleName
        Status  = $Status
        Seconds = $Seconds
        Note    = $note
    })
}

function Get-RecapMark {
    param([string]$Status)

    # Symbols only when the console can render them; otherwise plain words.
    if (-not $script:NoEmoji -and [Console]::OutputEncoding.CodePage -eq 65001) {
        switch ($Status) {
            'OK' { return [string][char]0x2713 }
            'FAIL' { return [string][char]0x2717 }
            default { return [string][char]0x2013 }
        }
    }
    switch ($Status) {
        'OK' { return 'ok  ' }
        'FAIL' { return 'FAIL' }
        default { return 'skip' }
    }
}

# Human-only closing recap: one line per module, then any warnings that
# scrolled past. Written before the stable SUMMARY line; never in JSONL. At
# --log-level warn, only failures.
function Write-RunRecap {
    param([string[]]$NotRun = @())

    $quiet = $script:LogLevelNum -lt 2
    if ($quiet -and ($script:LogLevelNum -lt 1 -or $script:Failures.Count -eq 0)) { return }
    if ($script:ModuleResults.Count + $script:AbsentModules.Count -eq 0) { return }

    $width = [int]($script:ModuleResults | ForEach-Object { $_.Name.Length } | Measure-Object -Maximum).Maximum
    $heading = if ($script:DryRun) { 'Results (dry run)' } else { 'Results' }
    Write-HumanLine ''
    Write-HumanLine $heading
    foreach ($result in $script:ModuleResults) {
        if ($quiet -and $result.Status -ne 'FAIL') { continue }
        $seconds = if ($result.Status -eq 'SKIP') { '' } else { '{0}s' -f $result.Seconds }
        $line = '  {0} {1} {2,5}' -f (Get-RecapMark -Status $result.Status), $result.Name.PadRight($width), $seconds
        if ($result.Note) {
            $line += '  ' + $result.Note
        }
        Write-HumanLine $line.TrimEnd()
    }
    if (-not $quiet -and $script:AbsentModules.Count -gt 0) {
        Write-HumanLine ('  {0} not installed: {1}' -f (Get-RecapMark -Status 'SKIP'), ($script:AbsentModules -join ', '))
    }
    if ($NotRun.Count -gt 0) {
        Write-HumanLine ('  {0} not run: {1}' -f (Get-RecapMark -Status 'SKIP'), ($NotRun -join ', '))
    }
    if ($quiet) {
        Write-HumanLine ''
        return
    }

    if ($script:Changes.Count -gt 0) {
        Write-HumanLine ''
        Write-HumanLine ('Changed ({0})' -f $script:Changes.Count)
        foreach ($group in ($script:Changes | Group-Object -Property Module)) {
            $shown = 0
            foreach ($change in $group.Group) {
                $shown++
                if ($shown -gt 20 -and $script:LogLevelNum -lt 3) {
                    Write-HumanLine ('  {0}: ... and {1} more (--log-level debug lists all)' -f $group.Name, ($group.Count - 20))
                    break
                }
                Write-HumanLine ('  {0}: {1} {2} -> {3}' -f $change.Module, $change.Package, $(if ($change.From) { $change.From } else { '(new)' }), $change.To)
            }
        }
    }

    if ($script:RunWarnings.Count -gt 0) {
        Write-HumanLine ''
        Write-HumanLine ('Warnings ({0})' -f $script:RunWarnings.Count)
        foreach ($warning in $script:RunWarnings) {
            $moduleName = if ($warning.Module -eq 'main') { 'updates' } else { $warning.Module }
            Write-HumanLine ('  {0}: {1}' -f $moduleName, (Format-RecapNote -ModuleName $moduleName -Note $warning.Message))
        }
    }
    Write-HumanLine ''
}

# Human-only next step after failures; never emitted as JSONL.
function Write-RetryHint {
    if ($script:LogLevelNum -lt 1 -or $script:Failures.Count -eq 0) {
        return
    }
    if ($script:StrictStopped) {
        Write-HumanLine 'Stopped at the first failure (--strict).'
    }
    if ($script:Retryable.Count -gt 0) {
        # --require cannot name a module that --only leaves out.
        $leftOut = @($script:RequiredModules | Where-Object { $script:Retryable -notcontains $_ })
        $without = if ($leftOut.Count -gt 0) { ' and without --require' } else { '' }
        Write-HumanLine ('Retry just the failures: re-run the same command with --only {0}{1}' -f ($script:Retryable -join ','), $without)
    }
}

function Invoke-SelectedModules {
    $selected = @(Get-SelectedModules)
    $notRun = @()
    $runTime = [System.Diagnostics.Stopwatch]::StartNew()

    foreach ($moduleName in $selected) {
        Write-ModuleStartEvent -ModuleName $moduleName
        Write-ProgressLine (Format-BoundaryStart -ModuleName $moduleName)
        $script:CurrentModule = $moduleName
        $script:ModuleSkipReason = ''
        $script:ModuleLastError = ''
        $script:ModuleLastWarning = ''
        $script:ModuleWarningCount = 0
        $script:ModuleChanged = $null
        $changesBefore = $script:Changes.Count
        $moduleTime = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $before = Get-ModuleInventory -ModuleName $moduleName
        } catch {
            $before = $null
        }
        try {
            $rc = Invoke-Module -ModuleName $moduleName
        } catch {
            # For example, a tool on PATH that Windows cannot start.
            Write-ErrorLine ('{0}: {1}' -f $moduleName, $_.Exception.GetBaseException().Message)
            $rc = 1
        }
        if ($rc -eq 2 -and (Test-ModuleRequired -Name $moduleName)) {
            $reason = if ($script:ModuleSkipReason) { $script:ModuleSkipReason } else { $script:ModuleLastWarning }
            Write-ErrorLine ('{0}: required, but skipped: {1}' -f $moduleName, $reason)
            $rc = 1
        } elseif ($rc -ne 0 -and $rc -ne 2) {
            $script:Retryable.Add($moduleName)
        }
        if ($null -ne $before -and $rc -ne 2) {
            try {
                $after = Get-ModuleInventory -ModuleName $moduleName
                if ($null -ne $after) {
                    Add-InventoryChanges -ModuleName $moduleName -Before $before -After $after
                    $script:ModuleChanged = $script:Changes.Count - $changesBefore
                }
            } catch {
                Write-DebugLine ('{0}: could not list what changed: {1}' -f $moduleName, $_.Exception.Message)
            }
        }
        $script:CurrentModule = 'main'
        $seconds = [int][Math]::Round($moduleTime.Elapsed.TotalSeconds)
        $stopAfterFailure = $false

        switch ($rc) {
            0 {
                $script:Successes.Add($moduleName)
                Add-ModuleResult -ModuleName $moduleName -Status 'OK' -Seconds $seconds
                Write-ModuleEndEvent -ModuleName $moduleName -Status 'ok' -Seconds $seconds
                Write-ProgressLine (Format-BoundaryEnd -ModuleName $moduleName -Status 'OK' -Seconds $seconds)
            }
            2 {
                $script:Skipped.Add($moduleName)
                Add-ModuleResult -ModuleName $moduleName -Status 'SKIP' -Seconds $seconds
                Write-ModuleEndEvent -ModuleName $moduleName -Status 'skip' -Seconds $seconds
                Write-ProgressLine (Format-BoundaryEnd -ModuleName $moduleName -Status 'SKIP' -Seconds $seconds)
            }
            default {
                $script:Failures.Add($moduleName)
                Add-ModuleResult -ModuleName $moduleName -Status 'FAIL' -Seconds $seconds
                Write-ModuleEndEvent -ModuleName $moduleName -Status 'fail' -Seconds $seconds
                Write-ProgressLine (Format-BoundaryEnd -ModuleName $moduleName -Status 'FAIL' -Seconds $seconds)
                if ($script:Strict) {
                    $stopAfterFailure = $true
                    $script:StrictStopped = $true
                }
            }
        }

        if ($stopAfterFailure) {
            $notRun = @($selected | Select-Object -Skip ([array]::IndexOf($selected, $moduleName) + 1))
            break
        }
    }

    # A run whose tools are all missing succeeds, which hides a scheduled job
    # with a bare PATH. With --only, a missing tool is already an error.
    if ($script:OnlyModules.Count -eq 0 -and $script:Skipped.Count -gt 0 -and $script:Successes.Count -eq 0 -and $script:Failures.Count -eq 0) {
        Write-WarnLine ('no module ran: all {0} selected modules were skipped; if this is a scheduled run, check its PATH' -f $script:Skipped.Count)
    }

    $totalSeconds = [int][Math]::Round($runTime.Elapsed.TotalSeconds)
    Write-SummaryEvent -TotalSeconds $totalSeconds
    Write-RunRecap -NotRun $notRun
    Write-ProgressLine (Format-Summary -Ok $script:Successes.Count -Skip $script:Skipped.Count -Fail $script:Failures.Count -TotalSeconds $totalSeconds)

    if ($script:Failures.Count -gt 0) {
        Write-ErrorLine ("Completed in {0}s with failures: {1}" -f $totalSeconds, (($script:Failures | ForEach-Object { $_ }) -join ' '))
        Write-RetryHint
        return 1
    }

    if ($script:DryRun) {
        Write-LogLine 'Dry run finished. Nothing was changed. To apply it, run the same command without --dry-run.'
    } else {
        Write-LogLine ("Done in {0}s." -f $totalSeconds)
    }
    return 0
}

function Invoke-WindowsDoctor {
    $counts = @{ ok = 0; warn = 0; fail = 0 }
    function Add-DoctorCheck {
        param([string]$Check, [string]$Status, [string]$Message)
        $counts[$Status]++
        Write-JsonEvent @{ event = 'doctor_check'; check = $Check; status = $Status; message = $Message }
        if (-not $script:JsonMode) {
            [Console]::Out.WriteLine(('{0,-5} {1,-20} {2}' -f $Status.ToUpperInvariant(), $Check, $Message))
        }
    }

    $bootstrapFiles = @('updates.cmd', 'updates.ps1')
    $missingBootstrap = @($bootstrapFiles | Where-Object { -not (Test-ContainedRegularFile -RootPath $script:InstallRoot -Path (Join-Path $script:InstallRoot $_)) })
    if ($missingBootstrap.Count -eq 0) {
        Add-DoctorCheck 'bootstrap' 'ok' 'bootstrap entrypoints are present'
    } else {
        Add-DoctorCheck 'bootstrap' 'fail' ("missing, redirected, or outside install root: {0}" -f ($missingBootstrap -join ', '))
    }

    $pointerResults = @{}
    foreach ($pointer in @('current.txt', 'previous.txt')) {
        $path = Join-Path $script:InstallRoot $pointer
        if (-not (Test-ContainedRegularFile -RootPath $script:InstallRoot -Path $path)) {
            $status = if ($pointer -eq 'current.txt') { 'fail' } else { 'warn' }
            Add-DoctorCheck $pointer $status 'pointer is missing, redirected, or outside install root'
            continue
        }
        try {
            $version = ([System.IO.File]::ReadAllText($path)).Trim()
            if ([string]::IsNullOrWhiteSpace($version) -and $pointer -eq 'previous.txt') {
                Add-DoctorCheck $pointer 'ok' 'rollback pointer is empty (fresh install)'
                continue
            }
            if ($version -notmatch '^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$') { throw 'pointer is not SemVer' }
            $root = [System.IO.Path]::GetFullPath((Join-Path (Join-Path $script:InstallRoot 'versions') $version))
            $rootItem = Get-Item -LiteralPath $root -Force -ErrorAction Stop
            if (($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'payload root is a reparse point' }
            if (-not (Test-VersionedPayloadManifest -VersionRoot $root -ExpectedVersion $version)) { throw 'payload or manifest is invalid' }
            $pointerResults[$pointer] = $version
            Add-DoctorCheck $pointer 'ok' ("valid payload v{0}" -f $version)
        } catch {
            $status = if ($pointer -eq 'current.txt') { 'fail' } else { 'warn' }
            Add-DoctorCheck $pointer $status $_.Exception.Message
        }
    }

    $receiptPath = Join-Path $script:InstallRoot 'install-source.json'
    try {
        if (-not (Test-ContainedRegularFile -RootPath $script:InstallRoot -Path $receiptPath)) { throw 'receipt is missing, redirected, or outside install root' }
        $receipt = Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json -AsHashtable
        if ($receipt.kind -ne 'standalone' -or $receipt.channel -ne $script:ReleaseChannel -or $receipt.source_repo -ne $script:CanonicalRepo -or $receipt.scope -ne 'user') {
            throw 'receipt does not match the official standalone contract'
        }
        $receiptVersion = [string]$receipt.installed_version
        if ($receiptVersion -notmatch '^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$') { throw 'installed_version is not SemVer' }
        $receiptRoot = Join-Path (Join-Path $script:InstallRoot 'versions') $receiptVersion
        if (-not (Test-VersionedPayloadManifest -VersionRoot $receiptRoot -ExpectedVersion $receiptVersion)) { throw 'receipt-referenced payload is missing or invalid' }
        Add-DoctorCheck 'install-receipt' 'ok' ("official standalone receipt references valid payload v{0}" -f $receiptVersion)
    } catch {
        Add-DoctorCheck 'install-receipt' 'fail' $_.Exception.Message
    }

    $versionsRoot = Join-Path $script:InstallRoot 'versions'
    $staging = @(if (Test-Path -LiteralPath $versionsRoot -PathType Container) { Get-ChildItem -LiteralPath $versionsRoot -Directory -Filter '*.staging' -ErrorAction SilentlyContinue })
    if ($staging.Count -gt 0) {
        Add-DoctorCheck 'staging' 'warn' ("abandoned staging directories: {0}" -f (($staging | ForEach-Object Name) -join ', '))
    } else {
        Add-DoctorCheck 'staging' 'ok' 'no abandoned staging directories'
    }

    try {
        $item = Get-Item -LiteralPath $script:InstallRoot -Force -ErrorAction Stop
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw 'install root is a reparse point' }
        $versionsItem = Get-Item -LiteralPath $versionsRoot -Force -ErrorAction Stop
        if ($versionsItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw 'versions root is a reparse point' }
        foreach ($version in @($pointerResults.Values)) {
            $versionItem = Get-Item -LiteralPath (Join-Path $versionsRoot $version) -Force -ErrorAction Stop
            if ($versionItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw ("payload root v{0} is a reparse point" -f $version) }
        }
        $writeAccess = Get-PathEffectiveWriteAccess -Path $script:InstallRoot
        if ($null -eq $writeAccess) {
            Add-DoctorCheck 'install-root' 'warn' 'paths are accessible and not reparse points; effective write access could not be determined'
        } elseif ($writeAccess) {
            Add-DoctorCheck 'install-root' 'ok' 'paths are accessible, contained, and effectively writable'
        } else {
            Add-DoctorCheck 'install-root' 'fail' 'install root is not effectively writable'
        }
    } catch {
        Add-DoctorCheck 'install-root' 'fail' $_.Exception.Message
    }

    Write-JsonEvent @{ event = 'doctor_summary'; ok = $counts.ok; warn = $counts.warn; fail = $counts.fail }
    if (-not $script:JsonMode) {
        [Console]::Out.WriteLine(('SUMMARY ok={0} warn={1} fail={2}' -f $counts.ok, $counts.warn, $counts.fail))
    }
    if ($counts.fail -gt 0) { return 1 }
    return 0
}

# Let only one run change this user's tools at a time. The lock is a file held
# open without sharing: Windows releases it when the process ends, however it
# ends, and other users cannot reach this folder.
function Enter-RunLock {
    # The run that restarted itself, or a script it started, already holds it.
    $holder = 0
    if ([int]::TryParse([string]$env:UPDATES_RUN_LOCK_PID, [ref]$holder) -and (Get-Process -Id $holder -ErrorAction SilentlyContinue)) {
        return $true
    }
    try {
        $root = Get-SelfUpdateCacheRoot
        $null = [System.IO.Directory]::CreateDirectory($root)
        $script:RunLock = [System.IO.FileStream]::new((Join-Path $root 'run.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    } catch {
        $failure = $_.Exception.GetBaseException()
        # ERROR_SHARING_VIOLATION: another run has the file open.
        if ($failure.HResult -eq 0x80070020) {
            Write-ErrorLine 'another updates run is in progress; try again when it finishes'
            return $false
        }
        Write-DebugLine ('run lock: {0}; continuing without a lock' -f $failure.Message)
        return $true
    }
    $env:UPDATES_RUN_LOCK_PID = [string]$PID
    return $true
}

# A run started inside an open PowerShell session ends without ending the
# process, so release the lock instead of leaving that to Windows.
function Exit-RunLock {
    if ($null -eq $script:RunLock) { return }
    $script:RunLock.Dispose()
    $script:RunLock = $null
    Remove-Item Env:UPDATES_RUN_LOCK_PID -ErrorAction SilentlyContinue
}

function Invoke-UpdatesMain {
    PreScan-NoConfig -CliInput $script:EffectiveCliArgs
    Read-Config
    Parse-Args -CliInput $script:EffectiveCliArgs

    if (Test-Path Env:UPDATES_SELF_UPDATE_REPO) {
        Fail-Usage ("UPDATES_SELF_UPDATE_REPO is no longer supported in v2.0.0; self-update is fixed to {0}" -f $script:CanonicalRepo)
    }

    if ($script:DoctorMode) {
        return (Invoke-WindowsDoctor)
    }
    Ensure-LogFileReady
    Validate-OnlyModulesSupported
    Validate-RequiredModules
    Enter-ConsoleGuard
    try {
        if ($script:CheckMode) {
            return (Invoke-Check)
        }
        if (-not $script:DryRun -and -not (Enter-RunLock)) {
            return 1
        }
        $selfUpdateResult = $null
        try {
            $selfUpdateResult = Invoke-WindowsSelfUpdate -OriginalArgs $script:EffectiveCliArgs
        } catch {
            Write-DebugLine ('self-update: {0}' -f $_.Exception.Message)
            Write-WarnLine 'updates: self-update failed; continuing.'
        }
        if ($selfUpdateResult -and $selfUpdateResult.Relaunched) {
            return [int]$selfUpdateResult.ExitCode
        }

        Write-DebugLine ("log-level: {0}" -f $script:LogLevel)
        Write-LogLine $(if ($script:DryRun) { 'Dry run: showing what would run. Nothing will be changed.' } else { 'Starting updates...' })
        return (Invoke-SelectedModules)
    } finally {
        Exit-RunLock
        Exit-ConsoleGuard
    }
}

if ($MyInvocation.InvocationName -eq '.') {
    return
}

exit (Invoke-UpdatesMain)
