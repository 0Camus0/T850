param(
    [ValidateSet("reference", "candidate")]
    [string]$RunSet = "reference",

    [ValidateSet("d3d11", "d3d12", "gl", "vulkan", "webgpu")]
    [string[]]$Apis = @("d3d11", "d3d12", "gl", "vulkan"),

    [ValidateSet("auto", "wgsl", "spirv")]
    [string]$ShaderFlow = "auto",
    [ValidateSet("d3d11", "d3d12", "gl", "vulkan", "webgpu")]
    [string]$ReplayApi,
    [string[]]$Cases = @(),
    [int]$Width = 1280,
    [int]$Height = 720,
    [double]$DumpSeconds = 5.0,
    [double]$FixedDeltaSeconds = (1.0 / 60.0),
    [int]$TimeoutSeconds = 240,
    [string]$ExePath,
    [string]$OutputRoot,
    [string]$PermutationOutput,
    [string]$ReplayFromRunSet,
    [switch]$Force,
    [switch]$KeepRawDumps,
    [switch]$ContinueOnError
)

$ErrorActionPreference = "Stop"

$sourceRoot = Split-Path -Parent $PSScriptRoot
if (-not $ExePath) {
    $ExePath = Join-Path $sourceRoot "bin\x64\Release\DayScene.exe"
}
if (-not $OutputRoot) {
    $OutputRoot = Join-Path $sourceRoot "VisualBaselines"
}

$ExePath = [IO.Path]::GetFullPath($ExePath)
$OutputRoot = [IO.Path]::GetFullPath($OutputRoot)
$exeDir = Split-Path -Parent $ExePath
$assetsRoot = Join-Path $sourceRoot "Assets"
$runRoot = Join-Path $OutputRoot $RunSet

if (-not (Test-Path -LiteralPath $ExePath)) {
    throw "DayScene executable not found: $ExePath. Build x64 Release first."
}
if ($Width -le 0 -or $Height -le 0) {
    throw "Width and Height must be positive."
}
if ($DumpSeconds -lt 0.0) {
    throw "DumpSeconds must be non-negative."
}
if ($FixedDeltaSeconds -le 0.0 -or $FixedDeltaSeconds -gt 1.0) {
    throw "FixedDeltaSeconds must be greater than 0 and no more than 1 second."
}
if ($ReplayApi -and -not $ReplayFromRunSet) {
    throw "ReplayApi requires ReplayFromRunSet."
}
if ($PermutationOutput) {
    # Native stderr redirected into a pipeline is an error record; in Windows
    # PowerShell 5.1 with Stop that becomes terminating. Capture with Continue.
    $savedErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $help = & $ExePath --help 2>&1 | Out-String
        $helpExitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $savedErrorActionPreference
    }
    if ($helpExitCode -ne 0 -or $help -notmatch '--recordShaderPermutations') {
        throw "This DayScene build does not support runtime permutation recording. Rebuild the engine first."
    }
}

$modelDamagedHelmet = "Models/DamagedHelmet.glb"
$modelDoomSlayer = "Models/doomslayer_cine_all_animations_no-damage_double-sided-opaque.glb"

$caseDefinitions = @(
    [pscustomobject]@{
        Id = "sandbox"
        Scene = 0
        ExtraArgs = @("--model", $modelDamagedHelmet, "--orbitYaw", "0.75")
        RequiredAssets = @("Models/DamagedHelmet.glb")
        Note = "SandboxScene with a fixed model and orbit yaw."
    },
    [pscustomobject]@{
        Id = "day"
        Scene = 1
        ExtraArgs = @()
        RequiredAssets = @("Models/SponzaEsc.glb", "Models/SkyBox.glb")
        DumpSeconds = 15.0
        Note = "DayScene runtime demo."
    },
    [pscustomobject]@{
        Id = "quake3"
        Scene = 2
        ExtraArgs = @("--sceneFile", "Scenes/Q3/q3dm6_mod_3.t8scene")
        RequiredAssets = @("Scenes/Q3/q3dm6_mod_3.t8scene", "Models/Q3/q3dm6.glb", $modelDoomSlayer)
        Note = "Quake3Mock with the authored q3dm6 scene."
    },
    [pscustomobject]@{
        Id = "ragdoll-editor"
        Scene = 3
        ExtraArgs = @("--model", $modelDoomSlayer)
        RequiredAssets = @($modelDoomSlayer)
        Note = "RagdollEditor with the launcher-selected Doom Slayer model."
    },
    [pscustomobject]@{
        Id = "scene-template-q3-jolt"
        Scene = 4
        ExtraArgs = @("--sceneFile", "Scenes/Q3/q3dm6_mod_3_jolt.t8scene")
        RequiredAssets = @("Scenes/Q3/q3dm6_mod_3_jolt.t8scene", "Models/Q3/q3dm6.glb", $modelDoomSlayer)
        MinimumVulkanAdapterRam = 4GB
        Note = "SceneTemplate with the Jolt Q3 authored scene."
    },
    [pscustomobject]@{
        Id = "scene-template-q3"
        Scene = 4
        ExtraArgs = @("--sceneFile", "Scenes/Q3/q3dm6_mod_3.t8scene")
        RequiredAssets = @("Scenes/Q3/q3dm6_mod_3.t8scene", "Models/Q3/q3dm6.glb", $modelDoomSlayer)
        MinimumVulkanAdapterRam = 4GB
        Note = "SceneTemplate with the non-Jolt Q3 authored scene."
    },
    [pscustomobject]@{
        Id = "scene-template-day"
        Scene = 4
        ExtraArgs = @("--sceneFile", "Scenes/DayScene.t8scene")
        RequiredAssets = @("Scenes/DayScene.t8scene", "Models/SponzaEsc.glb", "Models/SkyBox.glb")
        Note = "SceneTemplate with DayScene.t8scene."
    },
    [pscustomobject]@{
        Id = "scene-template-forward"
        Scene = 4
        ExtraArgs = @("--sceneFile", "Scenes/ForwardScene.t8scene")
        RequiredAssets = @("Scenes/ForwardScene.t8scene", "Scenes/ForwardScene_RenderGraph.json", "Models/DamagedHelmet.glb")
        Note = "Authored static material scene using the shared single-target forward graph."
    },
    [pscustomobject]@{
        Id = "scene-template-nexus"
        Scene = 4
        ExtraArgs = @("--sceneFile", "Scenes/Nexus.t8scene")
        RequiredAssets = @("Scenes/Nexus.t8scene", "Models/nexus_wars_terrain.glb", "Models/marine.glb")
        Note = "Nexus.t8scene; source models are not present in the public runtime manifest."
    },
    [pscustomobject]@{
        Id = "voxel-streaming"
        Scene = 5
        ExtraArgs = @()
        RequiredAssets = @()
        Note = "VoxelScene with generated, asynchronously streamed mutable terrain."
    },
    [pscustomobject]@{
        Id = "minecraft"
        Scene = 6
        ExtraArgs = @()
        RequiredAssets = @("Scenes/Minecraft.t8scene")
        Note = "MinecraftScene with its authored world, streaming terrain and runtime materials."
    }
)

if ($Cases.Count -gt 0) {
    $unknownCases = @($Cases | Where-Object { $_ -notin $caseDefinitions.Id })
    if ($unknownCases.Count -gt 0) {
        throw "Unknown case(s): $($unknownCases -join ', '). Available: $($caseDefinitions.Id -join ', ')"
    }
    $caseDefinitions = @($caseDefinitions | Where-Object { $_.Id -in $Cases })
}

function Get-PpmDimensions {
    param([Parameter(Mandatory = $true)][string]$Path)

    $stream = [IO.File]::OpenRead($Path)
    try {
        $buffer = New-Object byte[] 256
        $count = $stream.Read($buffer, 0, $buffer.Length)
        $header = [Text.Encoding]::ASCII.GetString($buffer, 0, $count)
        $match = [regex]::Match($header, '^P6\s+(\d+)\s+(\d+)\s+255\s')
        if (-not $match.Success) {
            throw "Unsupported PPM header in $Path"
        }
        return [pscustomobject]@{
            Width = [int]$match.Groups[1].Value
            Height = [int]$match.Groups[2].Value
        }
    }
    finally {
        $stream.Dispose()
    }
}

function Get-PpmStats {
    param([Parameter(Mandatory = $true)][string]$Path)

    $bytes = [IO.File]::ReadAllBytes($Path)
    $header = [Text.Encoding]::ASCII.GetString($bytes, 0, [Math]::Min(256, $bytes.Length))
    $match = [regex]::Match($header, '^P6\s+(\d+)\s+(\d+)\s+255\s')
    if (-not $match.Success) {
        throw "Unsupported PPM header in $Path"
    }

    $offset = $match.Length
    $count = $bytes.Length - $offset
    [double]$sum = 0.0
    [double]$sumSquares = 0.0
    [int]$minimum = 255
    [int]$maximum = 0
    for ($index = $offset; $index -lt $bytes.Length; ++$index) {
        $value = [int]$bytes[$index]
        $sum += $value
        $sumSquares += $value * $value
        if ($value -lt $minimum) { $minimum = $value }
        if ($value -gt $maximum) { $maximum = $value }
    }
    $mean = $sum / $count
    $variance = [Math]::Max(0.0, ($sumSquares / $count) - ($mean * $mean))
    return [pscustomobject]@{
        MeanChannel = [Math]::Round($mean, 4)
        StandardDeviation = [Math]::Round([Math]::Sqrt($variance), 4)
        MinimumChannel = $minimum
        MaximumChannel = $maximum
    }
}

function Get-NewDumpDirectory {
    param(
        [Parameter(Mandatory = $true)][string]$Api,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$Before
    )

    $after = @(Get-ChildItem -LiteralPath $exeDir -Directory -Filter "dumps_${Api}_*" -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending)
    return $after | Where-Object { $_.FullName -notin $Before } | Select-Object -First 1
}

function ConvertTo-UInt64MemoryBytes {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [byte[]]) {
        if ($Value.Length -eq 0) { return $null }
        [uint64]$bytes = 0
        $count = [Math]::Min(8, $Value.Length)
        for ($index = $count - 1; $index -ge 0; --$index) {
            $bytes = ($bytes * 256) + [uint64]$Value[$index]
        }
        if ($bytes -gt 0) { return $bytes }
        return $null
    }
    try {
        $number = [int64]$Value
        if ($number -lt 0) { $number = $number -band [int64]4294967295 }
        if ($number -gt 0) { return [uint64]$number }
    } catch {
        return $null
    }
    return $null
}

function Get-MaximumAdapterMemoryBytes {
    # Win32_VideoController.AdapterRAM is a uint32 and caps just under 4 GiB. The
    # display-class registry value HardwareInformation.qwMemorySize is a 64-bit
    # byte count on modern drivers; MemorySize is the older fallback. Choose the
    # largest adapter; if nothing is readable the size is unknown.
    param([string]$ClassRoot = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}')

    $qwBytes = @()
    $legacyBytes = @()
    if (Test-Path -LiteralPath $ClassRoot) {
        foreach ($adapterKey in @(Get-ChildItem -LiteralPath $ClassRoot -ErrorAction SilentlyContinue)) {
            if ($adapterKey.PSChildName -notmatch '^\d{4}$') { continue }
            $properties = Get-ItemProperty -LiteralPath $adapterKey.PSPath -ErrorAction SilentlyContinue
            if ($null -eq $properties) { continue }
            $qwProperty = $properties.PSObject.Properties['HardwareInformation.qwMemorySize']
            if ($null -ne $qwProperty) {
                $bytes = ConvertTo-UInt64MemoryBytes $qwProperty.Value
                if ($null -ne $bytes) { $qwBytes += $bytes }
            }
            $legacyProperty = $properties.PSObject.Properties['HardwareInformation.MemorySize']
            if ($null -ne $legacyProperty) {
                $bytes = ConvertTo-UInt64MemoryBytes $legacyProperty.Value
                if ($null -ne $bytes) { $legacyBytes += $bytes }
            }
        }
    }
    $selected = @()
    $source = 'unknown'
    if ($qwBytes.Count -gt 0) {
        $selected = $qwBytes
        $source = 'registry HardwareInformation.qwMemorySize'
    } elseif ($legacyBytes.Count -gt 0) {
        $selected = $legacyBytes
        $source = 'registry HardwareInformation.MemorySize'
    }
    $maximum = $null
    foreach ($bytes in $selected) {
        if ($null -eq $maximum -or [uint64]$bytes -gt [uint64]$maximum) { $maximum = [uint64]$bytes }
    }
    return [pscustomobject]@{ Bytes = $maximum; Source = $source }
}

function Test-AdapterMemorySufficient {
    param($DetectedBytes, [uint64]$RequiredBytes)
    # An unknown size must not skip the case; run it and let the capture decide.
    if ($null -eq $DetectedBytes) { return $true }
    return [uint64]$DetectedBytes -ge $RequiredBytes
}

function Stop-ProcessTree {
    param([Parameter(Mandatory = $true)][System.Diagnostics.Process]$Process)
    # Kill only the process tree of the process object started above, by its
    # saved PID. taskkill /PID has no /IM name matching and works in Windows
    # PowerShell 5.1 and PowerShell 7; .NET Framework lacks Process.Kill($true).
    # Function-local Continue: in Windows PowerShell 5.1, taskkill stderr (for
    # example if the process already exited) becomes a terminating NativeCommandError
    # even with 2>$null while the script preference is Stop. The assignment is
    # local to this function scope, so the caller's preference is preserved.
    $ErrorActionPreference = 'Continue'
    if ($Process.HasExited) { return $true }
    $rootPid = $Process.Id
    if (Get-Command taskkill.exe -ErrorAction SilentlyContinue) {
        & taskkill.exe /PID $rootPid /T /F 2>$null | Out-Null
    } else {
        try { $Process.Kill() } catch {}
    }
    if (-not $Process.HasExited) {
        try { $Process.Kill() } catch {}
    }
    $exited = $false
    try { $exited = $Process.WaitForExit(10000) } catch {}
    if (-not $exited) {
        $processName = 'unknown'
        try { $processName = $Process.ProcessName } catch {}
        Write-Warning "Process $rootPid ($processName) is still running after taskkill /T /F and a 10 s wait."
        return $false
    }
    return $true
}

New-Item -ItemType Directory -Path $runRoot -Force | Out-Null

$savedErrorActionPreference = $ErrorActionPreference
try {
    $ErrorActionPreference = 'Continue'
    $gitCommit = (& git -C $sourceRoot rev-parse HEAD 2>$null)
    $gitStatus = @(& git -C $sourceRoot status --short 2>$null)
} finally {
    $ErrorActionPreference = $savedErrorActionPreference
}
$gpuInfo = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue |
    Select-Object Name, DriverVersion, AdapterRAM)
$adapterMemory = Get-MaximumAdapterMemoryBytes
$maximumAdapterRam = $adapterMemory.Bytes
$adapterMemorySource = $adapterMemory.Source
$detectedAdapterMemoryBytes = if ($null -ne $maximumAdapterRam) { [uint64]$maximumAdapterRam } else { $null }
if ($null -eq $maximumAdapterRam) {
    Write-Host "[baseline] Adapter memory unknown ($adapterMemorySource); hardware-limited Vulkan cases will run."
}
$exeHash = (Get-FileHash -LiteralPath $ExePath -Algorithm SHA256).Hash
$records = New-Object System.Collections.Generic.List[object]
$failureCount = 0

$manifestPath = Join-Path $runRoot "manifest.json"
if (Test-Path -LiteralPath $manifestPath) {
    # Load the earlier manifest so new records replace the same Case/Api pair
    # while records for pairs this run does not reach (including an early stop)
    # survive. Add-BaselineRecord does the replacement as records are added.
    $existingManifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($existingManifest.Captures) {
        foreach ($existingRecord in @($existingManifest.Captures)) {
            if ($null -ne $existingRecord) {
                $records.Add($existingRecord)
            }
        }
    }
}

function Add-BaselineRecord {
    param([Parameter(Mandatory = $true)]$Record)
    # Replace an earlier record for the same Case/Api pair; records for pairs
    # not recorded in this run stay in $records and are written back.
    for ($index = $records.Count - 1; $index -ge 0; $index--) {
        if ($records[$index].Case -eq $Record.Case -and $records[$index].Api -eq $Record.Api) {
            $records.RemoveAt($index)
        }
    }
    $records.Add($Record)
}

function Write-BaselineManifest {
    $manifest = [ordered]@{
        SchemaVersion = 1
        RunSet = $RunSet
        CapturedAtUtc = (Get-Date).ToUniversalTime().ToString("o")
        GitCommit = $gitCommit
        GitDirty = ($gitStatus.Count -gt 0)
        GitStatus = $gitStatus
        Executable = $ExePath
        ExecutableSha256 = $exeHash
        Width = $Width
        Height = $Height
        DumpSeconds = $DumpSeconds
        FixedDeltaSeconds = $FixedDeltaSeconds
        ReplayFromRunSet = $ReplayFromRunSet
        ReplayApi = $ReplayApi
        ShaderFlow = $ShaderFlow
        Apis = $Apis
        Gpu = $gpuInfo
        AdapterMemoryBytes = $detectedAdapterMemoryBytes
        AdapterMemorySource = $adapterMemorySource
        Captures = $records
    }
    $manifest | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $manifestPath -Encoding utf8
}

foreach ($case in $caseDefinitions) {
    $missingAssets = @($case.RequiredAssets | Where-Object {
        -not (Test-Path -LiteralPath (Join-Path $assetsRoot $_))
    })

    foreach ($api in $Apis) {
        $caseDir = Join-Path (Join-Path $runRoot $case.Id) $api
        $minimumVulkanAdapterRam = if ($case.PSObject.Properties['MinimumVulkanAdapterRam']) {
            [uint64]$case.MinimumVulkanAdapterRam
        } else { 0 }
        if ($api -eq "vulkan" -and $minimumVulkanAdapterRam -gt 0 -and
            -not (Test-AdapterMemorySufficient $maximumAdapterRam $minimumVulkanAdapterRam)) {
            if (Test-Path -LiteralPath $caseDir) {
                Remove-Item -LiteralPath $caseDir -Recurse -Force
            }
            $requiredGiB = [Math]::Round($minimumVulkanAdapterRam / 1GB, 1)
            $detectedGiB = [Math]::Round(([uint64]$maximumAdapterRam) / 1GB, 1)
            Write-Warning "Skipping $($case.Id)/$api; requires ${requiredGiB} GiB VRAM, detected ${detectedGiB} GiB."
            Add-BaselineRecord ([pscustomobject]@{
                Case = $case.Id
                Api = $api
                Status = "skipped_hardware_limit"
                RequiredAdapterRamBytes = $minimumVulkanAdapterRam
                DetectedAdapterRamBytes = $detectedAdapterMemoryBytes
                AdapterMemorySource = $adapterMemorySource
                Note = $case.Note
            })
            continue
        }
        if ($missingAssets.Count -gt 0) {
            if (Test-Path -LiteralPath $caseDir) {
                Remove-Item -LiteralPath $caseDir -Recurse -Force
            }
            Write-Warning "Skipping $($case.Id)/$api; missing: $($missingAssets -join ', ')"
            Add-BaselineRecord ([pscustomobject]@{
                Case = $case.Id
                Api = $api
                Status = "skipped_missing_assets"
                MissingAssets = $missingAssets
                Note = $case.Note
            })
            continue
        }

        if ((Test-Path -LiteralPath $caseDir) -and -not $Force) {
            throw "Capture already exists: $caseDir. Use -Force to replace it."
        }
        if (Test-Path -LiteralPath $caseDir) {
            Remove-Item -LiteralPath $caseDir -Recurse -Force
        }
        New-Item -ItemType Directory -Path $caseDir -Force | Out-Null

        $engineLog = Join-Path $caseDir "engine.log"
        $stdoutLog = Join-Path $caseDir "stdout.log"
        $stderrLog = Join-Path $caseDir "stderr.log"
        $before = @(Get-ChildItem -LiteralPath $exeDir -Directory -Filter "dumps_${api}_*" -ErrorAction SilentlyContinue |
            ForEach-Object FullName)

        $caseDumpSeconds = if ($case.PSObject.Properties['DumpSeconds']) { [double]$case.DumpSeconds } else { $DumpSeconds }
        $arguments = @(
            "--api", $api,
            "--scene", [string]$case.Scene,
            "--width", [string]$Width,
            "--height", [string]$Height,
            "--regressionFixedDt", $FixedDeltaSeconds.ToString([Globalization.CultureInfo]::InvariantCulture),
            "--logLevel", "info",
            "--logFile", $engineLog
        ) + $case.ExtraArgs
        if ($api -eq "webgpu") { $arguments += @("--shaderFlow", $ShaderFlow) }
        if ($PermutationOutput) {
            $arguments += @("--recordShaderPermutations", "--shaderPermutationOutput", ('"{0}"' -f [IO.Path]::GetFullPath($PermutationOutput)))
        }

        $captureMode = "timed"
        $replaySnapshot = $null
        if ($ReplayFromRunSet) {
            $sourceApi = if ($ReplayApi) { $ReplayApi } else { $api }
            $replaySnapshot = Join-Path (Join-Path (Join-Path (Join-Path $OutputRoot $ReplayFromRunSet) $case.Id) $sourceApi) "snapshot.json"
            if (-not (Test-Path -LiteralPath $replaySnapshot)) {
                $message = "Replay snapshot not found: $replaySnapshot"
                $failureCount++
                Add-BaselineRecord ([pscustomobject]@{
                    Case = $case.Id; Api = $api; Status = "replay_missing"; Error = $message; Note = $case.Note
                })
                Write-BaselineManifest
                throw "$($case.Id)/${api}: $message"
            }
            $arguments += @("--replaySnapshot", $replaySnapshot)
            $captureMode = "snapshot_replay"
        }
        else {
            $arguments += @("--dumpSnapshot-seconds", $caseDumpSeconds.ToString([Globalization.CultureInfo]::InvariantCulture))
        }

        Write-Host "[baseline] $RunSet $($case.Id)/$api (${Width}x${Height}, ${caseDumpSeconds}s)"
        $started = Get-Date
        $process = Start-Process -FilePath $ExePath -ArgumentList $arguments -WorkingDirectory $exeDir `
            -RedirectStandardOutput $stdoutLog -RedirectStandardError $stderrLog -PassThru
        $null = $process.Handle
        $completed = $process.WaitForExit($TimeoutSeconds * 1000)
        if (-not $completed) {
            $treeStopped = Stop-ProcessTree -Process $process
            $stoppedPid = $process.Id
            $process.Dispose()
            $message = "Timed out after $TimeoutSeconds seconds."
            if (-not $treeStopped) { $message += " Process $stoppedPid is still running after tree stop." }
            $failureCount++
            Add-BaselineRecord ([pscustomobject]@{
                Case = $case.Id; Api = $api; Status = "timeout"; Error = $message; Note = $case.Note
            })
            if (-not $ContinueOnError) {
                Write-BaselineManifest
                throw "$($case.Id)/${api}: $message"
            }
            continue
        }
        $process.WaitForExit()
        $exitCode = $process.ExitCode
        $process.Dispose()
        $dumpDir = Get-NewDumpDirectory -Api $api -Before $before
        if ($exitCode -ne 0 -or -not $dumpDir) {
            $message = "ExitCode=$exitCode; new dump directory found=$([bool]$dumpDir)."
            $failureCount++
            Add-BaselineRecord ([pscustomobject]@{
                Case = $case.Id; Api = $api; Status = "failed"; Error = $message; Note = $case.Note
            })
            if (-not $ContinueOnError) {
                Write-BaselineManifest
                throw "$($case.Id)/${api}: $message See $caseDir"
            }
            continue
        }

        $backBuffer = Join-Path $dumpDir.FullName "RT_Dump_BackBuffer.ppm"
        if (-not (Test-Path -LiteralPath $backBuffer)) {
            $message = "$($case.Id)/$api did not produce RT_Dump_BackBuffer.ppm in $($dumpDir.FullName)"
            $failureCount++
            Add-BaselineRecord ([pscustomobject]@{
                Case = $case.Id; Api = $api; Status = "no_backbuffer"; Error = $message; Note = $case.Note
            })
            if (-not $ContinueOnError) {
                Write-BaselineManifest
                throw "$($case.Id)/${api}: $message"
            }
            continue
        }
        $dimensions = Get-PpmDimensions -Path $backBuffer
        if ($dimensions.Width -ne $Width -or $dimensions.Height -ne $Height) {
            $message = "$($case.Id)/$api produced $($dimensions.Width)x$($dimensions.Height), expected ${Width}x${Height}."
            $failureCount++
            Add-BaselineRecord ([pscustomobject]@{
                Case = $case.Id; Api = $api; Status = "wrong_size"; Error = $message; Note = $case.Note
            })
            if (-not $ContinueOnError) {
                Write-BaselineManifest
                throw "$($case.Id)/${api}: $message"
            }
            continue
        }

        $imageStats = Get-PpmStats -Path $backBuffer
        $errorLines = @()
        foreach ($logPath in @($engineLog, $stdoutLog, $stderrLog)) {
            if (Test-Path -LiteralPath $logPath) {
                $errorLines += @(Select-String -LiteralPath $logPath -Pattern '\[ERROR\]|fatal error|device lost|vkQueueSubmit failed' |
                    ForEach-Object Line | Select-Object -Unique)
            }
        }

        $savedBackBuffer = Join-Path $caseDir "RT_Dump_BackBuffer.ppm"
        Copy-Item -LiteralPath $backBuffer -Destination $savedBackBuffer -Force
        if ($KeepRawDumps) {
            Get-ChildItem -LiteralPath $dumpDir.FullName -Filter '*.ppm' -File |
                Copy-Item -Destination $caseDir -Force
        }
        $snapshotPath = Join-Path $dumpDir.FullName "snapshot.json"
        if (Test-Path -LiteralPath $snapshotPath) {
            Copy-Item -LiteralPath $snapshotPath -Destination (Join-Path $caseDir "snapshot.json") -Force
        }

        $ended = Get-Date
        $record = [pscustomobject]@{
            Case = $case.Id
            Api = $api
            Status = "captured"
            Scene = $case.Scene
            ExtraArgs = $case.ExtraArgs
            Width = $dimensions.Width
            Height = $dimensions.Height
            DumpSeconds = $caseDumpSeconds
            FixedDeltaSeconds = $FixedDeltaSeconds
            CaptureMode = $captureMode
            ShaderFlow = if ($api -eq "webgpu") { $ShaderFlow } else { $null }
            Arguments = $arguments
            ReplaySnapshot = $replaySnapshot
            DurationSeconds = [math]::Round(($ended - $started).TotalSeconds, 3)
            ExitCode = $exitCode
            EngineErrorCount = $errorLines.Count
            EngineErrors = $errorLines | Select-Object -First 20
            ImageStats = $imageStats
            Screenshot = "$($case.Id)/$api/RT_Dump_BackBuffer.ppm"
            Sha256 = (Get-FileHash -LiteralPath $savedBackBuffer -Algorithm SHA256).Hash
            SourceDump = $dumpDir.Name
            Note = $case.Note
        }

        if ($errorLines.Count -gt 0 -or $imageStats.StandardDeviation -lt 1.0) {
            $record.Status = "invalid_capture"
            $record | Add-Member -NotePropertyName Error -NotePropertyValue (
                "EngineErrors=$($errorLines.Count); ImageStdDev=$($imageStats.StandardDeviation)")
            $failureCount++
        }
        Add-BaselineRecord $record
        $record | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $caseDir "capture.json") -Encoding utf8

        if (-not $KeepRawDumps) {
            Remove-Item -LiteralPath $dumpDir.FullName -Recurse -Force
        }
        if ($record.Status -ne "captured" -and -not $ContinueOnError) {
            Write-BaselineManifest
            throw "$($case.Id)/${api}: $($record.Error). See $caseDir"
        }
    }
}

Write-BaselineManifest

$capturedCount = @($records | Where-Object Status -eq "captured").Count
$skippedCount = @($records | Where-Object Status -like "skipped*").Count
Write-Host "[baseline] Captured=$capturedCount Skipped=$skippedCount Failed=$failureCount"
Write-Host "[baseline] Manifest: $manifestPath"
if ($failureCount -gt 0) { exit 1 }
exit 0