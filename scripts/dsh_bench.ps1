param(
  [string]$WorkDir = $env:YASAKANI_RDNA4_DIR,
  [string]$ManagePath = $env:STRATA_MANAGE_PS1,
  [string]$HealthUrl = $env:STRATA_HEALTH_URL,
  [string]$StrataBaseUrl = 'http://<YOUR_HOST>:18095',
  [int]$YasakaniPort = 18096,
  [string]$ApiKeyPath = $env:STRATA_API_KEY_PATH,
  [string]$ApiKey = '',
  [string]$PythonExe = 'python',
  [string]$ModelName = 'qwen4-35b-a3b-quality-16gb-v2'
)
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$WorkDir = Get-SettingValue -Value $WorkDir -EnvName 'YASAKANI_RDNA4_DIR' -Name 'WorkDir'
$ManagePath = Get-SettingValue -Value $ManagePath -EnvName 'STRATA_MANAGE_PS1' -Name 'ManagePath'
if ([string]::IsNullOrWhiteSpace($HealthUrl)) { $HealthUrl = "$StrataBaseUrl/health" }
$HealthUrl = Get-StrataHealthUrl -Url $HealthUrl
$pythonDir = Join-Path $WorkDir 'python'
$bin = Join-Path $WorkDir 'build-gfx1200\bin'
$modelDir = Join-Path $WorkDir "models\$ModelName"
$logs = Join-Path $WorkDir 'logs'
New-Item -ItemType Directory -Force -Path $logs | Out-Null
$yasakaniBase = "http://127.0.0.1:$YasakaniPort"
$strataBase = $StrataBaseUrl

$sys = 'You are a helpful assistant.'
$usr = 'Please explain how a 4-bit KV cache quantization works, what its tradeoffs are, and when it should be avoided. Be concrete and give examples.'
$mt = 512; $temp = 0
if ($ApiKey -eq '' -and $ApiKeyPath -ne '' -and (Test-Path -LiteralPath $ApiKeyPath)) {
  $ApiKey = (Get-Content -LiteralPath $ApiKeyPath -Raw).Trim()
}
function Req($url, $hdr) {
  $body = @{ model = 'm'; messages = @(@{ role = 'system'; content = $sys }, @{ role = 'user'; content = $usr }); max_tokens = $mt; temperature = $temp } | ConvertTo-Json -Depth 6 -Compress
  $b = [Text.Encoding]::UTF8.GetBytes($body)
  $t0 = Get-Date
  $r = Invoke-WebRequest -Uri $url -Method POST -ContentType 'application/json; charset=utf-8' -Headers $hdr -Body $b -TimeoutSec 600 -UseBasicParsing
  $wall = ((Get-Date) - $t0).TotalMilliseconds
  $j = $r.Content | ConvertFrom-Json
  return [pscustomobject]@{ wall = $wall; pt = $j.usage.prompt_tokens; ct = $j.usage.completion_tokens; pf = $j.timings.prompt_per_second; dc = $j.timings.predicted_per_second }
}
$yproc = $null
try {
  Invoke-StrataStop -ManagePath $ManagePath -WaitSeconds 3
  $env:PYTHONPATH = $pythonDir
  $env:YASAKANI_QWEN4_DLL = Join-Path $bin 'yskn_qwen4.dll'
  $yproc = Start-Process -FilePath $PythonExe -ArgumentList @('-m', 'yasakani', 'serve', '--model-dir', $modelDir, '--host', '127.0.0.1', '--port', "$YasakaniPort", '--max-ctx', '8192', '--no-draft') -WorkingDirectory $pythonDir -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $logs 'dy.out') -RedirectStandardError (Join-Path $logs 'dy.err')
  $null = Wait-HttpHealth -Url "$yasakaniBase/health" -MaxAttempts 80 -IntervalSec 5 -TimeoutSec 4
  for ($r = 1; $r -le 3; $r++) { $o = Req "$yasakaniBase/v1/chat/completions" @{}; Write-Output ("Y r$r wall={0:N0}ms pt={1} ct={2} prefill={3:N1} decode={4:N1}" -f $o.wall, $o.pt, $o.ct, $o.pf, $o.dc) }
  if ($yproc -and -not $yproc.HasExited) { try { & taskkill /PID $yproc.Id /T /F | Out-Null } catch { } }
  Start-Sleep -Seconds 3
  $ok = Restore-Strata -ManagePath $ManagePath -HealthUrl $HealthUrl
  $hdr = @{}
  if ($ApiKey -ne '') { $hdr['Authorization'] = "Bearer $ApiKey" }
  for ($r = 1; $r -le 3; $r++) { $o = Req "$strataBase/v1/chat/completions" $hdr; Write-Output ("S r$r wall={0:N0}ms pt={1} ct={2} prefill={3:N1} decode={4:N1}" -f $o.wall, $o.pt, $o.ct, $o.pf, $o.dc) }
} catch { Write-Output ("EXC: " + $_.Exception.Message) }
finally {
  if ($yproc -and -not $yproc.HasExited) { try { & taskkill /PID $yproc.Id /T /F | Out-Null } catch { } }
  $ok = Restore-Strata -ManagePath $ManagePath -HealthUrl $HealthUrl
  Write-Output ("FINAL STRATA: " + $(if ($ok) { 'OK' } else { 'FAILED' }))
}
