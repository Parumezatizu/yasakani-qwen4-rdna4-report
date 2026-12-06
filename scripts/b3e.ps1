param([string]$EnvAll='', [string]$Tag='t')
$manage='C:\AI\strata-q4-opt\manage.ps1'; $bin='C:\AI\yasakani-rdna4\build-gfx1200\bin'
try {
  & $manage stop 2>&1 | Out-Null; Start-Sleep -Seconds 3
  if ($EnvAll -ne '') { foreach ($kv in $EnvAll.Split(';')) { if ($kv -ne '') { $p=$kv.Split('='); Set-Item -Path ("Env:"+$p[0]) -Value $p[1] } } }
  for ($r=1; $r -le 3; $r++) {
    $o="C:\AI\yasakani-rdna4\logs\$Tag.$r.out"
    $a=@('--model','..\..\models\qwen4-35b-a3b-quality-16gb-v2.yskn','--ple','..\..\models\qwen4.ple4','--max-ctx','4096','--kv-rotg4','--no-graph','--prompt-file','..\..\prompt_14k.json','--gen','128')
    $p=Start-Process -FilePath (Join-Path $bin 'qwen4_cli.exe') -ArgumentList $a -WorkingDirectory $bin -PassThru -NoNewWindow -RedirectStandardOutput $o -RedirectStandardError "C:\AI\yasakani-rdna4\logs\$Tag.$r.err"
    $null=$p.WaitForExit(600000)
    $pf=(Get-Content $o | Select-String 'TIMING prefill').Line
    $dc=(Get-Content $o | Select-String 'TIMING decode').Line
    Write-Output ("$Tag r$r P:" + ($pf -replace '.*\(','' -replace ' tok/s\)',''))
    Write-Output ("$Tag r$r D:" + ($dc -replace '.*\(','' -replace ' tok/s.*',''))
  }
} finally {
  & $manage start 2>&1 | Out-Null
  $ok=$false; for($i=0;$i -lt 60;$i++){ try{$x=Invoke-WebRequest -Uri 'http://<YOUR_HOST>:18095/health' -TimeoutSec 5 -UseBasicParsing; if($x.StatusCode -eq 200){$ok=$true;break}}catch{}; Start-Sleep -Seconds 2 }
  Write-Output ("FINAL: " + $(if($ok){'OK'}else{'FAILED'}))
}
