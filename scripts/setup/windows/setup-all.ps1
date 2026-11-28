
[CmdletBinding()]
param(
    [Parameter()]
    [string]$Distribution,

    [Parameter()]
    [switch]$SkipWindowsGo
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ScriptDirectory = $PSScriptRoot
$SetupDirectory = Split-Path -Parent $ScriptDirectory

$Steps = [System.Collections.Generic.List[object]]::new()

function Write-Log {
    param([string]$Message)

    Write-Host "[memorydb-setup] $Message"
}

function Stop-WithError {
    param([string]$Message)

    throw "[memorydb-setup] ERROR: $Message"
}

function Test-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)

    return $principal.IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator
    )
}

function Add-StepResult {
    param(
        [string]$Name,
        [string]$Status,
        [string]$Details = ""
    )

    $Steps.Add([PSCustomObject]@{
        Name    = $Name
        Status  = $Status
        Details = $Details
    })
}

function Invoke-Step {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [scriptblock]$Action
    )

    Write-Host ""
    Write-Log "=================================================="
    Write-Log "Starting: $Name"
    Write-Log "=================================================="

    try {
        & $Action

        Add-StepResult -Name $Name -Status "SUCCESS"

        Write-Log "Completed: $Name"
    }
    catch {
        Add-StepResult `
            -Name $Name `
            -Status "FAILED" `
            -Details $_.Exception.Message

        Write-Host "[memorydb-setup] FAILED: $Name" -ForegroundColor Red
        throw
    }
}

function Invoke-Wsl {
    param(
        [Parameter(Mandatory)]
        [string[]]$Arguments
    )

    $previousErrorActionPreference = $ErrorActionPreference

    try {
        $ErrorActionPreference = "Continue"
        & wsl.exe @Arguments
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    if ($exitCode -ne 0) {
        Stop-WithError "WSL command failed with exit code $exitCode."
    }
}

function Invoke-WslOutput {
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

    $result = ($output | ForEach-Object { [string]$_ }) -join "`n"

    if ($exitCode -ne 0) {
        Stop-WithError "WSL command failed with exit code $exitCode. Output: $result"
    }

    return $result.Trim()
}

function Get-WslDistributions {
    $output = @(
        & wsl.exe --list --verbose
    )

    if ($LASTEXITCODE -ne 0) {
        Stop-WithError "Unable to list WSL distributions."
    }

    $distributions = [System.Collections.Generic.List[object]]::new()

    foreach ($line in $output) {
        # Remove NUL characters returned by the native WSL command.
        $normalizedLine = ([string]$line -replace "`0", "").Trim()

        if ([string]::IsNullOrWhiteSpace($normalizedLine)) {
            continue
        }

        $pattern = '^\s*(?<Default>\*)?\s*(?<Name>.+?)\s+(?<State>Running|Stopped)\s+(?<Version>[12])\s*$'

        if (
            $normalizedLine -match
            [regex]::new(
                $pattern,
                [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
            )
        ) {
            $distributions.Add([PSCustomObject]@{
                Name    = $Matches["Name"].Trim()
                State   = $Matches["State"]
                Version = [int]$Matches["Version"]
                Default = [bool]$Matches["Default"]
            })
        }
    }

    return $distributions.ToArray()
}

function Get-WslDistributionId {
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    $output = @(
        & wsl.exe --distribution $Name --exec cat /etc/os-release
    )

    if ($LASTEXITCODE -ne 0) {
        Stop-WithError "Unable to read /etc/os-release from $Name."
    }

    $idLine = $output |
        Where-Object { $_ -match '^ID=' } |
        Select-Object -First 1

    if (-not $idLine) {
        Stop-WithError "Unable to determine Linux distribution ID for $Name."
    }

    return ($idLine -replace '^ID=', '').Trim('"', "'").ToLowerInvariant()
}

function Select-WslDistribution {
    param(
        [Parameter(Mandatory)]
        [object[]]$Candidates
    )

    if ($Candidates.Count -eq 0) {
        Stop-WithError "No supported WSL distribution is available."
    }

    Write-Host ""
    Write-Log "Multiple supported WSL distributions were found."
    Write-Log "Select the distribution for MemoryDB setup:"

    for ($index = 0; $index -lt $Candidates.Count; $index++) {
        $candidate = $Candidates[$index]

        Write-Host (
            "  [{0}] {1} ({2}, WSL {3})" -f
            ($index + 1),
            $candidate.Name,
            $candidate.State,
            $candidate.Version
        )
    }

    Write-Host ""

    if (-not [Environment]::UserInteractive) {
        Stop-WithError "Multiple distributions found. Specify -Distribution explicitly."
    }

    $selection = Read-Host "Enter the distribution number"

    $selectedIndex = 0

    if (
        -not [int]::TryParse($selection, [ref]$selectedIndex) -or
        $selectedIndex -lt 1 -or
        $selectedIndex -gt $Candidates.Count
    ) {
        Stop-WithError "Invalid distribution selection."
    }

    return $Candidates[$selectedIndex - 1].Name
}

function Resolve-WslDistribution {
    param(
        [string]$RequestedDistribution
    )

    $allDistributions = @(Get-WslDistributions)

    if ($allDistributions.Count -eq 0) {
        Stop-WithError "No WSL distributions were found."
    }

    # Explicit selection takes precedence over automatic detection.
    if (-not [string]::IsNullOrWhiteSpace($RequestedDistribution)) {
        $selected = $allDistributions |
            Where-Object {
                $_.Name -ieq $RequestedDistribution.Trim()
            } |
            Select-Object -First 1

        if (-not $selected) {
            $available = ($allDistributions.Name -join ", ")

            Stop-WithError (
                "WSL distribution not found: $RequestedDistribution. " +
                "Available distributions: $available"
            )
        }

        if ($selected.Version -ne 2) {
            Stop-WithError "$($selected.Name) must use WSL 2."
        }

        $linuxId = Get-WslDistributionId -Name $selected.Name

        if ($linuxId -notin @("ubuntu", "debian")) {
            Stop-WithError "Unsupported WSL distribution: $linuxId."
        }

        Write-Log "Distribution explicitly selected: $($selected.Name)"

        return $selected.Name
    }

    # Automatic selection supports Ubuntu and Debian distributions.
    # Internal distributions such as docker-desktop are excluded.
    $candidates = @(
        $allDistributions |
            Where-Object {
                $_.Version -eq 2 -and
                $_.Name -match '^(?i:ubuntu|debian)(?:[-_. ].*)?$'
            }
    )

    if ($candidates.Count -eq 0) {
        Stop-WithError (
            "No supported Ubuntu or Debian WSL 2 distribution was found. " +
            "Install one or specify an existing supported distribution using -Distribution."
        )
    }

    $runningCandidates = @(
        $candidates |
            Where-Object { $_.State -eq "Running" }
    )

    if ($runningCandidates.Count -eq 1) {
        $selected = $runningCandidates[0]
    }
    elseif ($runningCandidates.Count -gt 1) {
        $selectedName = Select-WslDistribution -Candidates $runningCandidates

        $selected = $runningCandidates |
            Where-Object { $_.Name -eq $selectedName } |
            Select-Object -First 1
    }
    elseif ($candidates.Count -eq 1) {
        $selected = $candidates[0]
    }
    else {
        $selectedName = Select-WslDistribution -Candidates $candidates

        $selected = $candidates |
            Where-Object { $_.Name -eq $selectedName } |
            Select-Object -First 1
    }

    $linuxId = Get-WslDistributionId -Name $selected.Name

    if ($linuxId -notin @("ubuntu", "debian")) {
        Stop-WithError "Unsupported WSL distribution: $linuxId."
    }

    Write-Log "Distribution automatically selected: $($selected.Name)"
    Write-Log "WSL state: $($selected.State)"
    Write-Log "WSL version: $($selected.Version)"
    Write-Log "Linux distribution ID: $linuxId"

    return $selected.Name
}

function Get-LinuxScriptPath {
    $output = @(
        & wsl.exe --distribution $Distribution --exec wslpath -u $ScriptDirectory
    )

    if ($LASTEXITCODE -ne 0) {
        Stop-WithError "Unable to resolve the setup directory inside WSL."
    }

    $linuxDirectory = ($output -join "").Trim()

    if ([string]::IsNullOrWhiteSpace($linuxDirectory)) {
        Stop-WithError "WSL returned an empty setup directory."
    }

    return $linuxDirectory
}

function Invoke-LinuxSetupScript {
    param(
        [Parameter(Mandatory)]
        [string]$ScriptName
    )

    $linuxDirectory = Get-LinuxScriptPath
    $linuxScript = "$linuxDirectory/../linux/$ScriptName"

    $quotedScript = "'" + $linuxScript.Replace("'", "'\''") + "'"

    # Do not depend on the login shell loading Go's profile configuration.
    $command = "export PATH='/usr/local/go/bin':`$PATH; bash $quotedScript"

    Invoke-Wsl -Arguments @(
        "--distribution", $Distribution,
        "--exec", "bash", "-lc", $command
    )
}

function Import-Versions {
    $versionsFile = Join-Path $SetupDirectory "common\versions.env"

    if (-not (Test-Path -LiteralPath $versionsFile -PathType Leaf)) {
        Stop-WithError "Versions file not found: $versionsFile"
    }

    $versions = @{}

    foreach ($line in Get-Content -LiteralPath $versionsFile) {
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
        "KIND_VERSION",
        "KIND_NODE_IMAGE",
        "KUBECTL_VERSION",
        "PROTOC_VERSION",
        "PROTOC_GEN_GO_VERSION"
    )) {
        if (-not $versions.ContainsKey($required)) {
            Stop-WithError "Missing version setting: $required"
        }
    }

    return $versions
}

function Get-WindowsGoBin {
    $goBinOutput = & go env GOBIN 2>&1

    if ($LASTEXITCODE -ne 0) {
        Stop-WithError "Unable to query Windows Go GOBIN: $goBinOutput"
    }

    $goBin = ($goBinOutput | Out-String).Trim()

    if (-not $goBin) {
        $goPathOutput = & go env GOPATH 2>&1

        if ($LASTEXITCODE -ne 0) {
            Stop-WithError "Unable to query Windows Go GOPATH: $goPathOutput"
        }

        $goPath = ($goPathOutput | Out-String).Trim()

        if (-not $goPath) {
            Stop-WithError "Windows Go returned an empty GOPATH."
        }

        $goBin = Join-Path (($goPath -split ';')[0]) "bin"
    }

    return $goBin
}

function Test-WindowsGo {
    param([string]$ExpectedVersion)

    $goExecutable = Join-Path $env:ProgramFiles "Go\bin\go.exe"

    if (-not (Test-Path -LiteralPath $goExecutable -PathType Leaf)) {
        Stop-WithError "Windows Go executable not found."
    }

    $output = & $goExecutable version

    if (
        $LASTEXITCODE -ne 0 -or
        $output -notmatch "go$([regex]::Escape($ExpectedVersion))\b"
    ) {
        Stop-WithError "Windows Go version validation failed. Expected: $ExpectedVersion."
    }

    Write-Log "Windows Go validated: $output"
}

function Test-LinuxGo {
    param([string]$ExpectedVersion)

    $output = Invoke-WslOutput -Arguments @(
        "--distribution", $Distribution,
        "--exec", "/usr/local/go/bin/go", "version"
    )

    if ($output -notmatch "go$([regex]::Escape($ExpectedVersion))\b") {
        Stop-WithError "Linux Go version validation failed. Expected: $ExpectedVersion. Obtained: $output"
    }

    Write-Log "Linux Go validated: $output"
}

function Test-WindowsProtobuf {
    param(
        [string]$ExpectedProtocVersion,
        [string]$ExpectedPluginVersion
    )

    $protocCommand = Get-Command protoc -ErrorAction SilentlyContinue

    if (-not $protocCommand) {
        Stop-WithError "Windows protoc was not found in PATH."
    }

    $protocExecutable = $protocCommand.Source

    if ([string]::IsNullOrWhiteSpace($protocExecutable)) {
        $protocExecutable = $protocCommand.Path
    }

    if ([string]::IsNullOrWhiteSpace($protocExecutable)) {
        Stop-WithError "Unable to resolve the Windows protoc executable path."
    }

    $protocOutput = (
        & $protocExecutable --version 2>&1 | Out-String
    ).Trim()

    if (
        $LASTEXITCODE -ne 0 -or
        $protocOutput -ne "libprotoc $ExpectedProtocVersion"
    ) {
        Stop-WithError "Windows protoc validation failed. Expected: libprotoc $ExpectedProtocVersion. Obtained: $protocOutput"
    }

    $goBin = Get-WindowsGoBin
    $pluginExecutable = Join-Path $goBin "protoc-gen-go.exe"

    if (-not (Test-Path -LiteralPath $pluginExecutable -PathType Leaf)) {
        Stop-WithError "Windows protoc-gen-go executable not found: $pluginExecutable"
    }

    $pluginOutput = (
        & $pluginExecutable --version 2>&1 | Out-String
    ).Trim()

    $expectedPluginOutput = "protoc-gen-go.exe $ExpectedPluginVersion"

    if (
        $LASTEXITCODE -ne 0 -or
        $pluginOutput -ne $expectedPluginOutput
    ) {
        Stop-WithError "Windows protoc-gen-go validation failed. Expected: $expectedPluginOutput. Obtained: $pluginOutput"
    }

    Write-Log "Windows protoc validated: $protocOutput"
    Write-Log "Windows protoc-gen-go validated: $pluginOutput"
}

function Test-LinuxProtobuf {
    param(
        [string]$ExpectedProtocVersion,
        [string]$ExpectedPluginVersion
    )

    $homeDirectory = Invoke-WslOutput -Arguments @(
        "--distribution", $Distribution,
        "--exec", "printenv", "HOME"
    )

    if ([string]::IsNullOrWhiteSpace($homeDirectory)) {
        Stop-WithError "Unable to resolve the Linux home directory."
    }

    $protocExecutable = (
        "$homeDirectory/.local/opt/protobuf/" +
        "$ExpectedProtocVersion/bin/protoc"
    )

    $goBin = Invoke-WslOutput -Arguments @(
        "--distribution", $Distribution,
        "--exec", "/usr/local/go/bin/go", "env", "GOBIN"
    )

    if ([string]::IsNullOrWhiteSpace($goBin)) {
        $goPath = Invoke-WslOutput -Arguments @(
            "--distribution", $Distribution,
            "--exec", "/usr/local/go/bin/go", "env", "GOPATH"
        )

        if ([string]::IsNullOrWhiteSpace($goPath)) {
            Stop-WithError "Unable to resolve Linux Go GOPATH."
        }

        $goBin = "$(($goPath -split ':')[0])/bin"
    }

    $pluginExecutable = "$goBin/protoc-gen-go"

    $protocOutput = Invoke-WslOutput -Arguments @(
        "--distribution", $Distribution,
        "--exec", $protocExecutable, "--version"
    )

    $expectedProtocOutput = "libprotoc $ExpectedProtocVersion"

    if ($protocOutput -ne $expectedProtocOutput) {
        Stop-WithError (
            "Linux protoc validation failed. " +
            "Expected: $expectedProtocOutput. Obtained: $protocOutput"
        )
    }

    $pluginOutput = Invoke-WslOutput -Arguments @(
        "--distribution", $Distribution,
        "--exec", $pluginExecutable, "--version"
    )

    $expectedPluginOutput = "protoc-gen-go $ExpectedPluginVersion"

    if ($pluginOutput -ne $expectedPluginOutput) {
        Stop-WithError (
            "Linux protoc-gen-go validation failed. " +
            "Expected: $expectedPluginOutput. Obtained: $pluginOutput"
        )
    }

    Write-Log "Linux protoc validated: $protocOutput"
    Write-Log "Linux protoc-gen-go validated: $pluginOutput"
}

function Test-Docker {
    Invoke-Wsl -Arguments @(
        "--distribution", $Distribution,
        "--exec", "docker", "info"
    )

    Invoke-Wsl -Arguments @(
        "--distribution", $Distribution,
        "--exec", "docker", "compose", "version"
    )

    Write-Log "Docker daemon and Compose are accessible."
}

function Test-Kind {
    param([string]$ExpectedVersion)

    $output = Invoke-WslOutput -Arguments @(
        "--distribution", $Distribution,
        "--exec", "kind", "version"
    )

    if (
        $output -notmatch "^kind v$([regex]::Escape($ExpectedVersion))(\s|$)"
    ) {
        Stop-WithError "Kind version validation failed. Expected: $ExpectedVersion. Obtained: $output"
    }

    Write-Log "Kind validated: $output"
}

function Test-Kubectl {
    param([string]$ExpectedVersion)

    $output = Invoke-WslOutput -Arguments @(
        "--distribution", $Distribution,
        "--exec", "kubectl", "version", "--client"
    )

    if (
        $output -notmatch "Client Version: v$([regex]::Escape($ExpectedVersion))\b"
    ) {
        Stop-WithError "kubectl version validation failed. Expected: $ExpectedVersion. Obtained: $output"
    }

    Write-Log "kubectl validated: v$ExpectedVersion"
}

function Test-Cluster {
    param(
        [string]$ExpectedNodeImage
    )

    $clusterOutput = @(
        & wsl.exe --distribution $Distribution --exec kind get clusters
    )

    if ($LASTEXITCODE -ne 0) {
        Stop-WithError "Unable to list Kind clusters."
    }

    $clusters = @(
        $clusterOutput |
            ForEach-Object { ([string]$_).Trim() } |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    )

    if ($clusters -contains "memorydb") {
        Write-Log "Cluster memorydb already exists. Reusing it."
    }
    else {
        Write-Log "Creating Kind cluster memorydb."

        Invoke-Wsl -Arguments @(
            "--distribution", $Distribution,
            "--exec", "kind",
            "create", "cluster",
            "--name", "memorydb",
            "--image", $ExpectedNodeImage,
            "--wait", "120s"
        )
    }

    Invoke-Wsl -Arguments @(
        "--distribution", $Distribution,
        "--exec", "kubectl",
        "--context", "kind-memorydb",
        "wait", "--for=condition=Ready",
        "node", "--all",
        "--timeout=120s"
    )

    Invoke-Wsl -Arguments @(
        "--distribution", $Distribution,
        "--exec", "kubectl",
        "--context", "kind-memorydb",
        "cluster-info"
    )

    Invoke-Wsl -Arguments @(
        "--distribution", $Distribution,
        "--exec", "kubectl",
        "--context", "kind-memorydb",
        "get", "nodes", "-o", "wide"
    )

    Invoke-Wsl -Arguments @(
        "--distribution", $Distribution,
        "--exec", "kubectl",
        "--context", "kind-memorydb",
        "get", "pods", "-A"
    )

    Write-Log "Waiting for CoreDNS deployment to become available."

    Invoke-Wsl -Arguments @(
        "--distribution", $Distribution,
        "--exec", "kubectl",
        "--context", "kind-memorydb",
        "--namespace", "kube-system",
        "rollout", "status",
        "deployment/coredns",
        "--timeout=180s"
    )

    Write-Log "Kubernetes cluster validation completed."
}

function Show-Summary {
    Write-Host ""
    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host " MEMORYDB SETUP PIPELINE SUMMARY" -ForegroundColor Cyan
    Write-Host "==================================================" -ForegroundColor Cyan

    foreach ($step in $Steps) {
        $color = if ($step.Status -eq "SUCCESS") {
            "Green"
        }
        else {
            "Red"
        }

        Write-Host ("[{0}] {1}" -f $step.Status, $step.Name) -ForegroundColor $color

        if ($step.Details) {
            Write-Host "       $($step.Details)"
        }
    }

    $successCount = @($Steps | Where-Object Status -eq "SUCCESS").Count
    $failedCount = @($Steps | Where-Object Status -eq "FAILED").Count

    Write-Host ""
    Write-Log "Successful: $successCount"
    Write-Log "Failed: $failedCount"
}

function Main {
    if (-not (Test-Administrator)) {
        Stop-WithError "Run PowerShell as Administrator."
    }

    if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
        Stop-WithError "WSL is not installed or wsl.exe is unavailable."
    }

    # Resolve the distribution exactly once for the entire pipeline.
    $script:Distribution = Resolve-WslDistribution `
        -RequestedDistribution $Distribution

    $versions = Import-Versions

    Write-Host ""
    Write-Log "Selected distribution: $script:Distribution"
    Write-Log "Go: $($versions.GO_VERSION)"
    Write-Log "protoc: $($versions.PROTOC_VERSION)"
    Write-Log "protoc-gen-go: $($versions.PROTOC_GEN_GO_VERSION)"
    Write-Log "Kind: $($versions.KIND_VERSION)"
    Write-Log "kubectl: $($versions.KUBECTL_VERSION)"
    Write-Log "Node image: $($versions.KIND_NODE_IMAGE)"

    try {
        if (-not $SkipWindowsGo) {
            Invoke-Step -Name "Windows Go" -Action {
                & (Join-Path $ScriptDirectory "Install-Go.ps1")
                Test-WindowsGo -ExpectedVersion $versions.GO_VERSION
            }

            Invoke-Step -Name "Windows Protobuf" -Action {
                & (Join-Path $ScriptDirectory "Install-Protobuf.ps1")

                Test-WindowsProtobuf `
                    -ExpectedProtocVersion $versions.PROTOC_VERSION `
                    -ExpectedPluginVersion $versions.PROTOC_GEN_GO_VERSION
            }
        }
        else {
            Write-Log "Skipping native Windows Go and Protobuf installation."
        }

        Invoke-Step -Name "Go on WSL2" -Action {
            Invoke-LinuxSetupScript -ScriptName "install-go.sh"
            Test-LinuxGo -ExpectedVersion $versions.GO_VERSION
        }

        Invoke-Step -Name "Protobuf on WSL2" -Action {
            Invoke-LinuxSetupScript -ScriptName "install-protobuf.sh"

            Test-LinuxProtobuf `
                -ExpectedProtocVersion $versions.PROTOC_VERSION `
                -ExpectedPluginVersion $versions.PROTOC_GEN_GO_VERSION
        }

        Invoke-Step -Name "Docker Engine on WSL2" -Action {
            & (Join-Path $ScriptDirectory "Install-Docker.ps1") `
                -Distribution $script:Distribution
        }

        Invoke-Step -Name "Kind on WSL2" -Action {
            & (Join-Path $ScriptDirectory "Setup-Kind.ps1") `
                -Distribution $script:Distribution

            Test-Kind -ExpectedVersion $versions.KIND_VERSION
        }

        Invoke-Step -Name "kubectl on WSL2" -Action {
            & (Join-Path $ScriptDirectory "Setup-Kubectl.ps1") `
                -Distribution $script:Distribution

            Test-Kubectl -ExpectedVersion $versions.KUBECTL_VERSION
        }

        Invoke-Step -Name "Docker validation" -Action {
            Test-Docker
        }

        Invoke-Step -Name "Kubernetes cluster" -Action {
            Test-Cluster -ExpectedNodeImage $versions.KIND_NODE_IMAGE
        }
    }
    catch {
        Show-Summary
        throw
    }

    Show-Summary

    Write-Host ""
    Write-Host "MemoryDB development environment is ready." -ForegroundColor Green
}

try {
    Main
    exit 0
}
catch {
    Write-Host ""
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
