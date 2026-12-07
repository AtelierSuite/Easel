# Builds Easel for Windows into Windows\build\Easel-<architecture>:
#
#   the engine from Web\engine\swift, as EaselCore.dll, with the Swift runtime beside it
#   a string table for each language, from the web and Apple apps' catalogues
#   the WinUI app, self-contained, so the folder runs on a PC with nothing installed
#
# Needs the swift.org toolchain, Visual Studio's C++ build tools for both
# architectures and the .NET SDK (see README.md). Either architecture builds
# on either kind of PC.
param(
    [ValidateSet("arm64", "x64")][string[]]$Architecture = @("arm64", "x64"),
    [ValidateSet("Debug", "Release")][string]$Configuration = "Release",
    # After changing only the app's own files.
    [switch]$SkipEngine,
    [switch]$SkipStrings
)
$ErrorActionPreference = "Stop"

$windows = $PSScriptRoot
$root = Split-Path $windows
$build = Join-Path $windows "build"
$stringsDir = Join-Path $build "strings"
$hostArchitecture = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "x64" }

function Invoke-Checked([string]$command, [string[]]$arguments) {
    & $command @arguments
    if ($LASTEXITCODE -ne 0) { throw "$command failed ($LASTEXITCODE)." }
}

# The DLL names in a PE file's import and delay-load tables.
function Get-DllImports([string]$path) {
    $bytes = [IO.File]::ReadAllBytes($path)
    $pe = [BitConverter]::ToInt32($bytes, 0x3C)
    $sectionCount = [BitConverter]::ToUInt16($bytes, $pe + 6)
    $optional = $pe + 24
    $directories = $optional + $(if ([BitConverter]::ToUInt16($bytes, $optional) -eq 0x20B) { 112 } else { 96 })
    $sections = $optional + [BitConverter]::ToUInt16($bytes, $pe + 20)
    $toOffset = {
        param([uint32]$rva)
        for ($i = 0; $i -lt $sectionCount; $i++) {
            $section = $sections + 40 * $i
            $start = [BitConverter]::ToUInt32($bytes, $section + 12)
            $size = [Math]::Max([BitConverter]::ToUInt32($bytes, $section + 8), [BitConverter]::ToUInt32($bytes, $section + 16))
            if ($rva -ge $start -and $rva -lt $start + $size) { return [int]($rva - $start + [BitConverter]::ToUInt32($bytes, $section + 20)) }
        }
        return -1
    }
    $readName = {
        param([int]$offset)
        $end = $offset
        while ($bytes[$end] -ne 0) { $end++ }
        [Text.Encoding]::ASCII.GetString($bytes, $offset, $end - $offset)
    }
    # Import table: 20-byte entries, name at +12. Delay-load table: 32-byte entries, name at +4.
    foreach ($table in @(@{ Index = 1; Size = 20; Name = 12 }, @{ Index = 13; Size = 32; Name = 4 })) {
        $rva = [BitConverter]::ToUInt32($bytes, $directories + 8 * $table.Index)
        if ($rva -eq 0) { continue }
        $entry = & $toOffset $rva
        if ($entry -lt 0) { continue }
        while ($true) {
            $nameRva = [BitConverter]::ToUInt32($bytes, $entry + $table.Name)
            if ($nameRva -eq 0) { break }
            & $readName (& $toOffset $nameRva)
            $entry += $table.Size
        }
    }
}

$package = Join-Path $root "Web\engine\swift"

# Paintbrush is linked into the package; Git for Windows checks links out as
# files and the Mac's file share shows them as shortcuts, so make it a junction.
$paintbrush = Join-Path $package "Sources\Paintbrush"
$item = Get-Item $paintbrush -ErrorAction SilentlyContinue
if (-not $item -or -not $item.PSIsContainer) {
    Remove-Item -Force $paintbrush, "$paintbrush.lnk" -ErrorAction SilentlyContinue
    New-Item -ItemType Junction -Path $paintbrush -Target (Join-Path $root "Paintbrush") | Out-Null
}

# zlib and SQLite, from the addresses and checksums Web\engine\vendor.sh fetches them by.
function Get-Vendored([string]$name, [string]$check, [scriptblock]$install) {
    if (Test-Path (Join-Path $package "Sources\$check")) { return }
    $vendor = Get-Content (Join-Path $root "Web\engine\vendor.sh") -Raw
    $url = [regex]::Match($vendor, "$($name)_URL=""([^""]+)""").Groups[1].Value
    $sha = [regex]::Match($vendor, "$($name)_SHA256=""([^""]+)""").Groups[1].Value
    $work = Join-Path ([IO.Path]::GetTempPath()) ("easel-" + [Guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force $work | Out-Null
    $archive = Join-Path $work (Split-Path $url -Leaf)
    Write-Host "Fetching $url..."
    Invoke-Checked "curl.exe" @("-fsSL", "-o", $archive, $url)
    if ((Get-FileHash -Algorithm SHA256 $archive).Hash -ne $sha.ToUpperInvariant()) { throw "Checksum mismatch for $url" }
    Invoke-Checked "tar.exe" @("-xf", $archive, "-C", $work)
    & $install $work
    Remove-Item -Recurse -Force $work
}
if (-not $SkipEngine) {
    Get-Vendored "ZLIB" "zlib\include\zlib.h" {
        param($work)
        $zlib = Join-Path $package "Sources\zlib"
        New-Item -ItemType Directory -Force (Join-Path $zlib "include") | Out-Null
        Copy-Item (Join-Path $work "zlib-*\*.c"), (Join-Path $work "zlib-*\*.h") $zlib
        Move-Item -Force (Join-Path $zlib "zlib.h"), (Join-Path $zlib "zconf.h") (Join-Path $zlib "include")
    }
    Get-Vendored "SQLITE" "SQLite3\include\sqlite3.h" {
        param($work)
        $sqlite = Join-Path $package "Sources\SQLite3"
        New-Item -ItemType Directory -Force (Join-Path $sqlite "include") | Out-Null
        Copy-Item (Join-Path $work "sqlite-amalgamation-*\sqlite3.c") $sqlite
        Copy-Item (Join-Path $work "sqlite-amalgamation-*\sqlite3.h") (Join-Path $sqlite "include")
    }
}

if (-not $SkipStrings -and (-not $SkipEngine -or -not (Test-Path $stringsDir))) {
    Write-Host "Converting strings..."
    $catalogues = @(
        (Join-Path $root "Web\strings\Localizable.xcstrings"),
        (Join-Path $root "Shared\Support\Localizable.xcstrings"),
        (Join-Path $windows "Easel\Localizable.xcstrings")
    ) -join ","
    Invoke-Checked "swift" @(
        "run", "--package-path", $package, "--scratch-path", (Join-Path $build "swift-tools"), "--build-system", "native",
        "strings-tool", $stringsDir, "app=$catalogues"
    )
}

if (-not $SkipEngine) {
    $swiftRoot = if ($env:SWIFT_ROOT) { $env:SWIFT_ROOT } else { Join-Path $env:LOCALAPPDATA "Programs\Swift" }
    $swiftVersion = (Get-ChildItem (Join-Path $swiftRoot "Runtimes") | Sort-Object Name | Select-Object -Last 1).Name
}

foreach ($architecture in $Architecture) {
    $platform = if ($architecture -eq "arm64") { "ARM64" } else { "x64" }
    $triple = if ($architecture -eq "arm64") { "aarch64-unknown-windows-msvc" } else { "x86_64-unknown-windows-msvc" }
    $engine = Join-Path $build "engine\$platform"

    if (-not $SkipEngine) {
        Write-Host "Building the engine for $architecture..."
        $scratch = Join-Path $build "swift-$architecture"
        Invoke-Checked "swift" @(
            "build", "--package-path", $package, "--scratch-path", $scratch, "--build-system", "native",
            "-c", "release", "--triple", $triple, "--product", "EaselCore"
        )
        $runtime = Join-Path $build "runtime-$architecture"
        foreach ($folder in $engine, $runtime) {
            if (Test-Path $folder) { Remove-Item -Recurse -Force $folder }
            New-Item -ItemType Directory -Force $folder | Out-Null
        }

        # The Swift runtime: installed for this PC's own architecture, a merge module for the other.
        if ($architecture -eq $hostArchitecture) {
            Copy-Item (Join-Path $swiftRoot "Runtimes\$swiftVersion\usr\bin\*.dll") $runtime
        } else {
            $module = if ($architecture -eq "arm64") { "rtl.shared.arm64.msm" } else { "rtl.shared.amd64.msm" }
            & (Join-Path $windows "expand-msm.ps1") -Module (Join-Path $swiftRoot "Redistributables\$swiftVersion\$module") -Destination $runtime
        }
        $redistributable = Get-ChildItem "${env:ProgramFiles(x86)}\Microsoft Visual Studio\*\*\VC\Redist\MSVC\*\$architecture\Microsoft.VC*.CRT" -ErrorAction SilentlyContinue |
            Sort-Object FullName | Select-Object -Last 1
        if ($redistributable) {
            Get-ChildItem (Join-Path $redistributable.FullName "*.dll") | Where-Object { -not (Test-Path (Join-Path $runtime $_.Name)) } |
                Copy-Item -Destination $runtime
        }
        Copy-Item (Join-Path $scratch "$triple\release\EaselCore.dll") $engine

        # Only the runtime DLLs EaselCore.dll loads, directly or through each other.
        $pending = [Collections.Generic.Queue[string]]::new()
        $pending.Enqueue((Join-Path $engine "EaselCore.dll"))
        while ($pending.Count -gt 0) {
            foreach ($name in Get-DllImports $pending.Dequeue()) {
                $source = Join-Path $runtime $name
                if ((Test-Path $source) -and -not (Test-Path (Join-Path $engine $name))) {
                    Copy-Item $source $engine
                    $pending.Enqueue((Join-Path $engine $name))
                }
            }
        }
        Remove-Item -Recurse -Force $runtime
    }

    Write-Host "Building the app for $architecture..."
    Invoke-Checked "dotnet" @(
        "publish", (Join-Path $windows "Easel\Easel.csproj"), "-c", $Configuration, "-r", "win-$architecture",
        "-p:Platform=$platform", "-o", (Join-Path $build "Easel-$architecture"), "-nologo", "-v", "q"
    )
}
Write-Host "Built Easel into $build"
