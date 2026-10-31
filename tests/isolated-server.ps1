param([string]$FXServer = 'C:/FiveMDev/CAEP_NEXT/server/FXServer.exe', [string]$LicenseConfig)
$ErrorActionPreference = 'Stop'
$resource = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$repo = (Resolve-Path -LiteralPath (Join-Path $resource '../../..')).Path
$sandbox = Join-Path $PSScriptRoot 'artifacts/runtime'
[System.IO.Directory]::CreateDirectory((Join-Path $sandbox 'resources')) | Out-Null
$links = @{
    ExHFSM = $resource
    ox_lib = (Join-Path $repo '[ox]/ox_lib')
    ExHFSMProbe = (Join-Path $PSScriptRoot 'cfx/ExHFSMProbe')
    ExHFSMObserver = (Join-Path $PSScriptRoot 'cfx/ExHFSMObserver')
    ExHFSMExample = (Join-Path $resource 'examples/ExHFSMExample')
}
foreach ($name in $links.Keys) {
    $link = Join-Path $sandbox "resources/$name"
    if (-not (Test-Path -LiteralPath $link)) {
        node (Join-Path $PSScriptRoot 'junction.mjs') $links[$name] $link
        if ($LASTEXITCODE -ne 0) { throw "Cannot create test resource junction: $name" }
    }
}
$cfg = @'
endpoint_add_tcp "127.0.0.1:32190"
endpoint_add_udp "127.0.0.1:32190"
sv_hostname "ExHFSM isolated validation"
sv_maxclients 1
sv_lan 1
set sv_fxdkMode 1
set sv_master1 ""
set exhfsm_test_autostop 1
add_ace resource.ExHFSMObserver command.quit allow
ensure ox_lib
ensure ExHFSM
ensure ExHFSMObserver
ensure ExHFSMProbe
ensure ExHFSMExample
'@
[System.IO.File]::WriteAllText((Join-Path $sandbox 'server.cfg'), $cfg)
if ($LicenseConfig) {
    # Reuse the local server credential only for Cfx authentication. Never print it
    # or put it on the process command line. artifacts/ is gitignored.
    $licenseLine = [System.IO.File]::ReadAllLines((Resolve-Path -LiteralPath $LicenseConfig).Path) |
        Where-Object { $_ -match '^\s*(set\s+)?sv_licenseKey\s+' } | Select-Object -First 1
    if (-not $licenseLine) { throw 'No sv_licenseKey setting in the selected config.' }
    [System.IO.File]::AppendAllText((Join-Path $sandbox 'server.cfg'), "`r`n" + $licenseLine + "`r`n")
}
Set-Location -LiteralPath $sandbox
try {
    $outFile = Join-Path $sandbox 'stdout.log'
    $errFile = Join-Path $sandbox 'stderr.log'
    # ProcessStartInfo treats FiveM's [category] folders literally.
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $FXServer
    $startInfo.Arguments = '+set sv_fxdkMode 1 +exec server.cfg'
    $startInfo.WorkingDirectory = $sandbox
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.RedirectStandardInput = $true
    $process = [System.Diagnostics.Process]::Start($startInfo)
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    $timedOut = -not $process.WaitForExit(25000)
    if ($timedOut) { Stop-Process -Id $process.Id }
    [System.IO.File]::WriteAllText($outFile, $stdout.Result)
    [System.IO.File]::WriteAllText($errFile, $stderr.Result)
    Write-Output $stdout.Result
    Write-Output $stderr.Result
    if ($timedOut) { throw 'Isolated server timed out after 25 seconds.' }
    foreach ($marker in @(
        'PASS nested references, owner, reentry, throw, Wait, stale handles',
        'PASS auto scheduler and driver isolation',
        'PASS read/write owner isolation',
        'PASS owner-stop invalidates handle',
        'PASS delayed exit, stale signal, restart, forced poll wins trigger'
    )) {
        if (-not $stdout.Result.Contains($marker)) { throw "Missing Cfx validation marker: $marker" }
    }
    if ($stdout.Result -match '\[ExHFSM[^\r\n]*\] FAIL') { throw 'Cfx probe reported a failure.' }
}
finally { [System.IO.File]::WriteAllText((Join-Path $sandbox 'server.cfg'), $cfg) }
