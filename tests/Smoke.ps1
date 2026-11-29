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
    Write-Host 'PASS: parser, scan, ZIP, JSONL, manifest and SHA256' -ForegroundColor Green
}finally{Remove-Item -LiteralPath $out -Recurse -Force -ErrorAction SilentlyContinue}
