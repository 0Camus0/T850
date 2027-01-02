param(
    [Parameter(Mandatory = $true)]
    [string]$ReleaseDirectory,

    [switch]$RequireSignedAndroid
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$releaseRoot = [IO.Path]::GetFullPath($ReleaseDirectory)
if (-not (Test-Path -LiteralPath $releaseRoot -PathType Container)) {
    throw "Release directory does not exist: $releaseRoot"
}

Add-Type -AssemblyName System.IO.Compression.FileSystem

function Test-ZipEntries {
    param(
        [Parameter(Mandatory = $true)] [IO.FileInfo]$Archive,
        [Parameter(Mandatory = $true)] [string[]]$RequiredPatterns
    )

    if ($Archive.Length -le 0) { throw "Package is empty: $($Archive.FullName)" }
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive.FullName)
    try {
        $entries = @($zip.Entries | ForEach-Object { $_.FullName.Replace('\', '/') })
        foreach ($pattern in $RequiredPatterns) {
            if (-not ($entries | Where-Object { $_ -match $pattern } | Select-Object -First 1)) {
                throw "$($Archive.Name) is missing an entry matching '$pattern'"
            }
        }
    } finally {
        $zip.Dispose()
    }
}

$allZipPackages = @(Get-ChildItem -LiteralPath $releaseRoot -File -Filter '*.zip')
# Explicit script blocks (not the Where-Object Name -Match/-EQ shorthand) so the
# classification parses identically in Windows PowerShell 5.1 and PowerShell 7.
$windowsPackages = @($allZipPackages | Where-Object { $_.Name -match '^T850-(Win32|x64|ARM64)-Release\.zip$' })
$webPackages = @($allZipPackages | Where-Object { $_.Name -eq 'T850-Web-Release.zip' })
$macosPackages = @($allZipPackages | Where-Object { $_.Name -eq 'T850-macOS-arm64-Release.zip' })
$iosSimulatorPackages = @($allZipPackages | Where-Object { $_.Name -eq 'T850-iOS-Simulator-Release.zip' })
$iosDevicePackages = @($allZipPackages | Where-Object { $_.Name -match '^T850-iOS-Device-Release-.*unsigned.*\.zip$' })
# Compare file names, not FileInfo objects: name membership is the same
# test in 5.1 and 7 and does not depend on object comparison.
$knownZipNames = @(
    $windowsPackages | ForEach-Object { $_.Name }
    $webPackages | ForEach-Object { $_.Name }
    $macosPackages | ForEach-Object { $_.Name }
    $iosSimulatorPackages | ForEach-Object { $_.Name }
    $iosDevicePackages | ForEach-Object { $_.Name }
)
$unknownZipPackages = @($allZipPackages | Where-Object { $_.Name -notin $knownZipNames })
$androidPackages = @(Get-ChildItem -LiteralPath $releaseRoot -File -Filter '*.apk')
$steamPackages = @(Get-ChildItem -LiteralPath $releaseRoot -File -Filter 'T850-SteamDeck-*.tar.gz')
if (-not $windowsPackages.Count) { throw 'No Windows release ZIPs were found.' }
if ($webPackages.Count -ne 1) { throw "Expected one WebAssembly release ZIP, found $($webPackages.Count)." }
if ($macosPackages.Count -ne 1) { throw "Expected one macOS release ZIP, found $($macosPackages.Count)." }
if ($iosSimulatorPackages.Count -ne 1) { throw "Expected one iOS Simulator release ZIP, found $($iosSimulatorPackages.Count)." }
if ($iosDevicePackages.Count -ne 1) { throw "Expected one unsigned iOS device release ZIP, found $($iosDevicePackages.Count)." }
if ($unknownZipPackages.Count) { throw "Unknown release ZIPs were found: $($unknownZipPackages.Name -join ', ')" }
if (-not $androidPackages.Count) { throw 'No Android release APKs were found.' }
if (-not $steamPackages.Count) { throw 'No Steam Deck release tarball was found.' }
$unknownNonZipFiles = @(Get-ChildItem -LiteralPath $releaseRoot -File | Where-Object {
    $_.Extension -ne '.zip' -and
    $_.Name -ne 'SHA256SUMS.txt' -and
    $_.Extension -ne '.apk' -and
    $_.Name -notlike 'T850-SteamDeck-*.tar.gz'
})
if ($unknownNonZipFiles.Count) { throw "Unknown release assets were found: $($unknownNonZipFiles.Name -join ', ')" }

foreach ($package in $windowsPackages) {
    Test-ZipEntries $package @(
        '(^|/)DayScene\.exe$',
        '(^|/)T8ditor\.exe$',
        '(^|/)T850Launcher\.exe$',
        '(^|/)Shaders/.+',
        '(^|/)Scenes/.+',
        '(^|/)web/server\.mjs$',
        '(^|/)web/cloud-assets\.mjs$',
        '(^|/)web/site/DayScene\.wasm$',
        '(^|/)web/site/launcher\.html$',
        '(^|/)web/WebShaders/.+\.json$',
        '(^|/)web/CloudAssets/routes\.json$',
        '(^|/)web/assets/Scenes/.+'
    )
}

& (Join-Path $PSScriptRoot 'ValidateWebReleasePackage.ps1') -Archive $webPackages[0].FullName

foreach ($package in $androidPackages) {
    if ($RequireSignedAndroid -and $package.Name -match '-unsigned\.apk$') {
        throw "Tagged release contains an unsigned APK: $($package.Name)"
    }
    Test-ZipEntries $package @(
        '^AndroidManifest\.xml$',
        '^lib/(arm64-v8a|x86_64)/libT850Android\.so$',
        '^assets/.+'
    )
}

foreach ($package in $macosPackages) {
    Test-ZipEntries $package @(
        '(^|/)DayScene$',
        '(^|/)T8ditor$',
        '(^|/)T850\.sh$',
        '(^|/)T850Launcher\.app/Contents/MacOS/T850Launcher$',
        '(^|/)T850Launcher\.app/Contents/Info\.plist$',
        '(^|/)T850Launcher\.app/Contents/Resources/scenes\.json$',
        '(^|/)T850Launcher\.app/Contents/Resources/AppIcon\.icns$',
        '(^|/)config\.json$',
        '(^|/)DownloadCloudAssets\.py$',
        '(^|/)LICENSE$',
        '(^|/)licenses/vulkan-loader\.txt$',
        '(^|/)licenses/moltenvk\.txt$',
        '(^|/)lib/libvulkan[^/]*\.dylib$',
        '(^|/)lib/libMoltenVK\.dylib$',
        '(^|/)Assets/model-cloud-manifest\.json$',
        '(^|/)Assets/Shaders/.+',
        '(^|/)Assets/Models/.+',
        '(^|/)Assets/Fonts/.+',
        '(^|/)Assets/Textures/.+',
        '(^|/)Assets/Scenes/.+',
        '(^|/)Assets/Layouts/.+'
    )
}

foreach ($package in $iosSimulatorPackages) {
    Test-ZipEntries $package @(
        '^DayScene\.app/DayScene$',
        '^DayScene\.app/Info\.plist$',
        '^DayScene\.app/config\.json$',
        '^DayScene\.app/Shaders/.+',
        '^DayScene\.app/Models/.+',
        '^DayScene\.app/Fonts/.+',
        '^DayScene\.app/Textures/.+',
        '^DayScene\.app/Scenes/.+',
        '^DayScene\.app/Layouts/.+'
    )
}

foreach ($package in $iosDevicePackages) {
    if ($package.Name -notmatch 'unsigned') { throw "iOS device release ZIP must contain 'unsigned': $($package.Name)" }
    Test-ZipEntries $package @(
        '^DayScene\.app/DayScene$',
        '^DayScene\.app/Info\.plist$',
        '^DayScene\.app/config\.json$',
        '^DayScene\.app/Shaders/.+',
        '^DayScene\.app/Models/.+',
        '^DayScene\.app/Fonts/.+',
        '^DayScene\.app/Textures/.+',
        '^DayScene\.app/Scenes/.+',
        '^DayScene\.app/Layouts/.+'
    )
}

foreach ($package in $steamPackages) {
    if ($package.Length -le 0) { throw "Package is empty: $($package.FullName)" }
    $entries = @(& tar -tzf $package.FullName)
    if ($LASTEXITCODE -ne 0) { throw "Cannot inspect Steam Deck package: $($package.Name)" }
    foreach ($required in @(
        'T850-SteamDeck-Release/bin/SteamDeck/Release/DayScene',
        'T850-SteamDeck-Release/bin/SteamDeck/Release/T8ditor',
        'T850-SteamDeck-Release/bin/SteamDeck/Release/libc++.so.1',
        'T850-SteamDeck-Release/bin/SteamDeck/Release/libc++abi.so.1',
        'T850-SteamDeck-Release/bin/SteamDeck/Release/libunwind.so.1',
        'T850-SteamDeck-Release/steamdeck/T850.sh'
    )) {
        if ($entries -notcontains $required) {
            throw "$($package.Name) is missing '$required'"
        }
    }
}

$checksums = [string[]]@(foreach ($package in Get-ChildItem -LiteralPath $releaseRoot -File |
    Where-Object { $_.Name -ne 'SHA256SUMS.txt' } | Sort-Object -Property Name) {
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        $stream = [IO.File]::OpenRead($package.FullName)
        try { $value = ([BitConverter]::ToString($hash.ComputeHash($stream))).Replace('-', '').ToLowerInvariant() }
        finally { $stream.Dispose() }
    } finally {
        $hash.Dispose()
    }
    "$value  $($package.Name)"
})
[IO.File]::WriteAllLines((Join-Path $releaseRoot 'SHA256SUMS.txt'), $checksums)

Write-Host "Release package validation PASS: $($windowsPackages.Count) Windows, $($webPackages.Count) WebAssembly, $($androidPackages.Count) Android, $($steamPackages.Count) Steam Deck, $($macosPackages.Count) macOS, $($iosSimulatorPackages.Count) iOS Simulator, $($iosDevicePackages.Count) iOS device (unsigned)"
