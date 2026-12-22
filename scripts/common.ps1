# Common helpers for the YASAKANI RDNA4 measurement scripts.
# Dot-source this file from a script in the same directory:
#   . (Join-Path $PSScriptRoot 'common.ps1')
#
# Paths are supplied through script parameters or environment variables:
#   YASAKANI_RDNA4_DIR  YASAKANI work tree (contains build-gfx1200, models, python, logs)
#   STRATA_MANAGE_PS1   Strata manage.ps1 (stop/start)
#   STRATA_HEALTH_URL   Strata /health URL (default: http://<YOUR_HOST>:18095/health)
#   STRATA_API_KEY_PATH Optional file containing the Strata API bearer token

$script:DefaultStrataHealthUrl = 'http://<YOUR_HOST>:18095/health'

function Get-SettingValue {
    param(
        [string]$Value = '',
        [string]$EnvName = '',
        [string]$Name = 'Value',
        [string]$DefaultValue = ''
    )
    if ([string]::IsNullOrWhiteSpace($Value) -and $EnvName -ne '') {
        $Value = [Environment]::GetEnvironmentVariable($EnvName)
    }
    if ([string]::IsNullOrWhiteSpace($Value)) {
        $Value = $DefaultValue
    }
    if ([string]::IsNullOrWhiteSpace($Value)) {
        $hint = ''
        if ($EnvName -ne '') { $hint = " Pass -$Name or set environment variable $EnvName." }
        throw "Missing required setting: $Name.$hint"
    }
    return $Value
}

function Get-StrataHealthUrl {
    param([string]$Url = '')
    return (Get-SettingValue -Value $Url -EnvName 'STRATA_HEALTH_URL' -Name 'HealthUrl' -DefaultValue $script:DefaultStrataHealthUrl)
}

function Set-ScriptEnvironment {
    param([string]$EnvAll = '')
    if ([string]::IsNullOrWhiteSpace($EnvAll)) { return }
    foreach ($kv in $EnvAll.Split(';')) {
        if ([string]::IsNullOrWhiteSpace($kv)) { continue }
        $idx = $kv.IndexOf('=')
        if ($idx -lt 1) {
            throw "Invalid environment assignment '$kv' (expected NAME=VALUE)."
        }
        $name = $kv.Substring(0, $idx)
        $value = $kv.Substring($idx + 1)
        Set-Item -Path ("Env:" + $name) -Value $value
    }
}

function Invoke-StrataStop {
    param(
        [Parameter(Mandatory = $true)][string]$ManagePath,
        [int]$WaitSeconds = 3,
        [switch]$PassThruOutput
    )
    if (-not (Test-Path -LiteralPath $ManagePath)) {
        throw "Strata manage script not found: $ManagePath (pass -ManagePath or set STRATA_MANAGE_PS1)."
    }
    if ($PassThruOutput) {
        & $ManagePath stop 2>&1 | Out-String | Write-Output
    } else {
        & $ManagePath stop 2>&1 | Out-Null
    }
    if ($WaitSeconds -gt 0) { Start-Sleep -Seconds $WaitSeconds }
}

function Invoke-StrataStart {
    param(
        [Parameter(Mandatory = $true)][string]$ManagePath,
        [switch]$PassThruOutput
    )
    if (-not (Test-Path -LiteralPath $ManagePath)) {
        throw "Strata manage script not found: $ManagePath (pass -ManagePath or set STRATA_MANAGE_PS1)."
    }
    if ($PassThruOutput) {
        & $ManagePath start 2>&1 | Out-String | Write-Output
    } else {
        & $ManagePath start 2>&1 | Out-Null
    }
}

function Wait-HttpHealth {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [int]$MaxAttempts = 60,
        [int]$IntervalSec = 2,
        [int]$TimeoutSec = 5
    )
    for ($i = 0; $i -lt $MaxAttempts; $i++) {
        try {
            $r = Invoke-WebRequest -Uri $Url -TimeoutSec $TimeoutSec -UseBasicParsing
            if ($r.StatusCode -eq 200) { return $true }
        } catch { }
        if ($i -lt ($MaxAttempts - 1)) { Start-Sleep -Seconds $IntervalSec }
    }
    return $false
}

function Wait-StrataHealth {
    param(
        [Parameter(Mandatory = $true)][string]$HealthUrl,
        [int]$MaxAttempts = 60,
        [int]$IntervalSec = 2,
        [int]$TimeoutSec = 5
    )
    return (Wait-HttpHealth -Url $HealthUrl -MaxAttempts $MaxAttempts -IntervalSec $IntervalSec -TimeoutSec $TimeoutSec)
}

function Restore-Strata {
    param(
        [Parameter(Mandatory = $true)][string]$ManagePath,
        [string]$HealthUrl = '',
        [int]$MaxAttempts = 60,
        [int]$IntervalSec = 2,
        [int]$TimeoutSec = 5,
        [switch]$PassThruOutput
    )
    $HealthUrl = Get-StrataHealthUrl -Url $HealthUrl
    if ($PassThruOutput) {
        Invoke-StrataStart -ManagePath $ManagePath -PassThruOutput
    } else {
        Invoke-StrataStart -ManagePath $ManagePath
    }
    return (Wait-StrataHealth -HealthUrl $HealthUrl -MaxAttempts $MaxAttempts -IntervalSec $IntervalSec -TimeoutSec $TimeoutSec)
}

function Invoke-Qwen4Cli {
    param(
        [Parameter(Mandatory = $true)][string]$ExePath,
        [Parameter(Mandatory = $true)][object]$ArgumentList,
        [Parameter(Mandatory = $true)][string]$WorkingDirectory,
        [Parameter(Mandatory = $true)][string]$StdOutPath,
        [Parameter(Mandatory = $true)][string]$StdErrPath,
        [int]$TimeoutSec = 600
    )
    $p = Start-Process -FilePath $ExePath -ArgumentList $ArgumentList -WorkingDirectory $WorkingDirectory -PassThru -NoNewWindow -RedirectStandardOutput $StdOutPath -RedirectStandardError $StdErrPath
    $timedOut = -not $p.WaitForExit($TimeoutSec * 1000)
    if ($timedOut) {
        try { & taskkill /PID $p.Id /T /F | Out-Null } catch { }
    }
    $exitCode = $null
    if (-not $timedOut) { $exitCode = $p.ExitCode }
    return [pscustomobject]@{
        Process  = $p
        TimedOut = $timedOut
        ExitCode = $exitCode
    }
}

function Stop-Qwen4Cli {
    try { & taskkill /IM qwen4_cli.exe /F 2>$null | Out-Null } catch { }
}
