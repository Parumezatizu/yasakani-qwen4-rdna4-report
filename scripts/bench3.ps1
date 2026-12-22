param(
  [Parameter(Mandatory = $true)][string]$Tag,
  [string]$Prompt = 'prompt_14k.json',
  [int]$Gen = 128,
  [int]$Runs = 3,
  [int]$TimeoutSec = 600,
  [string]$EnvAll = '',
  [string]$WorkDir = $env:YASAKANI_RDNA4_DIR,
  [string]$ManagePath = $env:STRATA_MANAGE_PS1,
  [string]$HealthUrl = $env:STRATA_HEALTH_URL,
  [string]$CliExe = '',
  [string]$Model = '',
  [string]$Ple = ''
)
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$WorkDir = Get-SettingValue -Value $WorkDir -EnvName 'YASAKANI_RDNA4_DIR' -Name 'WorkDir'
$ManagePath = Get-SettingValue -Value $ManagePath -EnvName 'STRATA_MANAGE_PS1' -Name 'ManagePath'
$HealthUrl = Get-StrataHealthUrl -Url $HealthUrl
$bin = Join-Path $WorkDir 'build-gfx1200\bin'
if ($CliExe -eq '') { $CliExe = Join-Path $bin 'qwen4_cli.exe' }
if ($Model -eq '') { $Model = Join-Path $WorkDir 'models\qwen4-35b-a3b-quality-16gb-v2.yskn' }
if ($Ple -eq '') { $Ple = Join-Path $WorkDir 'models\qwen4.ple4' }
if ([System.IO.Path]::IsPathRooted($Prompt)) { $promptPath = $Prompt } else { $promptPath = Join-Path $WorkDir $Prompt }
$logs = Join-Path $WorkDir 'logs'
New-Item -ItemType Directory -Force -Path $logs | Out-Null
$results = @()
try {
  Write-Output "=== [$Tag] stop Strata ==="
  Invoke-StrataStop -ManagePath $ManagePath -WaitSeconds 3
  Set-ScriptEnvironment -EnvAll $EnvAll
  for ($r = 1; $r -le $Runs; $r++) {
    $out = Join-Path $logs ("$Tag.r$r.out")
    $err = Join-Path $logs ("$Tag.r$r.err")
    $args = @('--model', $Model, '--ple', $Ple,
              '--max-ctx', '4096', '--kv-rotg4', '--no-graph', '--prompt-file', $promptPath, '--gen', "$Gen")
    $res = Invoke-Qwen4Cli -ExePath $CliExe -ArgumentList $args -WorkingDirectory $bin -StdOutPath $out -StdErrPath $err -TimeoutSec $TimeoutSec
    if ($res.TimedOut) { Write-Output "run $r : TIMEOUT" }
    $txt = Get-Content $out -ErrorAction SilentlyContinue
    $pf = [string](($txt | Select-String 'TIMING prefill' | Select-Object -First 1).Line)
    $dc = [string](($txt | Select-String 'TIMING decode' | Select-Object -First 1).Line)
    Write-Output ("run $r : " + $pf)
    Write-Output ("run $r : " + $dc)
    $ids = (($txt | Select-String '^\s+gen\[') | ForEach-Object { ($_.Line -split '=')[1] }) -join ','
    Write-Output ("run $r ids-sha=" + (($ids | Get-FileHash -Algorithm SHA256 -InputStream ([IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($ids)))).Hash.Substring(0, 16)))
  }
} catch { Write-Output ("EXC: " + $_.Exception.Message) }
finally {
  Stop-Qwen4Cli
  Write-Output "=== [$Tag] restore Strata ==="
  $ok = Restore-Strata -ManagePath $ManagePath -HealthUrl $HealthUrl
  Write-Output ("FINAL STRATA HEALTH: " + $(if ($ok) { 'OK' } else { 'FAILED' }))
}
