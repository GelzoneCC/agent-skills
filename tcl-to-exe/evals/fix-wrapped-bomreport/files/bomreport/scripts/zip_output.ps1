param([Parameter(Mandatory = $true)][string]$OutDir)
$zip = Join-Path $OutDir 'report.zip'
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path (Join-Path $OutDir 'report.json') -DestinationPath $zip
