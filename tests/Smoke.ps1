#requires -Version 5.1
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$tokens=$null;$errors=$null
[void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'Scan.ps1'),[ref]$tokens,[ref]$errors)
if($errors.Count){throw ($errors | Out-String)}
$out=Join-Path ([IO.Path]::GetTempPath()) ('WinPulse_test_'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $out | Out-Null
try {
    & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Scan.ps1') -Samples 2 -IntervalSeconds 1 -EventDays 1 -OutputDirectory $out
    if($LASTEXITCODE -ne 0){throw 'Scanner exit code not zero'}
    $z=@(Get-ChildItem -LiteralPath $out -Filter 'WinPulse_Report_*.zip')
    if($z.Count -ne 1){throw 'Expected exactly one ZIP'}
    if(@(Get-ChildItem -LiteralPath $out -Force).Count -ne 1){throw 'Staging files remain'}
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $extract=Join-Path $out 'unpacked'
    [IO.Compression.ZipFile]::ExtractToDirectory($z[0].FullName,$extract)
    $m=Get-Content -LiteralPath (Join-Path $extract 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $r=Get-Content -LiteralPath (Join-Path $extract 'WinPulse_AI_Report.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    if($m.scan_id -ne $r.scan_id -or $r.schema_version -ne '1.0.0'){throw 'Manifest/report mismatch'}
    if(@($r.performance_samples).Count -ne 2){throw 'Expected 2 samples'}
    if(-not $r.modules.os -or -not $r.modules.logical_disks -or -not $r.modules.performance){throw 'Missing modules'}
    if($r.modules.os.status -ne 'success' -or $r.modules.logical_disks.status -ne 'success'){throw 'Core Windows collectors failed'}
    if(-not @($r.performance_samples | Where-Object {$null -ne $_.cpu -and $null -ne $_.memory}).Count){throw 'No usable CPU/memory telemetry'}
    $lines=@(Get-Content -LiteralPath (Join-Path $extract 'telemetry/performance.jsonl') -Encoding UTF8)
    if($lines.Count -ne 2){throw 'JSONL length mismatch'}
    foreach($line in $lines){[void]($line | ConvertFrom-Json)}
    foreach($file in $m.files){
        $path=Join-Path $extract $file.path
        if((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $file.sha256){throw "Hash mismatch: $($file.path)"}
        if((Get-Item -LiteralPath $path).Length -ne $file.bytes){throw "Size mismatch: $($file.path)"}
    }
    # Regression: launch without OutputDirectory from a different working directory.
    # Build Unicode characters programmatically for Windows PowerShell 5.1 source encoding.
    $unicode = -join ([char[]]@(0x0422,0x0435,0x0441,0x0442))
    $portable = Join-Path $out ('WinPulse '+$unicode+' [portable]')
    [void][IO.Directory]::CreateDirectory($portable)
    foreach($file in @('Scan.ps1','AI_CONTEXT.md','RunScan.bat')){
        Copy-Item -LiteralPath (Join-Path $root $file) -Destination (Join-Path $portable $file)
    }
    Push-Location -LiteralPath $out
    try {
        & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File (Join-Path $portable 'Scan.ps1') -Samples 2 -IntervalSeconds 1 -EventDays 1
        if($LASTEXITCODE -ne 0){throw 'Default-output portable regression failed'}
    } finally { Pop-Location }
    $portableZip=@(Get-ChildItem -LiteralPath $portable -Filter 'WinPulse_Report_*.zip')
    if($portableZip.Count -ne 1){throw 'Default report must be beside the script'}
    if(@(Get-ChildItem -LiteralPath $portable -Force).Count -ne 4){throw 'Unexpected portable staging files'}
    if(@(Get-ChildItem -LiteralPath $out -Filter 'WinPulse_Report_*.zip').Count -ne 1){throw 'Report leaked into working directory'}
    $archive=[IO.Compression.ZipFile]::OpenRead($portableZip[0].FullName)
    try {
        if(-not $archive.GetEntry('manifest.json') -or -not $archive.GetEntry('AI_CONTEXT.md')){throw 'Default report is incomplete'}
    } finally { $archive.Dispose() }
    Write-Host 'PASS: parser, scan, ZIP, JSONL, manifest, SHA256 and portable default path' -ForegroundColor Green
}finally{Remove-Item -LiteralPath $out -Recurse -Force -ErrorAction SilentlyContinue}
