#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateRange(2,120)][int]$Samples = 12,
    [ValidateRange(1,60)][int]$IntervalSeconds = 5,
    [ValidateRange(1,30)][int]$EventDays = 7,
    [string]$OutputDirectory
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$version = '0.1.1'
$schema = '1.0.0'
$started = [DateTime]::UtcNow
$scanId = [guid]::NewGuid().ToString('N')
$modules = [ordered]@{}
$findings = New-Object 'System.Collections.Generic.List[object]'
$telemetry = New-Object 'System.Collections.Generic.List[object]'
$encoding = New-Object System.Text.UTF8Encoding($false)
function Stamp { [DateTime]::UtcNow.ToString('o') }
function Say([string]$Message,[string]$Color='Cyan') {
    Write-Host ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'),$Message) -ForegroundColor $Color
}
function Label($Value) {
    if ($null -eq $Value) { return $null }
    $s = [string]$Value
    if ($env:USERNAME -and $env:USERNAME.Length -ge 3) {
        $s = $s -replace [regex]::Escape($env:USERNAME),'[user]'
    }
    $s = $s -replace '(?i)[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}','[email]'
    $s = $s -replace '(?i)\b[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b','[id]'
    $s = $s -replace '[\x00-\x1f\x7f]',' '
    if ($s.Length -gt 160) { $s = $s.Substring(0,160) }
    return $s
}
function Num($Value) {
    if ($null -eq $Value) { return $null }
    return [double]$Value
}
function MiB($Bytes) {
    if ($null -eq $Bytes) { return $null }
    [math]::Round([double]$Bytes / 1MB,1)
}
function GiB($Bytes) {
    if ($null -eq $Bytes) { return $null }
    [math]::Round([double]$Bytes / 1GB,2)
}
function DateUtc($Value) {
    if ($null -eq $Value) { return $null }
    try { ([datetime]$Value).ToUniversalTime().ToString('o') } catch { return $null }
}
function Cim([string]$Class,[string]$Namespace='root/cimv2',[string]$Filter='') {
    $p = @{ClassName=$Class;Namespace=$Namespace;OperationTimeoutSec=10;ErrorAction='Stop'}
    if ($Filter) { $p.Filter=$Filter }
    Get-CimInstance @p
}
function Collect([string]$Name,[scriptblock]$Body) {
    Say ('SCAN  ' + $Name)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $rows = New-Object 'System.Collections.Generic.List[object]'
    $status='success'; $errors=@()
    try {
        & $Body | ForEach-Object { if ($null -ne $_) { $rows.Add($_) } }
        if ($rows.Count -eq 0) { $status='no_data' }
        elseif ($Name -eq 'storage_reliability') {
            $failed = @($rows.ToArray() | Where-Object status -eq 'unavailable').Count
            if ($failed -eq $rows.Count) { $status='unavailable' }
            elseif ($failed -gt 0) { $status='partial' }
        }
    } catch {
        $status = if ($rows.Count) {'partial'} else {'unavailable'}
        $errors = @(@{type=$_.Exception.GetType().Name;category=[string]$_.CategoryInfo.Category})
    }
    $modules[$Name]=[ordered]@{
        status=$status; collected_at_utc=(Stamp); duration_ms=$sw.ElapsedMilliseconds;
        data=@($rows.ToArray()); collection_errors=$errors
    }
    $color=if($status -eq 'success'){'Green'}else{'Yellow'}
    Say ('{0,-11} {1} ({2} records, {3} ms)' -f $status.ToUpperInvariant(),$Name,$rows.Count,$sw.ElapsedMilliseconds) $color
}
function WriteJson([string]$Path,$Object) {
    $json = ConvertTo-Json -InputObject $Object -Depth 16
    [IO.File]::WriteAllText($Path,$json,$encoding)
}
function Finding([string]$Id,[string]$Severity,[string]$Confidence,[string]$Message,[string]$Evidence,$Value) {
    $findings.Add([ordered]@{id=$Id;severity=$Severity;confidence=$Confidence;message=$Message;evidence_ref=$Evidence;observed=$Value})
}
function Percent($Part,$Total) {
    if ($null -eq $Part -or $null -eq $Total -or [double]$Total -le 0) { return $null }
    [math]::Round(100.0 * [double]$Part / [double]$Total,1)
}
function Monitor {
    for($i=0;$i -lt $Samples;$i++) {
        $sw=[Diagnostics.Stopwatch]::StartNew()
        $row=[ordered]@{sample=$i+1;timestamp_utc=(Stamp);cpu=$null;memory=$null;disks=@();processes=@();errors=@()}
        try {
            $p=Cim 'Win32_PerfFormattedData_PerfOS_Processor' 'root/cimv2' "Name='_Total'"
            if($p){$row.cpu=@{busy_pct=(Num $p.PercentProcessorTime);privileged_pct=(Num $p.PercentPrivilegedTime)}}
            else{$row.errors+=@{source='cpu';type='NoData'}}
        } catch {$row.errors+=@{source='cpu';type=$_.Exception.GetType().Name}}
        try {
            $m=Cim 'Win32_PerfFormattedData_PerfOS_Memory'
            if($m){$row.memory=@{available_mib=(Num $m.AvailableMBytes);commit_pct=(Num $m.PercentCommittedBytesInUse);pages_input_per_sec=(Num $m.PagesInputPersec);pages_output_per_sec=(Num $m.PagesOutputPersec)}}
            else{$row.errors+=@{source='memory';type='NoData'}}
        } catch {$row.errors+=@{source='memory';type=$_.Exception.GetType().Name}}
        try {
            $d=@(Cim 'Win32_PerfFormattedData_PerfDisk_PhysicalDisk' | Where-Object Name -ne '_Total')
            $row.disks=@($d | ForEach-Object {
                @{name=(Label $_.Name);busy_pct=(Num $_.PercentDiskTime);queue=(Num $_.CurrentDiskQueueLength);read_bytes_sec=(Num $_.DiskReadBytesPersec);write_bytes_sec=(Num $_.DiskWriteBytesPersec)}
            })
            if(-not $d.Count){$row.errors+=@{source='disks';type='NoData'}}
        } catch {$row.errors+=@{source='disks';type=$_.Exception.GetType().Name}}
        try {
            $p=@(Cim 'Win32_PerfFormattedData_PerfProc_Process' | Where-Object {$_.IDProcess -gt 0 -and $_.Name -ne '_Total'})
            $top=@($p | Sort-Object PercentProcessorTime -Descending | Select-Object -First 12)
            $top+=@($p | Sort-Object WorkingSetPrivate -Descending | Select-Object -First 12)
            $top+=@($p | Sort-Object IODataBytesPersec -Descending | Select-Object -First 8)
            $row.processes=@($top | Sort-Object IDProcess -Unique | ForEach-Object {
                @{name=(Label $_.Name);pid=$_.IDProcess;cpu_pct_machine=[math]::Round([double]$_.PercentProcessorTime / [Environment]::ProcessorCount,1);private_working_set_mib=(MiB $_.WorkingSetPrivate);io_bytes_sec=(Num $_.IODataBytesPersec)}
            })
            if(-not $p.Count){$row.errors+=@{source='processes';type='NoData'}}
        } catch {$row.errors+=@{source='processes';type=$_.Exception.GetType().Name}}
        $row['collection_duration_ms']=$sw.ElapsedMilliseconds
        $telemetry.Add($row)
        $cpu=if($row.cpu){'{0}%' -f $row.cpu.busy_pct}else{'N/A'}
        $ram=if($row.memory){'{0} MiB free' -f $row.memory.available_mib}else{'N/A'}
        Say ('LIVE {0}/{1} | CPU {2} | RAM {3} | disks {4} | errors {5}' -f ($i+1),$Samples,$cpu,$ram,$row.disks.Count,$row.errors.Count) 'DarkCyan'
        if($i -lt ($Samples-1)){
            $delay=[math]::Max(0,($IntervalSeconds*1000)-$sw.ElapsedMilliseconds)
            if($delay -gt 0){Start-Sleep -Milliseconds ([int]$delay)}
        }
    }
}
function Events([string]$Log) {
    $filter=@{LogName=$Log;StartTime=(Get-Date).AddDays(-$EventDays);Level=@(1,2,3)}
    try { $ev=@(Get-WinEvent -FilterHashtable $filter -MaxEvents 2000 -ErrorAction Stop) }
    catch {
        if($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*'){ return @{window_days=$EventDays;sample_count=0;limit=2000;possibly_truncated=$false;groups=@();recent=@()} }
        throw
    }
    $groups=@($ev | Group-Object ProviderName,Id,Level | Sort-Object Count -Descending | Select-Object -First 100 | ForEach-Object {
        $first=$_.Group[0]
        @{provider=(Label $first.ProviderName);event_id=$first.Id;level=$first.Level;count=$_.Count;latest_utc=(DateUtc $first.TimeCreated)}
    })
    @{window_days=$EventDays;sample_count=$ev.Count;limit=2000;possibly_truncated=($ev.Count -eq 2000);groups=$groups;recent=@($ev | Select-Object -First 150 | ForEach-Object {@{provider=(Label $_.ProviderName);event_id=$_.Id;level=$_.Level;timestamp_utc=(DateUtc $_.TimeCreated)}})}
}
function Software {
    $roots=@('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*','HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*')
    foreach($root in $roots){
        if(Test-Path ($root.TrimEnd('*'))){
            Get-ItemProperty -Path $root -ErrorAction Stop | Where-Object DisplayName | ForEach-Object {
                @{name=(Label $_.DisplayName);version=(Label $_.DisplayVersion);publisher=(Label $_.Publisher);estimated_kib=(Num $_.EstimatedSize)}
            }
        }
    }
}
try { Clear-Host } catch { }
Write-Host @'
 __      __ _       ____        _          
 \ \    / /(_)     |  _ \ _   _| |___  ___ 
  \ \/\/ / | | _ _ |  _/| | | | / __|/ _ \
   \_/\_/  |_|_|||_|_|   \__,_|_\___|\___/
     W I N D O W S   D I A G N O S T I C S
     [ LOCAL ] [ READ-ONLY ] [ AI EXPORT ]
'@ -ForegroundColor Cyan
$isAdmin=([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
Say "WinPulse $version | PowerShell $($PSVersionTable.PSVersion) | Elevated: $isAdmin"
Say 'No network requests, repairs, installs, or raw event messages.'
Say 'Reports include software and process names. Review before sharing.' 'Yellow'
if(-not $isAdmin){Say 'Standard user mode: some storage, security and log checks may be unavailable.' 'Yellow'}
$stage=$null; $tempZip=$null
try {
    # Resolve the actual script file at runtime, not in the parameter default.
    $scriptFile = Get-Item -LiteralPath $PSCommandPath -ErrorAction Stop
    $scriptDirectory = $scriptFile.Directory.FullName
    if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
        $OutputDirectory = $scriptDirectory
    }
    $target = Get-Item -LiteralPath $OutputDirectory -ErrorAction Stop
    if ($target -isnot [IO.DirectoryInfo]) {
        throw 'Output directory must be an existing filesystem directory.'
    }
    $out = $target.FullName
    Say 'Output directory resolved. Preparing report.' 'DarkCyan'
    $base='WinPulse_Report_{0}_{1}' -f $started.ToString('yyyyMMdd_HHmmss'),$scanId.Substring(0,8)
    $stage=Join-Path $out ('.WinPulse_'+$scanId)
    $zip=Join-Path $out ($base+'.zip')
    $tempZip=Join-Path $out ($base+'.partial.zip')
    [void][IO.Directory]::CreateDirectory($stage)
    Collect 'os' {
        Cim 'Win32_OperatingSystem' | ForEach-Object {
            @{caption=(Label $_.Caption);version=$_.Version;build=$_.BuildNumber;architecture=$_.OSArchitecture;last_boot_utc=(DateUtc $_.LastBootUpTime);total_memory_mib=[math]::Round($_.TotalVisibleMemorySize/1024,1);free_memory_mib=[math]::Round($_.FreePhysicalMemory/1024,1);system_drive=$_.SystemDrive}
        }
    }
    Collect 'computer' { Cim 'Win32_ComputerSystem' | ForEach-Object {@{manufacturer=(Label $_.Manufacturer);model=(Label $_.Model);logical_processors=$_.NumberOfLogicalProcessors;memory_gib=(GiB $_.TotalPhysicalMemory)}} }
    Collect 'cpu' { Cim 'Win32_Processor' | ForEach-Object {@{name=(Label $_.Name);cores=$_.NumberOfCores;threads=$_.NumberOfLogicalProcessors;current_mhz=$_.CurrentClockSpeed;max_mhz=$_.MaxClockSpeed;load_pct=$_.LoadPercentage}} }
    Collect 'memory' { Cim 'Win32_PhysicalMemory' | ForEach-Object {@{capacity_gib=(GiB $_.Capacity);speed_mhz=$_.Speed;configured_speed_mhz=$_.ConfiguredClockSpeed;manufacturer=(Label $_.Manufacturer)}} }
    Collect 'gpu' { Cim 'Win32_VideoController' | ForEach-Object {@{name=(Label $_.Name);adapter_ram_mib=(MiB $_.AdapterRAM);driver_version=$_.DriverVersion;driver_date_utc=(DateUtc $_.DriverDate);device_status=$_.Status;problem_code=$_.ConfigManagerErrorCode}} }
    Collect 'logical_disks' { Cim 'Win32_LogicalDisk' 'root/cimv2' 'DriveType=3' | ForEach-Object {@{drive=$_.DeviceID;filesystem=$_.FileSystem;size_gib=(GiB $_.Size);free_gib=(GiB $_.FreeSpace);free_pct=(Percent $_.FreeSpace $_.Size)}} }
    Collect 'disk_mapping' {
        foreach($disk in (Cim 'Win32_DiskDrive')){
            $parts=@(Get-CimAssociatedInstance -InputObject $disk -Association Win32_DiskDriveToDiskPartition -OperationTimeoutSec 10)
            foreach($part in $parts){
                $volumes=@(Get-CimAssociatedInstance -InputObject $part -Association Win32_LogicalDiskToPartition -OperationTimeoutSec 10)
                foreach($vol in $volumes){@{disk_index=$disk.Index;drive=$vol.DeviceID;partition_index=$part.Index}}
            }
        }
    }
    Collect 'physical_disks' { Cim 'Win32_DiskDrive' | ForEach-Object {@{index=$_.Index;model=(Label $_.Model);size_gib=(GiB $_.Size);interface=$_.InterfaceType;status=$_.Status;firmware=(Label $_.FirmwareRevision)}} }
    Collect 'storage_health' {
        Get-PhysicalDisk -ErrorAction Stop | ForEach-Object {
            @{device_id=(Label $_.DeviceId);model=(Label $_.FriendlyName);media_type=[string]$_.MediaType;bus=[string]$_.BusType;health=[string]$_.HealthStatus;operational_status=@($_.OperationalStatus | ForEach-Object {[string]$_});size_gib=(GiB $_.Size)}
        }
    }
    Collect 'storage_reliability' {
        $disks=@(Get-PhysicalDisk -ErrorAction Stop)
        foreach($disk in $disks){
            try {
                $c=Get-StorageReliabilityCounter -PhysicalDisk $disk -ErrorAction Stop
                if(-not $c){throw 'No data'}
                @{device_id=(Label $disk.DeviceId);model=(Label $disk.FriendlyName);status='success';temperature_c=(Num $c.Temperature);wear_pct=(Num $c.Wear);power_on_hours=(Num $c.PowerOnHours);read_errors_total=(Num $c.ReadErrorsTotal);read_errors_uncorrected=(Num $c.ReadErrorsUncorrected);write_errors_total=(Num $c.WriteErrorsTotal);write_errors_uncorrected=(Num $c.WriteErrorsUncorrected)}
            }catch{@{device_id=(Label $disk.DeviceId);model=(Label $disk.FriendlyName);status='unavailable';error_type=$_.Exception.GetType().Name}}
        }
    }
    Collect 'smart_prediction' {
        # Legacy WMI does not reliably expose all SATA/NVMe devices. Do not infer health from absent records.
        Cim 'MSStorageDriver_FailurePredictStatus' 'root/wmi' | ForEach-Object {@{predict_failure=$_.PredictFailure;reason=$_.Reason}}
    }
    Collect 'thermal_zones' {
        Cim 'MSAcpi_ThermalZoneTemperature' 'root/wmi' | ForEach-Object {
            @{source='ACPI thermal zone, not guaranteed CPU/GPU';temperature_c=if($_.CurrentTemperature -gt 0){[math]::Round($_.CurrentTemperature/10-273.15,1)}else{$null}}
        }
    }
    Collect 'pagefile' { Cim 'Win32_PageFileUsage' | ForEach-Object {@{drive=if($_.Name -match '^[A-Za-z]:'){$_.Name.Substring(0,2)}else{$null};allocated_mib=$_.AllocatedBaseSize;current_mib=$_.CurrentUsage;peak_mib=$_.PeakUsage}} }
    Collect 'startup' { Cim 'Win32_StartupCommand' | ForEach-Object {@{name=(Label $_.Name);location_type=if($_.Location -match 'Startup'){'startup_folder'}else{'registry_or_other'}}} }
    Collect 'services' { Cim 'Win32_Service' | ForEach-Object {@{name=(Label $_.Name);display_name=(Label $_.DisplayName);state=$_.State;start_mode=$_.StartMode;exit_code=$_.ExitCode;pid=$_.ProcessId}} }
    Collect 'scheduled_tasks' { Get-ScheduledTask -ErrorAction Stop | ForEach-Object {@{name=(Label $_.TaskName);state=[string]$_.State;windows_task=($_.TaskPath -like '\Microsoft\Windows\*')}} }
    Collect 'installed_software' { Software }
    Collect 'drivers' { Cim 'Win32_PnPSignedDriver' | ForEach-Object {@{name=(Label $_.DeviceName);provider=(Label $_.DriverProviderName);version=$_.DriverVersion;date_utc=(DateUtc $_.DriverDate);signed=$_.IsSigned;device_class=$_.DeviceClass}} }
    Collect 'device_problems' { Cim 'Win32_PnPEntity' 'root/cimv2' 'ConfigManagerErrorCode<>0' | ForEach-Object {@{name=(Label $_.Name);class=$_.PNPClass;problem_code=$_.ConfigManagerErrorCode;status=$_.Status}} }
    Collect 'updates' { Get-HotFix -ErrorAction Stop | Sort-Object InstalledOn -Descending | Select-Object -First 30 | ForEach-Object {@{kb=$_.HotFixID;description=(Label $_.Description);installed_utc=(DateUtc $_.InstalledOn)}} }
    Collect 'defender' { Get-MpComputerStatus -ErrorAction Stop | ForEach-Object {@{antivirus_enabled=$_.AntivirusEnabled;real_time_enabled=$_.RealTimeProtectionEnabled;signature_age_days=$_.AntivirusSignatureAge;signature_updated_utc=(DateUtc $_.AntivirusSignatureLastUpdated)}} }
    Collect 'power' {
        $scheme=& "$env:SystemRoot\System32\powercfg.exe" /getactivescheme 2>$null
        if($LASTEXITCODE -ne 0){throw 'powercfg failed'}
        $id=[regex]::Match(($scheme -join ' '),'[0-9a-fA-F-]{36}').Value
        @{scheme_guid=$id;label=if($id -eq '381b4222-f694-41f0-9685-ff5bb260df2e'){'balanced'}elseif($id -eq '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'){'high_performance'}elseif($id -eq 'a1841308-3541-4fab-bc81-f71556f20b4a'){'power_saver'}else{'custom_or_unknown'}}
    }
    Collect 'system_events' { Events 'System' }
    Collect 'application_events' { Events 'Application' }
    Say 'LIVE MONITOR: use the computer normally; repeated snapshots follow.' 'White'
    Monitor
    $bad=@($telemetry | Where-Object {$_.errors.Count -gt 0}).Count
    $modules['performance']=[ordered]@{status=if($bad -eq 0){'success'}elseif($bad -eq $Samples -and @($telemetry | Where-Object {$null -ne $_.cpu -or $null -ne $_.memory -or $_.disks.Count -or $_.processes.Count}).Count -eq 0){'unavailable'}else{'partial'};collected_at_utc=(Stamp);data=@(@{samples=$telemetry.Count;requested_interval_seconds=$IntervalSeconds;samples_with_errors=$bad;file='telemetry/performance.jsonl'});collection_errors=@()}
    foreach($d in $modules['logical_disks'].data){
        if($null -ne $d.free_pct -and $d.free_pct -lt 15){
            $sev=if($d.free_pct -lt 5){'high'}else{'medium'}
            Finding ('DISK-SPACE-'+$d.drive.TrimEnd(':')) $sev 'high' 'Low free space on fixed volume; verify before cleanup.' 'modules.logical_disks.data' $d
        }
    }
    if(@($modules['smart_prediction'].data | Where-Object predict_failure -eq $true).Count){
        Finding 'SMART-PREDICT' 'critical' 'high' 'A legacy SMART provider predicts failure. Back up important data; identify the affected disk before repair.' 'modules.smart_prediction.data' @($modules['smart_prediction'].data)
    }
    foreach($d in $modules['storage_health'].data){
        if($d.health -in @('Warning','Unhealthy')){
            Finding ('STORAGE-HEALTH-'+$d.device_id) 'high' 'high' 'Storage provider reports degraded health; verify with disk-specific diagnostics.' 'modules.storage_health.data' $d
        }
    }
    $mem=@($telemetry | Where-Object {$null -ne $_.memory -and $null -ne $_.memory.available_mib})
    if($mem.Count -ge 2 -and @($mem | Where-Object {$_.memory.available_mib -lt 512}).Count -ge [math]::Ceiling($mem.Count/2)){
        Finding 'MEM-LOW' 'high' 'medium' 'Low available memory in at least half of valid samples; correlate paging and workload.' 'telemetry/performance.jsonl' @{valid_samples=$mem.Count;threshold_mib=512}
    }
    $cpu=@($telemetry | Where-Object {$null -ne $_.cpu -and $null -ne $_.cpu.busy_pct})
    if($cpu.Count -ge 2 -and @($cpu | Where-Object {$_.cpu.busy_pct -ge 90}).Count -ge [math]::Ceiling($cpu.Count/2)){
        Finding 'CPU-BUSY' 'medium' 'medium' 'High CPU utilization in at least half of valid samples; correlate process activity.' 'telemetry/performance.jsonl' @{valid_samples=$cpu.Count;threshold_pct=90}
    }
    $report=[ordered]@{schema_version=$schema;tool_version=$version;scan_id=$scanId;started_at_utc=$started.ToString('o');finished_at_utc=(Stamp);elevated=$isAdmin;units=@{mib='2^20 bytes';gib='2^30 bytes';pct='percent';cpu_process='normalized across logical processors';disk_busy='Windows counter, may exceed 100';time='UTC ISO 8601'};privacy=@{mode='minimized';raw_event_messages=$false;command_lines=$false;file_contents=$false;network_upload=$false;review_required=$true};modules=$modules;findings=@($findings.ToArray());performance_samples=@($telemetry.ToArray())}
    Say 'EXPORT: structured report, telemetry and AI context.' 'White'
    $diag=Join-Path $stage 'diagnostics'; $tel=Join-Path $stage 'telemetry'
    [void][IO.Directory]::CreateDirectory($diag)
    [void][IO.Directory]::CreateDirectory($tel)
    WriteJson (Join-Path $stage 'WinPulse_AI_Report.json') $report
    foreach($name in $modules.Keys){WriteJson (Join-Path $diag ($name+'.json')) $modules[$name]}
    $lines=@($telemetry | ForEach-Object {ConvertTo-Json -InputObject $_ -Depth 12 -Compress})
    [IO.File]::WriteAllLines((Join-Path $tel 'performance.jsonl'),[string[]]$lines,$encoding)
    Copy-Item -LiteralPath (Join-Path $scriptDirectory 'AI_CONTEXT.md') -Destination $stage
    $summary=@('# WinPulse diagnostic summary','',('Scan: '+$scanId),('Elevated: '+$isAdmin),('Samples: '+$telemetry.Count),'','## Findings')
    if(-not $findings.Count){$summary+='No threshold findings; this does NOT establish a healthy system.'}
    foreach($f in $findings){$summary+=('- [{0}] {1}: {2}' -f $f.severity,$f.id,$f.message)}
    $summary+=@('','## Collection coverage','', '| Module | Status | Records |','|---|---|---:|')
    foreach($name in $modules.Keys){$summary+=('| {0} | {1} | {2} |' -f $name,$modules[$name].status,$modules[$name].data.Count)}
    $summary+=@('','Review the archive before sharing. No automatic repairs. Missing data is not a pass.')
    [IO.File]::WriteAllLines((Join-Path $stage 'SUMMARY.md'),[string[]]$summary,$encoding)
    $index=@(Get-ChildItem -LiteralPath $stage -File -Recurse | ForEach-Object {
        @{path=$_.FullName.Substring($stage.Length+1).Replace('\','/');bytes=$_.Length;sha256=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()}
    })
    WriteJson (Join-Path $stage 'manifest.json') ([ordered]@{schema_version=$schema;tool_version=$version;scan_id=$scanId;entrypoint='WinPulse_AI_Report.json';context='AI_CONTEXT.md';summary='SUMMARY.md';files=$index})
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory($stage,$tempZip,[IO.Compression.CompressionLevel]::Optimal,$false)
    $check=[IO.Compression.ZipFile]::OpenRead($tempZip)
    try{
        foreach($required in @('manifest.json','AI_CONTEXT.md','SUMMARY.md','WinPulse_AI_Report.json','telemetry/performance.jsonl')){
            if(-not @($check.Entries | Where-Object {$_.FullName.Replace('\','/') -eq $required}).Count){throw "Archive entry missing: $required"}
        }
    }finally{$check.Dispose()}
    Move-Item -LiteralPath $tempZip -Destination $zip
    Say ('COMPLETE | findings: {0} | elapsed: {1:n0}s' -f $findings.Count,([DateTime]::UtcNow-$started).TotalSeconds) 'Green'
    Say ('ZIP: '+$zip) 'Green'
    exit 0
}catch{
    Say ('FAILED: '+$_.Exception.Message) 'Red'
    Say ('ERROR ID: {0} | script line: {1}' -f $_.FullyQualifiedErrorId,$_.InvocationInfo.ScriptLineNumber) 'Red'
    exit 1
}finally{
    if($stage -and (Test-Path -LiteralPath $stage)){Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue}
    if($tempZip -and (Test-Path -LiteralPath $tempZip)){Remove-Item -LiteralPath $tempZip -Force -ErrorAction SilentlyContinue}
}
