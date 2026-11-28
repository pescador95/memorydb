
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ScriptName = "protobuf-setup"
$SetupDirectory = Split-Path -Parent $PSScriptRoot
$VersionsFile = Join-Path $SetupDirectory "common\versions.env"

function Write-Log {
    param([string]$Message)

    Write-Host "[$ScriptName] $Message"
}

function Stop-Setup {
    param([string]$Message)

    throw "[$ScriptName] ERRO: $Message"
}

function Import-Versions {
    if (-not (Test-Path -LiteralPath $VersionsFile -PathType Leaf)) {
        Stop-Setup "Arquivo de versões não encontrado: $VersionsFile"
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
        "PROTOC_VERSION",
        "PROTOC_WINDOWS_AMD64_SHA256",
        "PROTOC_GEN_GO_VERSION"
    )) {
        if (-not $versions.ContainsKey($required)) {
            Stop-Setup "Configuração ausente em versions.env: $required"
        }
    }

    return $versions
}

function Add-UserPath {
    param(
        [Parameter(Mandatory)]
        [string]$Directory
    )

    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        Stop-Setup "Diretório inexistente para configuração do PATH: $Directory"
    }

    $normalizedDirectory = $Directory.TrimEnd('\')

    $currentUserPath = [Environment]::GetEnvironmentVariable("Path", "User")

    $entries = @(
        $currentUserPath -split ';' |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    )

    $entries = @(
        $entries |
            Where-Object {
                $_.TrimEnd('\') -ine $normalizedDirectory
            }
    )

    [Environment]::SetEnvironmentVariable(
        "Path",
        (@($Directory) + $entries) -join ';',
        "User"
    )

    $currentEntries = @(
        $env:Path -split ';' |
            Where-Object {
                -not [string]::IsNullOrWhiteSpace($_) -and
                $_.TrimEnd('\') -ine $normalizedDirectory
            }
    )

    $env:Path = (@($Directory) + $currentEntries) -join ';'
}

function Get-GoBin {
    $goCommand = Get-Command go -ErrorAction SilentlyContinue

    if (-not $goCommand) {
        Stop-Setup "Go não encontrado no PATH."
    }

    $goBinOutput = & go env GOBIN 2>&1

    if ($LASTEXITCODE -ne 0) {
        Stop-Setup "Falha ao consultar GOBIN do Go: $goBinOutput"
    }

    $goBin = ($goBinOutput | Out-String).Trim()

    if (-not $goBin) {
        $goPathOutput = & go env GOPATH 2>&1

        if ($LASTEXITCODE -ne 0) {
            Stop-Setup "Falha ao consultar GOPATH do Go: $goPathOutput"
        }

        $goPath = ($goPathOutput | Out-String).Trim()

        if (-not $goPath) {
            Stop-Setup "Não foi possível identificar o GOPATH."
        }

        $firstGoPath = ($goPath -split ';')[0]

        if ([string]::IsNullOrWhiteSpace($firstGoPath)) {
            Stop-Setup "O GOPATH retornado pelo Go é inválido."
        }

        $goBin = Join-Path $firstGoPath "bin"
    }

    return $goBin
}

function Install-Protoc {
    param(
        [Parameter(Mandatory)]
        [string]$Version,

        [Parameter(Mandatory)]
        [string]$ExpectedSha256
    )

    $installDirectory = Join-Path `
        -Path $env:LOCALAPPDATA `
        -ChildPath "Programs\protobuf\$Version"

    $temporaryDirectory = Join-Path `
        -Path $env:TEMP `
        -ChildPath "memorydb-protobuf-$PID"

    $zipFile = Join-Path $temporaryDirectory "protoc.zip"
    $extractDirectory = Join-Path $temporaryDirectory "extracted"

    $downloadUrl = "https://github.com/protocolbuffers/protobuf/releases/download/v$Version/protoc-$Version-win64.zip"

    try {
        New-Item -ItemType Directory -Force -Path $temporaryDirectory |
            Out-Null

        Write-Log "Baixando protoc $Version..."

        Invoke-WebRequest -Uri $downloadUrl -OutFile $zipFile

        $actualSha256 = (
            Get-FileHash -Path $zipFile -Algorithm SHA256
        ).Hash

        if ($actualSha256 -ne $ExpectedSha256) {
            Stop-Setup "SHA-256 inválido para o pacote baixado."
        }

        Write-Log "Integridade do download validada."

        Expand-Archive `
            -Path $zipFile `
            -DestinationPath $extractDirectory `
            -Force

        $extractedProtoc = Join-Path $extractDirectory "bin\protoc.exe"
        $extractedInclude = Join-Path $extractDirectory "include"

        if (-not (Test-Path -LiteralPath $extractedProtoc -PathType Leaf)) {
            Stop-Setup "protoc.exe não encontrado no pacote."
        }

        if (-not (Test-Path -LiteralPath $extractedInclude -PathType Container)) {
            Stop-Setup "Diretório include não encontrado no pacote."
        }

        New-Item -ItemType Directory -Force -Path $installDirectory |
            Out-Null

        $binDirectory = Join-Path $installDirectory "bin"

        New-Item -ItemType Directory -Force -Path $binDirectory |
            Out-Null

        Copy-Item "$extractDirectory\bin\*" $binDirectory -Recurse -Force
        Copy-Item $extractedInclude $installDirectory -Recurse -Force

        $protocExecutable = Join-Path $binDirectory "protoc.exe"

        if (-not (Test-Path -LiteralPath $protocExecutable -PathType Leaf)) {
            Stop-Setup "Falha ao instalar protoc.exe."
        }

        Add-UserPath -Directory $binDirectory

        Write-Log "protoc instalado em $installDirectory"

        return $protocExecutable
    }
    finally {
        if (Test-Path -LiteralPath $temporaryDirectory) {
            Remove-Item $temporaryDirectory -Recurse -Force
        }
    }
}

function Get-ProtocExecutable {
    param(
        [Parameter(Mandatory)]
        [string]$Version,

        [Parameter(Mandatory)]
        [string]$ExpectedSha256
    )

    $managedBinDirectory = Join-Path `
        -Path $env:LOCALAPPDATA `
        -ChildPath "Programs\protobuf\$Version\bin"

    $managedExecutable = Join-Path $managedBinDirectory "protoc.exe"

    if (Test-Path -LiteralPath $managedExecutable -PathType Leaf) {
        $output = (& $managedExecutable --version 2>&1 | Out-String).Trim()

        if ($LASTEXITCODE -eq 0 -and $output -eq "libprotoc $Version") {
            # Restaura o PATH mesmo quando o executável já existe.
            Add-UserPath -Directory $managedBinDirectory

            Write-Log "protoc $Version já está instalado."
            return $managedExecutable
        }
    }

    $existingCommand = Get-Command protoc -ErrorAction SilentlyContinue

    if ($existingCommand) {
        $existingExecutable = $existingCommand.Source

        if ([string]::IsNullOrWhiteSpace($existingExecutable)) {
            $existingExecutable = $existingCommand.Path
        }

        if (-not [string]::IsNullOrWhiteSpace($existingExecutable)) {
            $existingOutput = (
                & $existingExecutable --version 2>&1 | Out-String
            ).Trim()

            if (
                $LASTEXITCODE -eq 0 -and
                $existingOutput -eq "libprotoc $Version"
            ) {
                Write-Log "protoc $Version já está disponível no PATH."
                return $existingExecutable
            }
        }
    }

    return Install-Protoc `
        -Version $Version `
        -ExpectedSha256 $ExpectedSha256
}

function Install-ProtocGenGo {
    param(
        [Parameter(Mandatory)]
        [string]$Version
    )

    $goBin = Get-GoBin

    New-Item -ItemType Directory -Force -Path $goBin |
        Out-Null

    $env:GOBIN = $goBin

    Write-Log "Instalando protoc-gen-go $Version..."

    & go install "google.golang.org/protobuf/cmd/protoc-gen-go@$Version"

    if ($LASTEXITCODE -ne 0) {
        Stop-Setup "Falha ao instalar protoc-gen-go."
    }

    $pluginExecutable = Join-Path $goBin "protoc-gen-go.exe"

    if (-not (Test-Path -LiteralPath $pluginExecutable -PathType Leaf)) {
        Stop-Setup "protoc-gen-go.exe não foi encontrado em $goBin."
    }

    Add-UserPath -Directory $goBin

    return @{
        GoBin            = $goBin
        PluginExecutable = $pluginExecutable
    }
}

function Main {
    $versions = Import-Versions

    $protocVersion = $versions["PROTOC_VERSION"]
    $pluginVersion = $versions["PROTOC_GEN_GO_VERSION"]
    $protocSha256 = $versions["PROTOC_WINDOWS_AMD64_SHA256"]

    if (-not (Get-Command go -ErrorAction SilentlyContinue)) {
        Stop-Setup "Go não encontrado. Instale o Go antes de executar este script."
    }

    $goVersionOutput = & go version 2>&1

    if ($LASTEXITCODE -ne 0) {
        Stop-Setup "Não foi possível executar go version: $goVersionOutput"
    }

    Write-Log "Go encontrado: $goVersionOutput"
    Write-Log "Versão do protoc: $protocVersion"
    Write-Log "Versão do protoc-gen-go: $pluginVersion"

    $protocExecutable = Get-ProtocExecutable `
        -Version $protocVersion `
        -ExpectedSha256 $protocSha256

    $plugin = Install-ProtocGenGo -Version $pluginVersion

    $protocOutput = (
        & $protocExecutable --version 2>&1 | Out-String
    ).Trim()

    if (
        $LASTEXITCODE -ne 0 -or
        $protocOutput -ne "libprotoc $protocVersion"
    ) {
        Stop-Setup "Versão inesperada do protoc. Esperada: libprotoc $protocVersion. Obtida: $protocOutput"
    }

    $pluginOutput = (
        & $plugin.PluginExecutable --version 2>&1 | Out-String
    ).Trim()

    $expectedPluginOutput = "protoc-gen-go.exe $pluginVersion"

    if (
        $LASTEXITCODE -ne 0 -or
        $pluginOutput -ne $expectedPluginOutput
    ) {
        Stop-Setup "Versão inesperada do protoc-gen-go. Esperada: $expectedPluginOutput. Obtida: $pluginOutput"
    }

    Write-Host ""
    Write-Log "Instalação concluída e validada."
    Write-Host ""
    Write-Host "protoc:        $protocOutput"
    Write-Host "protoc-gen-go: $pluginOutput"
    Write-Host "Go bin:        $($plugin.GoBin)"
    Write-Host "protoc:        $protocExecutable"
    Write-Host ""
    Write-Log "Abra um novo terminal para carregar as alterações permanentes do PATH."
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
