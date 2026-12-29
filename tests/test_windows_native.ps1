param(
    [string]$Filter = '.*',
    [switch]$KeepTemp,
    # Cases to run at once. 0 means UPDATES_TEST_JOBS, or one per CPU; use 1 for debugging.
    [int]$Jobs = 0,
    [switch]$List,
    # Written at the end of a run in which every case passed.
    [string]$DoneFile,
    # Used by the workers, which run this script again for each case.
    [string]$RunCase,
    [int]$RunPart = 0,
    [int]$RunParts = 1
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'helpers/windows_test_lib.ps1')

if (-not $IsWindows) {
    Write-Host 'SKIP: Windows-native tests require Windows.'
    exit 0
}

# Production self-update skips under CI; these fixture tests need the non-CI path.
Remove-Item Env:CI -ErrorAction SilentlyContinue

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$currentReleaseVersion = '2.6.0'
$previousReleaseVersion = '2.4.0'

if ($RunCase) {
    Select-TestCase -Name $RunCase -Part $RunPart -Parts $RunParts
}

# Without a selected case, this only registers the case, which runs later.
function Should-RunTest {
    param(
        [string]$Name,
        [int]$Parts = 1
    )

    if ($RunCase) {
        return $Name -ceq $RunCase
    }
    if ($Name -match $Filter) {
        Register-TestCase -Name $Name -Parts $Parts
    }
    return $false
}

function Invoke-WithTempInstall {
    param(
        [Parameter(Mandatory = $true)]
        [scriptblock]$Body
    )

    $installRoot = New-TestRoot -Prefix 'updates-native-install'
    try {
        & $Body $installRoot
    } finally {
        if (-not $KeepTemp) {
            Remove-TestRoot -Path $installRoot
        }
    }
}

function New-MatchedVersionedPayload {
    param([string]$InstallRoot, [string]$Version)
    $payload = Get-Content -LiteralPath (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot) -Raw
    $payload = [regex]::Replace($payload, '(?m)^\$script:UpdatesVersion\s*=\s*''[^'']+''', ("`$script:UpdatesVersion = '{0}'" -f $Version), 1)
    New-VersionedPayload -InstallRoot $InstallRoot -Version $Version -PayloadContent $payload
}

function New-SelfUpdateFixture {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Root,
        [Parameter(Mandatory = $true)]
        [string]$Version,
        [int]$PayloadBootstrapMin = 1,
        [string]$PayloadPrefix = ''
    )

    $fixtureRoot = Join-Path $Root ('release-fixture-' + [guid]::NewGuid().ToString('N'))
    $assetRoot = Join-Path $fixtureRoot 'windows-root'
    $zipPath = Join-Path $fixtureRoot 'updates-windows.zip'
    $releaseManifestPath = Join-Path $fixtureRoot 'updates-release.json'
    $sumsPath = Join-Path $fixtureRoot 'SHA256SUMS'

    Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $assetRoot -Version $Version -WithReceipt
    Write-Utf8NoBom -Path (Join-Path $assetRoot 'previous.txt') -Content ''
    if ($PayloadBootstrapMin -ne 1) {
        $payloadManifestPath = Join-Path $assetRoot (Join-Path 'versions' (Join-Path $Version 'manifest.json'))
        Write-JsonFile -Path $payloadManifestPath -Data ([ordered]@{
            version       = $Version
            bootstrap_min = $PayloadBootstrapMin
            entry_script  = 'updates-main.ps1'
        })
    }

    if ($PayloadPrefix) {
        # After the param block, which must stay first in the script.
        $payloadPath = Join-Path $assetRoot (Join-Path 'versions' (Join-Path $Version 'updates-main.ps1'))
        $payloadText = [System.IO.File]::ReadAllText($payloadPath)
        Write-Utf8NoBom -Path $payloadPath -Content $payloadText.Replace("Set-StrictMode -Version Latest`n", "Set-StrictMode -Version Latest`n$PayloadPrefix")
    }

    Compress-Archive -Path (Join-Path $assetRoot '*') -DestinationPath $zipPath -Force

    Write-JsonFile -Path $releaseManifestPath -Data ([ordered]@{
        version       = $Version
        source_repo   = 'amanthanvi/updates'
        channel       = 'github-release'
        bootstrap_min = 1
        windows_asset = 'updates-windows.zip'
        unix_asset    = 'updates'
        checksum_asset = 'SHA256SUMS'
    })

    $zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Utf8NoBom -Path $sumsPath -Content ($zipHash + '  updates-windows.zip' + "`n")

    return [pscustomobject]@{
        ZipPath          = $zipPath
        ZipDigest        = 'sha256:' + $zipHash
        ReleaseManifest  = $releaseManifestPath
        ReleaseDigest    = 'sha256:' + ((Get-FileHash -LiteralPath $releaseManifestPath -Algorithm SHA256).Hash.ToLowerInvariant())
        SumsPath         = $sumsPath
        SumsDigest       = 'sha256:' + ((Get-FileHash -LiteralPath $sumsPath -Algorithm SHA256).Hash.ToLowerInvariant())
    }
}

if (Should-RunTest 'install-windows.ps1 creates official standalone layout under LOCALAPPDATA') {
    Invoke-TestCase 'install-windows.ps1 creates official standalone layout under LOCALAPPDATA' {
        Invoke-WithTempInstall {
            param($installRoot)

            $localAppData = Join-Path $installRoot 'localappdata'
            $installerPath = Join-Path $repoRoot 'install-windows.ps1'

            $result = Invoke-ProcessCapture `
                -FilePath (Get-PwshPath) `
                -ArgumentList @(
                    '-NoLogo',
                    '-NoProfile',
                    '-ExecutionPolicy', 'Bypass',
                    '-File', $installerPath,
                    '-SourceRoot', $repoRoot
                ) `
                -WorkingDirectory $repoRoot `
                -Environment @{
                    LOCALAPPDATA = $localAppData
                }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message "install-windows.ps1 should exit 0`n$result.Output"

            $officialRoot = Join-Path $localAppData 'Programs\updates'
            foreach ($path in @(
                (Join-Path $officialRoot 'updates.cmd'),
                (Join-Path $officialRoot 'updates.ps1'),
                (Join-Path $officialRoot 'current.txt'),
                (Join-Path $officialRoot 'previous.txt'),
                (Join-Path $officialRoot 'install-source.json'),
                (Join-Path $officialRoot ("versions\{0}\manifest.json" -f $currentReleaseVersion)),
                (Join-Path $officialRoot ("versions\{0}\updates-main.ps1" -f $currentReleaseVersion))
            )) {
                Assert-FileExists -Path $path -Message 'installer should create expected Windows layout file'
            }

            Assert-Equal -Expected $currentReleaseVersion -Actual ((Get-Content -LiteralPath (Join-Path $officialRoot 'current.txt') -Raw).Trim()) -Message 'current.txt should point at the installed version'
            Assert-Equal -Expected '' -Actual ([System.IO.File]::ReadAllText((Join-Path $officialRoot 'previous.txt'))) -Message 'previous.txt should be present and empty for a fresh install'

            $receipt = Get-Content -LiteralPath (Join-Path $officialRoot 'install-source.json') -Raw | ConvertFrom-Json -AsHashtable
            Assert-Equal -Expected 'standalone' -Actual $receipt.kind -Message 'install receipt should mark a standalone install'
            Assert-Equal -Expected 'github-release' -Actual $receipt.channel -Message 'install receipt should use the GitHub release channel'
            Assert-Equal -Expected 'amanthanvi/updates' -Actual $receipt.source_repo -Message 'install receipt should use the canonical repo'
            Assert-Equal -Expected 'user' -Actual $receipt.scope -Message 'install receipt should use user scope'
            Assert-Equal -Expected $currentReleaseVersion -Actual $receipt.installed_version -Message 'install receipt should record the installed version'

            $manifest = Get-Content -LiteralPath (Join-Path $officialRoot ("versions\{0}\manifest.json" -f $currentReleaseVersion)) -Raw | ConvertFrom-Json -AsHashtable
            Assert-Equal -Expected $currentReleaseVersion -Actual $manifest.version -Message 'payload manifest should record the installed version'
            Assert-Equal -Expected 1 -Actual ([int]$manifest.bootstrap_min) -Message 'payload manifest should require bootstrap schema 1'
            Assert-Equal -Expected 'updates-main.ps1' -Actual $manifest.entry_script -Message 'payload manifest should target updates-main.ps1'

            $versionResult = Invoke-Launcher -InstallRoot $officialRoot -ArgumentList @('--version') -Environment @{
                LOCALAPPDATA = $localAppData
            }
            Assert-Equal -Expected 0 -Actual $versionResult.ExitCode -Message 'installed updates.cmd --version should exit 0'
            Assert-Equal -Expected $currentReleaseVersion -Actual ($versionResult.Stdout.Trim()) -Message 'installed updates.cmd --version should print the payload version'
        }
    }
}

if (Should-RunTest 'install-windows.ps1 verifies optional local ZIP SHA256') {
    Invoke-TestCase 'install-windows.ps1 verifies optional local ZIP SHA256' {
        Invoke-WithTempInstall {
            param($installRoot)
            $fixture = New-SelfUpdateFixture -Root $installRoot -Version $currentReleaseVersion
            $installerPath = Join-Path $repoRoot 'install-windows.ps1'
            $goodHash = (Get-FileHash -LiteralPath $fixture.ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
            $goodRoot = Join-Path $installRoot 'good'
            $good = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', $installerPath, '-InstallRoot', $goodRoot, '-SourceZip', $fixture.ZipPath, '-SourceZipSha256', $goodHash) -WorkingDirectory $repoRoot
            Assert-Equal -Expected 0 -Actual $good.ExitCode -Message "matching local ZIP hash should install`n$($good.Output)"

            $bad = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', $installerPath, '-InstallRoot', (Join-Path $installRoot 'bad'), '-SourceZip', $fixture.ZipPath, '-SourceZipSha256', ('0' * 64)) -WorkingDirectory $repoRoot
            Assert-Equal -Expected 2 -Actual $bad.ExitCode -Message 'mismatched local ZIP hash should be a usage/integrity error'
            Assert-Match -Text $bad.Output -Pattern '(?i)does not match' -Message 'hash mismatch should be explicit'

            $warning = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', $installerPath, '-InstallRoot', (Join-Path $installRoot 'warning'), '-SourceZip', $fixture.ZipPath) -WorkingDirectory $repoRoot
            Assert-Equal -Expected 0 -Actual $warning.ExitCode -Message 'unhashed local ZIP remains supported in v2.1'
            Assert-Match -Text $warning.Output -Pattern '(?i)unauthenticated.*SourceZipSha256' -Message 'unhashed local ZIP should emit a trust warning'
        }
    }
}

if (Should-RunTest 'install-windows.ps1 commit failures preserve prior runnable install' -Parts 4) {
    Invoke-TestCase 'install-windows.ps1 commit failures preserve prior runnable install' {
        Invoke-WithTempInstall {
            param($testRoot)
            $installerPath = Join-Path $repoRoot 'install-windows.ps1'
            $oldSource = Join-Path $testRoot 'old-source'
            $null = New-Item -ItemType Directory -Path $oldSource
            foreach ($name in @('updates.cmd', 'updates.ps1')) { Copy-Item -LiteralPath (Join-Path $repoRoot $name) -Destination (Join-Path $oldSource $name) }
            $oldPayload = Get-Content -LiteralPath (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot) -Raw
            $oldPayload = [regex]::Replace($oldPayload, '(?m)^\$script:UpdatesVersion\s*=\s*''[^'']+''', ("`$script:UpdatesVersion = '{0}'" -f $previousReleaseVersion), 1)
            Write-Utf8NoBom -Path (Join-Path $oldSource 'updates-main.ps1') -Content $oldPayload

            foreach ($step in (Select-CasePart @('payload-staged', 'payload-validated', 'payload-aside', 'updates.cmd-temp', 'updates.cmd', 'updates.ps1-temp', 'updates.ps1', 'receipt-temp', 'receipt', 'previous-temp', 'previous', 'current-temp', 'current'))) {
                $installRoot = Join-Path $testRoot ("install-{0}" -f ($step -replace '\.', '-'))
                $initial = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', $installerPath, '-InstallRoot', $installRoot, '-SourceRoot', $oldSource, '-Version', $previousReleaseVersion) -WorkingDirectory $repoRoot
                Assert-Equal -Expected 0 -Actual $initial.ExitCode -Message ("prior install setup failed for {0}`n{1}" -f $step, $initial.Output)

                $upgrade = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', $installerPath, '-InstallRoot', $installRoot, '-SourceRoot', $repoRoot, '-Version', $currentReleaseVersion) -WorkingDirectory $repoRoot -Environment @{ UPDATES_INSTALL_TESTING = '1'; UPDATES_INSTALL_FAIL_AFTER = $step }
                Assert-True -Condition ($upgrade.ExitCode -ne 0) -Message ("injected {0} failure should fail installer" -f $step)
                Assert-Match -Text $upgrade.Output -Pattern ('injected installer failure after {0}' -f [regex]::Escape($step)) -Message ("failure hook should identify {0}" -f $step)
                $stagingLeftovers = @(Get-ChildItem -LiteralPath (Join-Path $installRoot 'versions') -Directory -Filter '.install-*.staging' -ErrorAction SilentlyContinue)
                Assert-Equal -Expected 0 -Actual $stagingLeftovers.Count -Message ("installer must clean GUID staging roots after {0} failure" -f $step)
                $tempLeftovers = @(Get-ChildItem -LiteralPath $installRoot -File -Filter '.*.tmp' -ErrorAction SilentlyContinue)
                Assert-Equal -Expected 0 -Actual $tempLeftovers.Count -Message ("installer must clean GUID temp files after {0} failure" -f $step)

                $launch = Invoke-Launcher -InstallRoot $installRoot -ArgumentList @('--version')
                Assert-Equal -Expected 0 -Actual $launch.ExitCode -Message ("install must remain runnable after {0} failure`n{1}" -f $step, $launch.Output)
                Assert-True -Condition ($launch.Stdout.Trim() -in @($previousReleaseVersion, $currentReleaseVersion)) -Message ("launcher version must be old or new after {0}" -f $step)
                $receipt = Get-Content -LiteralPath (Join-Path $installRoot 'install-source.json') -Raw | ConvertFrom-Json -AsHashtable
                $receiptVersion = [string]$receipt.installed_version
                $receiptPayload = Join-Path $installRoot (Join-Path 'versions' (Join-Path $receiptVersion 'updates-main.ps1'))
                Assert-FileExists -Path $receiptPayload -Message ("receipt payload missing after {0}" -f $step)
                $embedded = [regex]::Match((Get-Content -LiteralPath $receiptPayload -Raw), '(?m)^\$script:UpdatesVersion\s*=\s*''([^'']+)''').Groups[1].Value
                Assert-Equal -Expected $receiptVersion -Actual $embedded -Message ("receipt payload version mismatch after {0}" -f $step)
            }
        }
    }
}

if (Should-RunTest 'install-windows.ps1 same-version reinstall preserves valid rollback pointer') {
    Invoke-TestCase 'install-windows.ps1 same-version reinstall preserves valid rollback pointer' {
        Invoke-WithTempInstall {
            param($testRoot)
            $installerPath = Join-Path $repoRoot 'install-windows.ps1'
            $installRoot = Join-Path $testRoot 'install'
            $oldSource = Join-Path $testRoot 'old-source'
            $null = New-Item -ItemType Directory -Path $oldSource
            foreach ($name in @('updates.cmd', 'updates.ps1')) { Copy-Item -LiteralPath (Join-Path $repoRoot $name) -Destination (Join-Path $oldSource $name) }
            $oldPayload = Get-Content -LiteralPath (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot) -Raw
            $oldPayload = [regex]::Replace($oldPayload, '(?m)^\$script:UpdatesVersion\s*=\s*''[^'']+''', ("`$script:UpdatesVersion = '{0}'" -f $previousReleaseVersion), 1)
            Write-Utf8NoBom -Path (Join-Path $oldSource 'updates-main.ps1') -Content $oldPayload

            $oldInstall = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', $installerPath, '-InstallRoot', $installRoot, '-SourceRoot', $oldSource, '-Version', $previousReleaseVersion) -WorkingDirectory $repoRoot
            Assert-Equal -Expected 0 -Actual $oldInstall.ExitCode -Message "old install setup should succeed`n$($oldInstall.Output)"
            $upgrade = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', $installerPath, '-InstallRoot', $installRoot, '-SourceRoot', $repoRoot, '-Version', $currentReleaseVersion) -WorkingDirectory $repoRoot
            Assert-Equal -Expected 0 -Actual $upgrade.ExitCode -Message "upgrade should succeed`n$($upgrade.Output)"
            $reinstall = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', $installerPath, '-InstallRoot', $installRoot, '-SourceRoot', $repoRoot, '-Version', $currentReleaseVersion) -WorkingDirectory $repoRoot
            Assert-Equal -Expected 0 -Actual $reinstall.ExitCode -Message "same-version reinstall should succeed`n$($reinstall.Output)"
            Assert-Equal -Expected $previousReleaseVersion -Actual ((Get-Content -LiteralPath (Join-Path $installRoot 'previous.txt') -Raw).Trim()) -Message 'same-version reinstall must preserve the valid rollback pointer'
        }
    }
}

if (Should-RunTest 'install-windows.ps1 names what is wrong with a local ZIP') {
    Invoke-TestCase 'install-windows.ps1 names what is wrong with a local ZIP' {
        Invoke-WithTempInstall {
            param($testRoot)
            $common = @('-NoLogo', '-NoProfile', '-File', (Join-Path $repoRoot 'install-windows.ps1'), '-InstallRoot', (Join-Path $testRoot 'install'), '-SourceZip')
            $missing = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList ($common + @((Join-Path $testRoot 'missing.zip'), '-SourceZipSha256', ('0' * 64))) -WorkingDirectory $repoRoot
            Assert-Equal -Expected 2 -Actual $missing.ExitCode -Message "a missing ZIP should be a usage error`n$($missing.Output)"
            Assert-Match -Text $missing.Output -Pattern 'source zip not found' -Message 'the missing ZIP should be named'

            foreach ($case in @(
                @{ File = 'install-source.json'; Field = 'channel'; Pattern = 'install-source\.json does not match' },
                @{ File = "versions/$currentReleaseVersion/manifest.json"; Field = 'bootstrap_min'; Pattern = 'payload manifest does not match' }
            )) {
                $layout = Join-Path $testRoot $case.Field
                Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $layout -Version $currentReleaseVersion -WithReceipt
                Write-Utf8NoBom -Path (Join-Path $layout 'previous.txt') -Content ''
                $jsonPath = Join-Path $layout $case.File
                $data = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json -AsHashtable
                $data.Remove($case.Field)
                Write-JsonFile -Path $jsonPath -Data $data
                $zipPath = Join-Path $testRoot ($case.Field + '.zip')
                Compress-Archive -Path (Join-Path $layout '*') -DestinationPath $zipPath
                $result = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList ($common + $zipPath) -WorkingDirectory $repoRoot
                Assert-Equal -Expected 2 -Actual $result.ExitCode -Message "a ZIP without $($case.Field) should be refused`n$($result.Output)"
                Assert-Match -Text $result.Output -Pattern $case.Pattern -Message "the file without $($case.Field) should be named"
            }
        }
    }
}

if (Should-RunTest 'install-windows.ps1 follows the current folder of a PowerShell session') {
    Invoke-TestCase 'install-windows.ps1 follows the current folder of a PowerShell session' {
        Invoke-WithTempInstall {
            param($testRoot)
            $folder = Join-Path $testRoot 'session folder'
            $null = New-Item -ItemType Directory -Path $folder
            $fixture = New-SelfUpdateFixture -Root $testRoot -Version $currentReleaseVersion
            Copy-Item -LiteralPath $fixture.ZipPath -Destination (Join-Path $folder 'updates-windows.zip')
            $command = "Set-Location -LiteralPath {0}; & {1} -SourceZip ./updates-windows.zip -InstallRoot ./here" -f (Quote-PowerShellLiteral -Value $folder), (Quote-PowerShellLiteral -Value (Join-Path $repoRoot 'install-windows.ps1'))
            $result = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', $command) -WorkingDirectory $testRoot
            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message "relative paths should install`n$($result.Output)"
            Assert-FileExists -Path (Join-Path $folder 'here/current.txt') -Message 'the install should be below the current folder'
        }
    }
}

if (Should-RunTest 'install-windows.ps1 succeeds when its temp folder cannot be deleted') {
    Invoke-TestCase 'install-windows.ps1 succeeds when its temp folder cannot be deleted' {
        Invoke-WithTempInstall {
            param($testRoot)
            $fixture = New-SelfUpdateFixture -Root $testRoot -Version $currentReleaseVersion
            # Stands in for a virus scanner that still reads a file in that folder.
            $command = @'
function Expand-Archive {
    param([string]$LiteralPath, [string]$DestinationPath, [switch]$Force)
    Microsoft.PowerShell.Archive\Expand-Archive @PSBoundParameters
    $global:held = [System.IO.File]::Open((Join-Path (Split-Path -Parent $DestinationPath) 'held'), 'Create', 'Write', 'None')
}
& __INSTALLER__ -SourceZip __ZIP__ -InstallRoot __ROOT__
'@
            $command = $command.Replace('__INSTALLER__', (Quote-PowerShellLiteral -Value (Join-Path $repoRoot 'install-windows.ps1')))
            $command = $command.Replace('__ZIP__', (Quote-PowerShellLiteral -Value $fixture.ZipPath))
            $command = $command.Replace('__ROOT__', (Quote-PowerShellLiteral -Value (Join-Path $testRoot 'install')))
            $tempFolder = Join-Path $testRoot 'temp'
            $null = New-Item -ItemType Directory -Path $tempFolder
            $result = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', $command) -WorkingDirectory $testRoot -Environment @{ TEMP = $tempFolder; TMP = $tempFolder }
            Assert-Equal -Expected 1 -Actual @(Get-ChildItem -LiteralPath $tempFolder -Recurse -File -Filter 'held').Count -Message "the folder should have stayed behind`n$($result.Output)"
            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message "a finished install should succeed`n$($result.Output)"
        }
    }
}

if (Should-RunTest 'install-windows.ps1 replaces a corrupt existing payload') {
    Invoke-TestCase 'install-windows.ps1 replaces a corrupt existing payload' {
        Invoke-WithTempInstall {
            param($installRoot)
            $installerPath = Join-Path $repoRoot 'install-windows.ps1'
            $initial = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', $installerPath, '-InstallRoot', $installRoot, '-SourceRoot', $repoRoot, '-Version', $currentReleaseVersion) -WorkingDirectory $repoRoot
            Assert-Equal -Expected 0 -Actual $initial.ExitCode -Message "initial install should succeed`n$($initial.Output)"

            $payloadPath = Join-Path $installRoot (Join-Path 'versions' (Join-Path $currentReleaseVersion 'updates-main.ps1'))
            Add-Content -LiteralPath $payloadPath -Value ("`n`$script:UpdatesVersion = '{0}'" -f $currentReleaseVersion)

            $reinstall = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', $installerPath, '-InstallRoot', $installRoot, '-SourceRoot', $repoRoot, '-Version', $currentReleaseVersion) -WorkingDirectory $repoRoot
            Assert-Equal -Expected 0 -Actual $reinstall.ExitCode -Message "reinstall should replace a malformed existing payload`n$($reinstall.Output)"
            $assignments = [regex]::Matches((Get-Content -LiteralPath $payloadPath -Raw), '(?m)^\s*\$script:UpdatesVersion\s*=.*$')
            Assert-Equal -Expected 1 -Actual $assignments.Count -Message 'replacement payload should restore one canonical version assignment'
        }
    }
}

if (Should-RunTest 'install-windows.ps1 replaces a file at the version path') {
    Invoke-TestCase 'install-windows.ps1 replaces a file at the version path' {
        Invoke-WithTempInstall {
            param($installRoot)
            $installerPath = Join-Path $repoRoot 'install-windows.ps1'
            $versionRoot = Join-Path $installRoot (Join-Path 'versions' $currentReleaseVersion)
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $versionRoot) -Force
            Set-Content -LiteralPath $versionRoot -Value 'corrupt'

            $install = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', $installerPath, '-InstallRoot', $installRoot, '-SourceRoot', $repoRoot, '-Version', $currentReleaseVersion) -WorkingDirectory $repoRoot
            Assert-Equal -Expected 0 -Actual $install.ExitCode -Message "install should replace a file at the version path`n$($install.Output)"
            Assert-FileExists -Path (Join-Path $versionRoot 'updates-main.ps1') -Message 'replacement should install the version payload'
        }
    }
}

if (Should-RunTest 'install-windows.ps1 rejects target reparse roots before mutation') {
    Invoke-TestCase 'install-windows.ps1 rejects target reparse roots before mutation' {
        Invoke-WithTempInstall {
            param($testRoot)
            $installerPath = Join-Path $repoRoot 'install-windows.ps1'
            foreach ($seam in @('target-root', 'versions-root', 'target-version')) {
                $caseRoot = Join-Path $testRoot $seam
                $installRoot = Join-Path $caseRoot 'install'
                $outside = Join-Path $caseRoot 'outside'
                $null = New-Item -ItemType Directory -Path $installRoot -Force
                $null = New-Item -ItemType Directory -Path $outside -Force
                $sentinel = Join-Path $outside 'sentinel.txt'
                Write-Utf8NoBom -Path $sentinel -Content 'must-remain-unchanged'

                switch ($seam) {
                    'target-root' {
                        Remove-Item -LiteralPath $installRoot -Recurse -Force
                        $null = New-Item -ItemType Junction -Path $installRoot -Target $outside
                    }
                    'versions-root' {
                        $null = New-Item -ItemType Junction -Path (Join-Path $installRoot 'versions') -Target $outside
                    }
                    'target-version' {
                        $versions = Join-Path $installRoot 'versions'
                        $null = New-Item -ItemType Directory -Path $versions -Force
                        $null = New-Item -ItemType Junction -Path (Join-Path $versions $currentReleaseVersion) -Target $outside
                    }
                }

                $result = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', $installerPath, '-InstallRoot', $installRoot, '-SourceRoot', $repoRoot, '-Version', $currentReleaseVersion) -WorkingDirectory $repoRoot
                Assert-True -Condition ($result.ExitCode -ne 0) -Message ("installer must reject {0} reparse seam" -f $seam)
                Assert-Match -Text $result.Output -Pattern '(?i)reparse-point' -Message ("installer should identify {0} as a reparse point" -f $seam)
                Assert-Equal -Expected 'must-remain-unchanged' -Actual ([System.IO.File]::ReadAllText($sentinel)) -Message ("outside sentinel must remain unchanged for {0}" -f $seam)
                Assert-Equal -Expected 1 -Actual (@(Get-ChildItem -LiteralPath $outside -Force).Count) -Message ("installer must not create files through {0}" -f $seam)
            }
        }
    }
}

if (Should-RunTest 'install-windows.ps1 includes token auth and strict checksum parsing guards') {
    Invoke-TestCase 'install-windows.ps1 includes token auth and strict checksum parsing guards' {
        $source = Get-Content -LiteralPath (Join-Path $repoRoot 'install-windows.ps1') -Raw
        Assert-Match -Text $source -Pattern '\$headers\.Authorization\s*=\s*"Bearer \$\(\$env:GITHUB_TOKEN\)"' -Message 'release metadata and asset requests should use GITHUB_TOKEN bearer auth when configured'
        Assert-Match -Text $source -Pattern "\^\(\[0-9a-fA-F\]\{\{64\}\}\)\\s\+" -Message 'SHA256SUMS parser should require an anchored 64-hex digest before the literal asset name'
        Assert-True -Condition ($source -notmatch '(?i)Write-(?:Host|Output|Verbose|Debug|Information|Warning).*GITHUB_TOKEN') -Message 'installer must not log GITHUB_TOKEN'
    }
}

if (Should-RunTest 'install-windows.ps1 mocked official network validates release trust chain') {
    Invoke-TestCase 'install-windows.ps1 mocked official network validates release trust chain' {
        Invoke-WithTempInstall {
            param($testRoot)
            $installerPath = Join-Path $repoRoot 'install-windows.ps1'

            function New-NetworkFixture {
                param([string]$Name)
                $root = Join-Path $testRoot $Name
                $fixture = New-SelfUpdateFixture -Root $root -Version $currentReleaseVersion
                $null = New-Item -ItemType Directory -Path $root -Force
                Copy-Item -LiteralPath $fixture.ZipPath -Destination (Join-Path $root 'updates-windows.zip') -Force
                Copy-Item -LiteralPath $fixture.ReleaseManifest -Destination (Join-Path $root 'updates-release.json') -Force
                Copy-Item -LiteralPath $fixture.SumsPath -Destination (Join-Path $root 'SHA256SUMS') -Force
                Write-JsonFile -Path (Join-Path $root 'release-metadata.json') -Data ([ordered]@{
                    tag_name = "v$currentReleaseVersion"
                    draft = $false
                    prerelease = $false
                    immutable = $true
                    assets = @(
                        [ordered]@{ name = 'updates-windows.zip'; digest = $fixture.ZipDigest; browser_download_url = 'https://example.invalid/updates-windows.zip' },
                        [ordered]@{ name = 'updates-release.json'; digest = $fixture.ReleaseDigest; browser_download_url = 'https://example.invalid/updates-release.json' },
                        [ordered]@{ name = 'SHA256SUMS'; digest = $fixture.SumsDigest; browser_download_url = 'https://example.invalid/SHA256SUMS' }
                    )
                })
                return $root
            }

            function Invoke-NetworkFixtureInstall {
                param([string]$FixtureRoot, [string]$Name)
                return Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', $installerPath, '-InstallRoot', (Join-Path $testRoot ('install-' + $Name)), '-Version', $currentReleaseVersion) -WorkingDirectory $repoRoot -Environment @{
                    UPDATES_INSTALL_TESTING = '1'
                    UPDATES_INSTALL_RELEASE_FIXTURE_ROOT = $FixtureRoot
                    GITHUB_TOKEN = 'test-token-must-not-appear'
                }
            }

            $validRoot = New-NetworkFixture -Name 'valid'
            $valid = Invoke-NetworkFixtureInstall -FixtureRoot $validRoot -Name 'valid'
            Assert-Equal -Expected 0 -Actual $valid.ExitCode -Message "valid mocked official release should install`n$($valid.Output)"
            Assert-Match -Text $valid.Stderr -Pattern '^WARNING: updates installer test fixture mode bypasses the live canonical GitHub release fetch; verification uses local fixture files\.\r?\n' -Message 'fixture mode must prominently disclose that live canonical release fetch is bypassed'
            Assert-Equal -Expected 'bearer' -Actual ([System.IO.File]::ReadAllText((Join-Path $validRoot 'authorization-kind.txt'))) -Message 'mocked request should receive bearer authorization'
            Assert-True -Condition ($valid.Output -notmatch 'test-token-must-not-appear') -Message 'installer output must not reveal GITHUB_TOKEN'

            $digestRoot = New-NetworkFixture -Name 'digest'
            $digestMetadata = Get-Content -LiteralPath (Join-Path $digestRoot 'release-metadata.json') -Raw | ConvertFrom-Json -AsHashtable
            $digestMetadata.assets[0].digest = 'sha256:' + ('0' * 64)
            Write-JsonFile -Path (Join-Path $digestRoot 'release-metadata.json') -Data $digestMetadata
            Assert-True -Condition ((Invoke-NetworkFixtureInstall -FixtureRoot $digestRoot -Name 'digest').ExitCode -ne 0) -Message 'release asset digest mismatch must fail'

            $sumRoot = New-NetworkFixture -Name 'checksum'
            Write-Utf8NoBom -Path (Join-Path $sumRoot 'SHA256SUMS') -Content (('0' * 64) + '  updates-windows.zip' + "`n")
            $sumMetadata = Get-Content -LiteralPath (Join-Path $sumRoot 'release-metadata.json') -Raw | ConvertFrom-Json -AsHashtable
            $sumMetadata.assets[2].digest = 'sha256:' + ((Get-FileHash -LiteralPath (Join-Path $sumRoot 'SHA256SUMS') -Algorithm SHA256).Hash.ToLowerInvariant())
            Write-JsonFile -Path (Join-Path $sumRoot 'release-metadata.json') -Data $sumMetadata
            Assert-True -Condition ((Invoke-NetworkFixtureInstall -FixtureRoot $sumRoot -Name 'checksum').ExitCode -ne 0) -Message 'SHA256SUMS payload mismatch must fail'

            foreach ($field in @('draft', 'prerelease', 'immutable')) {
                $trustRoot = New-NetworkFixture -Name ('trust-' + $field)
                $metadata = Get-Content -LiteralPath (Join-Path $trustRoot 'release-metadata.json') -Raw | ConvertFrom-Json -AsHashtable
                $metadata[$field] = $field -ne 'immutable'
                Write-JsonFile -Path (Join-Path $trustRoot 'release-metadata.json') -Data $metadata
                Assert-True -Condition ((Invoke-NetworkFixtureInstall -FixtureRoot $trustRoot -Name ('trust-' + $field)).ExitCode -ne 0) -Message ("untrusted {0} release metadata must fail" -f $field)
            }

            $malformedRoot = New-NetworkFixture -Name 'malformed-sums'
            $zipHash = (Get-FileHash -LiteralPath (Join-Path $malformedRoot 'updates-windows.zip') -Algorithm SHA256).Hash.ToLowerInvariant()
            Write-Utf8NoBom -Path (Join-Path $malformedRoot 'SHA256SUMS') -Content ('prefix' + $zipHash + '  updates-windows.zip' + "`n")
            $malformedMetadata = Get-Content -LiteralPath (Join-Path $malformedRoot 'release-metadata.json') -Raw | ConvertFrom-Json -AsHashtable
            $malformedMetadata.assets[2].digest = 'sha256:' + ((Get-FileHash -LiteralPath (Join-Path $malformedRoot 'SHA256SUMS') -Algorithm SHA256).Hash.ToLowerInvariant())
            Write-JsonFile -Path (Join-Path $malformedRoot 'release-metadata.json') -Data $malformedMetadata
            Assert-True -Condition ((Invoke-NetworkFixtureInstall -FixtureRoot $malformedRoot -Name 'malformed-sums').ExitCode -ne 0) -Message 'malformed unanchored SHA256SUMS line must fail'
        }
    }
}

if (Should-RunTest 'updates.cmd invokes sibling bootstrap with pwsh flags and preserves exit code') {
    Invoke-TestCase 'updates.cmd invokes sibling bootstrap with pwsh flags and preserves exit code' {
        Invoke-WithTempInstall {
            param($installRoot)

            Copy-RepoWindowsCmd -RepoRoot $repoRoot -InstallRoot $installRoot
            $wrapperText = Get-Content -LiteralPath (Join-Path $installRoot 'updates.cmd') -Raw
            Assert-Match -Text $wrapperText -Pattern '(?i)\bpwsh(\.exe)?\b' -Message 'updates.cmd should invoke pwsh'
            Assert-Match -Text $wrapperText -Pattern '(?i)-NoLogo' -Message 'updates.cmd should pass -NoLogo'
            Assert-Match -Text $wrapperText -Pattern '(?i)-NoProfile' -Message 'updates.cmd should pass -NoProfile'
            Assert-Match -Text $wrapperText -Pattern '(?i)-ExecutionPolicy\s+Bypass' -Message 'updates.cmd should set ExecutionPolicy Bypass'
            Assert-Match -Text $wrapperText -Pattern '(?i)updates\.ps1' -Message 'updates.cmd should target the sibling updates.ps1 bootstrap'
            Assert-Match -Text $wrapperText -Pattern '(?i)%ERRORLEVEL%' -Message 'updates.cmd should preserve the child exit code'

            $argsLog = Join-Path $installRoot 'pwsh-args.log'
            $quotedArgsLog = Quote-PowerShellLiteral -Value $argsLog
            $bootstrap = @'
[System.IO.File]::WriteAllText(__ARGS_LOG__, ($args -join "`n"))
exit 27
'@ -replace '__ARGS_LOG__', $quotedArgsLog
            Write-Utf8NoBom -Path (Join-Path $installRoot 'updates.ps1') -Content $bootstrap

            $result = Invoke-Launcher -InstallRoot $installRoot -ArgumentList @('--version', '--json')

            Assert-Equal -Expected 27 -Actual $result.ExitCode -Message 'updates.cmd should return the bootstrap exit code unchanged'
            $loggedArgs = Get-Content -LiteralPath $argsLog -Raw
            Assert-Match -Text $loggedArgs -Pattern '(?m)^--version$' -Message 'updates.cmd should forward --version to the bootstrap'
            Assert-Match -Text $loggedArgs -Pattern '(?m)^--json$' -Message 'updates.cmd should forward --json to the bootstrap'
        }
    }
}

if (Should-RunTest 'updates.cmd finds its bootstrap when its name is quoted') {
    Invoke-TestCase 'updates.cmd finds its bootstrap when its name is quoted' {
        Invoke-WithTempInstall {
            param($installRoot)
            Copy-RepoWindowsCmd -RepoRoot $repoRoot -InstallRoot $installRoot
            Write-Utf8NoBom -Path (Join-Path $installRoot 'updates.ps1') -Content 'exit 27'
            $folder = Join-Path $installRoot 'elsewhere'
            Write-Utf8NoBom -Path (Join-Path $folder 'run.cmd') -Content "@`"updates`"`r`n"
            $result = Invoke-CmdScript -ScriptPath (Join-Path $folder 'run.cmd') -WorkingDirectory $folder -Environment @{ PATH = '{0};{1}' -f $installRoot, $env:PATH }
            Assert-Equal -Expected 27 -Actual $result.ExitCode -Message "a quoted name found on PATH should start the sibling bootstrap`n$($result.Output)"
        }
    }
}

if (Should-RunTest 'updates.ps1 launches the current payload from current.txt') {
    Invoke-TestCase 'updates.ps1 launches the current payload from current.txt' {
        Invoke-WithTempInstall {
            param($installRoot)

            Copy-RepoWindowsBootstrap -RepoRoot $repoRoot -InstallRoot $installRoot

            $marker = Join-Path $installRoot 'current-marker.txt'
            $quotedMarker = Quote-PowerShellLiteral -Value $marker
            $payload = @"
Set-StrictMode -Version Latest
[System.IO.File]::WriteAllText($quotedMarker, 'current')
Write-Output 'current-payload'
exit 0
"@

            New-VersionedPayload -InstallRoot $installRoot -Version '2.0.0' -PayloadContent $payload
            Set-VersionPointers -InstallRoot $installRoot -CurrentVersion '2.0.0'

            $result = Invoke-Bootstrap -InstallRoot $installRoot

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'bootstrap should launch the current payload'
            Assert-FileExists -Path $marker -Message 'current payload should run'
            Assert-Equal -Expected 'current' -Actual ((Get-Content -LiteralPath $marker -Raw).Trim()) -Message 'current payload marker mismatch'
            Assert-Match -Text $result.Stdout -Pattern 'current-payload' -Message 'bootstrap should surface payload stdout'
        }
    }
}

if (Should-RunTest 'updates.cmd forwards --version through bootstrap to the real payload') {
    Invoke-TestCase 'updates.cmd forwards --version through bootstrap to the real payload' {
        Invoke-WithTempInstall {
            param($installRoot)

            Copy-RepoWindowsCmd -RepoRoot $repoRoot -InstallRoot $installRoot
            Copy-RepoWindowsBootstrap -RepoRoot $repoRoot -InstallRoot $installRoot
            $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
            New-VersionedPayload -InstallRoot $installRoot -Version $currentReleaseVersion -PayloadPath $payloadSource
            Set-VersionPointers -InstallRoot $installRoot -CurrentVersion $currentReleaseVersion
            $pwshOnlyPath = @(
                (Split-Path -Parent (Get-PwshPath)),
                (Join-Path $env:SystemRoot 'System32')
            ) -join ';'

            $result = Invoke-Launcher -InstallRoot $installRoot -ArgumentList @('--version') -Environment @{
                PATH = $pwshOnlyPath
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'updates.cmd --version should exit 0'
            Assert-Equal -Expected $currentReleaseVersion -Actual ($result.Stdout.Trim()) -Message 'updates.cmd --version should print the payload version'
        }
    }
}

if (Should-RunTest 'updates.ps1 exits 130 on Ctrl+C') {
    Invoke-TestCase 'updates.ps1 exits 130 on Ctrl+C' {
        Invoke-WithTempInstall {
            param($testRoot)

            $installRoot = Join-Path $testRoot 'with a space'
            Copy-RepoWindowsBootstrap -RepoRoot $repoRoot -InstallRoot $installRoot

            $readyPath = Join-Path $installRoot 'ctrl-c-ready.txt'
            $quotedReadyPath = Quote-PowerShellLiteral -Value $readyPath
            $payload = @"
Set-StrictMode -Version Latest
[System.IO.File]::WriteAllText($quotedReadyPath, 'ready')
while (`$true) {
    Start-Sleep -Milliseconds 200
}
"@

            New-VersionedPayload -InstallRoot $installRoot -Version '2.0.0' -PayloadContent $payload
            Set-VersionPointers -InstallRoot $installRoot -CurrentVersion '2.0.0'
            $result = Invoke-WindowsSignalCase -InstallRoot $installRoot -SignalType CtrlC -ReadyPath $readyPath

            Assert-Equal -Expected 0 -Actual $result.helper_exit -Message ('signal helper should succeed for Ctrl+C: {0}' -f $result.message)
            Assert-Equal -Expected 'ok' -Actual $result.status -Message 'Ctrl+C signal helper status mismatch'
            Assert-Equal -Expected 130 -Actual $result.child_exit -Message 'bootstrap should exit 130 on Ctrl+C'
        }
    }
}

if (Should-RunTest 'updates.ps1 exits 130 on Ctrl+Break') {
    Invoke-TestCase 'updates.ps1 exits 130 on Ctrl+Break' {
        Invoke-WithTempInstall {
            param($installRoot)

            Copy-RepoWindowsBootstrap -RepoRoot $repoRoot -InstallRoot $installRoot

            $readyPath = Join-Path $installRoot 'ctrl-break-ready.txt'
            $quotedReadyPath = Quote-PowerShellLiteral -Value $readyPath
            $payload = @"
Set-StrictMode -Version Latest
[System.IO.File]::WriteAllText($quotedReadyPath, 'ready')
while (`$true) {
    Start-Sleep -Milliseconds 200
}
"@

            New-VersionedPayload -InstallRoot $installRoot -Version '2.0.0' -PayloadContent $payload
            Set-VersionPointers -InstallRoot $installRoot -CurrentVersion '2.0.0'
            $result = Invoke-WindowsSignalCase -InstallRoot $installRoot -SignalType CtrlBreak -ReadyPath $readyPath

            Assert-Equal -Expected 0 -Actual $result.helper_exit -Message ('signal helper should succeed for Ctrl+Break: {0}' -f $result.message)
            Assert-Equal -Expected 'ok' -Actual $result.status -Message 'Ctrl+Break signal helper status mismatch'
            Assert-Equal -Expected 130 -Actual $result.child_exit -Message 'bootstrap should exit 130 on Ctrl+Break'
        }
    }
}

if (Should-RunTest 'native payload ends a batch-file tool on Ctrl+C') {
    Invoke-TestCase 'native payload ends a batch-file tool on Ctrl+C' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stubs'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            $readyPath = Join-Path $installRoot 'batch-ready.txt'
            Write-CmdStub -Path (Join-Path $stubDir 'pipx.cmd') -Lines @(
                'if not "%~1"=="upgrade-all" exit /b 0',
                ('echo x>"{0}"' -f $readyPath),
                '%SystemRoot%\System32\ping.exe -n 60 127.0.0.1 >nul',
                ('echo x>"{0}"' -f (Join-Path $installRoot 'continued.txt'))
            )
            # Only the stub may be found, and pwsh for the helper.
            $oldPath = $env:PATH
            try {
                $env:PATH = $stubDir + ';' + (Split-Path -Parent (Get-PwshPath))
                $result = Invoke-WindowsSignalCase -InstallRoot $installRoot -SignalType CtrlC -ReadyPath $readyPath -BootstrapArguments '--only pipx'
            } finally {
                $env:PATH = $oldPath
            }
            Assert-Equal -Expected 'ok' -Actual $result.status -Message ('Ctrl+C should end the run: {0}' -f $result.message)
            Assert-Equal -Expected 130 -Actual $result.child_exit -Message 'the run should exit 130'
            $left = @(Get-CimInstance -ClassName Win32_Process -Filter "Name = 'cmd.exe'" | Where-Object { $_.CommandLine -and $_.CommandLine.Contains($stubDir) })
            Assert-Equal -Expected 0 -Actual $left.Count -Message 'no cmd.exe should wait at a hidden question'
            Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $installRoot 'continued.txt'))) -Message 'the batch file should not carry on'
        }
    }
}

if (Should-RunTest 'native payload ends a batch-file tool when it is killed') {
    Invoke-TestCase 'native payload ends a batch-file tool when it is killed' {
        # PowerShell kills a program whose output it captures on Ctrl+C.
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stubs'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            $readyPath = Join-Path $installRoot 'batch-ready.txt'
            Write-CmdStub -Path (Join-Path $stubDir 'pipx.cmd') -Lines @(
                'if not "%~1"=="upgrade-all" exit /b 0',
                ('echo x>"{0}"' -f $readyPath),
                '%SystemRoot%\System32\ping.exe -n 60 127.0.0.1 >nul'
            )
            $process = Start-BootstrapProcess -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'pipx', '--no-color', '--no-emoji') -Environment @{ PATH = $stubDir; HOME = $installRoot }
            try {
                Wait-ForCondition -Predicate { Test-Path -LiteralPath $readyPath } -TimeoutMs 120000
            } finally {
                $process.Kill()
            }
            $isRunning = { @(Get-CimInstance -ClassName Win32_Process -Filter "Name = 'cmd.exe'" | Where-Object { $_.CommandLine -and $_.CommandLine.Contains($stubDir) }).Count -gt 0 }
            Wait-ForCondition -Predicate { -not (& $isRunning) } -TimeoutMs 5000 -FailureMessage 'the batch file outlived updates'
        }
    }
}

if (Should-RunTest 'updates.ps1 leaves nothing behind in a PowerShell session') {
    Invoke-TestCase 'updates.ps1 leaves nothing behind in a PowerShell session' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stubs'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'pipx.cmd') -Lines @('exit /b 0')
            Write-CmdStub -Path (Join-Path $stubDir 'rustup.cmd') -Lines @('exit /b 0')
            $environment = @{ PATH = $stubDir; HOME = $installRoot; UPDATES_RUN_LOCK_PID = $null }
            $run = "-NoProfile -File '{0}' --no-self-update --only pipx --no-color --no-emoji" -f (Join-Path $installRoot 'updates.ps1')
            $payload = Join-Path $installRoot (Join-Path 'versions' (Join-Path $currentReleaseVersion 'updates-main.ps1'))
            # The payload alone, because older bootstraps start it in the session.
            $script = @(
                "& '$(Join-Path $installRoot 'updates.ps1')' --no-self-update --only pipx --no-color -- | Out-Null",
                '"usage=$LASTEXITCODE"',
                "& '$(Join-Path $installRoot 'updates.ps1')' --dry-run --only pipx,rustup --no-color | Select-String 'START' -NoEmphasis",
                '"list=$LASTEXITCODE"',
                "& '$payload' -CliArgs @('--no-self-update', '--only', 'pipx', '--no-color', '--no-emoji')",
                '"first=$LASTEXITCODE lock=$env:UPDATES_RUN_LOCK_PID own=$env:UPDATES_OWN_PROCESS"',
                '$env:UPDATES_RUN_LOCK_PID = $null',
                "& '$(Get-PwshPath)' $run",
                '"second=$LASTEXITCODE types=$(@(''UpdatesBootstrapConsoleSignals'' -as [type]).Where({ $_ }).Count)"'
            ) -join '; '
            $result = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-Command', $script) -WorkingDirectory $installRoot -Environment $environment
            Assert-Match -Text $result.Stdout -Pattern '(?m)^usage=0\r?$' -Message "a run from a session should work`n$($result.Output)"
            Assert-Match -Text $result.Stdout -Pattern '(?ms)^==> pipx START.*^==> rustup START.*^list=0\r?$' -Message "a list typed without quotes should work`n$($result.Output)"
            Assert-Match -Text $result.Stdout -Pattern '(?m)^first=0 lock= own=\r?$' -Message "the session should not keep the lock`n$($result.Output)"
            Assert-Match -Text $result.Stdout -Pattern '(?m)^second=0 types=0\r?$' -Message "another run should start, and no Ctrl+C handler should remain`n$($result.Output)"
        }
    }
}

if (Should-RunTest 'Install-RepoWindowsRuntime removes stale receipt when omitted') {
    Invoke-TestCase 'Install-RepoWindowsRuntime removes stale receipt when omitted' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -WithReceipt
            $receiptPath = Join-Path $installRoot 'install-source.json'
            Assert-FileExists -Path $receiptPath -Message 'helper should write a receipt when requested'

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            if (Test-Path -LiteralPath $receiptPath -PathType Leaf) {
                throw "expected Install-RepoWindowsRuntime without -WithReceipt to remove stale install-source.json at $receiptPath"
            }
        }
    }
}

if (Should-RunTest 'native payload errors when --only selects an unsupported Windows module') {
    Invoke-TestCase 'native payload errors when --only selects an unsupported Windows module' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'brew', '--no-color', '--no-emoji')

            Assert-Equal -Expected 2 -Actual $result.ExitCode -Message '--only brew should be rejected on native Windows'
            Assert-Match -Text $result.Output -Pattern '(?i)brew: module is not supported on this platform' -Message 'unsupported module error should be explicit'
        }
    }
}

if (Should-RunTest 'native payload errors when --only selects a missing Windows dependency') {
    Invoke-TestCase 'native payload errors when --only selects a missing Windows dependency' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $emptyPath = Join-Path $installRoot 'empty-path'
            $null = New-Item -ItemType Directory -Path $emptyPath -Force

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'winget', '--no-color', '--no-emoji') -Environment @{
                PATH        = $emptyPath
                HOME        = $installRoot
                USERPROFILE = $installRoot
            }

            Assert-Equal -Expected 1 -Actual $result.ExitCode -Message '--only winget should fail when winget is missing'
            Assert-Match -Text $result.Output -Pattern '(?i)winget: winget not found' -Message 'missing winget dependency should be explicit in --only mode'
        }
    }
}

if (Should-RunTest 'native payload --full overrides config skips for supported Windows modules') {
    Invoke-TestCase 'native payload --full overrides config skips for supported Windows modules' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'winget.cmd') -Lines @()
            Write-Utf8NoBom -Path (Join-Path $installRoot '.updatesrc') -Content "SKIP_MODULES=winget`n"

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--dry-run',
                '--full',
                '--skip', 'node,bun,python,uv,pipx,rustup,go',
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message '--full should still succeed on native Windows'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*winget(\.cmd)? upgrade --all --silent --accept-source-agreements --accept-package-agreements' -Message '--full should override config SKIP_MODULES for supported Windows modules'
        }
    }
}

if (Should-RunTest 'native payload dry-run covers winget, node fallback, bun, python, uv, pipx, rustup, and go') {
    Invoke-TestCase 'native payload dry-run covers winget, node fallback, bun, python, uv, pipx, rustup, and go' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'winget.cmd') -Lines @()
            Write-CmdStub -Path (Join-Path $stubDir 'npx.cmd') -Lines @()
            Write-CmdStub -Path (Join-Path $stubDir 'npm.cmd') -Lines @()
            Write-CmdStub -Path (Join-Path $stubDir 'bun.cmd') -Lines @()
            Write-CmdStub -Path (Join-Path $stubDir 'py.cmd') -Lines @(
                'if "%~1"=="-3" shift',
                'if "%~1"=="-c" exit /b 0',
                'if "%~1"=="-m" if "%~2"=="pip" if "%~3"=="--version" echo pip 25.0 from py-stub'
            )
            Write-CmdStub -Path (Join-Path $stubDir 'uv.cmd') -Lines @()
            Write-CmdStub -Path (Join-Path $stubDir 'pipx.cmd') -Lines @()
            Write-CmdStub -Path (Join-Path $stubDir 'rustup.cmd') -Lines @()
            Write-CmdStub -Path (Join-Path $stubDir 'go.cmd') -Lines @()
            Write-Utf8NoBom -Path (Join-Path $installRoot '.updatesrc') -Content "GO_BINARIES=example.com/cmd/foo example.com/cmd/bar@v1.2.3`n"

            $envMap = @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
            }

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--dry-run',
                '--only', 'winget,node,bun,python,uv,pipx,rustup,go',
                '--no-color',
                '--no-emoji'
            ) -Environment $envMap

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'dry-run module coverage should succeed'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*winget(\.cmd)? upgrade --all --silent --accept-source-agreements --accept-package-agreements' -Message 'winget dry-run command mismatch'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: npx --yes npm-check-updates -g --enginesNode --jsonUpgraded --packageManager npm' -Message 'node should fall back to engine-aware npx when ncu is absent'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*npm(\.cmd)? install -g -- <packages\.\.\.>' -Message 'node dry-run install command mismatch'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*bun(\.cmd)? update -g' -Message 'bun dry-run command mismatch'
            Assert-Match -Text $result.Output -Pattern '(?i)bun: skipping bun upgrade because Bun does not appear to be standalone-installed\.' -Message 'bun standalone skip should be explicit'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*py(\.cmd)? -3 -m pip --disable-pip-version-check list --outdated --format=json' -Message 'python should resolve py -3 first on Windows'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*py(\.cmd)? -3 -m pip --disable-pip-version-check install -U <package>' -Message 'python dry-run install command mismatch'
            Assert-Match -Text $result.Output -Pattern '(?i)uv: skipping uv self update because uv does not appear to be standalone-installed\.' -Message 'uv standalone skip should be explicit'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*uv(\.cmd)? tool upgrade --all' -Message 'uv tool upgrade dry-run command mismatch'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*pipx(\.cmd)? upgrade-all' -Message 'pipx dry-run command mismatch'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*rustup(\.cmd)? update' -Message 'rustup dry-run command mismatch'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*go(\.cmd)? install example\.com/cmd/foo@latest' -Message 'go should default missing versions to @latest'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*go(\.cmd)? install example\.com/cmd/bar@v1\.2\.3' -Message 'go should preserve explicit versions'
        }
    }
}

if (Should-RunTest 'native payload falls back from incapable ncu to engine-aware npx') {
    Invoke-TestCase 'native payload falls back from incapable ncu to engine-aware npx' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'ncu.cmd') -Lines @(
                'echo ncu %*>>"%NODE_MARKER%"',
                'if "%~1"=="--help" (echo legacy ncu help & exit /b 0)',
                'echo incapable ncu query should not run 1>&2',
                'exit /b 1'
            )
            # npm writes this next to ncu.cmd; it cannot be started as a process.
            Write-Utf8NoBom -Path (Join-Path $stubDir 'ncu.ps1') -Content 'exit 1'
            Write-CmdStub -Path (Join-Path $stubDir 'npx.cmd') -Lines @(
                'echo npx %*>>"%NODE_MARKER%"',
                'echo {"example-cli":"2.0.0"}'
            )
            Write-CmdStub -Path (Join-Path $stubDir 'npm.cmd') -Lines @(
                'echo npm %*>>"%NODE_MARKER%"'
            )

            $markerPath = Join-Path $installRoot 'node-marker.txt'
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--only', 'node',
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
                NODE_MARKER = $markerPath
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'node should fall back from incapable ncu to npx'
            $marker = Get-Content -LiteralPath $markerPath -Raw
            Assert-Match -Text $marker -Pattern '(?im)^ncu --help enginesNode\r?$' -Message 'node should probe direct ncu capability'
            Assert-NotMatch -Text $marker -Pattern '(?im)^ncu -g ' -Message 'incapable direct ncu should not query upgrades'
            Assert-Match -Text $marker -Pattern '(?im)^npx --yes npm-check-updates -g --enginesNode --jsonUpgraded --packageManager npm\r?$' -Message 'npx fallback should filter by active Node engine'
        }
    }
}

if (Should-RunTest 'native payload isolates npm packages and does not retry EBADENGINE') {
    Invoke-TestCase 'native payload isolates npm packages and does not retry EBADENGINE' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'npx.cmd') -Lines @(
                'echo {"npm":"12.0.1","example-cli":"2.0.0","linked":"9.0.0"}'
            )
            Write-CmdStub -Path (Join-Path $stubDir 'npm.cmd') -Lines @(
                'echo npm %*>>"%NODE_MARKER%"',
                'echo %* | "%SystemRoot%\System32\findstr.exe" /C:"--link" >nul',
                'if not errorlevel 1 (echo C:\npm\node_modules\linked:linked@1.0.0:C:\src\linked& exit /b 0)',
                'echo %* | "%SystemRoot%\System32\findstr.exe" /C:"--dry-run" >nul',
                'if not errorlevel 1 exit /b 0',
                'echo %* | "%SystemRoot%\System32\findstr.exe" /C:"npm@12.0.1" >nul',
                'if not errorlevel 1 (',
                '  echo npm error code EBADENGINE 1>&2',
                '  exit /b 0',
                ')',
                'echo %* | "%SystemRoot%\System32\findstr.exe" /C:"example-cli@2.0.0" >nul',
                'if not errorlevel 1 exit /b 0',
                'exit /b 1'
            )

            $markerPath = Join-Path $installRoot 'node-marker.txt'
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--only', 'node',
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
                NODE_MARKER = $markerPath
            }

            Assert-Equal -Expected 1 -Actual $result.ExitCode -Message 'one incompatible package should fail the node module'
            $marker = Get-Content -LiteralPath $markerPath -Raw
            Assert-Match -Text $marker -Pattern '(?im)^npm install -g -- npm@12\.0\.1\r?$' -Message 'incompatible package should be attempted once'
            Assert-Match -Text $marker -Pattern '(?im)^npm install -g -- example-cli@2\.0\.0\r?$' -Message 'later compatible package should still be attempted'
            Assert-NotMatch -Text $marker -Pattern '(?im)^npm install .*linked@' -Message 'a package that npm link ties to a checkout should be left alone'
            Assert-Equal -Expected 1 -Actual ([regex]::Matches($marker, '(?im)^npm install -g -- npm@12\.0\.1\r?$').Count) -Message 'EBADENGINE must not retry'
            Assert-Match -Text $result.Output -Pattern 'npm@12\.0\.1 is incompatible with the active Node runtime' -Message 'engine failure should be actionable'
        }
    }
}

if (Should-RunTest 'native payload rejects an engine-incompatible candidate returned by ncu') {
    Invoke-TestCase 'native payload rejects an engine-incompatible candidate returned by ncu' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'npx.cmd') -Lines @(
                'echo {"npm":"12.0.1","example-cli":"2.0.0"}'
            )
            Write-CmdStub -Path (Join-Path $stubDir 'npm.cmd') -Lines @(
                'echo npm %*>>"%NODE_MARKER%"',
                'echo %* | "%SystemRoot%\System32\findstr.exe" /C:"--dry-run" >nul',
                'if not errorlevel 1 if not "%NPM_CONFIG_FORCE%"=="false" exit /b 1',
                'if not errorlevel 1 if not "%NPM_CONFIG_ENGINE_STRICT%"=="true" exit /b 1',
                'if not errorlevel 1 if not "%NPM_CONFIG_LOGLEVEL%"=="error" exit /b 1',
                'if errorlevel 1 if defined NPM_CONFIG_FORCE exit /b 1',
                'if errorlevel 1 if defined NPM_CONFIG_ENGINE_STRICT exit /b 1',
                'if errorlevel 1 if defined NPM_CONFIG_LOGLEVEL exit /b 1',
                'echo %* | "%SystemRoot%\System32\findstr.exe" /C:"--dry-run --ignore-scripts --engine-strict --loglevel=error -- npm@12.0.1" >nul',
                'if not errorlevel 1 (',
                '  echo npm error code EBADENGINE 1>&2',
                '  exit /b 1',
                ')',
                'echo %* | "%SystemRoot%\System32\findstr.exe" /C:"npm@12.0.1" >nul',
                'if not errorlevel 1 (',
                '  echo Engine-incompatible npm candidate must be rejected before install 1>&2',
                '  exit /b 1',
                ')',
                'exit /b 0'
            )
            Write-Utf8NoBom -Path (Join-Path $installRoot '.updatesrc') -Content "NODE_NPM_INSTALL_FLAGS=--registry=https://registry.example.invalid --force false -f=true -fg --silent`n"

            $markerPath = Join-Path $installRoot 'node-marker.txt'
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--only', 'node',
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
                NODE_MARKER = $markerPath
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'engine-incompatible ncu candidate should warn and skip'
            $marker = Get-Content -LiteralPath $markerPath -Raw
            Assert-Match -Text $marker -Pattern '(?im)^npm install -g --registry=https://registry\.example\.invalid --dry-run --ignore-scripts --engine-strict --loglevel=error -- npm@12\.0\.1\r?$' -Message 'candidate should receive a diagnostic engine-strict preflight without force'
            Assert-Equal -Expected 1 -Actual ([regex]::Matches($marker, '(?im)^npm .*npm@12\.0\.1\r?$').Count) -Message 'engine-incompatible candidate should only receive the preflight'
            Assert-Match -Text $marker -Pattern '(?im)^npm install -g --registry=https://registry\.example\.invalid --force false -f=true -fg --silent -- example-cli@2\.0\.0\r?$' -Message 'later compatible package should retain configured install flags'
            Assert-Match -Text $result.Output -Pattern 'skipping npm@12\.0\.1 because it is incompatible with the active Node runtime' -Message 'engine skip should be actionable'
        }
    }
}

if (Should-RunTest 'NODE_NPM_INSTALL_FLAGS appears in node dry-run output') {
    Invoke-TestCase 'NODE_NPM_INSTALL_FLAGS appears in node dry-run output' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'npx.cmd') -Lines @()
            Write-CmdStub -Path (Join-Path $stubDir 'npm.cmd') -Lines @()
            Write-Utf8NoBom -Path (Join-Path $installRoot '.updatesrc') -Content "NODE_NPM_INSTALL_FLAGS=--legacy-peer-deps`n"

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--dry-run',
                '--only', 'node',
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'NODE_NPM_INSTALL_FLAGS dry-run should succeed'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*npm(\.cmd)? install -g --legacy-peer-deps -- <packages\.\.\.>' -Message 'node dry-run should include NODE_NPM_INSTALL_FLAGS'
        }
    }
}

if (Should-RunTest 'native payload node retries npm ERESOLVE with legacy peer deps') {
    Invoke-TestCase 'native payload node retries npm ERESOLVE with legacy peer deps' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'npx.cmd') -Lines @(
                'echo {"@tarquinen/opencode-dcp":"3.1.13"}'
            )
            Write-CmdStub -Path (Join-Path $stubDir 'npm.cmd') -Lines @(
                'echo npm %*>>"%NODE_MARKER%"',
                'echo %* | "%SystemRoot%\System32\findstr.exe" /C:"--legacy-peer-deps" >nul',
                'if not errorlevel 1 exit /b 0',
                'echo %* | "%SystemRoot%\System32\findstr.exe" /C:"@tarquinen/opencode-dcp@3.1.13" >nul',
                'if not errorlevel 1 (',
                '  echo npm error code ERESOLVE 1>&2',
                '  exit /b 1',
                ')'
            )

            $markerPath = Join-Path $installRoot 'node-marker.txt'
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--only', 'node',
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
                NODE_MARKER = $markerPath
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'node ERESOLVE retry should succeed'
            $marker = Get-Content -LiteralPath $markerPath -Raw
            Assert-Match -Text $marker -Pattern '(?im)^npm install -g -- @tarquinen/opencode-dcp@3\.1\.13\r?$' -Message 'node should first try strict npm install'
            Assert-Match -Text $marker -Pattern '(?im)^npm install -g --legacy-peer-deps -- @tarquinen/opencode-dcp@3\.1\.13\r?$' -Message 'node should retry with legacy peer deps'
            Assert-NotMatch -Text $result.Output -Pattern 'npm error code ERESOLVE' -Message 'successful ERESOLVE retry should suppress first-pass npm error details'
            Assert-Match -Text $result.Output -Pattern 'retrying with --legacy-peer-deps' -Message 'retry warning should be visible'
        }
    }
}

if (Should-RunTest 'native payload node retry dedupes NODE_NPM_INSTALL_FLAGS legacy peer deps') {
    Invoke-TestCase 'native payload node retry dedupes NODE_NPM_INSTALL_FLAGS legacy peer deps' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'npx.cmd') -Lines @(
                'echo {"@tarquinen/opencode-dcp":"3.1.13"}'
            )
            Write-CmdStub -Path (Join-Path $stubDir 'npm.cmd') -Lines @(
                'echo npm %*>>"%NODE_MARKER%"',
                'echo %* | "%SystemRoot%\System32\findstr.exe" /C:"--strict-peer-deps --legacy-peer-deps -- @tarquinen/opencode-dcp@3.1.13" >nul',
                'if not errorlevel 1 exit /b 0',
                'echo %* | "%SystemRoot%\System32\findstr.exe" /C:"@tarquinen/opencode-dcp@3.1.13" >nul',
                'if not errorlevel 1 (',
                '  echo npm error code ERESOLVE 1>&2',
                '  exit /b 1',
                ')'
            )
            Write-Utf8NoBom -Path (Join-Path $installRoot '.updatesrc') -Content "NODE_NPM_INSTALL_FLAGS=--legacy-peer-deps --strict-peer-deps`n"

            $markerPath = Join-Path $installRoot 'node-marker.txt'
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--only', 'node',
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
                NODE_MARKER = $markerPath
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'node ERESOLVE retry should succeed'
            $marker = Get-Content -LiteralPath $markerPath -Raw
            Assert-Match -Text $marker -Pattern '(?im)^npm install -g --legacy-peer-deps --strict-peer-deps -- @tarquinen/opencode-dcp@3\.1\.13\r?$' -Message 'node should first include configured npm flags'
            Assert-Match -Text $marker -Pattern '(?im)^npm install -g --strict-peer-deps --legacy-peer-deps -- @tarquinen/opencode-dcp@3\.1\.13\r?$' -Message 'node retry should dedupe and force legacy peer deps last'
            $retryLine = [regex]::Match($marker, '(?im)^npm install -g --strict-peer-deps --legacy-peer-deps -- @tarquinen/opencode-dcp@3\.1\.13\r?$').Value
            Assert-Equal -Expected 1 -Actual ([regex]::Matches($retryLine, '--legacy-peer-deps').Count) -Message 'retry should include --legacy-peer-deps exactly once'
        }
    }
}

if (Should-RunTest 'native payload node reruns npm with allow-scripts when npm requests approval') {
    Invoke-TestCase 'native payload node reruns npm with allow-scripts when npm requests approval' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'npx.cmd') -Lines @(
                'echo {"opencode-ai":"1.17.8"}'
            )
            Write-CmdStub -Path (Join-Path $stubDir 'npm.cmd') -Lines @(
                'echo npm %*>>"%NODE_MARKER%"',
                'echo %* | "%SystemRoot%\System32\findstr.exe" /C:"--allow-scripts=opencode-ai,koffi" >nul',
                'if not errorlevel 1 exit /b 0',
                'echo npm warn allow-scripts approve with --allow-scripts=opencode-ai,koffi 1>&2'
            )

            $markerPath = Join-Path $installRoot 'node-marker.txt'
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--only', 'node',
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
                NODE_MARKER = $markerPath
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'node allow-scripts retry should succeed'
            $marker = Get-Content -LiteralPath $markerPath -Raw
            Assert-Match -Text $marker -Pattern '(?im)^npm install -g -- opencode-ai@1\.17\.8\r?$' -Message 'node should first try strict npm install'
            Assert-Match -Text $marker -Pattern '(?im)^npm install -g --allow-scripts=opencode-ai,koffi -- opencode-ai@1\.17\.8\r?$' -Message 'node should retry with npm-provided allow-scripts list'
            Assert-NotMatch -Text $result.Output -Pattern 'npm warn allow-scripts approve' -Message 'successful allow-scripts retry should suppress first-pass npm warning details'
            Assert-Match -Text $result.Output -Pattern 'retrying once with npm-provided allow-scripts list' -Message 'allow-scripts retry warning should be visible'
        }
    }
}

if (Should-RunTest 'native payload node keeps a successful install after allow-scripts retry exhaustion') {
    Invoke-TestCase 'native payload node keeps a successful install after allow-scripts retry exhaustion' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'npx.cmd') -Lines @(
                'echo {"opencode-ai":"1.17.8"}'
            )
            Write-CmdStub -Path (Join-Path $stubDir 'npm.cmd') -Lines @(
                'echo npm %*>>"%NODE_MARKER%"',
                'echo npm warn allow-scripts approve with --allow-scripts=opencode-ai,koffi 1>&2'
            )

            $markerPath = Join-Path $installRoot 'node-marker.txt'
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--only', 'node',
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
                NODE_MARKER = $markerPath
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'successful npm install should remain successful after the bounded allow-scripts retry'
            $marker = Get-Content -LiteralPath $markerPath -Raw
            Assert-Equal -Expected 2 -Actual ([regex]::Matches($marker, '(?im)^npm install -g (?!.*--dry-run).*$').Count) -Message 'node should attempt one allow-scripts retry and stop'
            Assert-Match -Text $marker -Pattern '(?im)^npm install -g --allow-scripts=opencode-ai,koffi -- opencode-ai@1\.17\.8\r?$' -Message 'node should preserve the npm-provided allow-scripts argument'
            Assert-Match -Text $result.Output -Pattern 'npm install completed for opencode-ai@1\.17\.8, but npm still reports install scripts needing approval after retry' -Message 'retry exhaustion should remain visible as a warning'
            Assert-Match -Text $result.Output -Pattern 'npm warn allow-scripts approve with --allow-scripts=opencode-ai,koffi' -Message 'final npm diagnostics should remain visible'
        }
    }
}

if (Should-RunTest 'native payload node surfaces unparseable allow-scripts warnings without retrying') {
    Invoke-TestCase 'native payload node surfaces unparseable allow-scripts warnings without retrying' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'npx.cmd') -Lines @(
                'echo {"opencode-ai":"1.17.8"}'
            )
            Write-CmdStub -Path (Join-Path $stubDir 'npm.cmd') -Lines @(
                'echo npm %*>>"%NODE_MARKER%"',
                'echo npm warn allow-scripts install scripts need approval 1>&2'
            )

            $markerPath = Join-Path $installRoot 'node-marker.txt'
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--only', 'node',
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
                NODE_MARKER = $markerPath
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'node should not fail on unparseable allow-scripts warning'
            $marker = Get-Content -LiteralPath $markerPath -Raw
            Assert-Match -Text $marker -Pattern '(?im)^npm install -g -- opencode-ai@1\.17\.8\r?$' -Message 'node should run the strict npm install'
            Assert-NotMatch -Text $marker -Pattern '(?im)^npm install -g --allow-scripts=' -Message 'node should not guess an allow-scripts retry'
            Assert-Match -Text $result.Output -Pattern 'no allow-scripts list could be parsed' -Message 'unparseable warning should produce a fallback warning'
            Assert-Match -Text $result.Output -Pattern 'npm warn allow-scripts install scripts need approval' -Message 'unparseable npm warning should remain visible'
        }
    }
}

if (Should-RunTest 'native payload uses --user for externally managed Python environments') {
    Invoke-TestCase 'native payload uses --user for externally managed Python environments' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'py.cmd') -Lines @(
                'if "%~1"=="-3" shift',
                'if "%~1"=="-c" (echo 1 & exit /b 0)',
                'if "%~1"=="-m" if "%~2"=="pip" if "%~3"=="--version" echo pip 25.0 from py-stub',
                'if "%~1"=="-m" if "%~3"=="install" if "%~4"=="--help" echo --break-system-packages'
            )

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--dry-run',
                '--only', 'python',
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'externally managed Python dry-run should still succeed'
            Assert-Match -Text $result.Output -Pattern 'python: another package manager controls this Python, so only packages installed with pip install --user are upgraded\.' -Message 'PEP 668 detection should be explicit'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*py(\.cmd)? -3 -m pip --disable-pip-version-check list --outdated --format=json --exclude-editable --user' -Message 'externally managed Python should query user-site packages'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*py(\.cmd)? -3 -m pip --disable-pip-version-check install -U --user --break-system-packages <package>' -Message 'externally managed Python should install into the user site, which pip refuses without the second flag'
        }
    }
}

if (Should-RunTest 'native payload strict mode stops after the first module failure') {
    Invoke-TestCase 'native payload strict mode stops after the first module failure' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'winget.cmd') -Lines @(
                'echo winget-failed 1>&2',
                'exit /b 1'
            )
            Write-CmdStub -Path (Join-Path $stubDir 'npx.cmd') -Lines @(
                'echo npx-ran>>"%STRICT_MARKER%"',
                'echo {}'
            )
            Write-CmdStub -Path (Join-Path $stubDir 'npm.cmd') -Lines @(
                'echo npm-ran>>"%STRICT_MARKER%"'
            )

            $markerPath = Join-Path $installRoot 'strict-marker.txt'
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--strict',
                '--only', 'winget,node',
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH          = $stubDir
                HOME          = $installRoot
                USERPROFILE   = $installRoot
                STRICT_MARKER = $markerPath
            }

            Assert-Equal -Expected 1 -Actual $result.ExitCode -Message '--strict should return a failing exit code after the first module failure'
            if (Test-Path -LiteralPath $markerPath) {
                throw "--strict should stop before the next module runs.`nMarker contents:`n$(Get-Content -LiteralPath $markerPath -Raw)"
            }
            Assert-Match -Text $result.Output -Pattern '(?i)winget: upgrade failed' -Message 'strict-mode failure should surface the failing module'
        }
    }
}

if (Should-RunTest 'native payload treats empty Bun globals as up to date') {
    Invoke-TestCase 'native payload treats empty Bun globals as up to date' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'bun.cmd') -Lines @(
                'echo %BUN_STUB_ERROR% 1>&2',
                'exit /b 1'
            )
            # npm writes this next to bun.cmd; it cannot be started as a process.
            Write-Utf8NoBom -Path (Join-Path $stubDir 'bun.ps1') -Content 'exit 1'
            $environment = @{
                PATH           = $stubDir
                HOME           = $installRoot
                USERPROFILE    = $installRoot
                BUN_STUB_ERROR = 'No package.json, so nothing to update'
            }

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'bun', '--no-color', '--no-emoji') -Environment $environment
            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'an empty Bun global install should not fail the bun module'
            Assert-Match -Text $result.Stdout -Pattern 'bun: no Bun global packages installed; nothing to update' -Message 'empty Bun globals should be reported as up to date'
            Assert-Match -Text $result.Stdout -Pattern '==> bun END \(OK\)' -Message 'empty Bun globals should end OK'

            $environment.BUN_STUB_ERROR = 'error: registry unreachable'
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'bun', '--no-color', '--no-emoji') -Environment $environment
            Assert-Equal -Expected 1 -Actual $result.ExitCode -Message 'other bun update errors should still fail'
            Assert-Match -Text $result.Stderr -Pattern '(?m)^ERROR: bun: global upgrade failed: error: registry unreachable\r?$' -Message 'other bun update errors should give the reason, on stderr'
        }
    }
}

if (Should-RunTest 'native Bun module knows the folder in BUN_INSTALL') {
    Invoke-TestCase 'native Bun module knows the folder in BUN_INSTALL' {
        $savedBunInstall = $env:BUN_INSTALL
        try {
            & {
                . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                $env:BUN_INSTALL = 'D:\tools\bun'
                foreach ($path in @('D:\Tools\bun\bin\bun.exe', "$(Get-HomeDir)\.bun\bin\bun.exe")) {
                    Assert-True -Condition (Test-BunStandaloneInstall -BunPath $path) -Message "Bun's installer owns $path"
                }
                Assert-True -Condition (-not (Test-BunStandaloneInstall -BunPath 'D:\other\bin\bun.exe')) -Message 'a Bun elsewhere is not standalone'
            }
        } finally {
            $env:BUN_INSTALL = $savedBunInstall
        }
    }
}

if (Should-RunTest 'native payload closing recap explains failures and skips and suggests a retry') {
    Invoke-TestCase 'native payload closing recap explains failures and skips and suggests a retry' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'winget.cmd') -Lines @(
                'echo winget-failed 1>&2',
                'exit /b 1'
            )
            $environment = @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
            }

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--no-color', '--no-emoji') -Environment $environment
            Assert-Equal -Expected 1 -Actual $result.ExitCode -Message 'a failing winget should fail the run'
            Assert-Match -Text $result.Stdout -Pattern '(?m)^Results\r?$' -Message 'the recap heading should be shown'
            Assert-Match -Text $result.Stdout -Pattern '(?m)^  FAIL winget +\d+s  upgrade failed \(exit code 0x[0-9A-F]{8}\)\r?$' -Message 'the recap should explain the failure'
            Assert-Match -Text $result.Stdout -Pattern '(?m)^  skip node +npm-check-updates not available \(need ncu or npx\)\r?$' -Message 'a warning skip should carry its reason'
            Assert-Match -Text $result.Stdout -Pattern '(?m)^  skip not installed: bun, uv, pipx, rustup, gh, claude, codex, opencode, cursor, pi, skills, go\r?$' -Message 'missing tools should share one line'
            Assert-NotMatch -Text $result.Stdout -Pattern '(?m)^Warnings \(' -Message 'a skip warning shown on its recap line should not be repeated'
            Assert-Match -Text $result.Stdout -Pattern '(?s)^.*\r?\nResults\r?\n.*\r?\n==> SUMMARY ' -Message 'the recap should come before the stable summary'
            $lastLine = @($result.Stdout -split "`r?`n" | Where-Object { $_ })[-1]
            Assert-Equal -Expected 'Retry just the failures: re-run the same command with --only winget' -Actual $lastLine -Message 'the retry hint should be the last line'

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--strict', '--no-color', '--no-emoji') -Environment $environment
            Assert-Match -Text $result.Stdout -Pattern '(?m)^Stopped at the first failure \(--strict\)\.\r?$' -Message '--strict should say that it stopped'
            Assert-Match -Text $result.Stdout -Pattern '(?m)^  skip not run: node, bun, .*, go\r?$' -Message '--strict should list the modules that never ran'

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--json', '--no-color', '--no-emoji') -Environment $environment
            Assert-NotMatch -Text $result.Stdout -Pattern 'Results|Retry just' -Message 'the recap and retry hint should stay out of JSONL'
            Assert-Match -Text $result.Stderr -Pattern 'Retry just the failures' -Message 'JSON mode should keep the retry hint on stderr'

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--log-level', 'warn', '--no-color', '--no-emoji') -Environment $environment
            Assert-Match -Text $result.Stdout -Pattern '(?m)^  FAIL winget .*\r?\n\r?\n==> SUMMARY ' -Message '--log-level warn should list only failures'
            Assert-Match -Text $result.Stdout -Pattern '(?m)^Retry just the failures: ' -Message '--log-level warn should keep the retry hint'

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--dry-run', '--only', 'winget,bun', '--only', 'winget', '--no-color', '--no-emoji') -Environment $environment
            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'the dry-run winget plan should succeed'
            Assert-Match -Text $result.Stdout -Pattern '(?m)^Results \(dry run\)\r?$' -Message 'dry runs should label the recap'
            Assert-NotMatch -Text $result.Stdout -Pattern '==> bun START' -Message 'the last --only should replace earlier lists'

            Assert-Match -Text $result.Stdout -Pattern '(?m)^  ok   winget +\d+s  would run\r?$' -Message 'a dry run should not look like a finished update'
            Assert-Match -Text $result.Stdout -Pattern '(?s)^Dry run: showing what would run\. Nothing will be changed\..*\nDry run finished\. Nothing was changed\. To apply it, run the same command without --dry-run\.\s*$' -Message 'a dry run should open and end by saying so'
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--dry-run', '--only', ' , ', '--no-color', '--no-emoji') -Environment $environment
            Assert-Equal -Expected 2 -Actual $result.ExitCode -Message 'an empty --only list should be a usage error'
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--dry-run', '--only', '', 'bun', '--no-color', '--no-emoji') -Environment $environment
            Assert-Equal -Expected 2 -Actual $result.ExitCode -Message 'an empty --only value should fail instead of taking the next argument'
            Assert-NotMatch -Text $result.Stdout -Pattern '==> bun START' -Message 'an empty --only value should not run modules'
            # Like Bash, every empty option value is rejected up front.
            foreach ($emptyOption in @('--skip', '--log-file')) {
                $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--dry-run', $emptyOption, '', '--only', 'winget') -Environment $environment
                Assert-Equal -Expected 2 -Actual $result.ExitCode -Message ("an empty {0} value should be a usage error" -f $emptyOption)
            }

            # Warnings that scrolled past are repeated; ones outside a module are labeled updates.
            Write-Utf8NoBom -Path (Join-Path $installRoot '.updatesrc') -Content "PARALLEL=2`n"
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--dry-run', '--only', 'winget', '--no-color', '--no-emoji') -Environment $environment
            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'a config warning should not fail the run'
            Assert-Match -Text $result.Stdout -Pattern '(?m)^Warnings \(1\)\r?$' -Message 'the recap should count resurfaced warnings'
            Assert-Match -Text $result.Stdout -Pattern '(?m)^  updates: config: PARALLEL is ignored on native Windows\r?$' -Message 'warnings outside a module should be labeled updates'
        }
    }
}

if (Should-RunTest 'native payload keeps stdout JSON-only when child tools emit output') {
    Invoke-TestCase 'native payload keeps stdout JSON-only when child tools emit output' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $logPath = Join-Path $installRoot 'winget-json.log'

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'winget.cmd') -Lines @(
                'echo winget-stdout',
                'echo winget-stderr 1>&2'
            )

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--json',
                '--no-self-update',
                '--only', 'winget',
                '--log-file', $logPath,
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'JSON-mode winget run should succeed'
            Assert-Match -Text $result.Stderr -Pattern 'winget-stdout' -Message 'child stdout should be redirected to stderr in JSON mode'
            Assert-Match -Text $result.Stderr -Pattern 'winget-stderr' -Message 'child stderr should remain on stderr in JSON mode'
            if ($result.Stdout -match 'winget-stdout|winget-stderr') {
                throw "child process output leaked into stdout JSON stream:`n$($result.Stdout)"
            }
            foreach ($line in @($result.Stdout -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
                try {
                    $jsonEvent = $line | ConvertFrom-Json -ErrorAction Stop
                } catch {
                    throw "stdout line was not valid JSON:`n$line"
                }
                Assert-True -Condition ($null -ne $jsonEvent.event) -Message 'each stdout line should be a JSON event object'
            }
            Assert-Match -Text (Get-Content -LiteralPath $logPath -Raw) -Pattern 'winget-stdout' -Message 'child stdout should be mirrored to the log file'
            Assert-Match -Text (Get-Content -LiteralPath $logPath -Raw) -Pattern 'winget-stderr' -Message 'child stderr should be mirrored to the log file'
        }
    }
}

if (Should-RunTest 'native payload rejects --parallel on Windows') {
    Invoke-TestCase 'native payload rejects --parallel on Windows' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--parallel', '2',
                '--only', 'python',
                '--no-color',
                '--no-emoji'
            )

            Assert-Equal -Expected 2 -Actual $result.ExitCode -Message '--parallel should be rejected on native Windows'
            Assert-Match -Text $result.Output -Pattern '(?i)--parallel.*not supported.*native Windows' -Message 'unsupported parallel error should be explicit'
        }
    }
}

if (Should-RunTest 'native payload rejects oversized --parallel values on Windows') {
    Invoke-TestCase 'native payload rejects oversized --parallel values on Windows' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--parallel', '999999999999',
                '--only', 'python',
                '--no-color',
                '--no-emoji'
            )

            Assert-Equal -Expected 2 -Actual $result.ExitCode -Message 'oversized --parallel should stay on the controlled usage path'
            Assert-Match -Text $result.Output -Pattern '(?i)--parallel must be >= 1' -Message 'oversized --parallel should report the normal validation error'
        }
    }
}

if (Should-RunTest 'native payload warns and ignores PARALLEL from config on Windows') {
    Invoke-TestCase 'native payload warns and ignores PARALLEL from config on Windows' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'winget.cmd') -Lines @()
            Write-Utf8NoBom -Path (Join-Path $installRoot '.updatesrc') -Content "PARALLEL=8`n"

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--dry-run',
                '--only', 'winget',
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'config PARALLEL should warn and continue on native Windows'
            Assert-Match -Text $result.Output -Pattern '(?i)config: PARALLEL is ignored on native Windows' -Message 'config PARALLEL warning should be explicit'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*winget(\.cmd)? upgrade --all --silent --accept-source-agreements --accept-package-agreements' -Message 'warning should not block the requested module run'
        }
    }
}

if (Should-RunTest 'native payload warns on oversized PARALLEL config values on Windows') {
    Invoke-TestCase 'native payload warns on oversized PARALLEL config values on Windows' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot

            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'winget.cmd') -Lines @()
            Write-Utf8NoBom -Path (Join-Path $installRoot '.updatesrc') -Content "PARALLEL=999999999999`n"

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @(
                '--no-self-update',
                '--dry-run',
                '--only', 'winget',
                '--no-color',
                '--no-emoji'
            ) -Environment @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'oversized config PARALLEL should warn and continue'
            Assert-Match -Text $result.Output -Pattern '(?i)config: PARALLEL must be >= 1' -Message 'oversized config PARALLEL should stay on the normal warning path'
            Assert-Match -Text $result.Output -Pattern '(?i)DRY RUN: .*winget(\.cmd)? upgrade --all --silent --accept-source-agreements --accept-package-agreements' -Message 'oversized config PARALLEL should not block the requested module run'
        }
    }
}

if (Should-RunTest 'updates.ps1 falls back to previous.txt when current payload is invalid') {
    Invoke-TestCase 'updates.ps1 falls back to previous.txt when current payload is invalid' {
        Invoke-WithTempInstall {
            param($installRoot)

            Copy-RepoWindowsBootstrap -RepoRoot $repoRoot -InstallRoot $installRoot

            $currentRoot = Join-Path $installRoot 'versions\2.0.0'
            $null = New-Item -ItemType Directory -Path $currentRoot -Force
            Write-JsonFile -Path (Join-Path $currentRoot 'manifest.json') -Data ([ordered]@{
                version       = '2.0.0'
                bootstrap_min = 1
                entry_script  = 'updates-main.ps1'
            })

            $marker = Join-Path $installRoot 'previous-marker.txt'
            $quotedMarker = Quote-PowerShellLiteral -Value $marker
            $previousPayload = @"
Set-StrictMode -Version Latest
[System.IO.File]::WriteAllText($quotedMarker, 'previous')
Write-Output 'previous-payload'
exit 0
"@
            New-VersionedPayload -InstallRoot $installRoot -Version '1.9.9' -PayloadContent $previousPayload
            Set-VersionPointers -InstallRoot $installRoot -CurrentVersion '2.0.0' -PreviousVersion '1.9.9'

            $result = Invoke-Bootstrap -InstallRoot $installRoot

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'bootstrap should fall back to previous payload when current is invalid'
            Assert-FileExists -Path $marker -Message 'previous payload should run when fallback is needed'
            Assert-Equal -Expected 'previous' -Actual ((Get-Content -LiteralPath $marker -Raw).Trim()) -Message 'previous payload marker mismatch'
            Assert-Match -Text $result.Stdout -Pattern 'previous-payload' -Message 'bootstrap should surface previous payload stdout after fallback'
        }
    }
}

if (Should-RunTest 'Set-VersionPointers removes stale previous.txt when previous version is omitted') {
    Invoke-TestCase 'Set-VersionPointers removes stale previous.txt when previous version is omitted' {
        Invoke-WithTempInstall {
            param($installRoot)

            Set-VersionPointers -InstallRoot $installRoot -CurrentVersion '2.0.0' -PreviousVersion '1.9.9'
            Assert-FileExists -Path (Join-Path $installRoot 'previous.txt') -Message 'fixture should create previous.txt before removal coverage'

            Set-VersionPointers -InstallRoot $installRoot -CurrentVersion '2.0.1'

            Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $installRoot 'previous.txt') -PathType Leaf)) -Message 'Set-VersionPointers should remove stale previous.txt when no previous version is supplied'
        }
    }
}

if (Should-RunTest 'native payload self-update applies a verified Windows release and updates pointers') {
    Invoke-TestCase 'native payload self-update applies a verified Windows release and updates pointers' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
            $fixture = New-SelfUpdateFixture -Root $installRoot -Version $currentReleaseVersion
            $logPath = Join-Path $installRoot 'self-update.log'
            $relaunchArgsPath = Join-Path $installRoot 'relaunch-args.txt'
            $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
            $localAppData = Join-Path $installRoot 'localappdata'
            $null = New-Item -ItemType Directory -Path $localAppData -Force
            # A damaged folder of the new version must be replaced.
            New-MatchedVersionedPayload -InstallRoot $installRoot -Version $currentReleaseVersion
            Write-Utf8NoBom -Path (Join-Path $installRoot "versions/$currentReleaseVersion/manifest.json") -Content '{}'

            & {
                . $payloadSource
                $script:UpdatesVersion = $previousReleaseVersion
                $script:InstallRoot = $installRoot
                $script:LogFile = $logPath
                $script:JsonMode = $false
                $script:LogLevel = 'info'
                $script:LogLevelNum = 2
                $script:DryRun = $false
                $script:SelfUpdate = $true
                $env:LOCALAPPDATA = $localAppData

                function Test-InstallRootWritable { return $true }
                function Test-GitCheckout { return $false }
                function Test-SymlinkedInstall { return $false }
                function Get-LatestReleaseMetadata {
                    return [pscustomobject]@{
                        tag_name   = "v$currentReleaseVersion"
                        draft      = $false
                        prerelease = $false
                        immutable  = $true
                        assets     = @(
                            [pscustomobject]@{ name = 'updates-windows.zip'; digest = $fixture.ZipDigest; browser_download_url = 'https://example.invalid/updates-windows.zip' },
                            [pscustomobject]@{ name = 'updates-release.json'; digest = $fixture.ReleaseDigest; browser_download_url = 'https://example.invalid/updates-release.json' },
                            [pscustomobject]@{ name = 'SHA256SUMS'; digest = $fixture.SumsDigest; browser_download_url = 'https://example.invalid/SHA256SUMS' }
                        )
                    }
                }
                function Invoke-WebRequest {
                    param([string]$Uri, $Headers, [string]$OutFile, [int]$TimeoutSec)
                    $script:LastDownload = $OutFile
                    switch ($Uri) {
                        'https://example.invalid/updates-windows.zip' { Copy-Item -LiteralPath $fixture.ZipPath -Destination $OutFile -Force }
                        'https://example.invalid/updates-release.json' { Copy-Item -LiteralPath $fixture.ReleaseManifest -Destination $OutFile -Force }
                        'https://example.invalid/SHA256SUMS' { Copy-Item -LiteralPath $fixture.SumsPath -Destination $OutFile -Force }
                        default { throw "Unexpected download URI: $Uri" }
                    }
                }
                function Invoke-SelfUpdatedRelaunch {
                    param([string[]]$OriginalArgs)
                    [System.IO.File]::WriteAllText($relaunchArgsPath, ($OriginalArgs -join "`n"))
                    # Something still reads a download when the temp folder is deleted.
                    $script:HeldDownload = [System.IO.File]::Open($script:LastDownload, 'Open', 'Read', 'None')
                    return 17
                }

                Ensure-LogFileReady
                $script:HeldDownload = $null
                try {
                    $script:SelfUpdateResult = Invoke-WindowsSelfUpdate -OriginalArgs @('--self-update', '--no-color')
                } finally {
                    if ($script:HeldDownload) {
                        $script:HeldDownload.Dispose()
                        Remove-TestRoot -Path (Split-Path -Parent $script:LastDownload)
                    }
                }
            }

            Assert-Equal -Expected $currentReleaseVersion -Actual ((Get-Content -LiteralPath (Join-Path $installRoot 'current.txt') -Raw).Trim()) -Message 'current.txt should advance after a verified self-update'
            Assert-Equal -Expected $previousReleaseVersion -Actual ((Get-Content -LiteralPath (Join-Path $installRoot 'previous.txt') -Raw).Trim()) -Message 'previous.txt should preserve the prior version after self-update'
            Assert-Match -Text (Get-Content -LiteralPath (Join-Path $installRoot 'install-source.json') -Raw) -Pattern ('"installed_version"\s*:\s*"{0}"' -f [regex]::Escape($currentReleaseVersion)) -Message 'install receipt should be rewritten to the new version'
            Assert-FileExists -Path (Join-Path $installRoot ("versions\{0}\updates-main.ps1" -f $currentReleaseVersion)) -Message 'new version payload should be staged into the install root'
            Assert-Match -Text (Get-Content -LiteralPath $logPath -Raw) -Pattern ('updated to {0}; restarting' -f [regex]::Escape($currentReleaseVersion)) -Message 'successful self-update should be logged'
            Assert-Equal -Expected 17 -Actual $script:SelfUpdateResult.ExitCode -Message 'self-update should propagate the relaunch exit code'
            Assert-Match -Text (Get-Content -LiteralPath $relaunchArgsPath -Raw) -Pattern '(?m)^--self-update$' -Message 'self-update relaunch should preserve original args'
        }
    }
}

if (Should-RunTest 'native payload self-update preserves rollback pointer during previous.txt recovery') {
    Invoke-TestCase 'native payload self-update preserves rollback pointer during previous.txt recovery' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
            $fixture = New-SelfUpdateFixture -Root $installRoot -Version $currentReleaseVersion
            $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
            $localAppData = Join-Path $installRoot 'localappdata'
            $null = New-Item -ItemType Directory -Path $localAppData -Force

            Set-Content -LiteralPath (Join-Path $installRoot 'current.txt') -Value 'broken-version' -NoNewline
            Set-Content -LiteralPath (Join-Path $installRoot 'previous.txt') -Value $previousReleaseVersion -NoNewline

            & {
                . $payloadSource
                $script:UpdatesVersion = $previousReleaseVersion
                $script:InstallRoot = $installRoot
                $script:JsonMode = $false
                $script:LogLevel = 'info'
                $script:LogLevelNum = 2
                $script:DryRun = $false
                $script:SelfUpdate = $true
                $env:LOCALAPPDATA = $localAppData

                function Test-InstallRootWritable { return $true }
                function Test-GitCheckout { return $false }
                function Test-SymlinkedInstall { return $false }
                function Get-LatestReleaseMetadata {
                    return [pscustomobject]@{
                        tag_name   = "v$currentReleaseVersion"
                        draft      = $false
                        prerelease = $false
                        immutable  = $true
                        assets     = @(
                            [pscustomobject]@{ name = 'updates-windows.zip'; digest = $fixture.ZipDigest; browser_download_url = 'https://example.invalid/updates-windows.zip' },
                            [pscustomobject]@{ name = 'updates-release.json'; digest = $fixture.ReleaseDigest; browser_download_url = 'https://example.invalid/updates-release.json' },
                            [pscustomobject]@{ name = 'SHA256SUMS'; digest = $fixture.SumsDigest; browser_download_url = 'https://example.invalid/SHA256SUMS' }
                        )
                    }
                }
                function Invoke-WebRequest {
                    param([string]$Uri, $Headers, [string]$OutFile, [int]$TimeoutSec)
                    switch ($Uri) {
                        'https://example.invalid/updates-windows.zip' { Copy-Item -LiteralPath $fixture.ZipPath -Destination $OutFile -Force }
                        'https://example.invalid/updates-release.json' { Copy-Item -LiteralPath $fixture.ReleaseManifest -Destination $OutFile -Force }
                        'https://example.invalid/SHA256SUMS' { Copy-Item -LiteralPath $fixture.SumsPath -Destination $OutFile -Force }
                        default { throw "Unexpected download URI: $Uri" }
                    }
                }
                function Invoke-SelfUpdatedRelaunch { return 0 }

                $result = Invoke-WindowsSelfUpdate -OriginalArgs @()
                Assert-True -Condition $result.Relaunched -Message 'verified recovery self-update should still relaunch'
            }

            Assert-Equal -Expected $currentReleaseVersion -Actual ((Get-Content -LiteralPath (Join-Path $installRoot 'current.txt') -Raw).Trim()) -Message 'current.txt should advance after a verified self-update'
            Assert-Equal -Expected $previousReleaseVersion -Actual ((Get-Content -LiteralPath (Join-Path $installRoot 'previous.txt') -Raw).Trim()) -Message 'previous.txt should keep the validated running payload version during recovery'
        }
    }
}

if (Should-RunTest 'native payload self-update payload commit failures preserve old current') {
    Invoke-TestCase 'native payload self-update payload commit failures preserve old current' {
        foreach ($failureStep in @('payload-staged', 'payload-validated', 'payload-aside', 'target-committed')) {
            Invoke-WithTempInstall {
                param($installRoot)

                Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
                New-MatchedVersionedPayload -InstallRoot $installRoot -Version $previousReleaseVersion
                $fixture = New-SelfUpdateFixture -Root $installRoot -Version $currentReleaseVersion
                $foreignStagingRoot = Join-Path $installRoot (Join-Path 'versions' ("{0}.{1}.staging" -f $currentReleaseVersion, ('a' * 32)))
                $null = New-Item -ItemType Directory -Path $foreignStagingRoot -Force
                $foreignSentinel = Join-Path $foreignStagingRoot 'foreign-sentinel.txt'
                Write-Utf8NoBom -Path $foreignSentinel -Content 'foreign-staging-must-survive'
                $damagedPayload = Join-Path $installRoot (Join-Path 'versions' (Join-Path $currentReleaseVersion 'updates-main.ps1'))
                $null = New-Item -ItemType Directory -Path (Split-Path -Parent $damagedPayload) -Force
                Write-Utf8NoBom -Path $damagedPayload -Content 'damaged'
                $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
                $localAppData = Join-Path $installRoot 'localappdata'
                $null = New-Item -ItemType Directory -Path $localAppData -Force

                & {
                    . $payloadSource
                    $script:UpdatesVersion = $previousReleaseVersion
                    $script:InstallRoot = $installRoot
                    $script:JsonMode = $false
                    $script:LogLevel = 'debug'
                    $script:LogLevelNum = 3
                    $script:DryRun = $false
                    $script:SelfUpdate = $true
                    $env:LOCALAPPDATA = $localAppData
                    $env:UPDATES_SELF_UPDATE_TESTING = '1'
                    $env:UPDATES_SELF_UPDATE_FAIL_AFTER = $failureStep

                    function Test-InstallRootWritable { return $true }
                    function Test-GitCheckout { return $false }
                    function Test-SymlinkedInstall { return $false }
                    function Get-LatestReleaseMetadata {
                        return [pscustomobject]@{
                            tag_name   = "v$currentReleaseVersion"
                            draft      = $false
                            prerelease = $false
                            immutable  = $true
                            assets     = @(
                                [pscustomobject]@{ name = 'updates-windows.zip'; digest = $fixture.ZipDigest; browser_download_url = 'https://example.invalid/updates-windows.zip' },
                                [pscustomobject]@{ name = 'updates-release.json'; digest = $fixture.ReleaseDigest; browser_download_url = 'https://example.invalid/updates-release.json' },
                                [pscustomobject]@{ name = 'SHA256SUMS'; digest = $fixture.SumsDigest; browser_download_url = 'https://example.invalid/SHA256SUMS' }
                            )
                        }
                    }
                    function Invoke-WebRequest {
                        param([string]$Uri, $Headers, [string]$OutFile, [int]$TimeoutSec)
                        switch ($Uri) {
                            'https://example.invalid/updates-windows.zip' { Copy-Item -LiteralPath $fixture.ZipPath -Destination $OutFile -Force }
                            'https://example.invalid/updates-release.json' { Copy-Item -LiteralPath $fixture.ReleaseManifest -Destination $OutFile -Force }
                            'https://example.invalid/SHA256SUMS' { Copy-Item -LiteralPath $fixture.SumsPath -Destination $OutFile -Force }
                            default { throw "Unexpected download URI: $Uri" }
                        }
                    }
                    function Invoke-SelfUpdatedRelaunch { throw 'failure-injected self-update must not relaunch' }

                    try {
                        $result = Invoke-WindowsSelfUpdate -OriginalArgs @()
                        Assert-True -Condition ($null -eq $result) -Message ("{0} failure should be non-fatal and must not relaunch" -f $failureStep)
                    } finally {
                        Remove-Item Env:UPDATES_SELF_UPDATE_TESTING -ErrorAction SilentlyContinue
                        Remove-Item Env:UPDATES_SELF_UPDATE_FAIL_AFTER -ErrorAction SilentlyContinue
                    }
                }

                Assert-Equal -Expected $previousReleaseVersion -Actual ((Get-Content -LiteralPath (Join-Path $installRoot 'current.txt') -Raw).Trim()) -Message ("current pointer must remain old after {0} failure" -f $failureStep)
                $receipt = Get-Content -LiteralPath (Join-Path $installRoot 'install-source.json') -Raw | ConvertFrom-Json -AsHashtable
                Assert-Equal -Expected $previousReleaseVersion -Actual ([string]$receipt.installed_version) -Message ("receipt must remain old after {0} failure" -f $failureStep)
                if ($failureStep -ne 'target-committed') {
                    Assert-Equal -Expected 'damaged' -Actual ([System.IO.File]::ReadAllText($damagedPayload)) -Message ("the old payload folder must be put back after {0} failure" -f $failureStep)
                }
                Assert-Equal -Expected 'foreign-staging-must-survive' -Actual ([System.IO.File]::ReadAllText($foreignSentinel)) -Message ("self-update must preserve foreign staging after {0} failure" -f $failureStep)
                $ownedLeftovers = @(Get-ChildItem -LiteralPath (Join-Path $installRoot 'versions') -Directory -Filter ("{0}.*.staging" -f $currentReleaseVersion) -ErrorAction SilentlyContinue | Where-Object { $_.FullName -ne $foreignStagingRoot })
                Assert-Equal -Expected 0 -Actual $ownedLeftovers.Count -Message ("self-update must clean only its owned staging root after {0} failure" -f $failureStep)
                $launch = Invoke-Launcher -InstallRoot $installRoot -ArgumentList @('--version')
                Assert-Equal -Expected 0 -Actual $launch.ExitCode -Message ("old current must remain runnable after {0} failure`n{1}" -f $failureStep, $launch.Output)
                Assert-Equal -Expected $previousReleaseVersion -Actual $launch.Stdout.Trim() -Message ("launcher must still execute old current after {0} failure" -f $failureStep)
            }
        }
    }
}

if (Should-RunTest 'native payload self-update returns to the old version when the restart cannot start') {
    Invoke-TestCase 'native payload self-update returns to the old version when the restart cannot start' {
        foreach ($failureStep in @('relaunch')) {
            Invoke-WithTempInstall {
                param($installRoot)

                Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
                New-MatchedVersionedPayload -InstallRoot $installRoot -Version $previousReleaseVersion
                $fixture = New-SelfUpdateFixture -Root $installRoot -Version $currentReleaseVersion
                $foreignStagingRoot = Join-Path $installRoot (Join-Path 'versions' ("{0}.{1}.staging" -f $currentReleaseVersion, ('a' * 32)))
                $null = New-Item -ItemType Directory -Path $foreignStagingRoot -Force
                $foreignSentinel = Join-Path $foreignStagingRoot 'foreign-sentinel.txt'
                Write-Utf8NoBom -Path $foreignSentinel -Content 'foreign-staging-must-survive'
                $damagedPayload = Join-Path $installRoot (Join-Path 'versions' (Join-Path $currentReleaseVersion 'updates-main.ps1'))
                $null = New-Item -ItemType Directory -Path (Split-Path -Parent $damagedPayload) -Force
                Write-Utf8NoBom -Path $damagedPayload -Content 'damaged'
                Write-Utf8NoBom -Path (Join-Path $installRoot 'previous.txt') -Content "2.0.0`n"
                $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
                $localAppData = Join-Path $installRoot 'localappdata'
                $null = New-Item -ItemType Directory -Path $localAppData -Force

                & {
                    . $payloadSource
                    $script:UpdatesVersion = $previousReleaseVersion
                    $script:InstallRoot = $installRoot
                    $script:JsonMode = $false
                    $script:LogLevel = 'debug'
                    $script:LogLevelNum = 3
                    $script:DryRun = $false
                    $script:SelfUpdate = $true
                    $env:LOCALAPPDATA = $localAppData
                    $env:UPDATES_SELF_UPDATE_TESTING = '1'
                    $env:UPDATES_SELF_UPDATE_FAIL_AFTER = $failureStep

                    function Test-InstallRootWritable { return $true }
                    function Test-GitCheckout { return $false }
                    function Test-SymlinkedInstall { return $false }
                    function Get-LatestReleaseMetadata {
                        return [pscustomobject]@{
                            tag_name   = "v$currentReleaseVersion"
                            draft      = $false
                            prerelease = $false
                            immutable  = $true
                            assets     = @(
                                [pscustomobject]@{ name = 'updates-windows.zip'; digest = $fixture.ZipDigest; browser_download_url = 'https://example.invalid/updates-windows.zip' },
                                [pscustomobject]@{ name = 'updates-release.json'; digest = $fixture.ReleaseDigest; browser_download_url = 'https://example.invalid/updates-release.json' },
                                [pscustomobject]@{ name = 'SHA256SUMS'; digest = $fixture.SumsDigest; browser_download_url = 'https://example.invalid/SHA256SUMS' }
                            )
                        }
                    }
                    function Invoke-WebRequest {
                        param([string]$Uri, $Headers, [string]$OutFile, [int]$TimeoutSec)
                        switch ($Uri) {
                            'https://example.invalid/updates-windows.zip' { Copy-Item -LiteralPath $fixture.ZipPath -Destination $OutFile -Force }
                            'https://example.invalid/updates-release.json' { Copy-Item -LiteralPath $fixture.ReleaseManifest -Destination $OutFile -Force }
                            'https://example.invalid/SHA256SUMS' { Copy-Item -LiteralPath $fixture.SumsPath -Destination $OutFile -Force }
                            default { throw "Unexpected download URI: $Uri" }
                        }
                    }

                    try {
                        $result = Invoke-WindowsSelfUpdate -OriginalArgs @()
                        Assert-True -Condition ($null -eq $result) -Message ("{0} failure should be non-fatal and must not relaunch" -f $failureStep)
                    } finally {
                        Remove-Item Env:UPDATES_SELF_UPDATE_TESTING -ErrorAction SilentlyContinue
                        Remove-Item Env:UPDATES_SELF_UPDATE_FAIL_AFTER -ErrorAction SilentlyContinue
                    }
                }

                Assert-Equal -Expected $previousReleaseVersion -Actual ((Get-Content -LiteralPath (Join-Path $installRoot 'current.txt') -Raw).Trim()) -Message ("current pointer must remain old after {0} failure" -f $failureStep)
                Assert-True -Condition (-not (Test-Path Env:UPDATES_SELF_UPDATED)) -Message 'the restart guard should be cleared'
                Assert-Equal -Expected '2.0.0' -Actual ((Get-Content -LiteralPath (Join-Path $installRoot 'previous.txt') -Raw).Trim()) -Message 'the rollback version should be restored'
                $receipt = Get-Content -LiteralPath (Join-Path $installRoot 'install-source.json') -Raw | ConvertFrom-Json -AsHashtable
                Assert-Equal -Expected $currentReleaseVersion -Actual ([string]$receipt.installed_version) -Message 'the receipt should name the newest installed version'
                Assert-True -Condition ([System.IO.File]::ReadAllText($damagedPayload).Length -gt 1000) -Message 'a damaged payload folder should be replaced'
                Assert-Equal -Expected 'foreign-staging-must-survive' -Actual ([System.IO.File]::ReadAllText($foreignSentinel)) -Message ("self-update must preserve foreign staging after {0} failure" -f $failureStep)
                $ownedLeftovers = @(Get-ChildItem -LiteralPath (Join-Path $installRoot 'versions') -Directory -Filter ("{0}.*.staging" -f $currentReleaseVersion) -ErrorAction SilentlyContinue | Where-Object { $_.FullName -ne $foreignStagingRoot })
                Assert-Equal -Expected 0 -Actual $ownedLeftovers.Count -Message ("self-update must clean only its owned staging root after {0} failure" -f $failureStep)
                $launch = Invoke-Launcher -InstallRoot $installRoot -ArgumentList @('--version')
                Assert-Equal -Expected 0 -Actual $launch.ExitCode -Message ("old current must remain runnable after {0} failure`n{1}" -f $failureStep, $launch.Output)
                Assert-Equal -Expected $previousReleaseVersion -Actual $launch.Stdout.Trim() -Message ("launcher must still execute old current after {0} failure" -f $failureStep)
            }
        }
    }
}

if (Should-RunTest 'native payload self-update refuses a new version that cannot start') {
    Invoke-TestCase 'native payload self-update refuses a new version that cannot start' {
        foreach ($failureStep in @('none')) {
            Invoke-WithTempInstall {
                param($installRoot)

                Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
                New-MatchedVersionedPayload -InstallRoot $installRoot -Version $previousReleaseVersion
                $fixture = New-SelfUpdateFixture -Root $installRoot -Version $currentReleaseVersion -PayloadPrefix "throw 'broken release'`n"
                $foreignStagingRoot = Join-Path $installRoot (Join-Path 'versions' ("{0}.{1}.staging" -f $currentReleaseVersion, ('a' * 32)))
                $null = New-Item -ItemType Directory -Path $foreignStagingRoot -Force
                $foreignSentinel = Join-Path $foreignStagingRoot 'foreign-sentinel.txt'
                Write-Utf8NoBom -Path $foreignSentinel -Content 'foreign-staging-must-survive'
                $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
                $localAppData = Join-Path $installRoot 'localappdata'
                $null = New-Item -ItemType Directory -Path $localAppData -Force

                & {
                    . $payloadSource
                    $script:UpdatesVersion = $previousReleaseVersion
                    $script:InstallRoot = $installRoot
                    $script:JsonMode = $false
                    $script:LogLevel = 'debug'
                    $script:LogLevelNum = 3
                    $script:DryRun = $false
                    $script:SelfUpdate = $true
                    $env:LOCALAPPDATA = $localAppData
                    $env:UPDATES_SELF_UPDATE_TESTING = '1'
                    $env:UPDATES_SELF_UPDATE_FAIL_AFTER = $failureStep

                    function Test-InstallRootWritable { return $true }
                    function Test-GitCheckout { return $false }
                    function Test-SymlinkedInstall { return $false }
                    function Get-LatestReleaseMetadata {
                        return [pscustomobject]@{
                            tag_name   = "v$currentReleaseVersion"
                            draft      = $false
                            prerelease = $false
                            immutable  = $true
                            assets     = @(
                                [pscustomobject]@{ name = 'updates-windows.zip'; digest = $fixture.ZipDigest; browser_download_url = 'https://example.invalid/updates-windows.zip' },
                                [pscustomobject]@{ name = 'updates-release.json'; digest = $fixture.ReleaseDigest; browser_download_url = 'https://example.invalid/updates-release.json' },
                                [pscustomobject]@{ name = 'SHA256SUMS'; digest = $fixture.SumsDigest; browser_download_url = 'https://example.invalid/SHA256SUMS' }
                            )
                        }
                    }
                    function Invoke-WebRequest {
                        param([string]$Uri, $Headers, [string]$OutFile, [int]$TimeoutSec)
                        switch ($Uri) {
                            'https://example.invalid/updates-windows.zip' { Copy-Item -LiteralPath $fixture.ZipPath -Destination $OutFile -Force }
                            'https://example.invalid/updates-release.json' { Copy-Item -LiteralPath $fixture.ReleaseManifest -Destination $OutFile -Force }
                            'https://example.invalid/SHA256SUMS' { Copy-Item -LiteralPath $fixture.SumsPath -Destination $OutFile -Force }
                            default { throw "Unexpected download URI: $Uri" }
                        }
                    }

                    function Invoke-SelfUpdatedRelaunch { throw 'a version that cannot start must not be relaunched' }

                    try {
                        $result = Invoke-WindowsSelfUpdate -OriginalArgs @()
                        Assert-True -Condition ($null -eq $result) -Message ("{0} failure should be non-fatal and must not relaunch" -f $failureStep)
                    } finally {
                        Remove-Item Env:UPDATES_SELF_UPDATE_TESTING -ErrorAction SilentlyContinue
                        Remove-Item Env:UPDATES_SELF_UPDATE_FAIL_AFTER -ErrorAction SilentlyContinue
                    }
                }

                Assert-Equal -Expected $previousReleaseVersion -Actual ((Get-Content -LiteralPath (Join-Path $installRoot 'current.txt') -Raw).Trim()) -Message ("current pointer must remain old after {0} failure" -f $failureStep)
                Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $installRoot (Join-Path 'versions' $currentReleaseVersion)))) -Message 'a version that cannot start must not be installed'
                Assert-True -Condition (-not (Test-Path Env:UPDATES_SELF_UPDATED)) -Message 'the restart guard should be cleared'
                Assert-Equal -Expected 'foreign-staging-must-survive' -Actual ([System.IO.File]::ReadAllText($foreignSentinel)) -Message ("self-update must preserve foreign staging after {0} failure" -f $failureStep)
                $ownedLeftovers = @(Get-ChildItem -LiteralPath (Join-Path $installRoot 'versions') -Directory -Filter ("{0}.*.staging" -f $currentReleaseVersion) -ErrorAction SilentlyContinue | Where-Object { $_.FullName -ne $foreignStagingRoot })
                Assert-Equal -Expected 0 -Actual $ownedLeftovers.Count -Message ("self-update must clean only its owned staging root after {0} failure" -f $failureStep)
                $launch = Invoke-Launcher -InstallRoot $installRoot -ArgumentList @('--version')
                Assert-Equal -Expected 0 -Actual $launch.ExitCode -Message ("old current must remain runnable after {0} failure`n{1}" -f $failureStep, $launch.Output)
                Assert-Equal -Expected $previousReleaseVersion -Actual $launch.Stdout.Trim() -Message ("launcher must still execute old current after {0} failure" -f $failureStep)
            }
        }
    }
}

if (Should-RunTest 'native payload starts a staged payload in a folder with a typographic quote') {
    Invoke-TestCase 'native payload starts a staged payload in a folder with a typographic quote' {
        Invoke-WithTempInstall {
            param($testRoot)
            $installRoot = Join-Path $testRoot ("O{0}Neil's" -f [char]0x2019)
            New-MatchedVersionedPayload -InstallRoot $installRoot -Version $currentReleaseVersion
            & {
                . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                $script:InstallRoot = $installRoot
                Assert-True -Condition (Test-PayloadRuns -VersionRoot (Join-Path $installRoot "versions/$currentReleaseVersion") -ExpectedVersion $currentReleaseVersion) -Message 'the payload should start'
            }
        }
    }
}

if (Should-RunTest 'native payload self-update rejects redirected mutation roots') {
    Invoke-TestCase 'native payload self-update rejects redirected mutation roots' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
            New-MatchedVersionedPayload -InstallRoot $installRoot -Version $previousReleaseVersion
            $fixture = New-SelfUpdateFixture -Root $installRoot -Version $currentReleaseVersion
            $outside = Join-Path $installRoot 'outside-target'
            $null = New-Item -ItemType Directory -Path $outside -Force
            $sentinel = Join-Path $outside 'sentinel.txt'
            Write-Utf8NoBom -Path $sentinel -Content 'must-remain-unchanged'
            $targetRoot = Join-Path $installRoot (Join-Path 'versions' $currentReleaseVersion)
            $null = New-Item -ItemType Junction -Path $targetRoot -Target $outside
            $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
            $localAppData = Join-Path $installRoot 'localappdata'
            $null = New-Item -ItemType Directory -Path $localAppData -Force

            & {
                . $payloadSource
                $script:UpdatesVersion = $previousReleaseVersion
                $script:InstallRoot = $installRoot
                $script:JsonMode = $false
                $script:LogLevel = 'debug'
                $script:LogLevelNum = 3
                $script:DryRun = $false
                $script:SelfUpdate = $true
                $env:LOCALAPPDATA = $localAppData

                function Test-InstallRootWritable { return $true }
                function Test-GitCheckout { return $false }
                function Test-SymlinkedInstall { return $false }
                function Get-LatestReleaseMetadata {
                    return [pscustomobject]@{
                        tag_name   = "v$currentReleaseVersion"
                        draft      = $false
                        prerelease = $false
                        immutable  = $true
                        assets     = @(
                            [pscustomobject]@{ name = 'updates-windows.zip'; digest = $fixture.ZipDigest; browser_download_url = 'https://example.invalid/updates-windows.zip' },
                            [pscustomobject]@{ name = 'updates-release.json'; digest = $fixture.ReleaseDigest; browser_download_url = 'https://example.invalid/updates-release.json' },
                            [pscustomobject]@{ name = 'SHA256SUMS'; digest = $fixture.SumsDigest; browser_download_url = 'https://example.invalid/SHA256SUMS' }
                        )
                    }
                }
                function Invoke-WebRequest {
                    param([string]$Uri, $Headers, [string]$OutFile, [int]$TimeoutSec)
                    switch ($Uri) {
                        'https://example.invalid/updates-windows.zip' { Copy-Item -LiteralPath $fixture.ZipPath -Destination $OutFile -Force }
                        'https://example.invalid/updates-release.json' { Copy-Item -LiteralPath $fixture.ReleaseManifest -Destination $OutFile -Force }
                        'https://example.invalid/SHA256SUMS' { Copy-Item -LiteralPath $fixture.SumsPath -Destination $OutFile -Force }
                        default { throw "Unexpected download URI: $Uri" }
                    }
                }
                function Invoke-SelfUpdatedRelaunch { throw 'unsafe-path self-update must not relaunch' }

                $result = Invoke-WindowsSelfUpdate -OriginalArgs @()
                Assert-True -Condition ($null -eq $result) -Message 'unsafe mutation root should skip self-update without relaunch'
            }

            Assert-Equal -Expected 'must-remain-unchanged' -Actual ([System.IO.File]::ReadAllText($sentinel)) -Message 'outside sentinel must remain unchanged'
            Assert-Equal -Expected 1 -Actual (@(Get-ChildItem -LiteralPath $outside -Force).Count) -Message 'self-update must not create or delete through target junction'
            Assert-Equal -Expected $previousReleaseVersion -Actual ((Get-Content -LiteralPath (Join-Path $installRoot 'current.txt') -Raw).Trim()) -Message 'unsafe target must leave old current unchanged'
            $receipt = Get-Content -LiteralPath (Join-Path $installRoot 'install-source.json') -Raw | ConvertFrom-Json -AsHashtable
            Assert-Equal -Expected $previousReleaseVersion -Actual ([string]$receipt.installed_version) -Message 'unsafe target must leave receipt unchanged'
            $launch = Invoke-Launcher -InstallRoot $installRoot -ArgumentList @('--version')
            Assert-Equal -Expected 0 -Actual $launch.ExitCode -Message "old payload must remain runnable`n$($launch.Output)"
            Assert-Equal -Expected $previousReleaseVersion -Actual $launch.Stdout.Trim() -Message 'launcher must still execute old current'
        }
    }
}

if (Should-RunTest 'native payload self-updates an install below a versioned home folder') {
    Invoke-TestCase 'native payload self-updates an install below a versioned home folder' {
        Invoke-WithTempInstall {
            param($testRoot)
            $installRoot = Join-Path $testRoot 'Programs/updates'
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            & git init --quiet $testRoot
            & {
                . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                $script:InstallRoot = $installRoot
                Assert-True -Condition (-not (Test-GitCheckout)) -Message 'an install that Git does not track is not a checkout'
                & git -C $installRoot add updates.ps1
                Assert-True -Condition (Test-GitCheckout) -Message 'an install that Git tracks is a checkout'
            }
        }
    }
}

if (Should-RunTest 'native payload self-update skips live metadata fetch when cache is fresh') {
    Invoke-TestCase 'native payload self-update skips live metadata fetch when cache is fresh' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
            $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
            $localAppData = Join-Path $installRoot 'localappdata'
            $markerPath = Join-Path $installRoot 'live-metadata-marker.txt'
            $null = New-Item -ItemType Directory -Path $localAppData -Force

            & {
                . $payloadSource
                $script:UpdatesVersion = $previousReleaseVersion
                $script:InstallRoot = $installRoot
                $script:JsonMode = $false
                $script:LogLevel = 'debug'
                $script:LogLevelNum = 3
                $script:DryRun = $false
                $script:SelfUpdate = $true
                $script:ForceSelfUpdate = $false
                $env:LOCALAPPDATA = $localAppData

                function Test-InstallRootWritable { return $true }
                function Test-GitCheckout { return $false }
                function Test-SymlinkedInstall { return $false }
                function Get-LatestReleaseMetadata {
                    [System.IO.File]::WriteAllText($markerPath, 'fetched')
                    throw 'Get-LatestReleaseMetadata should not run with a fresh cache'
                }

                $cachePath = Get-SelfUpdateCachePath
                $null = Write-SelfUpdateCache -Path $cachePath -CheckedAt (Get-SelfUpdateEpoch) -LatestTag 'v2.0.0'
                $result = Invoke-WindowsSelfUpdate -OriginalArgs @()
                Assert-True -Condition ($null -eq $result) -Message 'fresh current-version cache should skip self-update work'
            }

            Assert-True -Condition (-not (Test-Path -LiteralPath $markerPath)) -Message 'fresh current-version cache should not fetch live metadata'
        }
    }
}

if (Should-RunTest 'native payload never trusts forged newer cached release metadata') {
    Invoke-TestCase 'native payload never trusts forged newer cached release metadata' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
            $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
            $localAppData = Join-Path $installRoot 'localappdata'
            $markerPath = Join-Path $installRoot 'live-metadata-marker.txt'
            $null = New-Item -ItemType Directory -Path $localAppData -Force

            & {
                . $payloadSource
                $script:UpdatesVersion = $previousReleaseVersion
                $script:InstallRoot = $installRoot
                $script:JsonMode = $false
                $script:LogLevel = 'debug'
                $script:LogLevelNum = 3
                $script:DryRun = $false
                $script:SelfUpdate = $true
                $script:ForceSelfUpdate = $false
                $env:LOCALAPPDATA = $localAppData

                function Test-InstallRootWritable { return $true }
                function Test-GitCheckout { return $false }
                function Test-SymlinkedInstall { return $false }
                function Get-LatestReleaseMetadata {
                    [System.IO.File]::WriteAllText($markerPath, 'fetched')
                    return [pscustomobject]@{ tag_name = "v$previousReleaseVersion"; draft = $false; prerelease = $false; immutable = $true; assets = @() }
                }
                function Invoke-WebRequest { throw 'forged cached URL must never be contacted' }

                $cachePath = Get-SelfUpdateCachePath
                $legacyCache = @(
                    ('checked_at={0}' -f (Get-SelfUpdateEpoch))
                    "latest_tag=v$currentReleaseVersion"
                    'draft=0'
                    'prerelease=0'
                    'immutable=1'
                    'windows_url=https://attacker.invalid/updates-windows.zip'
                    ('windows_digest=sha256:{0}' -f ('0' * 64))
                    'manifest_url=https://attacker.invalid/updates-release.json'
                    ('manifest_digest=sha256:{0}' -f ('0' * 64))
                    'sums_url=https://attacker.invalid/SHA256SUMS'
                    ('sums_digest=sha256:{0}' -f ('0' * 64))
                    ''
                ) -join "`n"
                $null = New-Item -ItemType Directory -Path (Split-Path -Parent $cachePath) -Force
                [System.IO.File]::WriteAllText($cachePath, $legacyCache, [System.Text.UTF8Encoding]::new($false))
                $result = Invoke-WindowsSelfUpdate -OriginalArgs @()
                Assert-True -Condition ($null -eq $result) -Message 'live current-version metadata should end self-update cleanly'
            }

            Assert-FileExists -Path $markerPath -Message 'newer cached tags must force canonical live metadata fetch'
            Assert-Equal -Expected $previousReleaseVersion -Actual ((Get-Content -LiteralPath (Join-Path $installRoot 'current.txt') -Raw).Trim()) -Message 'forged cache must not activate a payload'
        }
    }
}

if (Should-RunTest 'native self-update cache persists only timestamp and latest tag') {
    Invoke-TestCase 'native self-update cache persists only timestamp and latest tag' {
        Invoke-WithTempInstall {
            param($installRoot)
            & {
                . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                $cachePath = Join-Path $installRoot 'self-update.cache'
                Assert-True -Condition (Write-SelfUpdateCache -Path $cachePath -CheckedAt 123 -LatestTag 'v2.1.0') -Message 'cache write should succeed'
                Assert-Equal -Expected "checked_at=123`nlatest_tag=v2.1.0`n" -Actual ([System.IO.File]::ReadAllText($cachePath)) -Message 'cache must persist tag freshness only'
                [System.IO.File]::AppendAllText($cachePath, "windows_url=https://attacker.invalid/payload.zip`nimmutable=1`n", [System.Text.UTF8Encoding]::new($false))
                $cache = Read-SelfUpdateCache -Path $cachePath
                Assert-Equal -Expected 123 -Actual ([int64]$cache.CheckedAt) -Message 'cache should read checked_at'
                Assert-Equal -Expected 'v2.1.0' -Actual $cache.LatestTag -Message 'cache should read latest_tag'
                Assert-True -Condition ($cache.PSObject.Properties.Name -notcontains 'WindowsUrl') -Message 'legacy trust fields must not be exposed from cache reads'
                Assert-True -Condition ($cache.PSObject.Properties.Name -notcontains 'Immutable') -Message 'legacy trust fields must be ignored'
            }
        }
    }
}

if (Should-RunTest 'native payload fresh newer-version tag-only cache fetches live metadata') {
    Invoke-TestCase 'native payload fresh newer-version tag-only cache fetches live metadata' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
            $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
            $localAppData = Join-Path $installRoot 'localappdata'
            $markerPath = Join-Path $installRoot 'live-metadata-marker.txt'
            $null = New-Item -ItemType Directory -Path $localAppData -Force

            & {
                . $payloadSource
                $script:UpdatesVersion = $previousReleaseVersion
                $script:InstallRoot = $installRoot
                $script:JsonMode = $false
                $script:LogLevel = 'debug'
                $script:LogLevelNum = 3
                $script:DryRun = $false
                $script:SelfUpdate = $true
                $script:ForceSelfUpdate = $false
                $env:LOCALAPPDATA = $localAppData

                function Test-InstallRootWritable { return $true }
                function Test-GitCheckout { return $false }
                function Test-SymlinkedInstall { return $false }
                function Get-LatestReleaseMetadata {
                    [System.IO.File]::WriteAllText($markerPath, 'fetched')
                    return [pscustomobject]@{
                        tag_name   = 'v2.0.0'
                        draft      = $false
                        prerelease = $false
                        immutable  = $true
                        assets     = @()
                    }
                }

                $cachePath = Get-SelfUpdateCachePath
                $null = Write-SelfUpdateCache -Path $cachePath -CheckedAt (Get-SelfUpdateEpoch) -LatestTag "v$currentReleaseVersion"
                $result = Invoke-WindowsSelfUpdate -OriginalArgs @()
                Assert-True -Condition ($null -eq $result) -Message 'tag-only newer-version cache should still exit cleanly after live metadata fallback'
            }

            Assert-FileExists -Path $markerPath -Message 'tag-only newer-version cache should fetch live metadata'
            Assert-Equal -Expected 'fetched' -Actual ((Get-Content -LiteralPath $markerPath -Raw).Trim()) -Message 'live metadata fallback marker mismatch'
        }
    }
}

if (Should-RunTest 'native payload force self-update bypasses fresh cache') {
    Invoke-TestCase 'native payload force self-update bypasses fresh cache' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
            $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
            $localAppData = Join-Path $installRoot 'localappdata'
            $markerPath = Join-Path $installRoot 'force-self-update-marker.txt'
            $null = New-Item -ItemType Directory -Path $localAppData -Force

            & {
                . $payloadSource
                $script:UpdatesVersion = $previousReleaseVersion
                $script:InstallRoot = $installRoot
                $script:JsonMode = $false
                $script:LogLevel = 'debug'
                $script:LogLevelNum = 3
                $script:DryRun = $false
                $script:SelfUpdate = $true
                $script:ForceSelfUpdate = $true
                $env:LOCALAPPDATA = $localAppData

                function Test-InstallRootWritable { return $true }
                function Test-GitCheckout { return $false }
                function Test-SymlinkedInstall { return $false }
                function Get-LatestReleaseMetadata {
                    [System.IO.File]::WriteAllText($markerPath, 'fetched')
                    return [pscustomobject]@{
                        tag_name   = 'v2.0.0'
                        draft      = $false
                        prerelease = $false
                        immutable  = $true
                        assets     = @()
                    }
                }

                $cachePath = Get-SelfUpdateCachePath
                $null = Write-SelfUpdateCache -Path $cachePath -CheckedAt (Get-SelfUpdateEpoch) -LatestTag 'v2.0.0'
                $result = Invoke-WindowsSelfUpdate -OriginalArgs @('--self-update')
                Assert-True -Condition ($null -eq $result) -Message 'force-refresh current-version check should still exit cleanly'
            }

            Assert-FileExists -Path $markerPath -Message '--self-update should bypass a fresh cache and fetch live metadata'
            Assert-Equal -Expected 'fetched' -Actual ((Get-Content -LiteralPath $markerPath -Raw).Trim()) -Message 'live metadata marker mismatch'
        }
    }
}

if (Should-RunTest 'native payload runs its modules when self-update goes wrong') {
    Invoke-TestCase 'native payload runs its modules when self-update goes wrong' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $currentReleaseVersion -WithReceipt
            $savedEnvironment = @{ LOCALAPPDATA = $env:LOCALAPPDATA; TEMP = $env:TEMP; TMP = $env:TMP }
            $newer = [pscustomobject]@{
                tag_name   = 'v99.0.0'
                draft      = $false
                prerelease = $false
                immutable  = $true
                assets     = @('updates-windows.zip', 'updates-release.json', 'SHA256SUMS' | ForEach-Object { [pscustomobject]@{ name = $_; digest = 'sha256:0'; browser_download_url = 'https://example.invalid/' } })
            }
            try {
                foreach ($case in @(
                    @{ Name = 'a proxy page'; Fetch = { '<html>blocked</html>' }; Warning = 'updates: self-update failed; continuing.' },
                    @{ Name = 'an empty answer'; Fetch = { }; Warning = 'updates: self-update failed; continuing.' },
                    @{ Name = 'no network'; Fetch = { throw 'offline' }; Warning = '' },
                    @{ Name = 'no network for --self-update'; Fetch = { throw 'offline' }; Arguments = @('--self-update'); Warning = 'updates: self-update metadata fetch failed; continuing.' },
                    @{ Name = 'no temp drive'; Fetch = { $newer }; Temp = 'Q:\missing'; Warning = 'updates: self-update failed; continuing.' }
                )) {
                    & {
                        . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                        $script:InstallRoot = $installRoot
                        $script:EffectiveCliArgs = @('--no-config', '--no-color', '--no-emoji') + @($case['Arguments'] | Where-Object { $_ })
                        $env:LOCALAPPDATA = Join-Path $installRoot $case.Name
                        if ($case['Temp']) { $env:TEMP = $env:TMP = $case.Temp }
                        function Test-GitCheckout { return $false }
                        function Get-LatestReleaseMetadata { & $case.Fetch }
                        function Invoke-SelectedModules { return 5 }
                        Assert-Equal -Expected 5 -Actual (Invoke-UpdatesMain) -Message ('the modules should run after {0}' -f $case.Name)
                        $warnings = @($script:RunWarnings | ForEach-Object Message | Where-Object { $_ -notmatch 'self-update available' })
                        Assert-Equal -Expected $case.Warning -Actual ($warnings -join '|') -Message ('warnings after {0}' -f $case.Name)
                    }
                }
            } finally {
                foreach ($name in $savedEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name]) }
            }
        }
    }
}

if (Should-RunTest 'native payload self-update continues when asset download retries fail') {
    Invoke-TestCase 'native payload self-update continues when asset download retries fail' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
            $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
            $logPath = Join-Path $installRoot 'self-update.log'

            & {
                . $payloadSource
                $script:UpdatesVersion = $previousReleaseVersion
                $script:InstallRoot = $installRoot
                $script:LogFile = $logPath
                $script:JsonMode = $false
                $script:LogLevel = 'debug'
                $script:LogLevelNum = 3
                $script:DryRun = $false
                $script:SelfUpdate = $true

                function Test-InstallRootWritable { return $true }
                function Test-GitCheckout { return $false }
                function Test-SymlinkedInstall { return $false }
                function Get-LatestReleaseMetadata {
                    return [pscustomobject]@{
                        tag_name   = "v$currentReleaseVersion"
                        draft      = $false
                        prerelease = $false
                        immutable  = $true
                        assets     = @(
                            [pscustomobject]@{ name = 'updates-windows.zip'; digest = 'sha256:deadbeef'; browser_download_url = 'https://example.invalid/updates-windows.zip' },
                            [pscustomobject]@{ name = 'updates-release.json'; digest = 'sha256:deadbeef'; browser_download_url = 'https://example.invalid/updates-release.json' },
                            [pscustomobject]@{ name = 'SHA256SUMS'; digest = 'sha256:deadbeef'; browser_download_url = 'https://example.invalid/SHA256SUMS' }
                        )
                    }
                }
                function Invoke-WebRequest { throw 'simulated download failure' }

                Ensure-LogFileReady
                $result = Invoke-WindowsSelfUpdate -OriginalArgs @()
                Assert-True -Condition ($null -eq $result) -Message 'download failure should stay non-fatal and skip relaunch'
            }

            Assert-Equal -Expected $previousReleaseVersion -Actual ((Get-Content -LiteralPath (Join-Path $installRoot 'current.txt') -Raw).Trim()) -Message 'download failure should leave current.txt unchanged'
            Assert-Match -Text (Get-Content -LiteralPath $logPath -Raw) -Pattern 'self-update asset download or staging failed; continuing' -Message 'download failure should emit the non-fatal warning'
        }
    }
}

if (Should-RunTest 'native payload hard-errors when UPDATES_SELF_UPDATE_REPO is set') {
    Invoke-TestCase 'native payload hard-errors when UPDATES_SELF_UPDATE_REPO is set' {
        Invoke-WithTempInstall {
            param($installRoot)

            Copy-RepoWindowsBootstrap -RepoRoot $repoRoot -InstallRoot $installRoot
            $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
            New-VersionedPayload -InstallRoot $installRoot -Version '2.0.0' -PayloadPath $payloadSource
            Set-VersionPointers -InstallRoot $installRoot -CurrentVersion '2.0.0'
            Write-InstallReceipt -InstallRoot $installRoot -InstalledVersion '2.0.0'

            $emptyPath = Join-Path $installRoot 'empty-path'
            $null = New-Item -ItemType Directory -Path $emptyPath -Force

            foreach ($overrideValue in @('other/repo', '')) {
                $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-color', '--no-emoji', '--json') -Environment @{
                    PATH                     = $emptyPath
                    UPDATES_SELF_UPDATE_REPO = $overrideValue
                }

                Assert-Equal -Expected 2 -Actual $result.ExitCode -Message 'custom self-update repo override should be a usage error on Windows v2'
                Assert-Match -Text $result.Stderr -Pattern '(?m)^ERROR: UPDATES_SELF_UPDATE_REPO' -Message 'error should reference UPDATES_SELF_UPDATE_REPO explicitly'
                Assert-Equal -Expected 'error' -Actual (($result.Stdout | ConvertFrom-Json).event) -Message '--json should report the error as an event'
                Assert-Match -Text $result.Output -Pattern '(?i)(not supported|no longer supported|unsupported)' -Message 'error should explain that custom self-update repos are not supported'
            }
        }
    }
}

if (Should-RunTest 'native payload self-update skips on release digest mismatch') {
    Invoke-TestCase 'native payload self-update skips on release digest mismatch' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
            $fixture = New-SelfUpdateFixture -Root $installRoot -Version $currentReleaseVersion
            $logPath = Join-Path $installRoot 'self-update.log'
            $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
            $localAppData = Join-Path $installRoot 'localappdata'
            $null = New-Item -ItemType Directory -Path $localAppData -Force

            & {
                . $payloadSource
                $script:UpdatesVersion = $previousReleaseVersion
                $script:InstallRoot = $installRoot
                $script:LogFile = $logPath
                $script:JsonMode = $false
                $script:LogLevel = 'info'
                $script:LogLevelNum = 2
                $script:DryRun = $false
                $script:SelfUpdate = $true
                $env:LOCALAPPDATA = $localAppData

                function Test-InstallRootWritable { return $true }
                function Test-GitCheckout { return $false }
                function Test-SymlinkedInstall { return $false }
                function Get-LatestReleaseMetadata {
                    return [pscustomobject]@{
                        tag_name   = "v$currentReleaseVersion"
                        draft      = $false
                        prerelease = $false
                        immutable  = $true
                        assets     = @(
                            [pscustomobject]@{ name = 'updates-windows.zip'; digest = 'sha256:deadbeef'; browser_download_url = 'https://example.invalid/updates-windows.zip' },
                            [pscustomobject]@{ name = 'updates-release.json'; digest = $fixture.ReleaseDigest; browser_download_url = 'https://example.invalid/updates-release.json' },
                            [pscustomobject]@{ name = 'SHA256SUMS'; digest = $fixture.SumsDigest; browser_download_url = 'https://example.invalid/SHA256SUMS' }
                        )
                    }
                }
                function Invoke-WebRequest {
                    param([string]$Uri, $Headers, [string]$OutFile, [int]$TimeoutSec)
                    switch ($Uri) {
                        'https://example.invalid/updates-windows.zip' { Copy-Item -LiteralPath $fixture.ZipPath -Destination $OutFile -Force }
                        'https://example.invalid/updates-release.json' { Copy-Item -LiteralPath $fixture.ReleaseManifest -Destination $OutFile -Force }
                        'https://example.invalid/SHA256SUMS' { Copy-Item -LiteralPath $fixture.SumsPath -Destination $OutFile -Force }
                        default { throw "Unexpected download URI: $Uri" }
                    }
                }
                function Invoke-SelfUpdatedRelaunch { throw 'a release with the wrong digest must not be relaunched' }

                Ensure-LogFileReady
                $null = Invoke-WindowsSelfUpdate -OriginalArgs @('--self-update')
            }

            Assert-Equal -Expected $previousReleaseVersion -Actual ((Get-Content -LiteralPath (Join-Path $installRoot 'current.txt') -Raw).Trim()) -Message 'digest mismatch should leave current.txt unchanged'
            Assert-Match -Text (Get-Content -LiteralPath $logPath -Raw) -Pattern 'zip digest mismatch' -Message 'digest mismatch should be logged'
        }
    }
}

if (Should-RunTest 'native payload skips self-update when install receipt is missing') {
    Invoke-TestCase 'native payload skips self-update when install receipt is missing' {
        Invoke-WithTempInstall {
            param($installRoot)

            Copy-RepoWindowsBootstrap -RepoRoot $repoRoot -InstallRoot $installRoot
            $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
            New-VersionedPayload -InstallRoot $installRoot -Version '2.0.0' -PayloadPath $payloadSource
            Set-VersionPointers -InstallRoot $installRoot -CurrentVersion '2.0.0'

            $emptyPath = Join-Path $installRoot 'empty-path'
            $null = New-Item -ItemType Directory -Path $emptyPath -Force

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-color', '--no-emoji') -Environment @{
                PATH = $emptyPath
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'missing install receipt should skip self-update, not fail the run'
            Assert-Match -Text $result.Output -Pattern '(?is)(receipt.*self-update|self-update.*receipt)' -Message 'missing receipt should be called out in output'
        }
    }
}

if (Should-RunTest 'native payload skips self-update when install receipt is damaged') {
    Invoke-TestCase 'native payload skips self-update when install receipt is damaged' {
        Invoke-WithTempInstall {
            param($installRoot)
            & {
                . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                $script:InstallRoot = $installRoot
                foreach ($content in @('', 'null', '{}', '[]', '{"kind":"standalone","channel":"github-release","source_repo":"amanthanvi/updates"}')) {
                    Write-Utf8NoBom -Path (Join-Path $installRoot 'install-source.json') -Content $content
                    $script:RunWarnings.Clear()
                    Assert-True -Condition ($null -eq (Get-InstallReceipt)) -Message "the receipt '$content' should not be accepted"
                    Assert-Equal -Expected 'updates: self-update skipped because install-source.json is invalid.' -Actual ($script:RunWarnings[0].Message) -Message "the receipt '$content' should be named as the reason"
                }
            }
        }
    }
}

if (Should-RunTest 'native payload self-update skips when extracted payload manifest is invalid') {
    Invoke-TestCase 'native payload self-update skips when extracted payload manifest is invalid' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
            $fixture = New-SelfUpdateFixture -Root $installRoot -Version $currentReleaseVersion -PayloadBootstrapMin 99
            $logPath = Join-Path $installRoot 'self-update.log'
            $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
            $localAppData = Join-Path $installRoot 'localappdata'
            $null = New-Item -ItemType Directory -Path $localAppData -Force

            & {
                . $payloadSource
                $script:UpdatesVersion = $previousReleaseVersion
                $script:InstallRoot = $installRoot
                $script:LogFile = $logPath
                $script:JsonMode = $false
                $script:LogLevel = 'info'
                $script:LogLevelNum = 2
                $script:DryRun = $false
                $script:SelfUpdate = $true
                $env:LOCALAPPDATA = $localAppData

                function Test-InstallRootWritable { return $true }
                function Test-GitCheckout { return $false }
                function Test-SymlinkedInstall { return $false }
                function Get-LatestReleaseMetadata {
                    return [pscustomobject]@{
                        tag_name   = "v$currentReleaseVersion"
                        draft      = $false
                        prerelease = $false
                        immutable  = $true
                        assets     = @(
                            [pscustomobject]@{ name = 'updates-windows.zip'; digest = $fixture.ZipDigest; browser_download_url = 'https://example.invalid/updates-windows.zip' },
                            [pscustomobject]@{ name = 'updates-release.json'; digest = $fixture.ReleaseDigest; browser_download_url = 'https://example.invalid/updates-release.json' },
                            [pscustomobject]@{ name = 'SHA256SUMS'; digest = $fixture.SumsDigest; browser_download_url = 'https://example.invalid/SHA256SUMS' }
                        )
                    }
                }
                function Invoke-WebRequest {
                    param([string]$Uri, $Headers, [string]$OutFile, [int]$TimeoutSec)
                    switch ($Uri) {
                        'https://example.invalid/updates-windows.zip' { Copy-Item -LiteralPath $fixture.ZipPath -Destination $OutFile -Force }
                        'https://example.invalid/updates-release.json' { Copy-Item -LiteralPath $fixture.ReleaseManifest -Destination $OutFile -Force }
                        'https://example.invalid/SHA256SUMS' { Copy-Item -LiteralPath $fixture.SumsPath -Destination $OutFile -Force }
                        default { throw "Unexpected download URI: $Uri" }
                    }
                }
                function Invoke-SelfUpdatedRelaunch { throw 'a release with an invalid manifest must not be relaunched' }

                Ensure-LogFileReady
                $null = Invoke-WindowsSelfUpdate -OriginalArgs @('--self-update')
            }

            Assert-Equal -Expected $previousReleaseVersion -Actual ((Get-Content -LiteralPath (Join-Path $installRoot 'current.txt') -Raw).Trim()) -Message 'invalid extracted manifest should leave current.txt unchanged'
            Assert-Match -Text (Get-Content -LiteralPath $logPath -Raw) -Pattern 'extracted manifest is invalid' -Message 'invalid extracted manifest should be logged'
        }
    }
}

if (Should-RunTest 'native payload skips self-update when install receipt source_repo mismatches') {
    Invoke-TestCase 'native payload skips self-update when install receipt source_repo mismatches' {
        Invoke-WithTempInstall {
            param($installRoot)

            Copy-RepoWindowsBootstrap -RepoRoot $repoRoot -InstallRoot $installRoot
            $payloadSource = Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot
            New-VersionedPayload -InstallRoot $installRoot -Version '2.0.0' -PayloadPath $payloadSource
            Set-VersionPointers -InstallRoot $installRoot -CurrentVersion '2.0.0'
            Write-InstallReceipt -InstallRoot $installRoot -InstalledVersion '2.0.0' -SourceRepo 'someone/else'

            $emptyPath = Join-Path $installRoot 'empty-path'
            $null = New-Item -ItemType Directory -Path $emptyPath -Force

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-color', '--no-emoji') -Environment @{
                PATH = $emptyPath
            }

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'mismatched install receipt should skip self-update, not fail the run'
            Assert-Match -Text $result.Output -Pattern '(?is)(receipt.*source_repo|source_repo.*receipt|receipt.*mismatch)' -Message 'receipt source_repo mismatch should be visible in output'
        }
    }
}

if (Should-RunTest 'native registry owns every supported Windows handler') {
    Invoke-TestCase 'native registry owns every supported Windows handler' {
        & {
            . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
            foreach ($module in @($script:ModuleRegistry | Where-Object { $_.Platforms -contains 'windows' })) {
                Assert-True -Condition (-not [string]::IsNullOrWhiteSpace([string]$module.Handler)) -Message ("Windows module {0} should own a handler" -f $module.Name)
                Assert-True -Condition ($null -ne (Get-Command -Name $module.Handler -CommandType Function -ErrorAction SilentlyContinue)) -Message ("handler {0} should exist" -f $module.Handler)
            }
        }
    }
}

if (Should-RunTest 'native payload runs Claude and Pi update modules') {
    Invoke-TestCase 'native payload runs Claude and Pi update modules' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $currentReleaseVersion
            $stubDir = Join-Path $installRoot 'stubs'
            $log = Join-Path $installRoot 'ai-modules.log'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'claude.cmd') -Lines @(('echo claude:%*>>"{0}"' -f $log))
            Write-CmdStub -Path (Join-Path $stubDir 'pi.cmd') -Lines @(('echo pi:%*>>"{0}"' -f $log))
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'claude,pi', '--no-emoji', '--no-color') -Environment @{ PATH = $stubDir }
            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message "Claude/Pi modules should succeed`n$($result.Output)"
            $calls = Get-Content -LiteralPath $log -Raw
            Assert-Match -Text $calls -Pattern '(?m)^claude:update\s*$' -Message 'Claude module should follow the configured release channel'
            Assert-Match -Text $calls -Pattern '(?m)^pi:update --all\s*$' -Message 'Pi module should run pi update --all'
        }
    }
}

if (Should-RunTest 'native Claude and Pi modules cover missing dry-run failure strict and JSON') {
    Invoke-TestCase 'native Claude and Pi modules cover missing dry-run failure strict and JSON' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $currentReleaseVersion
            $emptyPath = Join-Path $installRoot 'empty'
            $null = New-Item -ItemType Directory -Path $emptyPath
            $missing = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'claude', '--no-emoji') -Environment @{ PATH = $emptyPath }
            Assert-Equal -Expected 1 -Actual $missing.ExitCode -Message 'explicit missing Claude dependency should fail the run'
            $missingPi = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'pi', '--no-emoji') -Environment @{ PATH = $emptyPath }
            Assert-Equal -Expected 1 -Actual $missingPi.ExitCode -Message 'explicit missing Pi dependency should fail the run'
            Assert-Match -Text $missingPi.Output -Pattern '(?i)pi not found' -Message 'missing Pi dependency should be explicit'

            $stubDir = Join-Path $installRoot 'stubs'
            $log = Join-Path $installRoot 'ai-matrix.log'
            $null = New-Item -ItemType Directory -Path $stubDir
            Write-CmdStub -Path (Join-Path $stubDir 'claude.cmd') -Lines @(('echo claude:%*>>"{0}"' -f $log))
            Write-CmdStub -Path (Join-Path $stubDir 'pi.cmd') -Lines @(('echo pi:%*>>"{0}"' -f $log))
            $dry = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'claude,pi', '--dry-run', '--no-emoji') -Environment @{ PATH = $stubDir }
            Assert-Equal -Expected 0 -Actual $dry.ExitCode -Message 'Claude/Pi dry-run should succeed'
            Assert-True -Condition (-not (Test-Path -LiteralPath $log)) -Message 'Claude/Pi dry-run must not invoke commands'
            Assert-Match -Text $dry.Output -Pattern '(?i)DRY RUN: .*claude(\.cmd)? update' -Message 'Claude dry-run command should be visible'
            Assert-Match -Text $dry.Output -Pattern '(?i)DRY RUN: .*pi(\.cmd)? update' -Message 'Pi dry-run command should be visible'

            Write-Utf8NoBom -Path (Join-Path $stubDir 'claude.cmd') -Content "@echo off`r`necho claude-failed`r`nexit /b 7`r`n"
            Write-CmdStub -Path (Join-Path $stubDir 'pi.cmd') -Lines @(('echo pi:%*>>"{0}"' -f $log))
            $strict = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'claude,pi', '--strict', '--json', '--no-emoji') -Environment @{ PATH = $stubDir }
            Assert-Equal -Expected 1 -Actual $strict.ExitCode -Message 'Claude command failure should fail the run'
            Assert-True -Condition (-not (Test-Path -LiteralPath $log)) -Message 'strict mode must stop before Pi after Claude failure'
            $events = @($strict.Stdout -split "`r?`n" | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
            Assert-True -Condition ($null -ne ($events | Where-Object { $_.event -eq 'module_start' -and $_.PSObject.Properties['module'] -and $_.module -eq 'claude' } | Select-Object -First 1)) -Message 'JSON should include Claude start event'
            Assert-True -Condition ($null -ne ($events | Where-Object { $_.event -eq 'module_end' -and $_.PSObject.Properties['module'] -and $_.module -eq 'claude' -and $_.status -eq 'fail' } | Select-Object -First 1)) -Message 'JSON should include Claude failure event'
            Assert-True -Condition ($null -eq ($events | Where-Object { $_.PSObject.Properties['module'] -and $_.module -eq 'pi' } | Select-Object -First 1)) -Message 'strict JSON must not include Pi events'

            Write-CmdStub -Path (Join-Path $stubDir 'claude.cmd') -Lines @(('echo claude:%*>>"{0}"' -f $log))
            Write-Utf8NoBom -Path (Join-Path $stubDir 'pi.cmd') -Content "@echo off`r`necho pi-failed`r`nexit /b 9`r`n"
            $piFailure = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'pi', '--json', '--no-emoji') -Environment @{ PATH = $stubDir }
            Assert-Equal -Expected 1 -Actual $piFailure.ExitCode -Message 'Pi command failure should fail non-strict run'
            $piEvents = @($piFailure.Stdout -split "`r?`n" | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
            Assert-True -Condition ($null -ne ($piEvents | Where-Object { $_.event -eq 'module_end' -and $_.module -eq 'pi' -and $_.status -eq 'fail' } | Select-Object -First 1)) -Message 'JSON should include Pi failure event'
        }
    }
}

if (Should-RunTest 'native payload runs Skills update module') {
    Invoke-TestCase 'native payload runs Skills update module' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $currentReleaseVersion
            $stubDir = Join-Path $installRoot 'stubs'
            $log = Join-Path $installRoot 'skills-module.log'
            $projectDir = Join-Path $installRoot 'project with spaces'
            $cwdLog = Join-Path $installRoot 'skills-cwd.log'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            $null = New-Item -ItemType Directory -Path $projectDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'skills.cmd') -Lines @(
                ('echo skills:%*>>"{0}"' -f $log),
                ('cd >"{0}"' -f $cwdLog)
            )
            $result = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', (Join-Path $installRoot 'updates.ps1'), '--no-self-update', '--only', 'skills', '--no-emoji', '--no-color') -WorkingDirectory $projectDir -Environment @{ PATH = $stubDir }
            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message "Skills module should succeed`n$($result.Output)"
            $calls = Get-Content -LiteralPath $log -Raw
            Assert-Match -Text $calls -Pattern '(?m)^skills:update --global\s*$' -Message 'Skills module should update only global skills by default'
            Assert-Equal -Expected $installRoot -Actual (Get-Content -LiteralPath $cwdLog -Raw).Trim() -Message 'Skills should run outside the caller project unless it updates that project'

            $emptyPath = Join-Path $installRoot 'empty-skills-path'
            $null = New-Item -ItemType Directory -Path $emptyPath -Force
            $missing = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'skills', '--no-emoji') -Environment @{ PATH = $emptyPath }
            Assert-Equal -Expected 1 -Actual $missing.ExitCode -Message 'explicit missing Skills dependency should fail the run'
            Assert-Match -Text $missing.Output -Pattern '(?i)skills not found' -Message 'missing Skills dependency should be explicit'

            $npxLog = Join-Path $installRoot 'skills-npx.log'
            Write-CmdStub -Path (Join-Path $stubDir 'npx.cmd') -Lines @(
                ('echo npx:%*>>"{0}"' -f $npxLog),
                ('cd >"{0}"' -f $cwdLog),
                'set answer=none',
                'set /p answer=',
                ('echo input:%answer%>>"{0}"' -f $npxLog)
            )
            Remove-Item -LiteralPath (Join-Path $stubDir 'skills.cmd') -Force
            $noNpx = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'skills', '--no-emoji') -Environment @{ PATH = $stubDir; HOME = $installRoot }
            Assert-Equal -Expected 1 -Actual $noNpx.ExitCode -Message 'npx must not run unless SKILLS_NPX=1'
            Assert-Match -Text $noNpx.Output -Pattern 'skills not found \(set SKILLS_NPX=1 in ~/\.updatesrc to run it through npx\)' -Message 'the error should name the setting'
            Assert-True -Condition (-not (Test-Path -LiteralPath $npxLog)) -Message 'npx must not have started'
            Write-Utf8NoBom -Path (Join-Path $installRoot '.updatesrc') -Content "SKILLS_NPX=1`nSKILLS_PROJECT=1`n"
            $fallback = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', (Join-Path $installRoot 'updates.ps1'), '--no-self-update', '--only', 'skills', '--non-interactive', '--no-emoji', '--no-color') -WorkingDirectory $projectDir -Environment @{ PATH = $stubDir; HOME = $installRoot }
            Assert-Equal -Expected 0 -Actual $fallback.ExitCode -Message "Skills npx fallback should succeed`n$($fallback.Output)"
            $npxCalls = Get-Content -LiteralPath $npxLog -Raw
            Assert-Match -Text $npxCalls -Pattern '(?m)^npx:--yes skills update --project --global\s*$' -Message 'npx fallback should update both scopes, and never approve flagged updates with --yes'
            Assert-Match -Text $npxCalls -Pattern '(?m)^input:none\s*$' -Message 'skills should get no input'
            Assert-Equal -Expected $projectDir -Actual (Get-Content -LiteralPath $cwdLog -Raw).Trim() -Message 'npx skills should retain the caller project directory'
        }
    }
}

if (Should-RunTest 'native Skills module uses the current folder only for its project') {
    Invoke-TestCase 'native Skills module uses the current folder only for its project' {
        # PowerShell puts its provider in front of the path of a network folder.
        Push-Location ('Microsoft.PowerShell.Core\FileSystem::{0}' -f $repoRoot)
        try {
            & {
                . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                function Resolve-ApplicationCommand { return $script:SkillsCommand }
                function Write-WarnLine { param([string]$Message) $script:SkillsWarning = $Message }
                function Invoke-LoggedProcess {
                    param([string]$FilePath, [string[]]$ArgumentList, [string]$WorkingDirectory = 'install folder', [switch]$NoInput)
                    $script:SkillsRun = '{0} in {1}' -f ($ArgumentList -join ' '), $WorkingDirectory
                    return [pscustomobject]@{ ExitCode = 0; Stdout = ''; Stderr = ''; Output = '' }
                }
                $script:SkillsCommand = 'skills.cmd'
                $script:SkillsWarning = ''
                Assert-Equal -Expected 0 -Actual (Invoke-ModuleSkills) -Message 'the Skills module should succeed'
                Assert-Equal -Expected 'update --global in install folder' -Actual $script:SkillsRun -Message 'npx would run a copy of skills that the current folder brings along'
                $script:SkillsProject = $true
                Assert-Equal -Expected 0 -Actual (Invoke-ModuleSkills) -Message 'the Skills module should succeed for a project'
                Assert-Equal -Expected "update --project --global in $repoRoot" -Actual $script:SkillsRun -Message 'skills should get a path that a process can start in'

                function Get-Location { return [pscustomobject]@{ ProviderPath = '\\server\share' } }
                Assert-Equal -Expected 0 -Actual (Invoke-ModuleSkills) -Message 'the Skills module should succeed in a network folder'
                Assert-Equal -Expected 'update --global in install folder' -Actual $script:SkillsRun -Message 'cmd.exe would look for the project in the Windows folder'
                Assert-Match -Text $script:SkillsWarning -Pattern 'network folder' -Message 'the project that is left out should be mentioned'
                $script:SkillsCommand = 'skills.exe'
                $null = Invoke-ModuleSkills
                Assert-Equal -Expected 'update --project --global in \\server\share' -Actual $script:SkillsRun -Message 'a program that is not a batch file can start in a network folder'
            }
        } finally {
            Pop-Location
        }
    }
}

if (Should-RunTest 'install-windows.ps1 repairs a damaged payload that still has the right version') {
    Invoke-TestCase 'install-windows.ps1 repairs a damaged payload that still has the right version' {
        Invoke-WithTempInstall {
            param($installRoot)
            $installArgs = @('-NoLogo', '-NoProfile', '-File', (Join-Path $repoRoot 'install-windows.ps1'), '-InstallRoot', $installRoot, '-SourceRoot', $repoRoot, '-Version', $currentReleaseVersion)
            $initial = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList $installArgs -WorkingDirectory $repoRoot
            Assert-Equal -Expected 0 -Actual $initial.ExitCode -Message "initial install should succeed`n$($initial.Output)"
            $versionsRoot = Join-Path $installRoot 'versions'
            $payloadPath = Join-Path $versionsRoot (Join-Path $currentReleaseVersion 'updates-main.ps1')
            $goodHash = (Get-FileHash -LiteralPath $payloadPath).Hash
            Add-Content -LiteralPath $payloadPath -Value 'throw "damaged"'
            $damagedHash = (Get-FileHash -LiteralPath $payloadPath).Hash

            $failed = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList $installArgs -WorkingDirectory $repoRoot -Environment @{ UPDATES_INSTALL_TESTING = '1'; UPDATES_INSTALL_FAIL_AFTER = 'payload-aside' }
            Assert-True -Condition ($failed.ExitCode -ne 0) -Message 'the injected failure should fail the installer'
            Assert-Equal -Expected $damagedHash -Actual (Get-FileHash -LiteralPath $payloadPath).Hash -Message 'a failed swap should put the old folder back'

            $repair = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList $installArgs -WorkingDirectory $repoRoot
            Assert-Equal -Expected 0 -Actual $repair.ExitCode -Message "reinstall should succeed`n$($repair.Output)"
            Assert-Equal -Expected $goodHash -Actual (Get-FileHash -LiteralPath $payloadPath).Hash -Message 'reinstall should restore the payload'
            Assert-Equal -Expected 1 -Actual @(Get-ChildItem -LiteralPath $versionsRoot).Count -Message 'no staging folder should remain'
        }
    }
}

if (Should-RunTest 'native payload refuses an option as the --log-file path') {
    Invoke-TestCase 'native payload refuses an option as the --log-file path' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stubs'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            $log = Join-Path $installRoot 'pi.log'
            Write-CmdStub -Path (Join-Path $stubDir 'pi.cmd') -Lines @(('echo pi:%*>>"{0}"' -f $log))
            foreach ($option in @('--dry-run', '--doctor', '-n', '-h')) {
                $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'pi', '--log-file', $option) -Environment @{ PATH = $stubDir; HOME = $installRoot }
                Assert-Equal -Expected 2 -Actual $result.ExitCode -Message ("--log-file {0} should be a usage error" -f $option)
                Assert-Match -Text $result.Output -Pattern ([regex]::Escape(('--log-file requires a path (got the option {0}; for a file with that name, use .\{0})' -f $option))) -Message 'the error should name the option'
                Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $installRoot $option))) -Message 'no file named after the option should be created'
            }
            Assert-True -Condition (-not (Test-Path -LiteralPath $log)) -Message 'no module should have run'

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--log-file', (Join-Path $installRoot 'new\u.log'), '--only', 'nope') -Environment @{ PATH = $stubDir; HOME = $installRoot }
            Assert-Equal -Expected 2 -Actual $result.ExitCode -Message "a usage error should exit 2 before the log's folder exists`n$($result.Output)"
            Assert-NotMatch -Text $result.Output -Pattern 'payload launch failed' -Message 'only the usage error should be shown'
        }
    }
}

if (Should-RunTest 'native payload writes one log file wherever the session started') {
    Invoke-TestCase 'native payload writes one log file wherever the session started' {
        $root = New-TestRoot -Prefix 'updates-native-log'
        Push-Location -LiteralPath $root
        try {
            & {
                . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                $script:LogFile = 'u.log'
                Ensure-LogFileReady
                Write-HumanLine 'from updates'
                Write-ProcessResultOutput ([pscustomobject]@{ Stdout = "from the tool`n"; Stderr = ''; Output = "from the tool`n" })
                Assert-Match -Text (Get-Content -LiteralPath (Join-Path $root 'u.log') -Raw) -Pattern '^from updates\r?\nfrom the tool\n$' -Message 'a relative --log-file should get everything'
            }
        } finally {
            Pop-Location
            Remove-TestRoot -Path $root
        }
    }
}

if (Should-RunTest 'native JSON lines do not depend on the code page or regional format') {
    Invoke-TestCase 'native JSON lines do not depend on the code page or regional format' {
        & {
            . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
            $script:JsonMode = $true
            $savedCulture = [cultureinfo]::CurrentCulture
            $savedOut = [Console]::Out
            $writer = [System.IO.StringWriter]::new()
            # A Buddhist calendar, and a time separator as in Finland.
            $culture = [cultureinfo]::new('th-TH', $false)
            $culture.DateTimeFormat.TimeSeparator = '.'
            try {
                [cultureinfo]::CurrentCulture = $culture
                [Console]::SetOut($writer)
                Write-JsonEvent @{ event = 'log'; message = "J$([char]0xFC)rgen" }
            } finally {
                [Console]::SetOut($savedOut)
                [cultureinfo]::CurrentCulture = $savedCulture
            }
            $line = $writer.ToString()
            Assert-NotMatch -Text $line -Pattern '[^\x00-\x7F]' -Message 'a code page can lose any other character'
            Assert-Equal -Expected "J$([char]0xFC)rgen" -Actual ($line | ConvertFrom-Json).message -Message 'the message should survive'
            Assert-Match -Text $line -Pattern '"timestamp":"20\d\d-\d\d-\d\dT\d\d:\d\d:\d\dZ"' -Message 'the timestamp should be ISO 8601'
        }
    }
}

if (Should-RunTest 'native config accepts a value that is a single quote') {
    Invoke-TestCase 'native config accepts a value that is a single quote' {
        $root = New-TestRoot -Prefix 'updates-native-config'
        try {
            & {
                . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                $config = Join-Path $root '.updatesrc'
                Write-Utf8NoBom -Path $config -Content "UNKNOWN='`nGO_BINARIES=`"`nNODE_NPM_INSTALL_FLAGS=`"--a --b`"`n"
                function Get-ConfigPath { return $config }
                Read-Config
                Assert-Equal -Expected '"' -Actual $script:GoBinaries -Message 'the character is kept, as in Bash'
                Assert-Equal -Expected '--a --b' -Actual $script:NodeNpmInstallFlags -Message 'later lines should be read, without their quotes'
            }
        } finally {
            Remove-TestRoot -Path $root
        }
    }
}

if (Should-RunTest 'native durations ignore clock changes') {
    Invoke-TestCase 'native durations ignore clock changes' {
        & {
            . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
            $script:LogLevelNum = 0
            $script:Clock = [datetime]'2026-03-29T01:59:45'
            # As at the start of daylight saving time.
            function Get-Date { $script:Clock = $script:Clock.AddHours(1); return $script:Clock }
            function Get-SelectedModules { return 'pipx' }
            function Get-ModuleInventory { return $null }
            function Invoke-Module { return 0 }
            Assert-Equal -Expected 0 -Actual (Invoke-SelectedModules) -Message 'the run should succeed'
            Assert-True -Condition ($script:ModuleResults[0].Seconds -lt 60) -Message ('a quick module took {0}s' -f $script:ModuleResults[0].Seconds)
        }
    }
}

if (Should-RunTest 'native payload shows what a tool prints while it runs') {
    Invoke-TestCase 'native payload shows what a tool prints while it runs' {
        $root = New-TestRoot -Prefix 'updates-native-live'
        try {
            & {
                . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                $script:LogLevelNum = 0
                $answer = Join-Path $root 'answer.txt'
                function Write-ProcessText {
                    param([string]$Text, [switch]$IsError)
                    if ($Text.Contains('Continue?')) { Write-Utf8NoBom -Path $answer -Content 'y' }
                    throw 'a full disk, for example, must not cut the tool off'
                }
                $tool = "[Console]::Out.Write('Continue?'); foreach (`$i in 1..100) { if (Test-Path -LiteralPath '$answer') { ' yes'; exit 7 }; Start-Sleep -Milliseconds 100 }; ' no answer'"
                $result = Invoke-LoggedProcess -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-Command', $tool)
                Assert-Equal -Expected 'Continue? yes' -Actual $result.Stdout.Trim() -Message 'a question should be visible while the tool waits'
                Assert-Equal -Expected 7 -Actual $result.ExitCode -Message 'the exit code should come back'
            }
        } finally {
            Remove-TestRoot -Path $root
        }
    }
}

if (Should-RunTest 'native payload matches module names in any case') {
    Invoke-TestCase 'native payload matches module names in any case' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stubs'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            foreach ($name in @('winget', 'pi')) { Write-CmdStub -Path (Join-Path $stubDir ($name + '.cmd')) -Lines @() }
            $environment = @{ PATH = $stubDir; HOME = $installRoot }
            $common = @('--no-self-update', '--dry-run', '--no-color', '--no-emoji')

            $skip = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($common + @('--skip', 'WINGET')) -Environment $environment
            Assert-NotMatch -Text $skip.Output -Pattern '==> winget START' -Message '--skip WINGET should skip winget'
            Assert-Match -Text $skip.Output -Pattern '==> pi START' -Message '--skip WINGET should keep the other modules'

            $only = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($common + @('--only', 'WinGet')) -Environment $environment
            Assert-Match -Text $only.Output -Pattern '(?m)^==> winget END \(OK\)' -Message '--only WinGet should run winget'

            $missing = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($common + @('--only', 'RUSTUP')) -Environment $environment
            Assert-Equal -Expected 1 -Actual $missing.ExitCode -Message 'a missing tool named in --only should fail in any case'

            Write-Utf8NoBom -Path (Join-Path $installRoot '.updatesrc') -Content "SKIP_MODULES=Winget`n"
            $config = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList $common -Environment $environment
            Assert-NotMatch -Text $config.Output -Pattern '==> winget START' -Message 'SKIP_MODULES=Winget should skip winget'
        }
    }
}

if (Should-RunTest 'native payload classifies winget exit codes') {
    Invoke-TestCase 'native payload classifies winget exit codes' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stubs'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            foreach ($case in @(
                @{ Code = -1978335212; Expected = 0; Text = 'winget: nothing to upgrade\.' },
                @{ Code = -1978335189; Expected = 0; Text = 'winget: nothing to upgrade\.' },
                @{ Code = -1978334967; Expected = 0; Text = 'WARN: winget: upgrades installed; restart Windows' },
                @{ Code = -1978334965; Expected = 0; Text = 'WARN: winget: upgrades installed; restart Windows' },
                @{ Code = -1978335188; Expected = 1; Text = 'ERROR: winget: upgrade failed \(exit code 0x8A15002C\)' }
            )) {
                Write-CmdStub -Path (Join-Path $stubDir 'winget.cmd') -Lines @(('exit /b {0}' -f $case.Code))
                $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'winget', '--no-color', '--no-emoji') -Environment @{ PATH = $stubDir; HOME = $installRoot }
                Assert-Equal -Expected $case.Expected -Actual $result.ExitCode -Message ("winget exit {0}`n{1}" -f $case.Code, $result.Output)
                Assert-Match -Text $result.Output -Pattern $case.Text -Message ("winget exit {0} should be explained" -f $case.Code)
            }
        }
    }
}

if (Should-RunTest 'native payload keeps going when a tool cannot start') {
    Invoke-TestCase 'native payload keeps going when a tool cannot start' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stubs'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-Utf8NoBom -Path (Join-Path $stubDir 'claude.exe') -Content 'not a program'
            Write-CmdStub -Path (Join-Path $stubDir 'pi.cmd') -Lines @()
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'claude,pi', '--no-color', '--no-emoji') -Environment @{ PATH = $stubDir; HOME = $installRoot }
            Assert-Equal -Expected 1 -Actual $result.ExitCode -Message "the broken tool should fail the run`n$($result.Output)"
            Assert-Match -Text $result.Output -Pattern '(?m)^ERROR: claude: .+' -Message 'the error should name the module'
            Assert-Match -Text $result.Output -Pattern '(?m)^==> pi END \(OK\)' -Message 'later modules should still run'
            Assert-Match -Text $result.Output -Pattern '(?m)^==> SUMMARY ok=1 skip=0 fail=1 .*failures=claude\r?$' -Message 'the summary should still print'
        }
    }
}

if (Should-RunTest 'native payload upgrades an active virtual environment only when asked') {
    Invoke-TestCase 'native payload upgrades an active virtual environment only when asked' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stubs'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            $log = Join-Path $installRoot 'pip.log'
            # The first -c call asks for the environment. A later one would ask
            # whether the base interpreter is managed by the system: it is.
            Write-CmdStub -Path (Join-Path $stubDir 'python.cmd') -Lines @(
                'if "%~1"=="-c" (echo venv:C:\work\project\.venv& exit /b 0)',
                ('echo python:%*>>"{0}"' -f $log),
                'if "%~5"=="--outdated" echo [{"name":"django","version":"5.2","latest_version":"6.1"}]',
                'if "%~5"=="--editable" echo []'
            )
            foreach ($extra in @(@(), @('--dry-run'), @('--pip-force'), @('--require', 'python'))) {
                $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList (@('--no-self-update', '--no-color', '--no-emoji') + $extra) -Environment @{ PATH = $stubDir; HOME = $installRoot }
                Assert-Match -Text $result.Output -Pattern 'a virtual environment is active \(C:\\work\\project\\\.venv\); deactivate it to upgrade global packages, or use --only python to upgrade this environment' -Message 'the skip should explain itself'
            }
            Assert-Equal -Expected 1 -Actual $result.ExitCode -Message 'a required python that was skipped should fail the run'
            Assert-NotMatch -Text $result.Output -Pattern 'Retry just the failures' -Message 'a retry hint would lead to changing the project'
            Assert-True -Condition (-not (Test-Path -LiteralPath $log)) -Message 'pip must not run in a virtual environment'

            $only = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'python', '--no-color', '--no-emoji') -Environment @{ PATH = $stubDir; HOME = $installRoot }
            Assert-Equal -Expected 0 -Actual $only.ExitCode -Message "--only python should run in a virtual environment`n$($only.Output)"
            Assert-Match -Text $only.Output -Pattern '(?m)^WARN: python: using the active virtual environment \(C:\\work\\project\\\.venv\), not global packages\r?$' -Message 'the environment should be named'
            $calls = Get-Content -LiteralPath $log -Raw
            Assert-Match -Text $calls -Pattern '(?m)^python:-m pip --disable-pip-version-check install -U django\s*$' -Message 'the environment should be upgraded'
        }
    }
}

if (Should-RunTest 'native payload skips the slow lookup for tools missing from PATH') {
    Invoke-TestCase 'native payload skips the slow lookup for tools missing from PATH' {
        $savedPath = $env:PATH
        $root = New-TestRoot -Prefix 'updates-native-lookup'
        try {
            & {
                . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                $quoted = Join-Path $root 'with space'
                $null = New-Item -ItemType Directory -Path $quoted, (Join-Path $root 'folder-tool')
                Write-Utf8NoBom -Path (Join-Path $root 'script-tool.ps1') -Content 'exit 0'
                Write-Utf8NoBom -Path (Join-Path $quoted 'quoted-tool.ps1') -Content 'exit 0'
                $env:PATH = @((Join-Path $root 'gone'), '', $root, ('"{0}"' -f $quoted)) -join [System.IO.Path]::PathSeparator
                $asked = New-Object System.Collections.Generic.List[string]
                function Get-Command {
                    param([string]$Name, $ErrorAction)
                    $asked.Add($Name)
                    Microsoft.PowerShell.Core\Get-Command $Name -ErrorAction $ErrorAction
                }
                Assert-Equal -Expected (Join-Path $root 'script-tool.ps1') -Actual (Resolve-ApplicationCommand @('missing.exe', 'script-tool')) -Message 'a tool on PATH should resolve'
                Assert-True -Condition ($null -eq (Resolve-ApplicationCommand @('missing.exe', 'missing', 'folder-tool', 'script'))) -Message 'a missing tool should not resolve'
                $null = Resolve-ApplicationCommand @('quoted-tool')
                Assert-Equal -Expected 'script-tool,quoted-tool' -Actual ($asked -join ',') -Message 'only names with a file on PATH should reach Get-Command'
                $env:PATH = ''
                Assert-True -Condition ($null -eq (Resolve-ApplicationCommand @('script-tool'))) -Message 'an empty PATH has no tools'
                foreach ($entry in @('~', '.')) {
                    $asked.Clear()
                    $env:PATH = $entry
                    $null = Resolve-ApplicationCommand @('missing.exe')
                    Assert-Equal -Expected 'missing.exe' -Actual ($asked -join ',') -Message "Get-Command should decide for the PATH entry $entry"
                }
            }
        } finally {
            $env:PATH = $savedPath
            Remove-TestRoot -Path $root
        }
    }
}

if (Should-RunTest 'native modules continue after one part fails') {
    Invoke-TestCase 'native modules continue after one part fails' {
        & {
            . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
            $script:LogLevelNum = 0
            $script:Calls = New-Object System.Collections.Generic.List[string]
            $script:Reply = { param($Command) 0 }
            $script:ReplyText = ''
            function Resolve-ApplicationCommand { param([string[]]$Candidates) return $Candidates[-1] }
            function Test-UvStandaloneInstall { return $true }
            function Resolve-PythonLauncher { return [pscustomobject]@{ FilePath = 'python'; Prefix = @(); Label = 'python' } }
            function Test-ExternallyManagedPython { return $false }
            function Invoke-CapturedProcess { return [pscustomobject]@{ ExitCode = 0; Stdout = ''; Stderr = ''; Output = '' } }
            function Invoke-LoggedProcess {
                param([string]$FilePath, [string[]]$ArgumentList = @(), [string]$WorkingDirectory, [switch]$Capture)
                $command = (@($FilePath) + $ArgumentList) -join ' '
                $script:Calls.Add($command)
                $stdout = if ($command -match 'list --outdated') { '[{"name":"one","version":"1","latest_version":"2"},{"name":"two","version":"1","latest_version":"2"}]' } elseif ($command -match 'list --user') { '[{"name":"one","version":"1"},{"name":"two","version":"1"}]' } elseif ($command -match 'list --editable') { '[{"name":"mylib","version":"1.0.dev1+g1a2b"}]' } elseif ($command -match 'list --exclude-editable') { '[{"name":"one","version":"1"},{"name":"torch","version":"2.9.1.post1+cu130"},{"name":"beta","version":"2.0rc1"},{"name":"old","version":"1.1build1"}]' } else { '' }
                if ($command -match ' -c (\S+) ') { $script:Constraints = (Get-Content -LiteralPath $Matches[1]) -join ' ' }
                return [pscustomobject]@{ ExitCode = (& $script:Reply $command); Stdout = $stdout; Stderr = ''; Output = $script:ReplyText }
            }

            foreach ($refusal in @(
                'error: Self-update is only available for uv binaries installed via the standalone installation scripts.',
                'error: uv was installed through an external package manager and cannot update itself.'
            )) {
                $script:Calls.Clear()
                $script:ReplyText = $refusal
                $script:Reply = { param($Command) if ($Command -match 'self update') { 2 } else { 0 } }
                Assert-Equal -Expected 0 -Actual (Invoke-ModuleUv) -Message 'a package-managed uv should not fail the module'
                Assert-Equal -Expected 'uv self update|uv tool upgrade --all' -Actual ($script:Calls -join '|') -Message 'uv tools should still be upgraded'
            }
            $script:Calls.Clear()
            $script:ReplyText = 'error: network down'
            Assert-Equal -Expected 1 -Actual (Invoke-ModuleUv) -Message 'a real self-update failure should fail the module'
            Assert-Equal -Expected 'uv self update|uv tool upgrade --all' -Actual ($script:Calls -join '|') -Message 'uv tools should be upgraded after a failed self-update'

            $script:Calls.Clear()
            $script:GoBinaries = 'example.com/one,example.com/two'
            $script:Reply = { param($Command) if ($Command -match 'one') { 1 } else { 0 } }
            Assert-Equal -Expected 1 -Actual (Invoke-ModuleGo) -Message 'a failed go install should fail the module'
            Assert-Equal -Expected 'go install example.com/one@latest|go install example.com/two@latest' -Actual ($script:Calls -join '|') -Message 'later go binaries should still be installed'

            $script:Calls.Clear()
            $script:NonInteractive = $true
            $script:Reply = { param($Command) if ($Command -match ' one$') { 1 } else { 0 } }
            Assert-Equal -Expected 1 -Actual (Invoke-ModulePython) -Message 'a failed pip upgrade should fail the module'
            Assert-Match -Text $script:Calls[0] -Pattern 'list --outdated --format=json --exclude-editable --no-input$' -Message '-n should keep pip list from prompting'
            Assert-Match -Text $script:Calls[-1] -Pattern ' -c (\S+) two$' -Message 'later packages should still be upgraded'
            Assert-Equal -Expected 'mylib==1.0.dev1+g1a2b one>=1 torch>=2.9.1.post1' -Actual $script:Constraints -Message 'editable installs should be held at their version'
            $null = $script:Calls[-1] -match ' -c (\S+) '
            Assert-Equal -Expected $false -Actual (Test-Path -LiteralPath $Matches[1]) -Message 'the constraints file should be removed'

            function Test-ExternallyManagedPython { return $true }
            $script:Reply = { param($Command) 0 }
            Assert-Equal -Expected 0 -Actual (Invoke-ModulePython) -Message 'user-site upgrades should succeed'
            Assert-Equal -Expected 'mylib==1.0.dev1+g1a2b one>=1 torch===2.9.1.post1+cu130 beta===2.0rc1 old===1.1build1' -Actual $script:Constraints -Message 'packages outside the user site should be held at their version'
            function Test-ExternallyManagedPython { return $false }

            function Write-ProcessResultOutput { param($Result) $script:Shown = $Result.Output }
            $script:Shown = ''
            $script:ReplyText = 'ERROR: broken metadata'
            $script:Reply = { param($Command) if ($Command -match 'list --editable') { 2 } else { 0 } }
            Assert-Equal -Expected 1 -Actual (Invoke-ModulePython) -Message 'a failed list of editable installs should fail the module'
            Assert-Equal -Expected 'ERROR: broken metadata' -Actual $script:Shown -Message 'the error from pip should be shown'

            $script:Calls.Clear()
            $script:ClaudeChannel = 'stable'
            $script:Reply = { param($Command) 0 }
            Assert-Equal -Expected 0 -Actual (Invoke-ModuleClaude) -Message 'claude should succeed'
            Assert-Equal -Expected 'claude install stable' -Actual ($script:Calls -join '|') -Message 'CLAUDE_CHANNEL should choose the channel'

            function Invoke-LoggedProcess { return [pscustomobject]@{ ExitCode = 0; Stdout = '[]'; Stderr = ''; Output = '' } }
            function Invoke-CapturedProcess {
                param([string]$FilePath, [string[]]$ArgumentList, [switch]$NoInput)
                if ($ArgumentList -contains 'index') {
                    $script:IndexQuery = '{0} (stdin closed: {1})' -f ($ArgumentList -join ' '), $NoInput
                    return [pscustomobject]@{ ExitCode = $script:IndexExitCode; Stdout = "  Could not fetch URL https://pypi.org/simple/pip/: connection error: no route - skipping`n"; Stderr = ''; Output = '' }
                }
                return [pscustomobject]@{ ExitCode = 0; Stdout = ''; Stderr = ''; Output = '' }
            }
            $script:IndexExitCode = 1
            Assert-Equal -Expected 1 -Actual (Invoke-ModulePython) -Message 'an unreachable package index should fail the module'
            Assert-Equal -Expected 'python: pip could not read its package index: connection error: no route' -Actual $script:ModuleLastError -Message 'the reason should be shown'
            Assert-Equal -Expected '-m pip --disable-pip-version-check index versions pip -vv --no-input (stdin closed: True)' -Actual $script:IndexQuery -Message '-n should keep the index query from using a login that pip list did not'
            $script:NonInteractive = $false
            Assert-Equal -Expected 1 -Actual (Invoke-ModulePython) -Message 'an unreachable package index should fail the module without -n too'
            Assert-Equal -Expected '-m pip --disable-pip-version-check index versions pip -vv (stdin closed: True)' -Actual $script:IndexQuery -Message 'without -n the index query should use a login from keyring, but never wait for one'
            # Another index has pip, but the list may lack packages from this one.
            $script:IndexExitCode = 0
            function Write-WarnLine { param([string]$Message) $script:IndexWarning = $Message }
            Assert-Equal -Expected 0 -Actual (Invoke-ModulePython) -Message 'one unreachable index of several should not fail the module'
            Assert-Equal -Expected 'python: pip could not read one of its package indexes: connection error: no route' -Actual $script:IndexWarning -Message 'an index that was left out should be mentioned'
            $script:IndexWarning = ''
            function Invoke-LoggedProcess {
                param([string]$FilePath, [string[]]$ArgumentList, [switch]$Capture)
                return [pscustomobject]@{ ExitCode = 0; Stdout = $(if ($ArgumentList -contains '--outdated') { '[{"name":"one","version":"1","latest_version":"2"}]' } else { '[]' }); Stderr = ''; Output = '' }
            }
            Assert-Equal -Expected 0 -Actual (Invoke-ModulePython) -Message 'the updates from the other index should be installed'
            Assert-Match -Text $script:IndexWarning -Pattern 'one of its package indexes' -Message 'an index that was left out should be mentioned next to updates too'
        }
    }
}

if (Should-RunTest 'native go module detects and updates installed binaries') {
    Invoke-TestCase 'native go module detects and updates installed binaries' {
        & {
            . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
            $script:LogLevelNum = 0
            $script:Calls = New-Object System.Collections.Generic.List[string]
            $script:Latest = "example.com/tools v1.10.0`r`nexample.com/current v2.0.0`r`nexample.com/tagged v0.2.0`r`nexample.com/ahead v2.9.0`r`nexample.com/major/v2 v2.0.0`r`n"
            function New-GoInfo {
                param([string]$File, [string]$Package, [string]$Module, [string]$Version, [string]$Sum, [string]$Extra = '', [string]$Go = 'go1.25.7')
                return ("{0}: {6}`r`n`tpath`t{1}`r`n`tmod`t{2}`t{3}`t{4}`r`n`tbuild`t-compiler=gc`r`n{5}" -f $File, $Package, $Module, $Version, $Sum, $Extra, $Go)
            }
            function Resolve-ApplicationCommand { return 'go' }
            function Test-Path { return $true }
            function Invoke-CapturedProcess {
                param([string]$FilePath, [string[]]$ArgumentList)
                $stdout = switch ($ArgumentList[0]) {
                    'env' { if ($ArgumentList[1] -eq 'GOPATH') { 'C:\go' } else { '' } }
                    'version' {
                        (New-GoInfo 'C:\go\bin\old.exe' 'example.com/tools/old' 'example.com/tools' 'v1.9.0' 'h1:x=') +
                        (New-GoInfo 'C:\go\bin\current.exe' 'example.com/current' 'example.com/current' 'v2.0.0' 'h1:x=' -Go 'go1.25.7 X:nodwarf5') +
                        (New-GoInfo 'C:\go\bin\tagged.exe' 'example.com/tagged' 'example.com/tagged' 'v0.1.0' 'h1:x=' "`tbuild`t-tags=extended,fast`r`n") +
                        (New-GoInfo 'C:\go\bin\local.exe' 'example.com/local' 'example.com/local' 'v1.0.0' '') +
                        (New-GoInfo 'C:\go\bin\devel.exe' 'example.com/devel' 'example.com/devel' '(devel)' '') +
                        (New-GoInfo 'C:\go\bin\commit.exe' 'example.com/commit' 'example.com/commit' 'v1.0.1-0.20250101000000-abcdefabcdef' 'h1:x=') +
                        (New-GoInfo 'C:\go\bin\ahead.exe' 'example.com/ahead' 'example.com/ahead' 'v3.0.0' 'h1:x=') +
                        (New-GoInfo 'C:\go\bin\major.exe' 'example.com/major/v2' 'example.com/major/v2' 'v2.0.0' 'h1:x=')
                    }
                    # After a failed lookup, go list -e puts the query into .Version.
                    'list' { if ($ArgumentList -contains '{{.Path}} {{if not .Error}}{{.Version}}{{end}}') { $script:Latest } else { $script:Latest -replace ' (?=\r)', ' latest' } }
                }
                return [pscustomobject]@{ ExitCode = 0; Stdout = [string]$stdout; Stderr = ''; Output = '' }
            }
            function Invoke-LoggedProcess {
                param([string]$FilePath, [string[]]$ArgumentList = @(), [string]$WorkingDirectory, [switch]$Capture)
                $script:Calls.Add((@($FilePath) + $ArgumentList) -join ' ')
                return [pscustomobject]@{ ExitCode = 0; Stdout = ''; Stderr = ''; Output = '' }
            }

            Assert-Equal -Expected 0 -Actual (Invoke-ModuleGo) -Message 'go should succeed'
            Assert-Equal -Expected 'go install example.com/tools/old@latest|go install -tags=extended,fast example.com/tagged@latest' -Actual ($script:Calls -join '|') -Message 'only outdated binaries from go install should be updated'

            $script:Calls.Clear()
            $script:DryRun = $true
            Assert-Equal -Expected 0 -Actual (Invoke-ModuleGo) -Message 'a go dry run should succeed'
            Assert-Equal -Expected 0 -Actual $script:Calls.Count -Message 'a go dry run should install nothing'
            $script:DryRun = $false

            $script:LogLevelNum = 2
            Assert-Equal -Expected 'old current tagged ahead major' -Actual ((Get-ModuleInventory -ModuleName 'go').Keys -join ' ') -Message 'binaries are listed by file name'
            $script:LogLevelNum = 0

            $script:Latest = $script:Latest.Replace('example.com/ahead v2.9.0', 'example.com/ahead ').Replace('example.com/major/v2 v2.0.0', 'example.com/major/v2 v2.1.0')
            Assert-Equal -Expected 1 -Actual (Invoke-ModuleGo) -Message 'an unknown newest version should be an error'
            Assert-Equal -Expected 1 -Actual (Invoke-ModuleCheck -ModuleName 'go') -Message 'an unknown newest version should fail the check'
            Assert-Equal -Expected 'old tagged major' -Actual (($script:CheckRows | ForEach-Object { $_.Package }) -join ' ') -Message 'updates of the other binaries should still be listed'
            Assert-Equal -Expected 'could not find the newest version of ahead' -Actual $script:CheckNote -Message 'the check should name the binary'

            foreach ($case in @(
                    @{ List = 'example.com/tools/old@latest,example.com/nope'; Expected = 0; Rows = 'old'; Note = 'cannot compare example.com/nope' },
                    @{ List = 'example.com/current,example.com/tools/old@v1.0.0'; Expected = 3; Rows = ''; Note = 'cannot compare example.com/tools/old@v1.0.0' },
                    @{ List = 'example.com/current,example.com/ahead@v3.0.0'; Expected = 0; Rows = ''; Note = '' },
                    @{ List = 'example.com/ahead@v3.0.0'; Expected = 0; Rows = ''; Note = '' }
                )) {
                $script:GoBinaries = $case.List
                $script:CheckRows.Clear()
                $script:CheckNote = ''
                Assert-Equal -Expected $case.Expected -Actual (Invoke-ModuleCheck -ModuleName 'go') -Message ('go check with GO_BINARIES={0}' -f $case.List)
                Assert-Equal -Expected $case.Rows -Actual (@($script:CheckRows | ForEach-Object { $_.Package }) -join ' ') -Message ('go rows with GO_BINARIES={0}' -f $case.List)
                Assert-Equal -Expected $case.Note -Actual $script:CheckNote -Message ('go note with GO_BINARIES={0}' -f $case.List)
            }
            $script:GoBinaries = ''

            function Invoke-CapturedProcess { return [pscustomobject]@{ ExitCode = 2; Stdout = ''; Stderr = "go: cannot find GOROOT directory: C:\old`r`n"; Output = '' } }
            Assert-Equal -Expected 2 -Actual (Invoke-ModuleGo) -Message 'a broken Go should be skipped'
            Assert-Equal -Expected 'go env failed: go: cannot find GOROOT directory: C:\old' -Actual $script:ModuleSkipReason -Message 'the skip should give the reason of Go itself'
        }
    }
}

if (Should-RunTest 'native payload updates gh extensions and standalone AI CLIs') {
    Invoke-TestCase 'native payload updates gh extensions and standalone AI CLIs' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stubs'
            $npmDir = Join-Path $installRoot 'node-runtime'
            $log = Join-Path $installRoot 'ai.log'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            $null = New-Item -ItemType Directory -Path (Join-Path $npmDir 'node_modules') -Force
            Write-CmdStub -Path (Join-Path $stubDir 'gh.cmd') -Lines @(
                ('echo gh %*>>"{0}"' -f $log),
                'if "%~2"=="list" echo gh stack'
            )
            foreach ($name in @('codex', 'opencode', 'cursor-agent')) {
                Write-CmdStub -Path (Join-Path $stubDir ($name + '.cmd')) -Lines @(('echo {0} %*>>"{1}"' -f $name, $log))
            }
            $arguments = @('--no-self-update', '--only', 'gh,codex,opencode,cursor', '--no-color', '--no-emoji')
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList $arguments -Environment @{ PATH = $stubDir; HOME = $installRoot }
            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message "the modules should succeed`n$($result.Output)"
            # Listing installed versions before and after is not what this checks.
            $calls = @(Get-Content -LiteralPath $log | ForEach-Object { $_.Trim() } | Where-Object { $_ -notmatch ' (?:list|--version)$' })
            Assert-Equal -Expected 'gh extension upgrade --all|codex update|opencode upgrade|cursor-agent update' -Actual ($calls -join '|') -Message 'each tool should run its own updater'

            Move-Item -LiteralPath (Join-Path $stubDir 'codex.cmd') -Destination (Join-Path $npmDir 'codex.cmd')
            Remove-Item -LiteralPath $log -Force
            $managed = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'codex', '--no-color', '--no-emoji') -Environment @{ PATH = $npmDir; HOME = $installRoot }
            Assert-Equal -Expected 0 -Actual $managed.ExitCode -Message 'a copy npm owns should be skipped'
            Assert-Match -Text $managed.Output -Pattern 'Skipping codex: installed by npm, which updates it\.' -Message 'the skip should name npm'
            Assert-NotMatch -Text ((Get-Content -LiteralPath $log -ErrorAction SilentlyContinue) -join '|') -Pattern 'codex update' -Message 'codex should not update a copy npm owns'

            Write-Utf8NoBom -Path (Join-Path $stubDir 'codex.cmd') -Content "@echo off`r`necho Error: Could not detect the Codex installation method. 1>&2`r`nexit /b 1`r`n"
            $unknown = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--only', 'codex', '--no-color', '--no-emoji') -Environment @{ PATH = $stubDir; HOME = $installRoot }
            Assert-Equal -Expected 0 -Actual $unknown.ExitCode -Message "an unknown Codex install should be skipped`n$($unknown.Output)"
            Assert-Match -Text $unknown.Output -Pattern '(?m)^==> codex END \(SKIP\)' -Message 'the skip should be visible'
        }
    }
}

if (Should-RunTest 'native check reads what each tool prints') {
    Invoke-TestCase 'native check reads what each tool prints' {
        & {
            . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
            $script:LogLevelNum = 0
            $script:Replies = @{
                'winget upgrade --accept-source-agreements' = @(0, "`r   - `r                     `rName           Id          Version   Available  Source`r`n-----------------------------------------------------`r`nFoo Bar        Foo.Bar     1.0       1.1        winget`r`nQuite Long N.. Long.Name   2.0-beta  2.0        winget`r`n3 upgrades available.`r`n`r`nThe following packages have an upgrade available, but require explicit targeting for upgrade:`r`nName   Id     Version Available Source`r`n--------------------------------------`r`nPinned Pin.Me 1.0     2.0       winget`r`n", '')
                'npm ls -g --depth=0 --parseable --long' = @(0, "C:\npm:`r`nC:\npm\node_modules\@scope\tool:@scope/tool@1.0.0`r`nC:\npm\node_modules\plain:plain@1.0.0`r`n", '')
                'ncu -g --enginesNode --jsonUpgraded' = @(0, '{"@scope/tool":"2.0.0","plain":"1.1.0","linked":"9.0.0"}', '')
                'npm ls -g --depth=0 --parseable --long --link' = @(0, "C:\npm:`r`nC:\npm\node_modules\linked:linked@1.0.0:C:\src\linked`r`n", '')
                'bun outdated -g' = @(0, "bun outdated v1.4.5`n| Package | Current | Update | Latest |`n|---|---|---|---|`n$([char]0x2502) @s/a (dev) $([char]0x2502) 1.0.0 $([char]0x2502) 1.1.0 $([char]0x2502) 2.0.0 $([char]0x2502)`n| same | 1.0.0 | 1.0.0 | 2.0.0 |`n", '')
                'uv tool list --outdated' = @(0, "ruff v0.1.0 [latest: 0.2.0]`n- ruff`n", '')
                'uv self update --dry-run' = @(0, '', "info: Checking`nWould update uv from v0.13.0 to v0.14.0`n")
                'pipx list --outdated' = @(0, "pycowsay: 0.0.0.1 -> 0.0.0.2`n", '')
                'rustup check' = @(100, "stable-x - Update available : 1.99.0 (aaa 2026-01-01) -> 1.100.1 (bbb 2026-02-02)`nnightly-x - Up to date : 1.102.0 (c)`nrustup - update available : 1.29.3 -> 1.29.4`n", '')
                'gh extension list' = @(0, "gh stack`tgithub/gh-stack`tv0.1.1`n", '')
                'gh extension upgrade --all --dry-run' = @(0, "[stack]: would have upgraded from v0.1.1 to v0.3.0`n", '')
                'python -m pip --disable-pip-version-check list --outdated --format=json --exclude-editable --no-input' = @(0, '[{"name":"idna","version":"3.1","latest_version":"3.2"}]', '')
                'python -m pip --disable-pip-version-check index versions pip -vv --no-input' = @(1, "  Could not fetch URL https://corp/simple/pip/: connection error: no route - skipping`r`n", '')
            }
            # This machine's own Volta settings must not matter here.
            $script:VoltaFound = $false
            function Resolve-ApplicationCommand {
                param([string[]]$Candidates)
                if ($Candidates[-1] -eq 'volta' -and -not $script:VoltaFound) { return $null }
                return $Candidates[-1]
            }
            function Resolve-NcuRunner { return [pscustomobject]@{ FilePath = 'ncu'; Prefix = @('-g', '--enginesNode', '--jsonUpgraded') } }
            function Resolve-PythonTarget { $script:PythonTarget = [pscustomobject]@{ FilePath = 'python'; Prefix = @() }; $script:PythonUseUser = $false; return 0 }
            function Test-UvStandaloneInstall { return $true }
            function Get-CommandManager { return '' }
            function Invoke-CapturedProcess {
                param([string]$FilePath, [string[]]$ArgumentList)
                $command = (@($FilePath) + $ArgumentList) -join ' '
                if (-not $script:Replies.ContainsKey($command)) { throw "unexpected command: $command" }
                $reply = $script:Replies[$command]
                return [pscustomobject]@{ ExitCode = $reply[0]; Stdout = $reply[1]; Stderr = $reply[2]; Output = $reply[1] + $reply[2] }
            }
            $expected = [ordered]@{
                winget = 'Foo.Bar 1.0>1.1|Long.Name 2.0-beta>2.0'
                node   = '@scope/tool 1.0.0>2.0.0|plain 1.0.0>1.1.0'
                bun    = '@s/a 1.0.0>1.1.0'
                python = 'idna 3.1>3.2'
                uv     = 'ruff 0.1.0>0.2.0|uv 0.13.0>0.14.0'
                pipx   = 'pycowsay 0.0.0.1>0.0.0.2'
                rustup = 'stable-x 1.99.0>1.100.1|rustup 1.29.3>1.29.4'
                gh     = 'stack v0.1.1>v0.3.0'
            }
            foreach ($moduleName in $expected.Keys) {
                $script:CheckRows.Clear()
                $script:CheckNote = ''
                Assert-Equal -Expected 0 -Actual (Invoke-ModuleCheck -ModuleName $moduleName) -Message ('{0} check should succeed: {1}' -f $moduleName, $script:CheckNote)
                $rows = @($script:CheckRows | ForEach-Object { '{0} {1}>{2}' -f $_.Package, $_.From, $_.To } | Sort-Object) -join '|'
                Assert-Equal -Expected (@($expected[$moduleName] -split '\|' | Sort-Object) -join '|') -Actual $rows -Message ('{0} rows' -f $moduleName)
                if ($moduleName -eq 'python') {
                    Assert-Equal -Expected 'pip could not read one of its package indexes: connection error: no route' -Actual $script:CheckNote -Message 'a list that may be incomplete should say so'
                }
            }
            Assert-Equal -Expected 3 -Actual (Invoke-ModuleCheck -ModuleName 'claude') -Message 'claude cannot tell'

            # pip prints an empty list and exits 0 when it cannot read its index.
            $script:Replies['python -m pip --disable-pip-version-check list --outdated --format=json --exclude-editable --no-input'] = @(0, '[]', '')
            foreach ($case in @(
                    @{ Expected = 0; Reply = @(0, "pip (26.3.1)`r`n", '') },
                    @{ Expected = 0; Reply = @(1, "  Could not fetch URL https://corp/simple/pip/: 404 Client Error: Not Found for url: https://corp/simple/pip/ - skipping`r`n", "ERROR: No matching distribution found for pip`r`n") },
                    @{ Expected = 0; Reply = @(1, '', "ERROR: unknown command `"index`"`r`n") },
                    @{ Expected = 3; Reply = @(0, "  Could not fetch URL https://corp/simple/pip/: connection error: no route - skipping`r`npip (26.3.1)`r`n", '') },
                    @{ Expected = 1; Reply = @(1, "  Could not fetch URL https://pypi.org/simple/pip/: connection error: no route - skipping`r`n", "ERROR: No matching distribution found for pip`r`n") }
                )) {
                $script:Replies['python -m pip --disable-pip-version-check index versions pip -vv --no-input'] = $case.Reply
                $script:CheckRows.Clear()
                Assert-Equal -Expected $case.Expected -Actual (Invoke-ModuleCheck -ModuleName 'python') -Message ('python check when pip says {0}{1}' -f $case.Reply[1], $case.Reply[2])
            }
            Assert-Equal -Expected 'pip could not read its package index: connection error: no route' -Actual $script:CheckNote -Message 'an unreachable index should be explained'

            function Test-BunStandaloneInstall { return $true }
            $script:CheckRows.Clear()
            $script:CheckNote = ''
            Assert-Equal -Expected 0 -Actual (Invoke-ModuleCheck -ModuleName 'bun') -Message 'outdated Bun packages should still be listed'
            Assert-Equal -Expected 'bun cannot check for its own update' -Actual $script:CheckNote -Message 'the check should say that a run would also upgrade Bun itself'
            $script:Replies['bun outdated -g'] = @(1, '', 'error: missing package.json, nothing outdated')
            $script:CheckRows.Clear()
            Assert-Equal -Expected 3 -Actual (Invoke-ModuleCheck -ModuleName 'bun') -Message 'a standalone Bun must not look up to date'

            $script:Replies['uv self update --dry-run'] = @(2, '', "error: uv was installed through an external package manager and cannot update itself.`n")
            Assert-Equal -Expected 0 -Actual (Invoke-ModuleCheck -ModuleName 'uv') -Message 'a uv that a package manager owns is not a failure'
            $script:Replies['uv self update --dry-run'] = @(2, '', "error: no network`n")
            Assert-Equal -Expected 1 -Actual (Invoke-ModuleCheck -ModuleName 'uv') -Message 'a failed uv self-check should fail'
            Assert-Equal -Expected 'error: no network' -Actual $script:CheckNote -Message 'the uv failure should be explained'

            # One broken app or extension must not hide the updates of the others,
            # and uv 0.10.12 and older can check only for its own update.
            $oldUv = "error: unexpected argument '{0}' found`n"
            foreach ($case in @(
                    @{ Module = 'pipx'; Expected = 1; Rows = 'pycowsay'; Note = 'Error: black has no metadata'; Replies = @{ 'pipx list --outdated' = @(1, "pycowsay: 0.0.0.1 -> 0.0.0.2`n", "Error: black has no metadata`n") } },
                    @{ Module = 'gh'; Expected = 1; Rows = 'stack'; Note = 'X Failed upgrading extension poi: HTTP 404'; Replies = @{ 'gh extension upgrade --all --dry-run' = @(1, "[stack]: would have upgraded from v0.1.1 to v0.3.0`n", "X Failed upgrading extension poi: HTTP 404`n") } },
                    @{ Module = 'uv'; Expected = 0; Rows = 'uv'; Note = 'this uv has no uv tool list --outdated'; Replies = @{ 'uv tool list --outdated' = @(2, '', ($oldUv -f '--outdated')); 'uv self update --dry-run' = @(0, '', "Would update uv from v0.10.0 to the latest version`n") } },
                    @{ Module = 'uv'; Expected = 3; Rows = ''; Note = 'this uv has no uv tool list --outdated'; Replies = @{ 'uv self update --dry-run' = @(2, '', ($oldUv -f '--dry-run')) } }
                )) {
                foreach ($command in $case.Replies.Keys) { $script:Replies[$command] = $case.Replies[$command] }
                $script:CheckRows.Clear()
                $script:CheckNote = ''
                Assert-Equal -Expected $case.Expected -Actual (Invoke-ModuleCheck -ModuleName $case.Module) -Message ('{0} check with a partial answer: {1}' -f $case.Module, $script:CheckNote)
                Assert-Equal -Expected $case.Rows -Actual (@($script:CheckRows | ForEach-Object { $_.Package }) -join ' ') -Message ('{0} rows of a partial answer' -f $case.Module)
                Assert-Equal -Expected $case.Note -Actual $script:CheckNote -Message ('{0} should say what is missing' -f $case.Module)
            }

            function Resolve-ApplicationCommand { param([string[]]$Candidates) if ($Candidates -contains 'npx') { return 'npx' } }
            Assert-Equal -Expected 2 -Actual (Invoke-ModuleCheck -ModuleName 'skills') -Message 'skills through npx needs SKILLS_NPX'
            $script:SkillsNpx = $true
            Assert-Equal -Expected 3 -Actual (Invoke-ModuleCheck -ModuleName 'skills') -Message 'skills through npx cannot tell'
            function Resolve-ApplicationCommand {
                param([string[]]$Candidates)
                if ($Candidates[-1] -eq 'volta' -and -not $script:VoltaFound) { return $null }
                return $Candidates[-1]
            }

            function Resolve-NcuRunner { return $null }
            Assert-Equal -Expected 2 -Actual (Invoke-ModuleCheck -ModuleName 'node') -Message 'a missing ncu skips node'
            $null = $script:OnlyModules.Add('node')
            Assert-Equal -Expected 1 -Actual (Invoke-ModuleCheck -ModuleName 'node') -Message 'a missing ncu fails a node check that --only asked for'

            $script:Replies['winget upgrade --accept-source-agreements'] = @(-1978335189, 'No applicable update found.', '')
            $script:CheckRows.Clear()
            Assert-Equal -Expected 0 -Actual (Invoke-ModuleCheck -ModuleName 'winget') -Message 'nothing to upgrade is not a failure'
            # Names in Chinese or Japanese take two columns per character, and a
            # table that cannot be read must not look like "up to date".
            function Format-WingetTable {
                param([object[]]$Rows, [string]$After = '', [string]$Before = '')
                $lines = foreach ($cells in $Rows) {
                    $line = ''
                    for ($i = 0; $i -lt $cells.Count; $i++) {
                        $width = $cells[$i].Length + [regex]::Matches($cells[$i], '[\u3041-\uD7A3]').Count
                        $line += $cells[$i] + (' ' * ((@(16, 14, 12, 12, 8)[$i]) - $width))
                    }
                    $line.TrimEnd()
                }
                $table = @($lines[0], ('-' * 62)) + @($lines | Select-Object -Skip 1)
                # winget puts a blank line and a sentence before its second table.
                if ($Before) { $table = @('', $Before) + $table }
                return (($table + @($After)) -join "`r`n") + "`r`n"
            }
            $header = @('Name', 'Id', 'Version', 'Available', 'Source')
            $wechat = @("$([char]0x5FAE)$([char]0x4FE1)", 'Tencent.WeChat', '3.9', '4.0', 'winget')
            $git = @('Git', 'Git.Git', '2.1', '2.2', 'winget')
            $jq = @('jq', 'jqlang.jq', '1.7', '1.8', 'winget')
            $japanese = @("$([char]0x540D)$([char]0x524D)", 'ID', "$([char]0x30D0)$([char]0x30FC)$([char]0x30B8)", "$([char]0x5229)$([char]0x7528)", "$([char]0x30BD)")
            $korean = @("$([char]0xC774)$([char]0xB984)", "$([char]0xC7A5)$([char]0xCE58) ID", "$([char]0xBC84)$([char]0xC804)", "$([char]0xC0AC)$([char]0xC6A9) $([char]0xAC00)$([char]0xB2A5)", "$([char]0xC6D0)$([char]0xBCF8)")
            $explicit = 'The following packages have an upgrade available, but require explicit targeting for upgrade:'
            foreach ($case in @(
                    @{ Name = 'a wide name between others'; Text = (Format-WingetTable @($header, $git, $wechat, $jq) '3 upgrades available.'); Result = 0; Rows = 'Git.Git|Tencent.WeChat|jqlang.jq' },
                    @{ Name = 'only a wide name'; Text = (Format-WingetTable @($header, $wechat) '1 upgrades available.'); Result = 0; Rows = 'Tencent.WeChat' },
                    @{ Name = 'wide column names'; Text = (Format-WingetTable @($japanese, $wechat, $git) "2 $([char]0x5229)$([char]0x7528)"); Result = 0; Rows = 'Tencent.WeChat|Git.Git' },
                    @{ Name = 'spaces in translated column names'; Text = (Format-WingetTable @($korean, $git, $jq) "2 $([char]0xAC00)$([char]0xB2A5)"); Result = 3; Rows = '' },
                    @{ Name = 'only packages that need explicit targeting'; Text = (Format-WingetTable @($header, $git) '' $explicit); Result = 0; Rows = '' },
                    @{ Name = 'only explicit targeting and a note with the same number'; Text = (Format-WingetTable @($header, $git) '1 package(s) have version numbers that cannot be determined. Use --include-unknown to see all results.' $explicit); Result = 0; Rows = '' },
                    @{ Name = 'only explicit targeting and a note about pins'; Text = (Format-WingetTable @($header, $git) "1 package(s) have pins that prevent upgrade. Use the 'winget pin' command to view and edit pins. Using the '--include-pinned' argument may show more results." $explicit); Result = 0; Rows = '' },
                    @{ Name = 'some that need explicit targeting, which winget counts too'; Text = (Format-WingetTable @($header, $wechat, $jq) '3 upgrades available.') + (Format-WingetTable @($header, $git) '' $explicit); Result = 0; Rows = 'Tencent.WeChat|jqlang.jq' },
                    @{ Name = 'two tables that do not add up'; Text = (Format-WingetTable @($header, $wechat, $jq) '4 upgrades available.') + (Format-WingetTable @($header, $git) '' $explicit); Result = 3; Rows = '' },
                    @{ Name = 'a row count that does not match'; Text = (Format-WingetTable @($header, $git) '2 upgrades available.'); Result = 3; Rows = '' }
                )) {
                $script:Replies['winget upgrade --accept-source-agreements'] = @(0, $case.Text, '')
                $script:CheckRows.Clear()
                Assert-Equal -Expected $case.Result -Actual (Invoke-ModuleCheck -ModuleName 'winget') -Message ('winget table with {0}' -f $case.Name)
                Assert-Equal -Expected $case.Rows -Actual (@($script:CheckRows | ForEach-Object { $_.Package }) -join '|') -Message ('winget rows with {0}' -f $case.Name)
            }

            $cut = @('Long', "Some.Long.Na$([char]0x2026)", '1.0', '1.1', 'winget')
            $script:Replies['winget upgrade --accept-source-agreements'] = @(0, (Format-WingetTable @($header, $git, $cut) '2 upgrades available.'), '')
            $script:CheckRows.Clear()
            Assert-Equal -Expected 0 -Actual (Invoke-ModuleCheck -ModuleName 'winget') -Message 'a cut ID is still an update'
            Assert-Equal -Expected 2 -Actual $script:CheckRows.Count -Message 'rows with a cut ID'
            Assert-Match -Text $script:CheckNote -Pattern '^winget cut off what ends in an ellipsis' -Message 'a cut ID should be explained'

            $script:Replies.Remove('winget upgrade --accept-source-agreements')
            Assert-Equal -Expected 1 -Actual (Invoke-ModuleCheck -ModuleName 'winget') -Message 'a winget that cannot start is a failure'
            Assert-Equal -Expected 'unexpected command: winget upgrade --accept-source-agreements' -Actual $script:CheckNote -Message 'the start error should be shown'

            # npm lists every package before it exits 1 for a problem in one.
            $script:Replies['npm ls -g --depth=0 --parseable --long'] = @(1, "C:\npm:`r`nC:\npm\node_modules\@scope\tool:@scope/tool@1.0.0:C:\src\tool`r`nC:\npm\node_modules\plain:plain@1.0.0:INVALID`r`n", "npm error code ELSPROBLEMS`n")
            Assert-Equal -Expected '@scope/tool 1.0.0|plain 1.0.0' -Actual (@((Get-InventoryNode).GetEnumerator() | ForEach-Object { '{0} {1}' -f $_.Key, $_.Value }) -join '|') -Message 'linked and invalid npm packages are listed'
            $script:OnlyModules.Clear()
            # npm-check-updates refuses to run when it finds Volta's settings.
            $savedVoltaHome = $env:VOLTA_HOME
            try {
                $env:VOLTA_HOME = 'C:\volta'
                $script:VoltaFound = $true
                Assert-Equal -Expected 2 -Actual (Invoke-ModuleCheck -ModuleName 'node') -Message 'packages that Volta manages are skipped'
                $script:VoltaFound = $false
                Assert-True -Condition (Invoke-WithoutVolta { -not $env:VOLTA_HOME }) -Message 'npm-check-updates should not see what an uninstalled Volta left'
                Assert-Equal -Expected 'C:\volta' -Actual $env:VOLTA_HOME -Message 'the setting should come back'
            } finally {
                $env:VOLTA_HOME = $savedVoltaHome
            }
            $script:Replies['gh extension list'] = @(4, '', "To get started with GitHub CLI, please run:  gh auth login`n")
            Assert-Equal -Expected 2 -Actual (Invoke-ModuleCheck -ModuleName 'gh') -Message 'gh without a login is skipped'

            $script:Replies['rustup toolchain list'] = @(0, "stable-x (active, default)`n1.95-x`n", '')
            $script:Replies['rustup run 1.95-x rustc --version'] = @(0, "rustc 1.95.1 (ccc 2026-01-01)`n", '')
            $script:Replies['rustup run stable-x rustc --version'] = @(0, "rustc 1.99.0 (aaa 2026-01-01)`n", '')
            $script:Replies['rustup --help'] = @(0, "rustup 1.29.3 (bbb 2026-01-01)`n`nThe Rust toolchain installer`n", '')
            $script:LogLevelNum = 2
            Assert-Equal -Expected 'stable-x 1.99.0 (aaa 2026-01-01)|1.95-x 1.95.1 (ccc 2026-01-01)|rustup 1.29.3' -Actual (@((Get-ModuleInventory -ModuleName 'rustup').GetEnumerator() | ForEach-Object { '{0} {1}' -f $_.Key, $_.Value }) -join '|') -Message 'rustup should list itself, because rustup update updates it too'
            $script:LogLevelNum = 0

            $script:Replies['pipx list --outdated'] = @(2, '', "usage: pipx`npipx: error: unrecognized arguments: --outdated`n")
            Assert-Equal -Expected 3 -Actual (Invoke-ModuleCheck -ModuleName 'pipx') -Message 'an old pipx cannot tell'
            $script:Replies['rustup check'] = @(1, '', "error: no network`n")
            Assert-Equal -Expected 1 -Actual (Invoke-ModuleCheck -ModuleName 'rustup') -Message 'a failed query should fail'
            Assert-Equal -Expected 'error: no network' -Actual $script:CheckNote -Message 'the failure should be explained'
        }
    }
}

if (Should-RunTest 'native payload --check reports without updating and a run lists its changes') {
    Invoke-TestCase 'native payload --check reports without updating and a run lists its changes' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stubs'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            $log = Join-Path $installRoot 'pipx.log'
            $state = Join-Path $installRoot 'upgraded'
            Write-CmdStub -Path (Join-Path $stubDir 'pipx.cmd') -Lines @(
                ('echo %*>>"{0}"' -f $log),
                'if "%~2"=="--outdated" echo cowsay: 1.0 -^> 2.0',
                ('if "%~2"=="--short" if exist "{0}" (echo cowsay 2.0) else (echo cowsay 1.0)' -f $state),
                ('if "%~1"=="upgrade-all" echo x>"{0}"' -f $state)
            )
            Write-CmdStub -Path (Join-Path $stubDir 'claude.cmd') -Lines @(('echo claude %*>>"{0}"' -f $log), 'if "%~1"=="--version" echo 2.1.0 (Claude Code)')
            $environment = @{ PATH = $stubDir; HOME = $installRoot }
            $common = @('--only', 'pipx,claude', '--no-color', '--no-emoji')

            $check = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($common + '--check') -Environment $environment
            Assert-Equal -Expected 3 -Actual $check.ExitCode -Message "outdated packages should exit 3`n$($check.Output)"
            Assert-Match -Text $check.Stdout -Pattern '(?m)^  pipx      1 outdated\r?$' -Message 'the module should be counted'
            Assert-Match -Text $check.Stdout -Pattern '(?m)^              cowsay 1\.0 -> 2\.0\r?$' -Message 'the package should be listed'
            Assert-Match -Text $check.Stdout -Pattern "(?m)^  claude    can't tell \(claude has no command that only checks\)\r?$" -Message 'claude cannot tell'
            Assert-Match -Text $check.Stdout -Pattern '(?m)^==> CHECK packages=1 outdated=1 current=0 unknown=1 skip=0 fail=0\r?$' -Message 'the check should be summarized'
            Assert-Equal -Expected 'list --outdated' -Actual ((Get-Content -LiteralPath $log -Raw).Trim()) -Message '--check should run only the query'

            $json = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($common + @('--check', '--json')) -Environment $environment
            $events = @($json.Stdout -split "`r?`n" | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
            $outdated = @($events | Where-Object event -EQ 'outdated')
            Assert-Equal -Expected 'pipx cowsay 1.0 2.0' -Actual ('{0} {1} {2} {3}' -f $outdated[0].module, $outdated[0].package, $outdated[0].from, $outdated[0].to) -Message 'JSON should carry the package'
            Assert-Equal -Expected 1 -Actual @($events | Where-Object event -EQ 'check_summary')[0].packages -Message 'JSON should carry the summary'

            $both = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($common + @('--check', '--dry-run')) -Environment $environment
            Assert-Equal -Expected 2 -Actual $both.ExitCode -Message '--check and --dry-run contradict each other'

            $run = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($common + @('--no-self-update', '--json')) -Environment $environment
            Assert-Equal -Expected 0 -Actual $run.ExitCode -Message "the run should succeed`n$($run.Output)"
            Assert-Match -Text $run.Stderr -Pattern '(?m)^Changed \(1\)\r?$' -Message 'the recap should count the changes'
            Assert-Match -Text $run.Stderr -Pattern '(?m)^  pipx: cowsay 1\.0 -> 2\.0\r?$' -Message 'the recap should list the change'
            $upgrades = @($run.Stdout -split "`r?`n" | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object event -EQ 'upgrade')
            Assert-Equal -Expected 1 -Actual $upgrades.Count -Message 'only real changes should emit upgrade events'

            $dry = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($common + @('--no-self-update', '--dry-run')) -Environment $environment
            Assert-NotMatch -Text $dry.Output -Pattern '(?m)^Changed' -Message 'a dry run changes nothing'
        }
    }
}

if (Should-RunTest 'native payload lets only one run change things at a time') {
    Invoke-TestCase 'native payload lets only one run change things at a time' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stubs'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            $ready = Join-Path $installRoot 'ready'
            $go = Join-Path $installRoot 'go'
            Write-CmdStub -Path (Join-Path $stubDir 'pipx.cmd') -Lines @(
                'if not "%~1"=="upgrade-all" exit /b 0',
                ('echo x>"{0}"' -f $ready),
                ':wait',
                ('if exist "{0}" exit /b 0' -f $go),
                '%SystemRoot%\System32\ping.exe -n 2 127.0.0.1 >nul',
                'goto wait'
            )
            $environment = @{ PATH = $stubDir; HOME = $installRoot; UPDATES_RUN_LOCK_PID = $null }
            $arguments = @('--no-self-update', '--only', 'pipx', '--no-color', '--no-emoji')
            $holder = Start-BootstrapProcess -InstallRoot $installRoot -ArgumentList $arguments -Environment $environment
            try {
                Wait-ForCondition -Predicate { Test-Path -LiteralPath $ready } -TimeoutMs 120000
                $second = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList $arguments -Environment $environment
                Assert-Equal -Expected 1 -Actual $second.ExitCode -Message "a second run should refuse to start`n$($second.Output)"
                Assert-Match -Text $second.Output -Pattern 'ERROR: another updates run is in progress; try again when it finishes' -Message 'the refusal should be explained'
                $dry = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($arguments + '--dry-run') -Environment $environment
                Assert-Equal -Expected 0 -Actual $dry.ExitCode -Message 'a dry run should not need the lock'
            } finally {
                Set-Content -LiteralPath $go -Value 'x'
                $null = $holder.WaitForExit(120000)
            }
            $third = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList $arguments -Environment $environment
            Assert-Equal -Expected 0 -Actual $third.ExitCode -Message "the lock should be released`n$($third.Output)"
        }
    }
}

if (Should-RunTest 'native payload --require fails a run whose module is skipped') {
    Invoke-TestCase 'native payload --require fails a run whose module is skipped' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stubs'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'rustup.cmd') -Lines @()
            $environment = @{ PATH = $stubDir; HOME = $installRoot }
            $common = @('--no-self-update', '--no-color', '--no-emoji')
            $ok = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($common + @('--require', 'RUSTUP')) -Environment $environment
            Assert-Equal -Expected 0 -Actual $ok.ExitCode -Message "a required module that ran is fine`n$($ok.Output)"
            $missing = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($common + @('--require', 'pipx,rustup')) -Environment $environment
            Assert-Equal -Expected 1 -Actual $missing.ExitCode -Message 'a skipped required module should fail the run'
            Assert-Match -Text $missing.Output -Pattern 'ERROR: pipx: required, but skipped: pipx not found' -Message 'the failure should say why'
            $check = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($common + @('--check', '--require', 'pipx')) -Environment $environment
            Assert-Equal -Expected 1 -Actual $check.ExitCode -Message '--check should honor --require'
            foreach ($bad in @(@('--require', 'nope'), @('--require', 'mas'), @('--require', 'pipx', '--skip', 'pipx'), @('--require'))) {
                $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($common + $bad) -Environment $environment
                Assert-Equal -Expected 2 -Actual $result.ExitCode -Message ('{0} should be a usage error' -f ($bad -join ' '))
            }
            Write-Utf8NoBom -Path (Join-Path $installRoot '.updatesrc') -Content "REQUIRE_MODULES=Pipx`n"
            $config = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList $common -Environment $environment
            Assert-Equal -Expected 1 -Actual $config.ExitCode -Message 'REQUIRE_MODULES should apply to a full run'
            $only = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($common + @('--only', 'rustup')) -Environment $environment
            Assert-Equal -Expected 0 -Actual $only.ExitCode -Message 'REQUIRE_MODULES should ignore modules the run did not select'
        }
    }
}

if (Should-RunTest 'native payload warns when every module was skipped') {
    Invoke-TestCase 'native payload warns when every module was skipped' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $emptyPath = Join-Path $installRoot 'empty'
            $null = New-Item -ItemType Directory -Path $emptyPath -Force
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--no-self-update', '--no-color', '--no-emoji') -Environment @{ PATH = $emptyPath; HOME = $installRoot }
            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'skipped modules should not fail the run'
            Assert-Match -Text $result.Output -Pattern '(?m)^WARN: no module ran: all \d+ selected modules were skipped; if this is a scheduled run, check its PATH\r?$' -Message 'an empty run should say so'
        }
    }
}

if (Should-RunTest 'native payload rejects duplicate or noncanonical version assignments') {
    Invoke-TestCase 'native payload rejects duplicate or noncanonical version assignments' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $currentReleaseVersion -WithReceipt
            $payloadPath = Join-Path $installRoot (Join-Path 'versions' (Join-Path $currentReleaseVersion 'updates-main.ps1'))
            $original = Get-Content -LiteralPath $payloadPath -Raw
            foreach ($mutant in @(
                ($original + "`n`$script:UpdatesVersion = '$currentReleaseVersion'`n"),
                ($original -replace [regex]::Escape("`$script:UpdatesVersion = '$currentReleaseVersion'"), "`$script:UpdatesVersion='$currentReleaseVersion'")
            )) {
                Write-Utf8NoBom -Path $payloadPath -Content $mutant
                & {
                    . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                    Assert-True -Condition (-not (Test-VersionedPayloadManifest -VersionRoot (Split-Path -Parent $payloadPath) -ExpectedVersion $currentReleaseVersion)) -Message 'validator must reject duplicate or noncanonical UpdatesVersion assignments'
                }
                $doctor = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--doctor', '--json') -Environment @{ PATH = '' }
                Assert-Equal -Expected 1 -Actual $doctor.ExitCode -Message 'doctor must reject duplicate or noncanonical UpdatesVersion assignments'
            }
        }
    }
}

if (Should-RunTest 'native doctor rejects file-level payload reparse points') {
    Invoke-TestCase 'native doctor rejects file-level payload reparse points' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $currentReleaseVersion -WithReceipt
            $versionRoot = Join-Path $installRoot (Join-Path 'versions' $currentReleaseVersion)
            $payloadPath = Join-Path $versionRoot 'updates-main.ps1'
            $realPayload = Join-Path $installRoot 'redirected-payload.ps1'
            Move-Item -LiteralPath $payloadPath -Destination $realPayload
            try {
                $null = New-Item -ItemType SymbolicLink -Path $payloadPath -Target $realPayload -ErrorAction Stop
            } catch {
                Write-Host 'SKIP: file symbolic links require Windows Developer Mode or elevation.'
                return
            }
            $doctor = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--doctor', '--json') -Environment @{ PATH = '' }
            Assert-Equal -Expected 1 -Actual $doctor.ExitCode -Message 'doctor must reject file-level payload reparse points'
            Assert-Match -Text $doctor.Stdout -Pattern '(?i)(invalid|redirected|reparse)' -Message 'doctor should report redirected payload as invalid'
        }
    }
}

if (Should-RunTest 'native doctor rejects redirected pointer and receipt files') {
    Invoke-TestCase 'native doctor rejects redirected pointer and receipt files' {
        foreach ($fileName in @('current.txt', 'previous.txt', 'install-source.json')) {
            Invoke-WithTempInstall {
                param($installRoot)
                Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $currentReleaseVersion -WithReceipt
                Write-Utf8NoBom -Path (Join-Path $installRoot 'previous.txt') -Content ''
                $trustedPath = Join-Path $installRoot $fileName
                $outsidePath = Join-Path $installRoot ('redirected-' + $fileName)
                Move-Item -LiteralPath $trustedPath -Destination $outsidePath
                try {
                    $null = New-Item -ItemType SymbolicLink -Path $trustedPath -Target $outsidePath -ErrorAction Stop
                } catch {
                    Write-Host 'SKIP: file symbolic links require Windows Developer Mode or elevation.'
                    return
                }

                $doctor = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--doctor', '--json') -Environment @{ PATH = '' }
                $events = @($doctor.Stdout -split "`r?`n" | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
                $checkName = if ($fileName -eq 'install-source.json') { 'install-receipt' } else { $fileName }
                $event = $events | Where-Object { $_.event -eq 'doctor_check' -and $_.check -eq $checkName } | Select-Object -First 1
                Assert-True -Condition ($null -ne $event) -Message ("doctor should emit a check for redirected {0}" -f $fileName)
                Assert-Match -Text ([string]$event.message) -Pattern '(?i)(redirected|outside install root)' -Message ("doctor should reject redirected {0} before reading" -f $fileName)
                $expectedStatus = if ($fileName -eq 'previous.txt') { 'warn' } else { 'fail' }
                Assert-Equal -Expected $expectedStatus -Actual ([string]$event.status) -Message ("redirected {0} should have correct severity" -f $fileName)
            }
        }
    }
}

if (Should-RunTest 'native payload rejects embedded payload version mismatch') {
    Invoke-TestCase 'native payload rejects embedded payload version mismatch' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $currentReleaseVersion -WithReceipt
            Write-Utf8NoBom -Path (Join-Path $installRoot 'previous.txt') -Content ''
            $payloadPath = Join-Path $installRoot (Join-Path 'versions' (Join-Path $currentReleaseVersion 'updates-main.ps1'))
            $payload = Get-Content -LiteralPath $payloadPath -Raw
            $payload = [regex]::Replace($payload, '(?m)^\$script:UpdatesVersion\s*=\s*''[^'']+''', "`$script:UpdatesVersion = '9.9.9'", 1)
            Write-Utf8NoBom -Path $payloadPath -Content $payload
            & {
                . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                Assert-True -Condition (-not (Test-VersionedPayloadManifest -VersionRoot (Split-Path -Parent $payloadPath) -ExpectedVersion $currentReleaseVersion)) -Message 'manifest validator must reject embedded version mismatch'
            }
            $doctor = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--doctor', '--json') -Environment @{ PATH = '' }
            Assert-Equal -Expected 1 -Actual $doctor.ExitCode -Message 'doctor should fail embedded payload version mismatch'
            Assert-Match -Text $doctor.Stdout -Pattern '(?i)payload.*invalid' -Message 'doctor should report invalid payload'
        }
    }
}

if (Should-RunTest 'native doctor is local read-only JSONL') {
    Invoke-TestCase 'native doctor is local read-only JSONL' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $currentReleaseVersion -WithReceipt
            Write-Utf8NoBom -Path (Join-Path $installRoot 'previous.txt') -Content ''
            $before = @(Get-ChildItem -LiteralPath $installRoot -Recurse -File | ForEach-Object { $_.FullName + ':' + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }) -join "`n"
            $doctorLog = Join-Path $installRoot 'doctor-must-not-create.log'
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--doctor', '--json', '--log-file', $doctorLog) -Environment @{ PATH = '' }
            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message "healthy doctor should exit 0`n$($result.Output)"
            foreach ($line in @($result.Stdout -split "`r?`n" | Where-Object { $_ })) { $null = $line | ConvertFrom-Json }
            Assert-Match -Text $result.Stdout -Pattern '"event":"doctor_check"' -Message 'doctor should emit check events'
            Assert-Match -Text $result.Stdout -Pattern '"event":"doctor_summary"' -Message 'doctor should emit summary event'
            $after = @(Get-ChildItem -LiteralPath $installRoot -Recurse -File | ForEach-Object { $_.FullName + ':' + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }) -join "`n"
            Assert-Equal -Expected $before -Actual $after -Message 'doctor must not mutate the install'
            Assert-True -Condition (-not (Test-Path -LiteralPath $doctorLog)) -Message 'doctor must not initialize --log-file'

            Write-Utf8NoBom -Path (Join-Path $installRoot 'install-source.json') -Content '{broken'
            $broken = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--doctor', '--json') -Environment @{ PATH = '' }
            Assert-Equal -Expected 1 -Actual $broken.ExitCode -Message 'doctor integrity failures should exit 1'
            $summary = @($broken.Stdout -split "`r?`n" | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.event -eq 'doctor_summary' })[-1]
            Assert-True -Condition ([int]$summary.fail -gt 0) -Message 'doctor failure summary should report failures'
        }
    }
}

if (Should-RunTest 'native doctor human output matches shared format') {
    Invoke-TestCase 'native doctor human output matches shared format' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $currentReleaseVersion -WithReceipt
            Write-Utf8NoBom -Path (Join-Path $installRoot 'previous.txt') -Content ''
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--doctor') -Environment @{ PATH = '' }
            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message "doctor warnings should exit 0`n$($result.Output)"
            Assert-Match -Text $result.Stdout -Pattern '(?m)^OK\s{4}bootstrap\s{12}bootstrap entrypoints are present\r?$' -Message 'doctor checks should use padded STATUS/check/message columns'
            Assert-Match -Text $result.Stdout -Pattern '(?m)^(?:OK\s{4}|WARN\s{2})install-root\s{9}(?:paths are accessible|paths are accessible, contained)' -Message 'doctor install-root result should use padded shared format'
            Assert-Match -Text $result.Stdout -Pattern '(?m)^SUMMARY ok=\d+ warn=\d+ fail=0\r?$' -Message 'doctor summary should match Bash exactly'
            Assert-True -Condition ($result.Stdout -notmatch '(?m)^doctor ') -Message 'doctor human output must not use the former Windows-only prefix'
        }
    }
}

if (Should-RunTest 'native doctor writability check uses ACLs without writes') {
    Invoke-TestCase 'native doctor writability check uses ACLs without writes' {
        Invoke-WithTempInstall {
            param($installRoot)
            $null = New-Item -ItemType Directory -Path $installRoot -Force
            $beforeNames = @(Get-ChildItem -LiteralPath $installRoot -Force | ForEach-Object Name)
            & {
                . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                Assert-True -Condition (Get-PathEffectiveWriteAccess -Path $installRoot) -Message 'temporary install root should initially be writable'
                $originalAcl = Get-Acl -LiteralPath $installRoot
                try {
                    $acl = Get-Acl -LiteralPath $installRoot
                    $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
                    $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
                        $sid,
                        [System.Security.AccessControl.FileSystemRights]::Write,
                        [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit,
                        [System.Security.AccessControl.PropagationFlags]::None,
                        [System.Security.AccessControl.AccessControlType]::Deny
                    )
                    $null = $acl.AddAccessRule($rule)
                    Set-Acl -LiteralPath $installRoot -AclObject $acl
                    Assert-True -Condition (-not (Get-PathEffectiveWriteAccess -Path $installRoot)) -Message 'explicit deny-write ACL should be reported as non-writable'
                } finally {
                    Set-Acl -LiteralPath $installRoot -AclObject $originalAcl
                }

                # Only in memory: Set-Acl may be unable to restore a folder that grants nothing but reading.
                $readOnlyAcl = [System.Security.AccessControl.DirectorySecurity]::new()
                $readOnlyAcl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($sid, [System.Security.AccessControl.FileSystemRights]::ReadAndExecute, [System.Security.AccessControl.AccessControlType]::Allow))
                function Get-Acl { $readOnlyAcl }
                Assert-Equal -Expected $false -Actual (Get-PathEffectiveWriteAccess -Path $installRoot) -Message 'a read-only ACL should be reported as non-writable'
            }
            $afterNames = @(Get-ChildItem -LiteralPath $installRoot -Force | ForEach-Object Name)
            Assert-Equal -Expected ($beforeNames -join "`n") -Actual ($afterNames -join "`n") -Message 'ACL writability check must not create probe files'
        }
    }
}

if (Should-RunTest 'native doctor accepts receipt for newest valid staged payload') {
    Invoke-TestCase 'native doctor accepts receipt for newest valid staged payload' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
            New-MatchedVersionedPayload -InstallRoot $installRoot -Version $previousReleaseVersion
            New-MatchedVersionedPayload -InstallRoot $installRoot -Version $currentReleaseVersion
            Write-InstallReceipt -InstallRoot $installRoot -InstalledVersion $currentReleaseVersion
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--doctor', '--json') -Environment @{ PATH = '' }
            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message "receipt may reference newest fully installed payload before current activation`n$($result.Output)"
        }
    }
}

if (Should-RunTest 'native self-update metadata commit failures preserve runnable payload') {
    Invoke-TestCase 'native self-update metadata commit failures preserve runnable payload' {
        foreach ($failureStep in @('previous-temp', 'previous', 'receipt-temp', 'receipt', 'current-temp', 'current')) {
            Invoke-WithTempInstall {
                param($installRoot)
                Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $previousReleaseVersion -WithReceipt
                New-MatchedVersionedPayload -InstallRoot $installRoot -Version $currentReleaseVersion
                $failureMessage = & {
                    . (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)
                    $script:InstallRoot = $installRoot
                    function Invoke-SelfUpdateCommitHook { param([string]$Step); if ($Step -eq $failureStep) { throw "injected $Step failure" } }
                    try {
                        Commit-SelfUpdateMetadata -PreviousVersion $previousReleaseVersion -InstalledVersion $currentReleaseVersion
                        return ''
                    } catch {
                        return $_.Exception.Message
                    }
                }
                Assert-Match -Text $failureMessage -Pattern ('injected {0} failure' -f [regex]::Escape($failureStep)) -Message ("failure hook should identify {0}" -f $failureStep)
                $current = (Get-Content -LiteralPath (Join-Path $installRoot 'current.txt') -Raw).Trim()
                $currentRoot = Join-Path $installRoot (Join-Path 'versions' $current)
                Assert-True -Condition (Test-Path -LiteralPath (Join-Path $currentRoot 'updates-main.ps1') -PathType Leaf) -Message ("current payload must remain runnable after {0} failure" -f $failureStep)
                $receipt = Get-Content -LiteralPath (Join-Path $installRoot 'install-source.json') -Raw | ConvertFrom-Json -AsHashtable
                $receiptRoot = Join-Path $installRoot (Join-Path 'versions' ([string]$receipt.installed_version))
                Assert-True -Condition (Test-Path -LiteralPath (Join-Path $receiptRoot 'updates-main.ps1') -PathType Leaf) -Message ("receipt payload must remain valid after {0} failure" -f $failureStep)
                $tempLeftovers = @(Get-ChildItem -LiteralPath $installRoot -File -Filter '.*.tmp' -ErrorAction SilentlyContinue)
                Assert-Equal -Expected 0 -Actual $tempLeftovers.Count -Message ("self-update must clean GUID temp files after {0} failure" -f $failureStep)
            }
        }
    }
}

if (Should-RunTest 'native doctor rejects reparse-point payload root') {
    Invoke-TestCase 'native doctor rejects reparse-point payload root' {
        Invoke-WithTempInstall {
            param($installRoot)
            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot -Version $currentReleaseVersion -WithReceipt
            Write-Utf8NoBom -Path (Join-Path $installRoot 'previous.txt') -Content ''
            $realRoot = Join-Path $installRoot 'real-payload'
            Move-Item -LiteralPath (Join-Path $installRoot (Join-Path 'versions' $currentReleaseVersion)) -Destination $realRoot
            $null = New-Item -ItemType Junction -Path (Join-Path $installRoot (Join-Path 'versions' $currentReleaseVersion)) -Target $realRoot
            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList @('--doctor', '--json') -Environment @{ PATH = '' }
            Assert-Equal -Expected 1 -Actual $result.ExitCode -Message 'doctor should fail reparse-point payload roots'
            Assert-Match -Text $result.Stdout -Pattern '(?i)reparse point' -Message 'doctor should identify the reparse-point seam'
        }
    }
}

if (Should-RunTest 'bootstrap relaunch guard allows exactly one self-restart') {
    Invoke-TestCase 'bootstrap relaunch guard allows exactly one self-restart' {
        Invoke-WithTempInstall {
            param($installRoot)

            Copy-RepoWindowsBootstrap -RepoRoot $repoRoot -InstallRoot $installRoot
            Copy-RepoWindowsCmd -RepoRoot $repoRoot -InstallRoot $installRoot

            $logPath = Join-Path $installRoot 'relaunch.log'
            $quotedLogPath = Quote-PowerShellLiteral -Value $logPath
            $payload = @'
Set-StrictMode -Version Latest
$logPath = __LOG_PATH__
Add-Content -LiteralPath $logPath -Value ('run:{0}' -f ($env:UPDATES_SELF_UPDATED ?? ''))
$count = @(Get-Content -LiteralPath $logPath).Count
if ($count -gt 2) {
    Write-Error 'relaunch loop detected'
    exit 99
}
if ($env:UPDATES_SELF_UPDATED -eq '1') {
    Write-Output 'relaunch-complete'
    exit 0
}
$installRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$env:UPDATES_SELF_UPDATED = '1'
& (Join-Path $installRoot 'updates.cmd') '--after-self-update'
exit $LASTEXITCODE
'@ -replace '__LOG_PATH__', $quotedLogPath

            New-VersionedPayload -InstallRoot $installRoot -Version '2.0.0' -PayloadContent $payload
            Set-VersionPointers -InstallRoot $installRoot -CurrentVersion '2.0.0'

            $result = Invoke-Bootstrap -InstallRoot $installRoot

            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'one-time relaunch guard should allow exactly one restart'
            Assert-FileExists -Path $logPath -Message 'relaunch payload should write a log'
            $lines = @(Get-Content -LiteralPath $logPath)
            Assert-Equal -Expected 2 -Actual $lines.Count -Message 'relaunch guard should cap execution at two launches'
            Assert-Equal -Expected 'run:' -Actual $lines[0] -Message 'first launch should run before the guard is set'
            Assert-Equal -Expected 'run:1' -Actual $lines[1] -Message 'second launch should observe UPDATES_SELF_UPDATED=1'
            Assert-Match -Text $result.Output -Pattern 'relaunch-complete' -Message 'second launch should complete normally after the guard is set'
        }
    }
}

if (Should-RunTest 'bootstrap passes -- and PowerShell-style arguments to the payload unchanged') {
    Invoke-TestCase 'bootstrap passes -- and PowerShell-style arguments to the payload unchanged' {
        Invoke-WithTempInstall {
            param($installRoot)

            Install-RepoWindowsRuntime -RepoRoot $repoRoot -InstallRoot $installRoot
            $stubDir = Join-Path $installRoot 'stub-bin'
            $null = New-Item -ItemType Directory -Path $stubDir -Force
            Write-CmdStub -Path (Join-Path $stubDir 'winget.cmd') -Lines @('exit /b 0')
            $environment = @{
                PATH        = $stubDir
                HOME        = $installRoot
                USERPROFILE = $installRoot
            }
            $baseArgs = @('--no-self-update', '--no-color', '--no-emoji')

            # updates takes no operands: anything after -- is a usage error, even an option.
            foreach ($case in @(
                    @{ Args = @('--', '--dry-run'); Unexpected = '--dry-run' },
                    @{ Args = @('--dry-run', '--', 'winget'); Unexpected = 'winget' },
                    @{ Args = @('--dry-run', '--', '--json'); Unexpected = '--json' }
                )) {
                $label = $case.Args -join ' '
                $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($baseArgs + $case.Args) -Environment $environment
                Assert-Equal -Expected 2 -Actual $result.ExitCode -Message ("an argument after -- in '{0}' should be a usage error" -f $label)
                Assert-Match -Text $result.Output -Pattern ('(?m)^ERROR: Unexpected argument: {0}\r?$' -f [regex]::Escape($case.Unexpected)) -Message ("'{0}' should name the unexpected argument" -f $label)
                Assert-NotMatch -Text $result.Output -Pattern '==> ' -Message ("'{0}' should not run modules" -f $label)
            }

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($baseArgs + @('--dry-run', '--only', 'winget', '--')) -Environment $environment
            Assert-Equal -Expected 0 -Actual $result.ExitCode -Message 'a trailing -- should be accepted'
            Assert-Match -Text $result.Stdout -Pattern '(?m)^==> winget START\r?$' -Message 'a trailing -- should not change the run'

            $result = Invoke-Bootstrap -InstallRoot $installRoot -ArgumentList ($baseArgs + @('--dry-run', '-o')) -Environment $environment
            Assert-Equal -Expected 2 -Actual $result.ExitCode -Message 'a PowerShell-style option should reach the payload as an unknown option'
            Assert-Match -Text $result.Output -Pattern '(?m)^ERROR: Unknown option: -o\r?$' -Message 'the payload, not PowerShell, should reject -o'
        }
    }
}

if (Should-RunTest 'self-update relaunch passes arguments through unchanged and keeps the relaunched output') {
    Invoke-TestCase 'self-update relaunch passes arguments through unchanged and keeps the relaunched output' {
        Invoke-WithTempInstall {
            param($installRoot)

            Copy-RepoWindowsBootstrap -RepoRoot $repoRoot -InstallRoot $installRoot
            Copy-RepoWindowsCmd -RepoRoot $repoRoot -InstallRoot $installRoot
            $payload = @'
param([string[]]$CliArgs)
$index = 0
foreach ($arg in @($CliArgs)) {
    [Console]::Out.WriteLine(('relaunched-arg[{0}]=<{1}>' -f $index, $arg))
    $index++
}
[Console]::Out.WriteLine(('relaunched-guard={0}' -f $env:UPDATES_SELF_UPDATED))
[Console]::Out.WriteLine(('relaunched-pwd={0}' -f (Get-Location).ProviderPath))
exit 17
'@
            New-VersionedPayload -InstallRoot $installRoot -Version '2.0.0' -PayloadContent $payload
            Set-VersionPointers -InstallRoot $installRoot -CurrentVersion '2.0.0'

            # cmd.exe would split on & and expand %PATH%; the quote, trailing
            # backslashes, and empty string exercise per-argument quoting.
            $workDir = Join-Path $installRoot 'R&D (100%) ^x !y'
            $null = New-Item -ItemType Directory -Path $workDir -Force
            $relaunchArgs = @('--log-file', (Join-Path $workDir 'u.log'), 'R&D', '%PATH%', 'a"b', 'dir\', 'two words\', '', '--')
            $argsPath = Join-Path $installRoot 'relaunch-args.json'
            Write-Utf8NoBom -Path $argsPath -Content (ConvertTo-Json -InputObject $relaunchArgs)
            $driverPath = Join-Path $installRoot 'relaunch-driver.ps1'
            $driver = @'
$ErrorActionPreference = 'Stop'
. __PAYLOAD__
$script:InstallRoot = __INSTALL_ROOT__
Set-Location -LiteralPath __WORK_DIR__
$relaunchArgs = [string[]]@(Get-Content -LiteralPath __ARGS_PATH__ -Raw | ConvertFrom-Json)
$rc = Invoke-SelfUpdatedRelaunch -OriginalArgs $relaunchArgs
[Console]::Out.WriteLine(('relaunch-rc={0}:{1}' -f $rc.GetType().Name, ($rc -join '|')))
'@
            $driver = $driver.Replace('__PAYLOAD__', (Quote-PowerShellLiteral -Value (Resolve-RepoWindowsPayloadSource -RepoRoot $repoRoot)))
            $driver = $driver.Replace('__INSTALL_ROOT__', (Quote-PowerShellLiteral -Value $installRoot))
            $driver = $driver.Replace('__WORK_DIR__', (Quote-PowerShellLiteral -Value $workDir))
            $driver = $driver.Replace('__ARGS_PATH__', (Quote-PowerShellLiteral -Value $argsPath))
            Write-Utf8NoBom -Path $driverPath -Content $driver

            $result = Invoke-ProcessCapture -FilePath (Get-PwshPath) -ArgumentList @('-NoLogo', '-NoProfile', '-File', $driverPath) -WorkingDirectory $installRoot -Environment @{ UPDATES_SELF_UPDATED = $null }

            Assert-Match -Text $result.Stdout -Pattern '(?m)^relaunch-rc=Int32:17\r?$' -Message 'relaunch should return only the relaunched exit code'
            for ($index = 0; $index -lt $relaunchArgs.Count; $index++) {
                Assert-Match -Text $result.Stdout -Pattern ('(?m)^relaunched-arg\[{0}\]=<{1}>\r?$' -f $index, [regex]::Escape($relaunchArgs[$index])) -Message ("relaunch should pass argument {0} unchanged and show the relaunched output" -f $index)
            }
            Assert-NotMatch -Text $result.Stdout -Pattern ('relaunched-arg\[{0}\]' -f $relaunchArgs.Count) -Message 'relaunch should not add arguments'
            Assert-Match -Text $result.Stdout -Pattern '(?m)^relaunched-guard=1\r?$' -Message 'relaunch should set the one-restart guard'
            Assert-Match -Text $result.Stdout -Pattern ('(?m)^relaunched-pwd={0}\r?$' -f [regex]::Escape($workDir)) -Message 'relaunch should keep the current directory'
        }
    }
}

if ($RunCase) {
    Complete-TestCase -DoneFile $DoneFile
    return
}
if ($List) {
    $script:RegisteredCases | ForEach-Object Name
    return
}
# The order changes nothing else, and a name that no longer exists is harmless.
Invoke-RegisteredCases -ScriptPath $PSCommandPath -Jobs $Jobs -KeepTemp:$KeepTemp -LongestFirst @(
    'install-windows.ps1 commit failures preserve prior runnable install'
    'native payload --require fails a run whose module is skipped'
    'native payload closing recap explains failures and skips and suggests a retry'
    'native payload matches module names in any case'
    'native payload self-update payload commit failures preserve old current'
    'native Claude and Pi modules cover missing dry-run failure strict and JSON'
    'native payload --check reports without updating and a run lists its changes'
)
Write-Host 'All Windows-native tests passed.'
if ($DoneFile) {
    [System.IO.File]::WriteAllText($DoneFile, 'passed')
}
