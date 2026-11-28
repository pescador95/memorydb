
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ScriptDirectory = Split-Path -Parent $MyInvocation.MyCommand.Path
$VersionsFile = Join-Path $ScriptDirectory "..\common\versions.env"

function Write-Log {
    param([string]$Message)

    Write-Host "[go-setup] $Message"
}

function Stop-WithError {
    param([string]$Message)

    throw "[go-setup] ERROR: $Message"
}

function Import-Versions {
    if (-not (Test-Path -LiteralPath $VersionsFile -PathType Leaf)) {
        Stop-WithError "Versions file not found: $VersionsFile"
    }

    $versions = @{}

    foreach ($line in Get-Content -LiteralPath $VersionsFile) {
        $trimmed = $line.Trim()

        if (
            [string]::IsNullOrWhiteSpace($trimmed) -or
            $trimmed.StartsWith("#")
        ) {
            continue
        }

        if ($trimmed -match '^([A-Z0-9_]+)=(.*)$') {
            $versions[$Matches[1]] = $Matches[2].Trim()
        }
    }

    foreach ($required in @(
        "GO_VERSION",
        "GO_WINDOWS_AMD64_SHA256"
    )) {
        if (-not $versions.ContainsKey($required)) {
            Stop-WithError "Missing version setting: $required"
        }
    }

    return $versions
}

function Test-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)

    return $principal.IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator
    )
}

function Get-GoExecutable {
    $programFiles = [Environment]::GetFolderPath("ProgramFiles")

    return Join-Path $programFiles "Go\bin\go.exe"
}

function Get-InstalledGoVersion {
    param(
        [Parameter(Mandatory)]
        [string]$GoExecutable
    )

    if (-not (Test-Path -LiteralPath $GoExecutable -PathType Leaf)) {
        return $null
    }

    $output = & $GoExecutable version 2>&1

    if ($LASTEXITCODE -ne 0) {
        return $null
    }

    if ($output -match '\bgo([0-9]+\.[0-9]+(?:\.[0-9]+)?)\b') {
        return $Matches[1]
    }

    return $null
}

function Install-Go {
    param(
        [Parameter(Mandatory)]
        [string]$Version,

        [Parameter(Mandatory)]
        [string]$ExpectedChecksum
    )

    $fileName = "go$Version.windows-amd64.msi"
    $downloadUrl = "https://go.dev/dl/$fileName"
    $temporaryDirectory = Join-Path ([IO.Path]::GetTempPath()) (
        "memorydb-go-" + [guid]::NewGuid().ToString("N")
    )

    New-Item -ItemType Directory -Path $temporaryDirectory | Out-Null

    $installerPath = Join-Path $temporaryDirectory $fileName

    try {
        Write-Log "Downloading Go $Version for Windows AMD64."

        Invoke-WebRequest `
            -Uri $downloadUrl `
            -OutFile $installerPath `
            -UseBasicParsing

        Write-Log "Validating SHA-256."

        $actualChecksum = (
            Get-FileHash -LiteralPath $installerPath -Algorithm SHA256
        ).Hash.ToLowerInvariant()

        if ($actualChecksum -ne $ExpectedChecksum.ToLowerInvariant()) {
            Stop-WithError "Invalid SHA-256. Expected: $ExpectedChecksum. Obtained: $actualChecksum."
        }

        Write-Log "Installing Go $Version."

        $process = Start-Process `
            -FilePath "msiexec.exe" `
            -ArgumentList @(
                "/i",
                "`"$installerPath`"",
                "/qn",
                "/norestart"
            ) `
            -Wait `
            -PassThru

        if ($process.ExitCode -notin @(0, 3010)) {
            Stop-WithError "MSI installation failed with exit code $($process.ExitCode)."
        }

        if ($process.ExitCode -eq 3010) {
            Write-Log "Windows restart is recommended to complete installation."
        }
    }
    finally {
        if (Test-Path -LiteralPath $temporaryDirectory) {
            Remove-Item -LiteralPath $temporaryDirectory -Recurse -Force
        }
    }
}

function Update-ProcessPath {
    $machinePath = [Environment]::GetEnvironmentVariable(
        "Path",
        [EnvironmentVariableTarget]::Machine
    )

    $goBin = Join-Path (
        [Environment]::GetFolderPath("ProgramFiles")
    ) "Go\bin"

    $entries = @(
        $machinePath -split ";" |
            ForEach-Object { $_.Trim().TrimEnd("\") } |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    )

    if ($entries -notcontains $goBin.TrimEnd("\")) {
        $newPath = (@($entries) + $goBin) -join ";"

        [Environment]::SetEnvironmentVariable(
            "Path",
            $newPath,
            [EnvironmentVariableTarget]::Machine
        )

        Write-Log "Added Go to the machine PATH."
    }

    $currentEntries = @(
        $env:Path -split ";" |
            ForEach-Object { $_.Trim().TrimEnd("\") }
    )

    if ($currentEntries -notcontains $goBin.TrimEnd("\")) {
        $env:Path = "$goBin;$env:Path"
    }
}

function Main {
    if (-not (Test-Administrator)) {
        Stop-WithError "Run PowerShell as Administrator."
    }

    if ([Environment]::Is64BitOperatingSystem -eq $false) {
        Stop-WithError "64-bit Windows is required."
    }

    $versions = Import-Versions
    $version = $versions["GO_VERSION"]
    $checksum = $versions["GO_WINDOWS_AMD64_SHA256"]

    $goExecutable = Get-GoExecutable
    $installedVersion = Get-InstalledGoVersion -GoExecutable $goExecutable

    if ($installedVersion -ne $version) {
        if ($installedVersion) {
            Write-Log "Replacing Go $installedVersion with Go $version."
        }

        Install-Go -Version $version -ExpectedChecksum $checksum
    }
    else {
        Write-Log "Go $version is already installed."
    }

    Update-ProcessPath

    $installedVersion = Get-InstalledGoVersion -GoExecutable $goExecutable

    if ($installedVersion -ne $version) {
        Stop-WithError "Final version validation failed. Expected: $version. Obtained: $installedVersion"
    }

    Write-Host ""
    Write-Log "Go version: $version"
    Write-Log "GOROOT: $(Split-Path -Parent (Split-Path -Parent $goExecutable))"
    Write-Log "Installation completed successfully."
}

Main
