$ErrorActionPreference = "Stop"

$repository = "agent-please/agent-please"
$version = if ($env:AGENT_PLEASE_DAEMON_VERSION) { $env:AGENT_PLEASE_DAEMON_VERSION } else { "latest" }
$installDirectory = if ($env:AGENT_PLEASE_INSTALL_DIR) { $env:AGENT_PLEASE_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA "AgentPlease\bin" }

$architecture = switch ($env:PROCESSOR_ARCHITECTURE) {
    "AMD64" { "x86_64" }
    "ARM64" { "aarch64" }
    default { throw "Unsupported Windows architecture: $env:PROCESSOR_ARCHITECTURE" }
}

$asset = "agent-please-daemon-windows-$architecture.zip"
if ($version -eq "latest") {
    $downloadUrl = "https://github.com/$repository/releases/latest/download/$asset"
} else {
    $downloadUrl = "https://github.com/$repository/releases/download/$version/$asset"
}

$temporaryDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ([System.Guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $temporaryDirectory | Out-Null
try {
    Write-Host "Downloading Agent Please Daemon for Windows ($architecture)..."
    $archivePath = Join-Path $temporaryDirectory $asset
    $checksumPath = "$archivePath.sha256"
    Invoke-WebRequest -Uri $downloadUrl -OutFile $archivePath
    Invoke-WebRequest -Uri "$downloadUrl.sha256" -OutFile $checksumPath

    $expectedChecksum = (Get-Content $checksumPath -Raw).Trim().Split(" ")[0].ToLowerInvariant()
    $actualChecksum = (Get-FileHash -Algorithm SHA256 -Path $archivePath).Hash.ToLowerInvariant()
    if ($actualChecksum -ne $expectedChecksum) {
        throw "Checksum verification failed for $asset"
    }

    Expand-Archive -Path $archivePath -DestinationPath $temporaryDirectory -Force
    & schtasks.exe /End /TN "AgentPleaseDaemon" 2>$null | Out-Null
    Start-Sleep -Milliseconds 500
    New-Item -ItemType Directory -Path $installDirectory -Force | Out-Null
    $executable = Join-Path $installDirectory "agent-please-daemon.exe"
    Copy-Item -Path (Join-Path $temporaryDirectory "agent-please-daemon.exe") -Destination $executable -Force

    Write-Host "Signing in to Agent Please..."
    & $executable login
    if ($LASTEXITCODE -ne 0) { throw "Agent Please sign-in failed." }
    Write-Host "Approving remote control for this device..."
    & $executable approve-remote-access
    if ($LASTEXITCODE -ne 0) { throw "Remote-control approval failed." }
    Write-Host "Installing the per-user logon task..."
    & $executable install
    if ($LASTEXITCODE -ne 0) { throw "Daemon service installation failed." }

    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    if (($userPath -split ";") -notcontains $installDirectory) {
        $updatedPath = if ([string]::IsNullOrEmpty($userPath)) { $installDirectory } else { "$userPath;$installDirectory" }
        [Environment]::SetEnvironmentVariable("Path", $updatedPath, "User")
        Write-Host "Added $installDirectory to the user PATH. Open a new terminal to use agent-please-daemon."
    }
    Write-Host "Agent Please Daemon is installed and ready in Devices."
} finally {
    Remove-Item -Recurse -Force $temporaryDirectory
}