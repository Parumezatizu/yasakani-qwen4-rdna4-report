$manage='C:\AI\strata-q4-opt\manage.ps1'
$sys='You are a helpful assistant.'
$usr='Please explain how a 4-bit KV cache quantization works, what its tradeoffs are, and when it should be avoided. Be concrete and give examples.'
$mt=512; $temp=0
$key=''; if (Test-Path 'C:\path\to\api-key.txt') { $key=(Get-Content 'C:\path\to\api-key.txt' -Raw).Trim() }
function Req($url,$hdr) {
  $body = @{ model='m'; messages=@(@{role='system';content=$sys},@{role='user';content=$usr}); max_tokens=$mt; temperature=$temp } | ConvertTo-Json -Depth 6 -Compress
  $b=[Text.Encoding]::UTF8.GetBytes($body)
  $t0=Get-Date
  $r=Invoke-WebRequest -Uri $url -Method POST -ContentType 'application/json; charset=utf-8' -Headers $hdr -Body $b -TimeoutSec 600 -UseBasicParsing
  $wall=((Get-Date)-$t0).TotalMilliseconds
  $j=$r.Content | ConvertFrom-Json
  return [pscustomobject]@{ wall=$wall; pt=$j.usage.prompt_tokens; ct=$j.usage.completion_tokens; pf=$j.timings.prompt_per_second; dc=$j.timings.predicted_per_second }
}
$yproc=$null
try {
  & $manage stop 2>&1 | Out-Null; Start-Sleep -Seconds 3
  $env:PYTHONPATH='C:\AI\yasakani-rdna4\python'
  $env:YASAKANI_QWEN4_DLL='C:\AI\yasakani-rdna4\build-gfx1200\bin\yskn_qwen4.dll'
  $yproc=Start-Process -FilePath 'python' -ArgumentList @('-m','yasakani','serve','--model-dir','C:\AI\yasakani-rdna4\models\qwen4-35b-a3b-quality-16gb-v2','--host','127.0.0.1','--port','18096','--max-ctx','8192','--no-draft') -WorkingDirectory 'C:\AI\yasakani-rdna4\python' -PassThru -NoNewWindow -RedirectStandardOutput 'C:\AI\yasakani-rdna4\logs\dy.out' -RedirectStandardError 'C:\AI\yasakani-rdna4\logs\dy.err'
  for($i=0;$i -lt 80;$i++){ try{$x=Invoke-WebRequest -Uri 'http://127.0.0.1:18096/health' -TimeoutSec 4 -UseBasicParsing; if($x.StatusCode -eq 200){break}}catch{}; Start-Sleep -Seconds 5 }
  for($r=1;$r -le 3;$r++){ $o=Req 'http://127.0.0.1:18096/v1/chat/completions' @{}; Write-Output ("Y r$r wall={0:N0}ms pt={1} ct={2} prefill={3:N1} decode={4:N1}" -f $o.wall,$o.pt,$o.ct,$o.pf,$o.dc) }
  if($yproc -and -not $yproc.HasExited){ try{& taskkill /PID $yproc.Id /T /F | Out-Null}catch{} }
  Start-Sleep -Seconds 3
  & $manage start 2>&1 | Out-Null
  $ok=$false; for($i=0;$i -lt 60;$i++){ try{$x=Invoke-WebRequest -Uri 'http://<YOUR_HOST>:18095/health' -TimeoutSec 5 -UseBasicParsing; if($x.StatusCode -eq 200){$ok=$true;break}}catch{}; Start-Sleep -Seconds 2 }
  $hdr=@{}; if($key -ne ''){ $hdr['Authorization']="Bearer $key" }
  for($r=1;$r -le 3;$r++){ $o=Req 'http://<YOUR_HOST>:18095/v1/chat/completions' $hdr; Write-Output ("S r$r wall={0:N0}ms pt={1} ct={2} prefill={3:N1} decode={4:N1}" -f $o.wall,$o.pt,$o.ct,$o.pf,$o.dc) }
} catch { Write-Output ("EXC: " + $_.Exception.Message) }
finally {
  if($yproc -and -not $yproc.HasExited){ try{& taskkill /PID $yproc.Id /T /F | Out-Null}catch{} }
  & $manage start 2>&1 | Out-Null
  $ok=$false; for($i=0;$i -lt 60;$i++){ try{$x=Invoke-WebRequest -Uri 'http://<YOUR_HOST>:18095/health' -TimeoutSec 5 -UseBasicParsing; if($x.StatusCode -eq 200){$ok=$true;break}}catch{}; Start-Sleep -Seconds 2 }
  Write-Output ("FINAL STRATA: " + $(if($ok){'OK'}else{'FAILED'}))
}
