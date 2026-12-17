param([switch]$NoAot, [switch]$Replace)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$versionFile = Join-Path $root 'branding/Version.xcconfig'
$configuration = Get-Content -LiteralPath $versionFile -Raw
if ($configuration -notmatch '(?m)^MARKETING_VERSION[ \t]*=[ \t]*(\d+\.\d+\.\d+)[ \t]*\r?$') {
    throw "Set MARKETING_VERSION to x.y.z in $versionFile before packaging."
}
$version = $Matches[1]
$name = "MarkiNotes-$version-Windows-x64"
$setup = "$name-Setup.exe"
$zip = "$name.zip"
$artifacts = @($setup, "$setup.sha256", $zip, "$zip.sha256")
$releases = Join-Path $root 'releases'
foreach ($file in $artifacts) {
    if (!$Replace -and (Test-Path -LiteralPath (Join-Path $releases $file))) {
        throw "Release artifact already exists: releases/$file. Use -Replace to rebuild it."
    }
}

$compiler = (Get-Command ISCC.exe -ErrorAction SilentlyContinue).Source
if (!$compiler) {
    $compiler = @(
        "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
        "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
        "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}
if (!$compiler) { throw 'Install Inno Setup 6: winget install --id JRSoftware.InnoSetup --exact' }

$work = Join-Path $root ('build/release-win-' + [guid]::NewGuid().ToString('N'))
$payload = Join-Path $work "MarkiNotes-$version"
$backup = Join-Path $work 'previous'
$moved = @()
$backedUp = @()
$keepBackup = $false
try {
    New-Item -ItemType Directory -Path $payload -Force | Out-Null
    $publishOptions = if ($NoAot) { @('-p:PublishAot=false') } else {
        @('-p:PublishAot=true', '-p:IlcTreatWarningsAsErrors=true', '-p:TrimmerSingleWarn=false')
    }
    & dotnet publish (Join-Path $root 'windows/MarkiNotes/MarkiNotes.csproj') -c Release -r win-x64 -o $payload `
        '-p:SatelliteResourceLanguages=en' '-p:DebugType=None' '-p:DebugSymbols=false' `
        '-p:WarningsAsErrors=NU1903%3BNU1904' @publishOptions
    if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed (exit $LASTEXITCODE)." }
    Get-ChildItem -LiteralPath $payload -Recurse -File -Filter '*.pdb' | Remove-Item

    foreach ($file in @('MarkiNotes.exe', 'MarkiNotes.pri', 'editor/index.html', 'editor/mermaid.min.js',
            'terminal/index.html', 'terminal/xterm.js', 'Assets/MarkiNotes.ico')) {
        if (!(Test-Path -LiteralPath (Join-Path $payload $file) -PathType Leaf)) {
            throw "Missing publish file: $file"
        }
    }

    $exe = Join-Path $payload 'MarkiNotes.exe'
    $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe)
    if (($info.ProductVersion -split '\+', 2)[0] -ne $version) {
        throw "Expected product version $version; found $($info.ProductVersion)."
    }
    $pe = [IO.BinaryReader]::new([IO.File]::OpenRead($exe))
    try {
        $pe.BaseStream.Position = 0x3c
        $pe.BaseStream.Position = $pe.ReadInt32()
        if ($pe.ReadUInt32() -ne 0x4550 -or $pe.ReadUInt16() -ne 0x8664) {
            throw 'MarkiNotes.exe is not an x64 PE executable.'
        }
    } finally { $pe.Dispose() }

    & $compiler /Qp "/DReleaseVersion=$version" "/DPayload=$payload" "/DReleaseOutput=$work" `
        (Join-Path $root 'windows/installer/MarkiNotes.iss')
    if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed (exit $LASTEXITCODE)." }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory($payload, (Join-Path $work $zip), 'Optimal', $true)
    foreach ($file in @($setup, $zip)) {
        $hash = (Get-FileHash -LiteralPath (Join-Path $work $file) -Algorithm SHA256).Hash.ToLowerInvariant()
        [IO.File]::WriteAllText((Join-Path $work "$file.sha256"), "$hash  $file`n", [Text.Encoding]::ASCII)
    }

    [IO.Directory]::CreateDirectory($releases) | Out-Null
    foreach ($file in $artifacts) {
        $destination = Join-Path $releases $file
        if ($Replace -and (Test-Path -LiteralPath $destination -PathType Leaf)) {
            [IO.Directory]::CreateDirectory($backup) | Out-Null
            [IO.File]::Move($destination, (Join-Path $backup $file))
            $backedUp += $file
        }
        [IO.File]::Move((Join-Path $work $file), $destination)
        $moved += $destination
    }
} catch {
    try {
        foreach ($file in $moved) { [IO.File]::Delete($file) }
        foreach ($file in $backedUp) { [IO.File]::Move((Join-Path $backup $file), (Join-Path $releases $file)) }
    } catch {
        $keepBackup = $true
        throw "Could not restore the previous release. Recovery files are in $work. $_"
    }
    throw
} finally {
    if (!$keepBackup -and (Test-Path -LiteralPath $work)) { Remove-Item -LiteralPath $work -Recurse -Force }
}
Write-Output "Created releases/$setup and releases/$zip with SHA-256 checksums."
