param(
  [string]$WorkDir = $env:YASAKANI_RDNA4_DIR,
  [string]$StrataBaseUrl = 'http://<YOUR_HOST>:18095',
  [string]$ApiKeyPath = $env:STRATA_API_KEY_PATH,
  [string]$ApiKey = '',
  [string]$PythonExe = 'python'
)
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$WorkDir = Get-SettingValue -Value $WorkDir -EnvName 'YASAKANI_RDNA4_DIR' -Name 'WorkDir'
$pyDir = (Join-Path $WorkDir 'python').Replace('\', '/')
$tiktokenPath = (Join-Path $WorkDir 'models\tiktoken.model.x').Replace('\', '/')
$text = (& $PythonExe -c "import json,sys; sys.path.insert(0,'$pyDir'); import tiktoken; from tiktoken.load import load_tiktoken_bpe; cfg=json.load(open('$tiktokenPath'));" 2>$null)
$body = @{ model = 'm'; messages = @(@{ role = 'user'; content = ('The history of computing begins with early mechanical aids and continues through electronic devices. ' * 90) }); max_tokens = 128; temperature = 0 } | ConvertTo-Json -Depth 6 -Compress
if ($ApiKey -eq '' -and $ApiKeyPath -ne '' -and (Test-Path -LiteralPath $ApiKeyPath)) {
  $ApiKey = (Get-Content -LiteralPath $ApiKeyPath -Raw).Trim()
}
$hdr = @{}
if ($ApiKey -ne '') { $hdr['Authorization'] = "Bearer $ApiKey" }
try {
  $r = Invoke-WebRequest -Uri "$StrataBaseUrl/v1/chat/completions" -Method POST -ContentType 'application/json' -Headers $hdr -Body $body -TimeoutSec 300 -UseBasicParsing
  $j = $r.Content | ConvertFrom-Json
  Write-Output ('STRATA usage: ' + ($j.usage | ConvertTo-Json -Compress))
  Write-Output ('STRATA timings: ' + ($j.timings | ConvertTo-Json -Compress))
} catch { Write-Output ('failed: ' + $_.Exception.Message) }
