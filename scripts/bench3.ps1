param(
  [Parameter(Mandatory=$true)][string]$Tag,
  [string]$Prompt = 'prompt_14k.json',
  [int]$Gen = 128,
  [int]$Runs = 3,
  [int]$TimeoutSec = 600,
  [string]$EnvAll = ''
)
$ErrorActionPreference = 'Continue'
$manage = 'C:\AI\strata-q4-opt\manage.ps1'
$bin = 'C:\AI\yasakani-rdna4\build-gfx1200\bin'
$logs = 'C:\AI\yasakani-rdna4\logs'
New-Item -ItemType Directory -Force -Path $logs | Out-Null
$results = @()
try {
  Write-Output "=== [$Tag] stop Strata ==="
  & $manage stop 2>&1 | Out-Null
  Start-Sleep -Seconds 3
  if ($EnvAll -ne '') {
    foreach ($kv in $EnvAll.Split(';')) { if ($kv -ne '') { $p = $kv.Split('='); Set-Item -Path ("Env:" + $p[0]) -Value $p[1] } }
  }
  for ($r = 1; $r -le $Runs; $r++) {
    $out = Join-Path $logs ("$Tag.r$r.out")
    $err = Join-Path $logs ("$Tag.r$r.err")
    $args = @('--model','..\..\models\qwen4-35b-a3b-quality-16gb-v2.yskn','--ple','..\..\models\qwen4.ple4',
              '--max-ctx','4096','--kv-rotg4','--no-graph','--prompt-file',("..\..\" + $Prompt),'--gen',"$Gen")
    $p = Start-Process -FilePath (Join-Path $bin 'qwen4_cli.exe') -ArgumentList $args -WorkingDirectory $bin -PassThru -NoNewWindow -RedirectStandardOutput $out -RedirectStandardError $err
    if (-not $p.WaitForExit($TimeoutSec * 1000)) { try { & taskkill /PID $p.Id /T /F | Out-Null } catch { } }
    $txt = Get-Content $out -ErrorAction SilentlyContinue
    $pf = ($txt | Select-String 'TIMING prefill').Line
    $dc = ($txt | Select-String 'TIMING decode').Line
    Write-Output ("run $r : " + $pf)
    Write-Output ("run $r : " + $dc)
    $ids = (($txt | Select-String '^\s+gen\[') | ForEach-Object { ($_.Line -split '=')[1] }) -join ','
    Write-Output ("run $r ids-sha=" + (($ids | Get-FileHash -Algorithm SHA256 -InputStream ([IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($ids)))).Hash.Substring(0,16)))
  }
} catch { Write-Output ("EXC: " + $_.Exception.Message) }
finally {
  try { & taskkill /IM qwen4_cli.exe /F 2>$null | Out-Null } catch { }
  Write-Output "=== [$Tag] restore Strata ==="
  & $manage start 2>&1 | Out-Null
  $ok = $false
  for ($i=0;$i -lt 60;$i++){ try { $x=Invoke-WebRequest -Uri 'http://<YOUR_HOST>:18095/health' -TimeoutSec 5 -UseBasicParsing; if ($x.StatusCode -eq 200) { $ok=$true; break } } catch { }; Start-Sleep -Seconds 2 }
  Write-Output ("FINAL STRATA HEALTH: " + $(if($ok){'OK'}else{'FAILED'}))
}
