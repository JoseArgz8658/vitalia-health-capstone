param(
    [ValidateSet('Preflight','Preparar','Iniciar','Verificar','Credenciales','Documentos','Detener')]
    [string]$Accion = 'Preflight',
    [string]$FlutterCommand = 'flutter',
    [switch]$NuevaSerie
)

$ErrorActionPreference = 'Stop'
if ($NuevaSerie -and $Accion -ne 'Documentos') { throw '-NuevaSerie requiere -Accion Documentos.' }
. (Join-Path $PSScriptRoot 'verificar-evaluacion-047.ps1')
if ($env:OS -ne 'Windows_NT' -or !$env:LOCALAPPDATA) { throw 'El instalador usa Windows y DPAPI.' }
if ($env:DOCKER_HOST -or $env:DOCKER_CONTEXT) { throw 'Quita DOCKER_HOST y DOCKER_CONTEXT para usar Docker Desktop local.' }
$root = Split-Path $PSScriptRoot -Parent
$project = 'vitalia-evaluacion-047'
$volume = 'vitalia-evaluacion-047-postgres-data'
$state = Join-Path $env:LOCALAPPDATA 'Vitalia\Evaluacion047'
$vault = Join-Path $state 'clave.dpapi'
$web = Join-Path $state 'web'
$compose = @('compose','--project-directory',$root,'--project-name',$project,
    '--env-file',(Join-Path $PSScriptRoot 'evaluacion-047.env'),
    '-f',(Join-Path $root 'compose.evaluacion-047.yaml'))

function Invoke-VitaliaDocker {
    param([Parameter(Mandatory)][string[]]$Arguments)
    $output = if ($script:dockerContext) { & docker --context $script:dockerContext @Arguments } else { & docker @Arguments }
    if ($LASTEXITCODE -ne 0) { throw 'Falló Docker. Revisa el mensaje anterior.' }
    $output
}
function Get-VitaliaHex([byte[]]$Bytes) {
    ([BitConverter]::ToString($Bytes)).Replace('-','').ToLowerInvariant()
}

$script:dockerContext = $null
$context = Invoke-VitaliaDocker @('context','show')
$endpoint = Invoke-VitaliaDocker @('context','inspect',$context,'--format','{{.Endpoints.docker.Host}}')
if ($endpoint -notmatch '^npipe:/{4}\.\/pipe\/(dockerDesktopLinuxEngine|docker_engine)$') {
    throw 'Selecciona un contexto local de Docker Desktop con contenedores Linux.'
}
$script:dockerContext = $context
$null = Invoke-VitaliaDocker @('compose','version')
if ((Invoke-VitaliaDocker @('info','--format','{{.OSType}}')) -cne 'linux') {
    throw 'Docker Desktop debe usar contenedores Linux.'
}

$volumes = @(Invoke-VitaliaDocker @('volume','ls','--format','{{.Name}}'))
$hasVolume = $volumes -ccontains $volume
$hasKey = Test-Path -LiteralPath $vault -PathType Leaf
if ($hasVolume -and !$hasKey) { throw 'Existe el volumen dedicado sin su clave DPAPI. Operación bloqueada.' }
if (!$hasKey -and $Accion -notin @('Preflight','Preparar')) { throw 'Primero prepara la evaluación.' }

if ($hasKey) {
    $secret = Get-Content -LiteralPath $vault -Raw | ConvertTo-SecureString
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret)
    try { $key = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
} else {
    $bytes = New-Object byte[] 32
    $random = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $random.GetBytes($bytes) } finally { $random.Dispose() }
    $key = Get-VitaliaHex $bytes
}
if ($key -cnotmatch '^[a-f0-9]{64}$') { throw 'La clave de evaluación no tiene el formato esperado.' }
$keyBytes = [byte[]]@(for ($i=0; $i -lt $key.Length; $i+=2) {
    [Convert]::ToByte($key.Substring($i,2),16)
})
$sha = [Security.Cryptography.SHA256]::Create()
$hmac = [Security.Cryptography.HMACSHA256]::new($keyBytes)
try {
    $instance = (Get-VitaliaHex ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($key)))).Substring(0,32)
    $password = Get-VitaliaHex ($hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes('vitalia-evaluacion-047:postgres')))
} finally {
    $sha.Dispose()
    $hmac.Dispose()
}
$runtime = @{ VITALIA_047_INSTANCE = $instance; VITALIA_047_PASSWORD = $password; VITALIA_047_WEB = $web }
$saved = @{}
try {
    foreach ($name in $runtime.Keys) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name,'Process')
        [Environment]::SetEnvironmentVariable($name,$runtime[$name],'Process')
    }

    $config = (Invoke-VitaliaDocker ($compose + @('--profile','maintenance','config','--format','json'))) -join "`n" | ConvertFrom-Json
    Assert-VitaliaEvaluationConfiguration $config $instance
    if ($hasVolume) {
        $metadata = ([object[]](Invoke-VitaliaDocker @('volume','inspect',$volume) | Out-String | ConvertFrom-Json))[0]
        Assert-VitaliaEvaluationVolume $metadata $instance
    }
    $containerIds = @(Invoke-VitaliaDocker @('ps','-aq','--filter',"label=com.docker.compose.project=$project"))
    $existing = @()
    if ($containerIds.Count -gt 0) {
        $existing = [object[]](Invoke-VitaliaDocker (@('inspect') + $containerIds) | Out-String | ConvertFrom-Json)
    }
    Assert-VitaliaEvaluationContainers $existing $instance

    if ($Accion -eq 'Detener') {
        Invoke-VitaliaDocker ($compose + @('stop','web','api','postgres'))
        return
    }
    $ownedWeb = @($existing | Where-Object {
        $_.State.Running -and $_.Config.Labels.'com.docker.compose.service' -eq 'web' -and
        @($_.NetworkSettings.Ports.'80/tcp' | Where-Object {
            $_.HostIp -ceq '127.0.0.1' -and $_.HostPort -ceq '5173'
        }).Count -eq 1
    }).Count -eq 1
    $listening = @(Get-NetTCPConnection -State Listen -LocalPort 5173 -ErrorAction SilentlyContinue).Count -gt 0
    Assert-VitaliaEvaluationPort $listening $ownedWeb

    if ($Accion -in @('Preflight','Preparar')) {
        # En Windows, Get-Command flutter puede devolver flutter.bat y flutter
        # (script Unix). Seleccionar un único ejecutable, preferentemente .bat.
        $flutterCandidates = @(Get-Command $FlutterCommand -CommandType Application -ErrorAction SilentlyContinue)
        $flutter = $flutterCandidates | Where-Object { $_.Source -like '*.bat' } | Select-Object -First 1
        if (-not $flutter) { $flutter = $flutterCandidates | Select-Object -First 1 }
        if (-not $flutter) { throw 'Flutter no está disponible. Agrégalo al PATH o indica -FlutterCommand con la ruta completa a flutter.bat.' }
        $flutterPath = [string]$flutter.Source
    }
    if ($Accion -eq 'Preflight') {
        Write-Host "Preflight correcto. Proyecto: $project. Volumen: $volume. Web: http://127.0.0.1:5173."
        return
    }

    function Invoke-VitaliaPrepare([string]$Command) {
        # El contenedor efímero recibe la clave solo para inicializar o verificar.
        $old = $env:VITALIA_047_KEY
        try {
            $env:VITALIA_047_KEY = $key
            Invoke-VitaliaDocker ($compose + @('run','--rm','--no-deps','-T','-e','VITALIA_047_KEY',
                '-e','VITALIA_047_INSTANCE','prepare',$Command))
        } finally {
            [Environment]::SetEnvironmentVariable('VITALIA_047_KEY',$old,'Process')
        }
    }

    if ($Accion -eq 'Preparar') {
        $null = New-Item -ItemType Directory -Path $state -Force
        if (!$hasKey) {
            $protected = ConvertTo-SecureString $key -AsPlainText -Force | ConvertFrom-SecureString
            $file = [IO.File]::Open($vault,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write)
            try {
                $data = [Text.Encoding]::UTF8.GetBytes($protected)
                $file.Write($data,0,$data.Length)
            } finally { $file.Dispose() }
        }

        Push-Location (Join-Path $root 'apps\vitalia')
        try {
            & $flutterPath pub get
            if ($LASTEXITCODE -ne 0) { throw 'Falló flutter pub get.' }
            & $flutterPath build web --release --no-web-resources-cdn "--output=$web" `
                --dart-define=VITALIA_SIL_MAIN_MODE=true --dart-define=VITALIA_API_SAME_ORIGIN=true `
                --dart-define=VITALIA_EVALUATION_047=true
            if ($LASTEXITCODE -ne 0) { throw 'Falló la compilación web de evaluación.' }
        } finally { Pop-Location }
        Invoke-VitaliaDocker ($compose + @('build','api'))
        Invoke-VitaliaDocker ($compose + @('up','-d','--wait','--wait-timeout','120','postgres'))
        $metadata = ([object[]](Invoke-VitaliaDocker @('volume','inspect',$volume) | Out-String | ConvertFrom-Json))[0]
        Assert-VitaliaEvaluationVolume $metadata $instance
        Invoke-VitaliaPrepare '--prepare'
        Invoke-VitaliaDocker ($compose + @('up','-d','--wait','--wait-timeout','120','api','web'))
    }

    if ($Accion -eq 'Iniciar') {
        Assert-VitaliaEvaluationResume $hasVolume $web
        Invoke-VitaliaDocker ($compose + @('up','-d','--no-build','--pull','never','--wait','--wait-timeout','120','postgres'))
        $null = Invoke-VitaliaPrepare '--status'
        Invoke-VitaliaDocker ($compose + @('up','-d','--no-build','--pull','never','--wait','--wait-timeout','120','api','web'))
        Write-Host 'Vitalia disponible en http://127.0.0.1:5173.'
        return
    }

    if ($Accion -eq 'Documentos') {
        $fixtures = Invoke-VitaliaPrepare '--fixtures' | Out-String | ConvertFrom-Json
        $directory = Join-Path $state 'documentos'
        if ($NuevaSerie) { $directory = Join-Path $directory ([guid]::NewGuid().ToString('N')) }
        $null = New-Item -ItemType Directory -Path $directory -Force
        foreach ($name in @('solicitud-evaluacion.pdf','informe-evaluacion.pdf')) {
            $path = Join-Path $directory $name
            if (!(Test-Path -LiteralPath $path)) {
                $file = [IO.File]::Open($path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write)
                try {
                    $bytes = [Convert]::FromBase64String($fixtures.$name)
                    $file.Write($bytes,0,$bytes.Length)
                } finally { $file.Dispose() }
            }
        }
        Write-Host "PDF ficticios disponibles en: $directory"
        return
    }
    $credentials = Invoke-VitaliaPrepare '--credentials' | Out-String | ConvertFrom-Json
    if ($Accion -eq 'Credenciales') {
        $credentials | ConvertTo-Json -Depth 4
        return
    }
    $inventory = Invoke-VitaliaPrepare '--status' | Out-String | ConvertFrom-Json
    if ($inventory.schema -ne 47) { throw 'No coincide el esquema 047.' }
    Test-VitaliaEvaluationAccess $credentials
    Write-Host 'Vitalia verificada en http://127.0.0.1:5173. Usa -Accion Credenciales para obtener los accesos.'
} finally {
    foreach ($name in $saved.Keys) {
        [Environment]::SetEnvironmentVariable($name,$saved[$name],'Process')
    }
}
