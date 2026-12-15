<#
smoke_test.ps1 -- runs a wrapped exe from an empty temp folder and reports what it did.

  powershell -NoProfile -ExecutionPolicy Bypass -Command "& 'C:\path\to\smoke_test.ps1' -Exe dist\MyTool.exe -ExpectExit 0 -Json -Arguments 'C:\in\data.csv','C:\out dir','-timeout','2'"

  (From a PowerShell prompt: & 'C:\path\to\smoke_test.ps1' -Exe ... -Arguments 'a','b')
  Use -Command, not -File: with -File, PowerShell 5.1 cannot pass an array, and an exe argument
  such as -timeout would be taken as a parameter of this script. Quote each exe argument.

Copies the exe into a fresh folder under %TEMP%, runs it there with stdin closed, and prints
stdout, stderr and the exit code. Pass full paths: the working folder changes.
-ExpectExit checks the exit code; -Json checks that the last stdout line is one JSON object.
Exits 0 when every check passed, 1 otherwise. -Keep keeps the temp folder.
#>
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Nullable[int]]$ExpectExit = $null,
    [switch]$Json,
    [int]$TimeoutSec = 600,
    [switch]$Keep,
    [string[]]$Arguments = @()
)
$ErrorActionPreference = 'Stop'

# Windows command-line quoting (the rules CommandLineToArgvW and Tcl's argv parser follow).
function Quote-Arg([string]$a) {
    if ($a -eq '') { return '""' }
    if ($a -notmatch '[\s"]') { return $a }
    $s = $a -replace '(\\*)"', '$1$1\"'
    $s = $s -replace '(\\+)$', '$1$1'
    return '"' + $s + '"'
}

if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) {
    Write-Output "FAIL: exe not found: $Exe"
    Write-Output "SMOKE FAIL"
    exit 1
}
$src = (Resolve-Path -LiteralPath $Exe).Path
$dir = Join-Path $env:TEMP ("tcl-to-exe-smoke\" + (Get-Date -Format 'yyyyMMdd_HHmmss') + "_$PID")
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$copy = Join-Path $dir (Split-Path $src -Leaf)
Copy-Item -LiteralPath $src -Destination $copy

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $copy
$psi.Arguments = ($Arguments | ForEach-Object { Quote-Arg $_ }) -join ' '
$psi.WorkingDirectory = $dir
$psi.UseShellExecute = $false
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.StandardOutputEncoding = [System.Text.Encoding]::Default   # Tcl writes pipes in the system code page
$psi.StandardErrorEncoding = [System.Text.Encoding]::Default

$p = [System.Diagnostics.Process]::Start($psi)
$p.StandardInput.Close()                      # a headless tool must not wait for input
$outTask = $p.StandardOutput.ReadToEndAsync()
$errTask = $p.StandardError.ReadToEndAsync()
$fail = @()
if (-not $p.WaitForExit($TimeoutSec * 1000)) {
    & taskkill /PID $p.Id /T /F | Out-Null
    $fail += "did not finish within $TimeoutSec s (killed)"
}
$p.WaitForExit()
$out = $outTask.Result
$err = $errTask.Result
$code = $p.ExitCode

Write-Output "exe:       $src"
Write-Output "ran in:    $dir"
Write-Output "arguments: $($psi.Arguments)"
Write-Output "exit code: $code"
Write-Output "--- stdout ---"
Write-Output $out.TrimEnd()
Write-Output "--- stderr ---"
Write-Output $err.TrimEnd()
Write-Output "--------------"

if ($null -ne $ExpectExit -and $code -ne $ExpectExit) { $fail += "exit code $code, expected $ExpectExit" }
if ($Json) {
    $last = ($out -split "`r?`n" | Where-Object { $_.Trim() -ne '' } | Select-Object -Last 1)
    if (-not $last -or -not $last.Trim().StartsWith('{')) {
        $fail += "last stdout line is not a JSON object"
    } else {
        try { $null = $last | ConvertFrom-Json } catch { $fail += "last stdout line does not parse as JSON: $($_.Exception.Message)" }
    }
}
if ($err.Trim() -match '^Error sourcing ') { $fail += "untrapped Tcl error (see stderr)" }

if (-not $Keep -and $fail.Count -eq 0) { Remove-Item -Recurse -Force -LiteralPath $dir }
if ($fail.Count -eq 0) {
    Write-Output "SMOKE PASS"
    exit 0
}
$fail | ForEach-Object { Write-Output "FAIL: $_" }
Write-Output "SMOKE FAIL (folder kept: $dir)"
exit 1
