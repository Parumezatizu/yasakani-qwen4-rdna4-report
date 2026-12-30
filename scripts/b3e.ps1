param(
  [string]$EnvAll = '',
  [string]$Tag = 't',
  [string]$WorkDir = $env:YASAKANI_RDNA4_DIR,
  [string]$ManagePath = $env:STRATA_MANAGE_PS1,
  [string]$HealthUrl = $env:STRATA_HEALTH_URL,
  [string]$CliExe = '',
  [string]$Model = '',
  [string]$Ple = '',
  [string]$PromptFile = '',
  [int]$Gen = 128,
  [int]$Runs = 3,
  [int]$TimeoutSec = 600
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
if ($PromptFile -eq '') { $PromptFile = Join-Path $WorkDir 'prompt_14k.json' }
$logs = Join-Path $WorkDir 'logs'
New-Item -ItemType Directory -Force -Path $logs | Out-Null

try {
  Invoke-StrataStop -ManagePath $ManagePath -WaitSeconds 3
  Set-ScriptEnvironment -EnvAll $EnvAll
  for ($r = 1; $r -le $Runs; $r++) {
    $o = Join-Path $logs "$Tag.$r.out"
    $e = Join-Path $logs "$Tag.$r.err"
    $a = @('--model', $Model, '--ple', $Ple, '--max-ctx', '4096', '--kv-rotg4', '--no-graph', '--prompt-file', $PromptFile, '--gen', "$Gen")
    $null = Invoke-Qwen4Cli -ExePath $CliExe -ArgumentList $a -WorkingDirectory $bin -StdOutPath $o -StdErrPath $e -TimeoutSec $TimeoutSec
    $txt = Get-Content $o -ErrorAction SilentlyContinue
    $pf = [string](($txt | Select-String 'TIMING prefill' | Select-Object -First 1).Line)
    $dc = [string](($txt | Select-String 'TIMING decode' | Select-Object -First 1).Line)
    Write-Output ("$Tag r$r P:" + ($pf -replace '.*\(', '' -replace ' tok/s\)', ''))
    Write-Output ("$Tag r$r D:" + ($dc -replace '.*\(', '' -replace ' tok/s.*', ''))
  }
} finally {
  $ok = Restore-Strata -ManagePath $ManagePath -HealthUrl $HealthUrl
  Write-Output ("FINAL: " + $(if ($ok) { 'OK' } else { 'FAILED' }))
}
