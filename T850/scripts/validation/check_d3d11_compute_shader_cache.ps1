[CmdletBinding()]
param(
    [string]$ExeDir,
    [int]$RestartInterval = 20,
    [int]$ProfileFrames = 120,
    [int]$TimeoutSeconds = 300,
    [string]$OutRoot
)
# D3D11 compute shader disk cache check (scene 8, PBF water).
#
# Runs DayScene twice with --backyard-restart-test so scene 8 re-creates its compute pipelines
# several times: once after clearing the d3d11 cache directory (cold) and once without clearing it
# (warm). Reads the runtime telemetry JSON written by --telemetry, plus the manifests in the d3d11
# cache directory. The warm run must have zero shader.cache.misses, zero shader.compile calls and
# at least one shader.cache.hits, with at least two Re-seeded restarts in its log. That proves a
# second start and every restart use the disk cache instead of compiling compute shaders again.
$ErrorActionPreference = 'Stop'
$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if (-not $ExeDir) { $ExeDir = Join-Path $sourceRoot 'bin\x64\Release' }
if (-not $OutRoot) { $OutRoot = Join-Path $sourceRoot 'build\diag\d3d11-compute-cache' }
$ExeDir = [IO.Path]::GetFullPath($ExeDir)
$OutRoot = [IO.Path]::GetFullPath($OutRoot)
$exe = Join-Path $ExeDir 'DayScene.exe'
$shaderRoot = Join-Path $ExeDir 'Shaders'
$apiCacheDir = Join-Path $shaderRoot '.t8shadercache\d3d11'
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw "DayScene.exe is missing: $exe" }
if (-not (Test-Path -LiteralPath $shaderRoot -PathType Container)) { throw "Shaders directory is missing: $shaderRoot" }
New-Item -ItemType Directory -Force $OutRoot | Out-Null

function Get-TelemetryTotals([string]$Path) {
    $data = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    $hits = 0.0
    $misses = 0.0
    $compiles = 0.0
    $frames = @($data.frames)
    foreach ($frame in $frames) {
        foreach ($counter in @($frame.counters)) {
            if ($null -eq $counter -or $null -eq $counter.value) { continue }
            if ($counter.name -eq 'shader.cache.hits') { $hits += [double]$counter.value }
            elseif ($counter.name -eq 'shader.cache.misses') { $misses += [double]$counter.value }
        }
        foreach ($scope in @($frame.scopes)) {
            if ($null -eq $scope) { continue }
            if ($scope.name -eq 'shader.compile') { $compiles += [double]$scope.count }
        }
    }
    return [pscustomobject]@{ Hits = $hits; Misses = $misses; Compiles = $compiles; Frames = $frames.Count }
}

function Invoke-Scene8Run([string]$Tag) {
    $runDir = Join-Path $OutRoot $Tag
    if (Test-Path -LiteralPath $runDir) { Remove-Item -LiteralPath $runDir -Recurse -Force }
    New-Item -ItemType Directory -Force $runDir | Out-Null
    $logPath = Join-Path $runDir 'run.log'
    $telemetryPath = Join-Path $runDir 'telemetry.json'
    $arguments = @(
        '--api', 'd3d11', '--scene', '8', '--unattended', '--logLevel', 'info',
        '--logFile', $logPath,
        '--profileCpuOnly', '--profileFrames', "$ProfileFrames",
        '--telemetry', '--telemetryFrequencyFrames', '1',
        '--telemetryOutput', $telemetryPath,
        '--backyard-restart-test', "$RestartInterval",
        '--width', '1280', '--height', '720'
    )
    $process = Start-Process -FilePath $exe -WorkingDirectory $ExeDir -ArgumentList $arguments -PassThru
    $null = $process.Handle
    $timedOut = -not $process.WaitForExit($TimeoutSeconds * 1000)
    if ($timedOut) {
        # Stop only the process started and saved above.
        Stop-Process -Id $process.Id -Force
        $process.WaitForExit()
    }
    $exitCode = if ($timedOut) { -1 } else { $process.ExitCode }
    $process.Dispose()

    $telemetryPathFound = $null
    if (Test-Path -LiteralPath $runDir) {
        $candidate = Get-ChildItem -LiteralPath $runDir -Filter 'telemetry*.json' |
            Sort-Object LastWriteTime | Select-Object -Last 1
        if ($candidate) { $telemetryPathFound = $candidate.FullName }
    }
    $telemetry = $null
    if ($telemetryPathFound) { $telemetry = Get-TelemetryTotals $telemetryPathFound }
    $restarts = 0
    $errors = 0
    if (Test-Path -LiteralPath $logPath) {
        $restartLines = @(Select-String -LiteralPath $logPath -Pattern '\[Backyard8\] Re-seeded:' -ErrorAction SilentlyContinue)
        $errorLines = @(Select-String -LiteralPath $logPath -Pattern '\[ERROR' -ErrorAction SilentlyContinue)
        if ($restartLines) { $restarts = $restartLines.Count }
        if ($errorLines) { $errors = $errorLines.Count }
    }
    return [pscustomobject]@{
        Tag = $Tag
        ExitCode = $exitCode
        TimedOut = $timedOut
        Telemetry = $telemetry
        Restarts = $restarts
        Errors = $errors
        LogPath = $logPath
        TelemetryPath = $telemetryPathFound
    }
}

$failures = New-Object System.Collections.Generic.List[string]
if (Test-Path -LiteralPath $apiCacheDir) { Remove-Item -LiteralPath $apiCacheDir -Recurse -Force }
$cold = Invoke-Scene8Run 'cold'
$warm = Invoke-Scene8Run 'warm'

foreach ($run in @($cold, $warm)) {
    if ($run.ExitCode -ne 0) { $failures.Add("$($run.Tag) exit=$($run.ExitCode) timedOut=$($run.TimedOut)") }
    if (-not (Test-Path -LiteralPath $run.LogPath)) { $failures.Add("$($run.Tag) wrote no log: $($run.LogPath)") }
    if ($run.Errors -ne 0) { $failures.Add("$($run.Tag) has $($run.Errors) [ERROR] line(s): $($run.LogPath)") }
    if ($run.Restarts -lt 2) { $failures.Add("$($run.Tag) logged $($run.Restarts) Re-seeded restart(s), need at least 2") }
    if (-not $run.Telemetry) { $failures.Add("$($run.Tag) wrote no telemetry JSON") }
    else {
        $t = $run.Telemetry
        Write-Output ("{0,-5} exit={1} restarts={2} frames={3} hits={4} misses={5} shader.compile={6}" -f
            $run.Tag, $run.ExitCode, $run.Restarts, $t.Frames, $t.Hits, $t.Misses, $t.Compiles)
    }
}
if ($cold.Telemetry) {
    if ($cold.Telemetry.Misses -le 0) { $failures.Add("cold run had no shader.cache.misses (expected a fresh compile)") }
    if ($cold.Telemetry.Compiles -le 0) { $failures.Add("cold run had no shader.compile calls (expected a fresh compile)") }
}
if ($warm.Telemetry) {
    if ($warm.Telemetry.Misses -ne 0) { $failures.Add("warm run had $($warm.Telemetry.Misses) shader.cache.misses (expected 0)") }
    if ($warm.Telemetry.Compiles -ne 0) { $failures.Add("warm run had $($warm.Telemetry.Compiles) shader.compile calls (expected 0)") }
    if ($warm.Telemetry.Hits -le 0) { $failures.Add("warm run had no shader.cache.hits (expected cached shaders)") }
}

$computeManifests = @()
foreach ($manifest in @(Get-ChildItem -LiteralPath $apiCacheDir -Recurse -Filter 'manifest.json' -ErrorAction SilentlyContinue)) {
    try {
        $record = Get-Content -LiteralPath $manifest.FullName -Raw | ConvertFrom-Json
    } catch {
        continue
    }
    if ($record.kind -ne 'compute') { continue }
    $computeManifests += $record
    if ($record.profile -notmatch '^cs_5_0;flags=0x[0-9A-Fa-f]+;config=(debug|release)$') {
        $failures.Add("compute manifest $($manifest.FullName) has unexpected profile '$($record.profile)'")
    }
    if ($record.driverSignature -notmatch 'compiler=fxc-[0-9]') {
        $failures.Add("compute manifest $($manifest.FullName) has unexpected driverSignature '$($record.driverSignature)'")
    }
    $artifact = Join-Path $manifest.DirectoryName 'cs.dxbc'
    if (-not (Test-Path -LiteralPath $artifact -PathType Leaf)) {
        $failures.Add("compute manifest $($manifest.FullName) has no cs.dxbc artifact")
    }
}
if ($computeManifests.Count -eq 0) {
    $failures.Add("no compute manifests found under $apiCacheDir; D3D11 compute did not write ShaderDiskCache entries")
}
if ($computeManifests.Count -gt 0) {
    Write-Output ("cache d3d11 compute manifests={0} (cs_5_0, flags/config and fxc version in key)" -f $computeManifests.Count)
}

if ($failures.Count -gt 0) {
    foreach ($failure in $failures) { Write-Output ("[D3D11ComputeCache] FAIL: " + $failure) }
    exit 1
}
Write-Output ("[D3D11ComputeCache] PASS: cold compiled, warm start and {0} restarts compiled 0 shaders (hits={1})" -f
    $warm.Restarts, $warm.Telemetry.Hits)
exit 0
