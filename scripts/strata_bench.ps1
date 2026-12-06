$text = (& 'python' -c "import json,sys; sys.path.insert(0,'C:/AI/yasakani-rdna4/python'); import tiktoken; from tiktoken.load import load_tiktoken_bpe; cfg=json.load(open('C:/AI/yasakani-rdna4/models/tiktoken.model.x'));" 2>$null)
$body = @{ model='m'; messages=@(@{role='user'; content=('The history of computing begins with early mechanical aids and continues through electronic devices. ' * 90)}); max_tokens=128; temperature=0 } | ConvertTo-Json -Depth 6 -Compress
$key = ''
if (Test-Path 'C:\path\to\api-key.txt') { $key = (Get-Content 'C:\path\to\api-key.txt' -Raw).Trim() }
$hdr = @{}
if ($key -ne '') { $hdr['Authorization'] = "Bearer $key" }
try {
  $r = Invoke-WebRequest -Uri 'http://<YOUR_HOST>:18095/v1/chat/completions' -Method POST -ContentType 'application/json' -Headers $hdr -Body $body -TimeoutSec 300 -UseBasicParsing
  $j = $r.Content | ConvertFrom-Json
  Write-Output ('STRATA usage: ' + ($j.usage | ConvertTo-Json -Compress))
  Write-Output ('STRATA timings: ' + ($j.timings | ConvertTo-Json -Compress))
} catch { Write-Output ('failed: ' + $_.Exception.Message) }
