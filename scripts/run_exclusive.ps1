param(
    [Parameter(Mandatory = $true)][string]$Tag,
    [Parameter(Mandatory = $true)][string]$CliArgs,
    [int]$TimeoutSec = 600,
    [string]$EnvName = '',
    [string]$EnvVal = '0',
    [string]$EnvName2 = '',
    [string]$EnvVal2 = '1',
    [string]$EnvAll = '',
    [string]$WorkDir = $env:YASAKANI_RDNA4_DIR,
    [string]$ManagePath = $env:STRATA_MANAGE_PS1,
    [string]$HealthUrl = $env:STRATA_HEALTH_URL,
    [string]$CliExe = ''
)
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$WorkDir = Get-SettingValue -Value $WorkDir -EnvName 'YASAKANI_RDNA4_DIR' -Name 'WorkDir'
$ManagePath = Get-SettingValue -Value $ManagePath -EnvName 'STRATA_MANAGE_PS1' -Name 'ManagePath'
$HealthUrl = Get-StrataHealthUrl -Url $HealthUrl
$workdir = Join-Path $WorkDir 'build-gfx1200\bin'
if ($CliExe -eq '') { $CliExe = Join-Path $workdir 'qwen4_cli.exe' }
$logdir = Join-Path $WorkDir 'logs'
New-Item -ItemType Directory -Force -Path $logdir | Out-Null

$exit = 99
try {
    Write-Output "=== [$Tag] stopping Strata for exclusive GPU ==="
    Invoke-StrataStop -ManagePath $ManagePath -WaitSeconds 3 -PassThruOutput

    if ($EnvName -ne '') { Set-Item -Path ("Env:" + $EnvName) -Value $EnvVal; Write-Output "=== [$Tag] env $EnvName=$EnvVal ===" }
    if ($EnvName2 -ne '') { Set-Item -Path ("Env:" + $EnvName2) -Value $EnvVal2; Write-Output "=== [$Tag] env $EnvName2=$EnvVal2 ===" }
    if ($EnvAll -ne '') {
        Set-ScriptEnvironment -EnvAll $EnvAll
        foreach ($kv in $EnvAll.Split(';')) {
            if ($kv -ne '') { Write-Output "=== [$Tag] env $kv ===" }
        }
    }
    Write-Output "=== [$Tag] running test (timeout ${TimeoutSec}s) ==="
    $res = Invoke-Qwen4Cli -ExePath $CliExe -ArgumentList $CliArgs -WorkingDirectory $workdir `
        -StdOutPath (Join-Path $logdir "$Tag.out") `
        -StdErrPath (Join-Path $logdir "$Tag.err") -TimeoutSec $TimeoutSec
    if ($res.TimedOut) {
        Write-Output "=== [$Tag] TIMEOUT -> killing ==="
    } else {
        $exit = $res.ExitCode
    }
    Write-Output "=== [$Tag] test exit=$exit ==="
    Write-Output "----- stdout -----"
    Get-Content (Join-Path $logdir "$Tag.out") -ErrorAction SilentlyContinue | Write-Output
    Write-Output "----- stderr (tail) -----"
    Get-Content (Join-Path $logdir "$Tag.err") -ErrorAction SilentlyContinue | Select-Object -Last 5 | Write-Output
} catch {
    Write-Output "=== [$Tag] EXCEPTION: $($_.Exception.Message) ==="
} finally {
    Write-Output "=== [$Tag] restoring Strata (always) ==="
    Stop-Qwen4Cli
    Invoke-StrataStart -ManagePath $ManagePath -PassThruOutput
    if (Wait-StrataHealth -HealthUrl $HealthUrl) {
        Write-Output "=== [$Tag] FINAL HEALTH: OK (200) ==="
    } else {
        Write-Output "=== [$Tag] FINAL HEALTH: FAILED ==="
    }
}
Write-Output "=== [$Tag] DONE exit=$exit ==="
