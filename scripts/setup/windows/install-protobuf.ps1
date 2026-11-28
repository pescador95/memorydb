$ErrorActionPreference = "Stop"

$ScriptName = "protobuf-setup"
$ProtocVersion = "36.2"
$ProtocGenGoVersion = "v1.36.12"

$InstallDirectory = Join-Path $env:LOCALAPPDATA "Programs\protobuf"
$ProtocExecutable = Join-Path $InstallDirectory "bin\protoc.exe"

$DownloadUrl = "https://github.com/protocolbuffers/protobuf/releases/download/v36.2/protoc-36.2-win64.zip"
$ExpectedSha256 = "f0c128dc0d8492eceece83bb459a4c0e316764b929ffbf1aa416357fd644edd3"

function Write-Log {
    param([string]$Message)

    Write-Host "[$ScriptName] $Message"
}

function Stop-Setup {
    param([string]$Message)

    throw "[$ScriptName] ERRO: $Message"
}

function Add-UserPath {
    param([string]$Directory)

    $CurrentPath = [Environment]::GetEnvironmentVariable("Path", "User")

    $Entries = @(
        $CurrentPath -split ';' |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    )

    if ($Entries -notcontains $Directory) {
        $NewPath = (@($Entries) + $Directory) -join ';'

        [Environment]::SetEnvironmentVariable(
            "Path",
            $NewPath,
            "User"
        )

        Write-Log "PATH do usuário atualizado: $Directory"
    }

    if (($env:Path -split ';') -notcontains $Directory) {
        $env:Path = "$env:Path;$Directory"
    }
}

function Get-GoBin {
    $GoBin = (& go env GOBIN).Trim()

    if (-not $GoBin) {
        $GoPath = (& go env GOPATH).Trim()

        if (-not $GoPath) {
            Stop-Setup "Não foi possível identificar o GOPATH."
        }

        $GoBin = Join-Path (($GoPath -split ';')[0]) "bin"
    }

    return $GoBin
}

function Install-Protoc {
    Write-Log "Baixando protoc $ProtocVersion..."

    $TemporaryDirectory = Join-Path(
        $env:TEMP,
        "memorydb-protobuf-$PID"
    )

    $ZipFile = Join-Path $TemporaryDirectory "protoc.zip"
    $ExtractDirectory = Join-Path $TemporaryDirectory "extracted"

    try {
        New-Item -ItemType Directory -Force -Path $TemporaryDirectory |
            Out-Null

        Invoke-WebRequest -Uri $DownloadUrl -OutFile $ZipFile

        $ActualSha256 = (Get-FileHash -Path $ZipFile -Algorithm SHA256).Hash

        if ($ActualSha256 -ne $ExpectedSha256) {
            Stop-Setup "SHA256 inválido para o arquivo baixado."
        }

        Write-Log "Integridade do download validada."

        Expand-Archive -Path $ZipFile -DestinationPath $ExtractDirectory -Force

        $ExtractedProtoc = Join-Path $ExtractDirectory "bin\protoc.exe"
        $ExtractedInclude = Join-Path $ExtractDirectory "include"

        if (-not (Test-Path $ExtractedProtoc)) {
            Stop-Setup "protoc.exe não encontrado no pacote."
        }

        if (-not (Test-Path $ExtractedInclude)) {
            Stop-Setup "Diretório include não encontrado no pacote."
        }

        New-Item -ItemType Directory -Force -Path $InstallDirectory |
            Out-Null

        $BinDirectory = Join-Path $InstallDirectory "bin"
        $IncludeDirectory = Join-Path $InstallDirectory "include"

        New-Item -ItemType Directory -Force -Path $BinDirectory |
            Out-Null

        Copy-Item "$ExtractDirectory\bin\*" $BinDirectory -Recurse -Force
        Copy-Item $ExtractedInclude $InstallDirectory -Recurse -Force

        Add-UserPath $BinDirectory

        Write-Log "protoc instalado em $InstallDirectory"
    }
    finally {
        if (Test-Path $TemporaryDirectory) {
            Remove-Item $TemporaryDirectory -Recurse -Force
        }
    }
}

# ---------------------------------------------------------------------------
# Verificações iniciais
# ---------------------------------------------------------------------------

if (-not (Get-Command go -ErrorAction SilentlyContinue)) {
    Stop-Setup "Go não encontrado. Instale o Go antes de executar este script."
}

Write-Log "Go encontrado: $((go version).Trim())"

# ---------------------------------------------------------------------------
# Localização ou instalação do protoc
# ---------------------------------------------------------------------------

$ProtocCommand = Get-Command protoc -ErrorAction SilentlyContinue

if (-not $ProtocCommand -and (Test-Path "C:\tools\protobuf\bin\protoc.exe")) {
    $ProtocExecutable = "C:\tools\protobuf\bin\protoc.exe"
}
elseif ($ProtocCommand) {
    $ProtocExecutable = $ProtocCommand.Source
}
else {
    Install-Protoc
}

if (-not (Test-Path $ProtocExecutable)) {
    Stop-Setup "protoc.exe não encontrado."
}

$ActualProtocVersion = (& $ProtocExecutable --version 2>&1 | Out-String).Trim()

if ($LASTEXITCODE -ne 0) {
    Stop-Setup "Não foi possível executar protoc."
}

Write-Log "protoc encontrado: $ActualProtocVersion"

# ---------------------------------------------------------------------------
# Instalação do protoc-gen-go
# ---------------------------------------------------------------------------

$GoBin = Get-GoBin

New-Item -ItemType Directory -Force -Path $GoBin |
    Out-Null

Write-Log "Instalando protoc-gen-go $ProtocGenGoVersion..."

& go install "google.golang.org/protobuf/cmd/protoc-gen-go@$ProtocGenGoVersion"

if ($LASTEXITCODE -ne 0) {
    Stop-Setup "Falha ao instalar protoc-gen-go."
}

$PluginExecutable = Join-Path $GoBin "protoc-gen-go.exe"

if (-not (Test-Path $PluginExecutable)) {
    Stop-Setup "protoc-gen-go.exe não foi encontrado em $GoBin."
}

Add-UserPath $GoBin

# ---------------------------------------------------------------------------
# Validação
# ---------------------------------------------------------------------------

$PluginVersion = (& $PluginExecutable --version 2>&1 | Out-String).Trim()

if ($LASTEXITCODE -ne 0) {
    Stop-Setup "Não foi possível executar protoc-gen-go."
}

$ExpectedPluginVersion = "protoc-gen-go.exe $ProtocGenGoVersion"

if ($PluginVersion -ne $ExpectedPluginVersion) {
    Stop-Setup "Versão inesperada do protoc-gen-go. Esperada: $ExpectedPluginVersion. Obtida: $PluginVersion"
}

Write-Host ""
Write-Log "Instalação concluída."
Write-Host ""
Write-Host "protoc:        $ActualProtocVersion"
Write-Host "protoc-gen-go: $PluginVersion"
Write-Host "Go bin:        $GoBin"
Write-Host "protoc:        $ProtocExecutable"
Write-Host ""
Write-Log "Abra um novo terminal para carregar as alterações permanentes do PATH."