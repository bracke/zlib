$ErrorActionPreference = 'Stop'
$tool = (Resolve-Path 'tools/bin/codec_interop_check.exe').Path
$dir = Join-Path ([System.IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $dir | Out-Null
Push-Location $dir
try {
    Set-Content -Path file -Value data
    cmd.exe /c mklink pointer file
    if ($LASTEXITCODE) { throw 'Cannot create test link' }
    $stamp = (Get-Item -LiteralPath pointer).LastWriteTimeUtc
    foreach ($fmt in 'zip','7z') {
        & $tool "--write-$fmt" pointer "links.$fmt" pointer
        if ($LASTEXITCODE) { throw "Cannot create $fmt" }
        foreach ($reader in 'image','directory') {
            $out = "$fmt-$reader"
            & $tool "--$reader" "links.$fmt" $out
            if ($LASTEXITCODE) { throw "Cannot extract $fmt with $reader" }
            $link = Get-Item -LiteralPath "$out/pointer" -Force
            if ($link.LinkType -ne 'SymbolicLink' -or $link.LinkTarget -ne 'file') {
                throw "Link target mismatch for $fmt with $reader"
            }
            if ($link.LastWriteTimeUtc -ne $stamp) { throw "Link time mismatch for $fmt" }
        }
        & $tool "--write-$fmt" file "file.$fmt" sub/file
        if ($LASTEXITCODE) { throw "Cannot create $fmt directory fixture" }
        New-Item -ItemType Directory -Path "outside-$fmt" | Out-Null
        New-Item -ItemType Junction -Path "$fmt-image/sub" -Target "$dir/outside-$fmt" | Out-Null
        & $tool --directory "file.$fmt" "$fmt-image" 2>$null
        if (-not $LASTEXITCODE -or (Test-Path "outside-$fmt/file")) { throw "Followed junction for $fmt" }
    }
    Write-Output 'Archive attribute checks passed'
    $global:LASTEXITCODE = 0
} finally {
    Pop-Location
    Remove-Item -Recurse -Force -LiteralPath $dir
}
