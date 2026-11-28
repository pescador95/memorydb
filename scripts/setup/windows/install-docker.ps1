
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

    Write-Host "[docker-setup] $Message"
}

function Stop-WithError {
    param([string]$Message)

    throw "[docker-setup] ERROR: $Message"
}

function Test-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)

    return $principal.IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator
    )
}

function Invoke-Wsl {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments
    )

    $previousErrorActionPreference = $ErrorActionPreference

    try {
        $ErrorActionPreference = "Continue"

        $output = @(& wsl.exe @Arguments)
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    if ($exitCode -ne 0) {
        Stop-WithError "Command failed: wsl.exe $($Arguments -join ' ') (exit code: $exitCode)"
    }

    return @(
        $output | ForEach-Object {
            ([string]$_) -replace "`0", ""
        }
    )
}

function Get-WslDistributionVersion {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Distro
    )

    $output = @(
        Invoke-Wsl -Arguments @("--list", "--verbose")
    )

    $pattern = '^\s*\*?\s*' +
        [regex]::Escape($Distro) +
        '\s+(?:Running|Stopped)\s+(?<Version>[12])\s*$'

    foreach ($line in $output) {
        $normalizedLine = ([string]$line -replace "`0", "").Trim()

        if ($normalizedLine -match $pattern) {
            return [int]$Matches["Version"]
        }
    }

    Stop-WithError "WSL distribution not found: $Distro"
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
        Stop-WithError "Could not determine Linux distribution ID for $Distro."
    }

    return ($idLine -replace '^ID=', '').Trim('"', "'").ToLowerInvariant()
}

function Assert-SupportedDistribution {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Distro
    )

    $version = Get-WslDistributionVersion -Distro $Distro

    if ($version -ne 2) {
        Stop-WithError "Distribution $Distro uses WSL $version. WSL 2 is required."
    }

    $linuxId = Get-LinuxDistributionId -Distro $Distro

    if ($linuxId -notin @("ubuntu", "debian")) {
        Stop-WithError "Unsupported Linux distribution: $Distro ($linuxId). Only Ubuntu and Debian are supported."
    }

    Write-Log "Selected distribution: $Distro (WSL 2, $linuxId)."
}

function Invoke-WslRootScript {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Distro,

        [Parameter(Mandatory = $true)]
        [string]$Script
    )

    $normalizedScript = $Script -replace "`r`n?", "`n"
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($normalizedScript)
    $encoded = [Convert]::ToBase64String($bytes)
    $command = "printf '%s' '$encoded' | base64 -d | bash"

    Invoke-Wsl -Arguments @(
        "--distribution", $Distro,
        "--user", "root",
        "--exec", "bash", "-lc", $command
    ) | Out-Null
}

function Enable-WslSystemd {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Distro
    )

    $script = @'
set -eu

config="/etc/wsl.conf"
temporary="$(mktemp)"

if [ -f "$config" ]; then
    awk '
        BEGIN {
            in_boot = 0
            found_boot = 0
            found_systemd = 0
        }

        /^\[boot\][[:space:]]*$/ {
            in_boot = 1
            found_boot = 1
            print
            next
        }

        /^\[/ {
            if (in_boot && !found_systemd) {
                print "systemd=true"
                found_systemd = 1
            }

            in_boot = 0
        }

        {
            if (in_boot && $0 ~ /^[[:space:]]*systemd[[:space:]]*=/) {
                print "systemd=true"
                found_systemd = 1
                next
            }

            print
        }

        END {
            if (!found_boot) {
                print ""
                print "[boot]"
                print "systemd=true"
            } else if (in_boot && !found_systemd) {
                print "systemd=true"
            }
        }
    ' "$config" > "$temporary"
else
    printf '[boot]\nsystemd=true\n' > "$temporary"
fi

install -m 0644 "$temporary" "$config"
rm -f "$temporary"
'@

    Write-Log "Configuring systemd in $Distro."
    Invoke-WslRootScript -Distro $Distro -Script $script
}

function Stop-WslDistribution {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Distro
    )

    Write-Log "Restarting $Distro to apply systemd configuration."

    Invoke-Wsl -Arguments @(
        "--terminate", $Distro
    ) | Out-Null
}

function Install-DockerInDistribution {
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

    $linuxScript = "$linuxDirectory/../linux/install-docker.sh"
    $quotedScript = "'" + $linuxScript.Replace("'", "'\''") + "'"
    $command = "bash $quotedScript"

    Write-Log "Running Docker installer in $Distro."

    Invoke-Wsl -Arguments @(
        "--distribution", $Distro,
        "--user", "root",
        "--exec", "bash", "-lc", $command
    ) | Out-Null
}

function Main {
    if (-not (Test-Administrator)) {
        Stop-WithError "Run PowerShell as Administrator."
    }

    if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
        Stop-WithError "WSL is not installed or wsl.exe is unavailable."
    }

    Write-Log "Updating WSL."
    Invoke-Wsl -Arguments @("--update") | Out-Null

    Assert-SupportedDistribution -Distro $Distribution

    Enable-WslSystemd -Distro $Distribution
    Stop-WslDistribution -Distro $Distribution
    Install-DockerInDistribution -Distro $Distribution

    Write-Host ""
    Write-Log "Docker Engine installed in $Distribution."
    Write-Log "Process completed successfully."
}

Main
