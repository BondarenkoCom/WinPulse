# WinPulse

Portable Windows diagnostics for AI-assisted troubleshooting. Version 0.1.0.

## Run

1. Download the repository ZIP (Code > Download ZIP) and extract it to a writable folder.
2. Double-click RunScan.bat. No Python, packages, installation or internet needed. Windows PowerShell 5.1 is required (standard on Windows 10/11).
3. Keep the PC in its usual workload during LIVE MONITOR. Console shows each collector, result and sample.
4. After completion, find WinPulse_Report_*.zip next to RunScan.bat. Review the contents before sharing with any AI or human. Never commit reports to GitHub.

For more coverage, right-click RunScan.bat > Run as administrator under the same user's account. Standard mode works but some modules may be unavailable. Administrator rights are not requested automatically. The launcher uses execution-policy bypass only for its PowerShell process, not a permanent policy change.

Advanced: from PowerShell, run .\Scan.ps1 -Samples 30 -IntervalSeconds 5 -EventDays 7. Defaults are 12 samples, 5 seconds target spacing and 7 days of warning/error events. CIM and event providers may be slow; intervals are best effort. There is no guaranteed global timeout. A writeable folder is required. Run on Windows, not Linux/macOS.

## Export

ZIP contains manifest.json (SHA-256 inventory), AI_CONTEXT.md, SUMMARY.md, WinPulse_AI_Report.json (standalone full report), diagnostics/*.json, telemetry/performance.jsonl. JSON schema version is 1.0.0; UTF-8. No extra directories remain after normal completion. If interrupted by force, a hidden-name staging directory or partial ZIP may remain; remove it manually after ensuring no scan is running.

## Scope / limits

Read-only diagnostics of hardware, OS, storage, memory, processes, startup, services, tasks, software, device errors, drivers, Defender, events and power configuration. Read-only means no repair, installation, registry writes or service changes; files are written locally to create the report. No remote telemetry. No file contents, raw command lines or raw event messages. Basic label redaction is not guaranteed anonymization. Reports may contain private software or task names.

Windows storage providers and thermal zones can be incomplete. No full vendor SMART attributes, reliable CPU/GPU core temperature, malware verdict, filesystem tree scan or repair mode in this release. No Win32_Product queries. No overall health score; threshold findings are hints, not root-cause proof. Status and errors distinguish missing observations from healthy results.

## QA

Run tests/Smoke.ps1 on Windows PowerShell 5.1 to check parsing, a short real scan, ZIP structure, JSON and manifest hashes. Review the coverage section of the generated report on actual target hardware. Linux cannot exercise Windows providers.

This repository is public: do not attach real reports, secrets or personal machine details to commits or issues.
