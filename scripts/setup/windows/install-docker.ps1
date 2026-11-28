
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$Distribution,

    [Parameter()]
    [switch]$UpdateWsl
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
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)

    return $principal.IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator
    )
}

function Invoke-Wsl {
    param(
        [Parameter(Mandatory)]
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
        $details = ($output | ForEach-Object { [string]$_ }) -join "`n"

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

function Get-WslDistributionVersion {
    param(
        [Parameter(Mandatory)]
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
        [Parameter(Mandatory)]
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
        [Parameter(Mandatory)]
        [string]$Distro
    )

    $version = Get-WslDistributionVersion -Distro $Distro

    if ($version -ne 2) {
        Stop-WithError "Distribution $Distro uses WSL $version. WSL 2 is required."
    }

    $linuxId = Get-LinuxDistributionId -Distro $Distro

    if ($linuxId -notin @("ubuntu", "debian")) {
        Stop-WithError (
            "Unsupported Linux distribution: $Distro ($linuxId). " +
            "Only Ubuntu and Debian are supported."
        )
    }

    Write-Log "Selected distribution: $Distro (WSL 2, $linuxId)."
}

function Invoke-WslRootScript {
    param(
        [Parameter(Mandatory)]
        [string]$Distro,

        [Parameter(Mandatory)]
        [string]$Script
    )

    $normalizedScript = $Script -replace "`r`n?", "`n"
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($normalizedScript)
    $encoded = [Convert]::ToBase64String($bytes)
    $command = "printf '%s' '$encoded' | base64 -d | bash"

    return @(
        Invoke-Wsl -Arguments @(
            "--distribution", $Distro,
            "--user", "root",
            "--exec", "bash", "-lc", $command
        )
    )
}

function Update-WslIfRequested {
    if (-not $UpdateWsl) {
        Write-Log "Skipping WSL update. Use -UpdateWsl to request it explicitly."
        return
    }

    Write-Log "Updating WSL because -UpdateWsl was specified."

    Invoke-Wsl -Arguments @("--update") | Out-Null

    Write-Log "WSL update completed."
}

function Enable-WslSystemd {
    param(
        [Parameter(Mandatory)]
        [string]$Distro
    )

    $script = @'
set -eu

config="/etc/wsl.conf"
temporary="$(mktemp)"

cleanup() {
    rm -f "$temporary"
}

trap cleanup EXIT

if [ -f "$config" ] && awk '
    BEGIN {
        in_boot = 0
        found_systemd = 0
        invalid_systemd = 0
    }

    /^[[:space:]]*\[/ {
        in_boot = ($0 ~ /^[[:space:]]*\[boot\][[:space:]]*$/)
        next
    }

    in_boot && /^[[:space:]]*systemd[[:space:]]*=/ {
        value = $0
        sub(/^[^=]*=/, "", value)
        gsub(/[[:space:]]/, "", value)

        found_systemd = 1

        if (tolower(value) != "true") {
            invalid_systemd = 1
        }
    }

    END {
        exit !(found_systemd && !invalid_systemd)
    }
' "$config"; then
    printf 'UNCHANGED\n'
    exit 0
fi

if [ -f "$config" ]; then
    awk '
        BEGIN {
            in_boot = 0
            found_boot = 0
            found_systemd = 0
        }

        /^[[:space:]]*\[boot\][[:space:]]*$/ {
            in_boot = 1
            found_boot = 1
            print
            next
        }

        /^[[:space:]]*\[/ {
            if (in_boot && !found_systemd) {
                print "systemd=true"
                found_systemd = 1
            }

            in_boot = 0
        }

        {
            if (
                in_boot &&
                $0 ~ /^[[:space:]]*systemd[[:space:]]*=/
            ) {
                if (!found_systemd) {
                    print "systemd=true"
                    found_systemd = 1
                }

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

printf 'CHANGED\n'
'@

    Write-Log "Checking systemd configuration in $Distro."

    $result = @(
        Invoke-WslRootScript -Distro $Distro -Script $script
    )

    $status = ($result -join "").Trim()

    switch ($status) {
        "UNCHANGED" {
            Write-Log "systemd is already enabled. No configuration change required."
            return $false
        }

        "CHANGED" {
            Write-Log "systemd configuration was updated."
            return $true
        }

        default {
            Stop-WithError "Unexpected systemd configuration result: $status"
        }
    }
}

function Stop-WslDistribution {
    param(
        [Parameter(Mandatory)]
        [string]$Distro
    )

    Write-Log "Restarting $Distro to apply the systemd configuration change."

    Invoke-Wsl -Arguments @(
        "--terminate", $Distro
    ) | Out-Null
}

function Test-DockerPackages {
    param(
        [Parameter(Mandatory)]
        [string]$Distro
    )

    $script = @'
set -eu

packages="
docker-ce
docker-ce-cli
containerd.io
docker-buildx-plugin
docker-compose-plugin
"

missing=0

for package in $packages; do
    status="$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null || true)"

    if [ "$status" != "installed" ]; then
        printf 'Missing Docker package: %s\n' "$package"
        missing=1
    fi
done

if [ "$missing" -eq 0 ]; then
    printf 'INSTALLED\n'
else
    printf 'MISSING\n'
fi
'@

    $result = @(
        Invoke-WslRootScript -Distro $Distro -Script $script
    )

    $output = ($result -join "`n").Trim()

    if ($output -match '(?m)^MISSING$') {
        Write-Log "Docker packages are incomplete."
        return $false
    }

    if ($output -match '(?m)^INSTALLED$') {
        Write-Log "All Docker Engine packages are already installed."
        return $true
    }

    Stop-WithError "Unable to determine Docker package installation status: $output"
}

function Install-DockerInDistribution {
    param(
        [Parameter(Mandatory)]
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

    Write-Log "Installing Docker Engine in $Distro."

    Invoke-Wsl -Arguments @(
        "--distribution", $Distro,
        "--user", "root",
        "--exec", "bash", "-lc", $command
    ) | Out-Null
}

function Start-AndVerifyDocker {
    param(
        [Parameter(Mandatory)]
        [string]$Distro
    )

    $script = @'
set -eu

if [ "$(ps -p 1 -o comm= | tr -d '[:space:]')" != "systemd" ]; then
    printf '%s\n' "systemd is not active as PID 1." >&2
    exit 1
fi

if ! command -v systemctl >/dev/null 2>&1; then
    printf '%s\n' "systemctl was not found." >&2
    exit 1
fi

systemctl enable --now docker

if ! systemctl is-active --quiet docker; then
    systemctl status docker --no-pager || true
    printf '%s\n' "Docker service is not active." >&2
    exit 1
fi

docker --version
containerd --version
docker buildx version
docker compose version
docker info --format 'Docker Engine active: {{.ServerVersion}}'
'@

    Write-Log "Ensuring Docker service is enabled and active."

    $result = @(
        Invoke-WslRootScript -Distro $Distro -Script $script
    )

    foreach ($line in $result) {
        Write-Log ([string]$line)
    }

    Write-Log "Docker Engine validated."
}

function Main {
    if (-not (Test-Administrator)) {
        Stop-WithError "Run PowerShell as Administrator."
    }

    if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
        Stop-WithError "WSL is not installed or wsl.exe is unavailable."
    }

    Assert-SupportedDistribution -Distro $Distribution

    Update-WslIfRequested

    $systemdChanged = Enable-WslSystemd -Distro $Distribution

    if ($systemdChanged) {
        Stop-WslDistribution -Distro $Distribution
    }
    else {
        Write-Log "No WSL distribution restart required."
    }

    $dockerInstalled = Test-DockerPackages -Distro $Distribution

    if (-not $dockerInstalled) {
        Install-DockerInDistribution -Distro $Distribution
    }
    else {
        Write-Log "Reusing the existing Docker Engine installation."
    }

    Start-AndVerifyDocker -Distro $Distribution

    Write-Host ""
    Write-Log "Docker Engine is ready in $Distribution."
    Write-Log "Process completed successfully."
}

Main
