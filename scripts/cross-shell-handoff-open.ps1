# Opens an envelope sealed by the bash leg of scripts/cross-shell-handoff.sh.
#
# Runs under Windows PowerShell (powershell.exe / pwsh.exe), which is the point:
# the seal and the open happen in two different shells, and the plaintext only
# exists inside the second one.
param(
  [Parameter(Mandatory = $true)][string]$Repo,
  [Parameter(Mandatory = $true)][string]$Priv,
  [Parameter(Mandatory = $true)][string]$Envelope,
  [string]$Out
)

$ErrorActionPreference = 'Stop'
Set-Location $Repo

$raw = & node (Join-Path $Repo 'bridge\whisper-agent-bus.mjs') open $Priv $Envelope
if ($LASTEXITCODE -ne 0) {
  Write-Error "open failed with exit $LASTEXITCODE"
}

# UTF-8 without a BOM, so the receiving shell can parse it as JSON.
$text = ($raw -join "`n") + "`n"
if ($Out) {
  [System.IO.File]::WriteAllText($Out, $text, (New-Object System.Text.UTF8Encoding($false)))
  Write-Output "OPEN_OK bytes=$($text.Length)"
}
else {
  Write-Output $text
}
