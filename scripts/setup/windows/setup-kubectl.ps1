
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$Distribution
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Write-Log {
    param([string]$Message)

    Write-Host "[kubectl-setup] $Message"
}

function Stop-WithError {
    param([string]$Message)

    throw "[kubectl-setup] ERROR: $Message"
}

function Invoke-Wsl {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments
    )

    $previousErrorActionPreference = $ErrorActionPreference

    try {
        $ErrorActionPreference = "Continue"

        $output = @(& wsl.exe @Arguments 2>&1)
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    if ($exitCode -ne 0) {
        $details = ($output | ForEach-Object {
            ([string]$_ -replace "`0", "").Trim()
        } | Where-Object {
            -not [string]::IsNullOrWhiteSpace($_)
        }) -join " "

        Stop-WithError (
            "Command failed: wsl.exe $($Arguments -join ' ') " +
            "(exit code: $exitCode). $details"
        )
    }

    return @(
        $output | ForEach-Object {
            ([string]$_) -replace "`0", ""
        }
    )
}

function Get-WslDistribution {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name
    )

    $output = @(
        Invoke-Wsl -Arguments @("--list", "--verbose")
    )

    $escapedName = [regex]::Escape($Name)
    $pattern = "^\s*\*?\s*$escapedName\s+(?<State>Running|Stopped)\s+(?<Version>[12])\s*$"

    foreach ($line in $output) {
        $normalizedLine = ([string]$line -replace "`0", "").Trim()

        if ($normalizedLine -match $pattern) {
            return [PSCustomObject]@{
                Name    = $Name
                State   = $Matches["State"]
                Version = [int]$Matches["Version"]
            }
        }
    }

    return $null
}

function Get-LinuxDistributionId {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Distro
    )

    $output = @(
        Invoke-Wsl -Arguments @(
            "--distribution", $Distro,
            "--exec", "cat", "/etc/os-release"
        )
    )

    $idLine = $output |
        Where-Object { $_ -match '^ID=' } |
        Select-Object -First 1

    if (-not $idLine) {
        return $null
    }

    return ($idLine -replace '^ID=', '').Trim('"', "'").ToLowerInvariant()
}

function Resolve-Distribution {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name
    )

    $distributionInfo = Get-WslDistribution -Name $Name

    if ($null -eq $distributionInfo) {
        Stop-WithError "WSL distribution not found: $Name"
    }

    if ($distributionInfo.Version -ne 2) {
        Stop-WithError "WSL 2 is required. Distribution '$Name' is using WSL $($distributionInfo.Version)."
    }

    $linuxId = Get-LinuxDistributionId -Distro $Name

    if ($linuxId -notin @("ubuntu", "debian")) {
        Stop-WithError "Unsupported Linux distribution '$Name'. Supported distributions: Ubuntu and Debian. Detected ID: '$linuxId'."
    }

    return $distributionInfo
}

function Install-KubectlInDistribution {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Distro
    )

    $output = @(
        Invoke-Wsl -Arguments @(
            "--distribution", $Distro,
            "--exec", "wslpath", "-u", $PSScriptRoot
        )
    )

    $linuxDirectory = ($output -join "").Trim()

    if ([string]::IsNullOrWhiteSpace($linuxDirectory)) {
        Stop-WithError "Could not resolve project directory in $Distro."
    }

    $linuxScript = "$linuxDirectory/../linux/setup-kubectl.sh"

    $quotedScript = "'" + $linuxScript.Replace("'", "'\''") + "'"
    $command = "bash $quotedScript"

    Write-Log "Running Linux installer in $Distro."

    Invoke-Wsl -Arguments @(
        "--distribution", $Distro,
        "--exec", "bash", "-lc", $command
    ) | Out-Null

    Write-Log "kubectl installation command completed in $Distro."
}

function Main {
    if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
        Stop-WithError "WSL is not installed or wsl.exe is unavailable."
    }

    Write-Log "Validating distribution: $Distribution"

    $distributionInfo = Resolve-Distribution -Name $Distribution

    Write-Log "Distribution: $($distributionInfo.Name)"
    Write-Log "WSL version: $($distributionInfo.Version)"
    Write-Log "State: $($distributionInfo.State)"

    Install-KubectlInDistribution -Distro $distributionInfo.Name

    Write-Host ""
    Write-Log "kubectl setup completed successfully."
}

Main
