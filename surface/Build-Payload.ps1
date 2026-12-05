#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet("Debug", "Release")][string]$Configuration = "Debug",
    [string]$WinUISurfaceWasdkVersion = "2.2.0"
)
$ErrorActionPreference = "Stop"
# This script owns only these generated children, never a user cache or caller source.
$work = & "$PSScriptRoot\Get-PayloadWorkDir.ps1"
$sdk = Join-Path $PSScriptRoot "obj\HostSDK"
function Assert-File([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Required shared input/output missing: $Path" }
}
function Copy-SourceTree([string]$Source, [string]$Destination) {
    & robocopy $Source $Destination /E /XD bin obj .vs .git Properties `
        /XF .gitignore *.bak *.user *.log *.vsix /NFL /NDL /NJH /NJS /NP /R:1 /W:1 | Out-Host
    if ($LASTEXITCODE -ge 8) { throw "Source staging failed: $Source (robocopy $LASTEXITCODE)" }
}
foreach ($file in @("Surface\Surface.csproj", "Surface\App.cs", "PreviewHost\PreviewHost.csproj",
    "PreviewHost\Package.appxmanifest", "SurfaceProvisioner\SurfaceProvisioner.csproj",
    "SurfaceProvisioner\HostBuilder.cs", "Shared\HostPayload.cs", "LICENSE.winui-vsc.txt")) {
    Assert-File "$PSScriptRoot\$file"
}
Get-Command dotnet -ErrorAction Stop | Out-Null
# A second packaging client must not concurrently delete this build's staging.
$lockPath = Join-Path $PSScriptRoot "obj\payload.lock"
New-Item -ItemType Directory -Force (Split-Path $lockPath) | Out-Null
$lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
try {
    foreach ($dir in @($work, $sdk)) {
        if (Test-Path $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
        New-Item -ItemType Directory -Force $dir | Out-Null
    }
    Copy-SourceTree "$PSScriptRoot\Surface" "$work\Surface"
    Copy-SourceTree "$PSScriptRoot\SurfaceProvisioner" "$work\SurfaceProvisioner"
    Copy-SourceTree "$PSScriptRoot\Shared" "$work\Shared"
    Copy-SourceTree "$PSScriptRoot\PreviewHost" "$work\PreviewHost"
    # One bundled surface per supported architecture: an x64 surface on an ARM64 machine runs under
    # emulation (slow) and cannot load the user's ARM64 build, so ARM64 gets its own native copy.
    $rawDirs = @{}
    foreach ($arch in @(@{ Platform = "x64"; Rid = "win-x64" }, @{ Platform = "ARM64"; Rid = "win-arm64" })) {
        & dotnet build "$work\Surface\Surface.csproj" -c $Configuration "-p:Platform=$($arch.Platform)" `
            "-p:RuntimeIdentifier=$($arch.Rid)" "-p:WinUISurfaceWasdkVersion=$WinUISurfaceWasdkVersion" --nologo -v minimal | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "Surface $($arch.Platform) build failed (exit $LASTEXITCODE)." }
        $raw = "$work\Surface\bin\$($arch.Platform)\$Configuration\net10.0-windows10.0.26100.0\$($arch.Rid)"
        foreach ($file in @("Surface.exe", "Surface.dll", "Surface.deps.json", "Surface.runtimeconfig.json",
            "Surface.pri", "Microsoft.WinUI.dll")) { Assert-File "$raw\$file" }
        # Bake PreviewHost's merged PRI (baseline Toolkit templates) in as Surface.pri: the same swap a
        # matched host does at startup via --user-pri, so bundled-version projects get Toolkit templates.
        & dotnet build "$work\PreviewHost\PreviewHost.csproj" -c $Configuration "-p:Platform=$($arch.Platform)" `
            "-p:RuntimeIdentifier=$($arch.Rid)" "-p:WinUISurfaceWasdkVersion=$WinUISurfaceWasdkVersion" --nologo -v minimal | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "PreviewHost $($arch.Platform) build failed (exit $LASTEXITCODE)." }
        $mergedPri = "$work\PreviewHost\bin\$($arch.Platform)\$Configuration\net10.0-windows10.0.26100.0\$($arch.Rid)\resources.pri"
        Assert-File $mergedPri
        Copy-Item -LiteralPath $mergedPri "$raw\Surface.pri" -Force
        if ($arch.Platform -eq "x64") {
            # The resolved (transitive) PRI packages baked in above; VS asks for a matched host only beyond these.
            $assets = Get-Content "$work\PreviewHost\obj\project.assets.json" -Raw | ConvertFrom-Json
            $baselinePackages = @($assets.libraries.PSObject.Properties | Where-Object {
                    $_.Value.type -eq "package" -and $_.Name -notmatch '^Microsoft\.WindowsAppSDK' -and
                    @($_.Value.files | Where-Object { $_ -like "*.pri" }).Count -gt 0 } | ForEach-Object { $_.Name } | Sort-Object)
            if ($baselinePackages.Count -eq 0) { throw "PreviewHost resolved no PRI-bearing template packages." }
        }
        Set-Content "$raw\Surface.wasdk.version" $WinUISurfaceWasdkVersion -NoNewline -Encoding ASCII
        $rawDirs[$arch.Platform] = $raw
    }
    # Installed SDK layout is deliberately backward compatible, NOT source ownership.
    Copy-SourceTree "$PSScriptRoot\Surface" "$sdk\surface\Surface"
    Copy-SourceTree "$PSScriptRoot\PreviewHost" "$sdk\PreviewHost"
    Copy-Item "$PSScriptRoot\LICENSE.winui-vsc.txt" "$sdk\LICENSE.winui-vsc.txt"
    Set-Content "$sdk\template-baseline.txt" ($baselinePackages -join "`n") -NoNewline -Encoding ASCII
    & dotnet build "$work\SurfaceProvisioner\SurfaceProvisioner.csproj" -c $Configuration `
        -o "$sdk\SurfaceProvisioner" --nologo -v minimal | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "SurfaceProvisioner build failed (exit $LASTEXITCODE)." }
    foreach ($file in @("SurfaceProvisioner.exe", "SurfaceProvisioner.dll",
        "SurfaceProvisioner.runtimeconfig.json", "SurfaceProvisioner.deps.json")) {
        Assert-File "$sdk\SurfaceProvisioner\$file"
    }
    # The DLL must load in an ARM64 dotnet as well as an x64 one (OpenDevelop runs it with "dotnet exec"): an IL-only
    # AnyCPU assembly is a PE32 image whose machine is I386 and whose CLR header has ILONLY without 32BITREQUIRED.
    # Plain byte parsing, so Windows PowerShell 5.1 can run it too (no System.Reflection.PortableExecutable there).
    $bytes = [IO.File]::ReadAllBytes("$sdk\SurfaceProvisioner\SurfaceProvisioner.dll")
    $pe = [BitConverter]::ToInt32($bytes, 0x3C)
    $machine = [BitConverter]::ToUInt16($bytes, $pe + 4)
    $optional = $pe + 24
    $magic = [BitConverter]::ToUInt16($bytes, $optional)
    # Data directory 14 (the CLR header) follows the 96-byte PE32 optional header fields.
    $clrRva = [BitConverter]::ToUInt32($bytes, $optional + 96 + 14 * 8)
    $sections = $optional + [BitConverter]::ToUInt16($bytes, $pe + 20)
    $flags = $null
    for ($i = 0; $i -lt [BitConverter]::ToUInt16($bytes, $pe + 6); $i++) {
        $section = $sections + 40 * $i
        $va = [BitConverter]::ToUInt32($bytes, $section + 12)
        $size = [BitConverter]::ToUInt32($bytes, $section + 8)
        if ($clrRva -ge $va -and $clrRva -lt $va + $size) {
            $flags = [BitConverter]::ToUInt32($bytes, [BitConverter]::ToUInt32($bytes, $section + 20) + $clrRva - $va + 16)
        }
    }
    # 0x14C = I386, 0x10B = PE32; CLR flag 1 = ILONLY, 2 = 32BITREQUIRED.
    if ($machine -ne 0x14C -or $magic -ne 0x10B -or $null -eq $flags -or -not ($flags -band 1) -or ($flags -band 2)) {
        throw ("SurfaceProvisioner.dll is not AnyCPU (machine 0x{0:X}, magic 0x{1:X}, CLR flags {2}); an ARM64 dotnet cannot load it." -f $machine, $magic, $flags)
    }
    # Every source/asset and the provisioner implementation affect this distribution identity.
    # Explicit source tree enumeration avoids compiled MVID/build timestamp fingerprints.
    $lines = foreach ($name in @("Surface", "PreviewHost", "SurfaceProvisioner", "Shared")) {
        Get-ChildItem "$PSScriptRoot\$name" -Recurse -File |
            Where-Object { $_.FullName.Substring($PSScriptRoot.Length) -notmatch '\\(bin|obj|Properties)\\' } |
            ForEach-Object { "$($_.FullName.Substring($PSScriptRoot.Length))=$((Get-FileHash $_.FullName -Algorithm SHA256).Hash)" }
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $stamp = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(
            (($lines | Sort-Object) -join "`n")))).Replace('-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
    Set-Content "$sdk\engine.stamp" $stamp -NoNewline -Encoding ASCII
    [pscustomobject]@{ SurfaceOutDir = $rawDirs["x64"]; SurfaceArm64OutDir = $rawDirs["ARM64"]
        HostSdkStageDir = $sdk; EngineStamp = $stamp }
} finally { $lock.Dispose() }
