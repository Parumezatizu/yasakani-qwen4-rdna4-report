param(
    [Parameter(Mandatory = $true)][string]$Tag,
    [Parameter(Mandatory = $true)][string]$CliArgs,
    [int]$TimeoutSec = 600,
    [string]$EnvName = '',
    [string]$EnvVal = '0',
    [string]$EnvName2 = '',
    [string]$EnvVal2 = '1',
    [string]$EnvAll = ''
)
$ErrorActionPreference = 'Continue'
$manage  = 'C:\AI\strata-q4-opt\manage.ps1'
$health  = 'http://<YOUR_HOST>:18095/health'
$workdir = 'C:\AI\yasakani-rdna4\build-gfx1200\bin'
$logdir  = 'C:\AI\yasakani-rdna4\logs'
New-Item -ItemType Directory -Force -Path $logdir | Out-Null

function Test-Health {
    for ($i = 0; $i -lt 60; $i++) {
        try {
            $r = Invoke-WebRequest -Uri $health -TimeoutSec 5 -UseBasicParsing
            if ($r.StatusCode -eq 200) { return $true }
        } catch { }
        Start-Sleep -Seconds 2
    }
    return $false
}

$exit = 99
try {
    Write-Output "=== [$Tag] stopping Strata for exclusive GPU ==="
    & $manage stop 2>&1 | Out-String | Write-Output
    Start-Sleep -Seconds 3

    if ($EnvName -ne '') { Set-Item -Path ("Env:" + $EnvName) -Value $EnvVal; Write-Output "=== [$Tag] env $EnvName=$EnvVal ===" }
    if ($EnvName2 -ne '') { Set-Item -Path ("Env:" + $EnvName2) -Value $EnvVal2; Write-Output "=== [$Tag] env $EnvName2=$EnvVal2 ===" }
    if ($EnvAll -ne '') {
        foreach ($kv in $EnvAll.Split(';')) {
            if ($kv -ne '') {
                $parts = $kv.Split('=')
                Set-Item -Path ("Env:" + $parts[0]) -Value $parts[1]
                Write-Output "=== [$Tag] env $($parts[0])=$($parts[1]) ==="
            }
        }
    }
    Write-Output "=== [$Tag] running test (timeout ${TimeoutSec}s) ==="
    $p = Start-Process -FilePath (Join-Path $workdir 'qwen4_cli.exe') `
        -ArgumentList $CliArgs -WorkingDirectory $workdir -PassThru -NoNewWindow `
        -RedirectStandardOutput (Join-Path $logdir "$Tag.out") `
        -RedirectStandardError  (Join-Path $logdir "$Tag.err")
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        Write-Output "=== [$Tag] TIMEOUT -> killing ==="
        try { & taskkill /PID $p.Id /T /F | Out-Null } catch { }
    } else {
        $exit = $p.ExitCode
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
    try { & taskkill /IM qwen4_cli.exe /F 2>$null | Out-Null } catch { }
    & $manage start 2>&1 | Out-String | Write-Output
    if (Test-Health) {
        Write-Output "=== [$Tag] FINAL HEALTH: OK (200) ==="
    } else {
        Write-Output "=== [$Tag] FINAL HEALTH: FAILED ==="
    }
}
Write-Output "=== [$Tag] DONE exit=$exit ==="
