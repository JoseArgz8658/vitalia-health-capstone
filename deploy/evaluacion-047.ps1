param(
    [ValidateSet('Preflight','Preparar','ActualizarAplicacion','Iniciar','PrepararIA','Verificar','Credenciales','PersonalizarCredenciales','Documentos','Detener','ReemplazarEscenario','Estado048','Iniciar048','Verificar048','Credenciales048','Documentos048','PrepararIA048','ActualizarWeb048','ActualizarAplicacion048')]
    [string]$Accion = 'Preflight',
    [string]$FlutterCommand = 'flutter',
    [string]$CorreoAdministrador,
    [string]$CorreoOperador,
    [string]$CorreoPaciente,
    [switch]$NuevaSerie,
    [string]$Confirmacion
)

$ErrorActionPreference = 'Stop'
if ($Accion -eq 'ReemplazarEscenario' -and $Confirmacion -cne 'REEMPLAZAR SOLO 047') {
    throw 'Para reemplazar todos los datos de 047 indica -Confirmacion "REEMPLAZAR SOLO 047".'
}
if ($NuevaSerie -and $Accion -notin @('Documentos','Documentos048')) { throw '-NuevaSerie requiere Documentos o Documentos048.' }
if ($Accion -eq 'PersonalizarCredenciales' -and
    (!$CorreoAdministrador -or !$CorreoOperador -or !$CorreoPaciente)) {
    throw 'Indica -CorreoAdministrador, -CorreoOperador y -CorreoPaciente.'
}
. (Join-Path $PSScriptRoot 'verificar-evaluacion-047.ps1')
if ($env:OS -ne 'Windows_NT' -or !$env:LOCALAPPDATA) { throw 'El instalador usa Windows y DPAPI.' }
if ($env:DOCKER_HOST -or $env:DOCKER_CONTEXT) { throw 'Quita DOCKER_HOST y DOCKER_CONTEXT para usar Docker Desktop local.' }
$root = Split-Path $PSScriptRoot -Parent
$project = 'vitalia-evaluacion-047'
$volume = 'vitalia-evaluacion-047-postgres-data'
$state = Join-Path $env:LOCALAPPDATA 'Vitalia\Evaluacion047'
$vault = Join-Path $state 'clave.dpapi'
$accessVault = Join-Path $state 'accesos.dpapi'
$web = Join-Path $state 'web'
$localModelMarker = Join-Path $state 'ollama.activo'
$compose = @('compose','--project-directory',$root,'--project-name',$project,
    '--env-file',(Join-Path $PSScriptRoot 'evaluacion-047.env'),
    '-f',(Join-Path $root 'compose.evaluacion-047.yaml'))

function Invoke-VitaliaDocker {
    param([Parameter(Mandatory)][string[]]$Arguments, [string]$StandardInput)
    if ($PSBoundParameters.ContainsKey('StandardInput')) {
        $output = if ($script:dockerContext) {
            $StandardInput | & docker --context $script:dockerContext @Arguments
        } else { $StandardInput | & docker @Arguments }
    } else {
        $output = if ($script:dockerContext) {
            & docker --context $script:dockerContext @Arguments
        } else { & docker @Arguments }
    }
    if ($LASTEXITCODE -ne 0) { throw 'Falló Docker. Revisa el mensaje anterior.' }
    $output
}

function Convert-VitaliaSecureString([Security.SecureString]$Secure) {
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
}

function Get-VitaliaPersonalizedAccess {
    if (!(Test-Path -LiteralPath $accessVault -PathType Leaf)) { return $null }
    $secure = Get-Content -LiteralPath $accessVault -Raw | ConvertTo-SecureString
    Convert-VitaliaSecureString $secure | ConvertFrom-Json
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
    if ($Accion -in @('Iniciar048','PrepararIA048','ActualizarAplicacion048')) {
        $apiPassword048 = Get-VitaliaHex ($hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes('vitalia-evaluacion-047:048-api')))
        $workerPassword048 = Get-VitaliaHex ($hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes('vitalia-evaluacion-047:048-worker')))
    }
} finally {
    $sha.Dispose()
    $hmac.Dispose()
}
$runtime = @{ VITALIA_047_INSTANCE = $instance; VITALIA_047_PASSWORD = $password; VITALIA_047_WEB = $web; VITALIA_047_OLLAMA = $(if (Test-Path -LiteralPath $localModelMarker -PathType Leaf) { "YES" } else { "NO" }) }
# Keep native Docker output readable in Windows PowerShell and never remove
# services from the 048 overlay while inspecting the base Compose file.
$runtime.COMPOSE_ANSI = 'never'
$runtime.COMPOSE_PROGRESS = 'plain'
$runtime.BUILDKIT_PROGRESS = 'plain'
$runtime.COMPOSE_REMOVE_ORPHANS = '0'
$saved = @{}
try {
    foreach ($name in $runtime.Keys) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name,'Process')
        [Environment]::SetEnvironmentVariable($name,$runtime[$name],'Process')
    }

    $configurationProfiles = @('--profile','maintenance')
    if ($Accion -in @('PrepararIA','PrepararIA048') -or $env:VITALIA_047_OLLAMA -eq 'YES') {
        $configurationProfiles += @('--profile','ia')
    }
    $config = (Invoke-VitaliaDocker ($compose + $configurationProfiles + @('config','--format','json'))) -join "`n" | ConvertFrom-Json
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
        # Los contenedores ya fueron comprobados por identidad y proyecto.
        $workers = @($existing | Where-Object {
            $_.State.Running -and $_.Config.Labels.'com.docker.compose.service' -ceq 'publication-worker'
        })
        foreach ($worker in $workers) { Invoke-VitaliaDocker @('stop','--time','30',$worker.Id) }
        Invoke-VitaliaDocker ($compose + @('stop','web','api','postgres'))
        if (@($existing | Where-Object { $_.Config.Labels.'com.docker.compose.service' -eq 'ollama' }).Count -gt 0) {
            Invoke-VitaliaDocker ($compose + @('--profile','ia','stop','ollama'))
        }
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

    if ($Accion -in @('Preflight','Preparar','ActualizarAplicacion','ReemplazarEscenario','ActualizarWeb048','ActualizarAplicacion048')) {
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

    function Invoke-VitaliaPrepare([string]$Command, [string]$Payload = '') {
        # El contenedor efímero recibe la clave solo para inicializar o verificar.
        $old = $env:VITALIA_047_KEY
        $previousProof = $env:VITALIA_047_RESET_PROOF
        try {
            $env:VITALIA_047_KEY = $key
            if ($Command -eq '--replace-scenario') {
                $env:VITALIA_047_RESET_PROOF = 'REEMPLAZAR_047_' + $instance
            }
            $arguments = $compose + @('run','--rm','--no-deps','-T','-e','VITALIA_047_KEY',
                '-e','VITALIA_047_INSTANCE','-e','VITALIA_047_RESET_PROOF','prepare',$Command)
            if ($Command -eq '--custom-credentials') {
                $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Payload))
                Invoke-VitaliaDocker $arguments -StandardInput $encoded
            } else {
                Invoke-VitaliaDocker $arguments
            }
        } finally {
            [Environment]::SetEnvironmentVariable('VITALIA_047_KEY',$old,'Process')
            [Environment]::SetEnvironmentVariable('VITALIA_047_RESET_PROOF',$previousProof,'Process')
        }
    }

    function Write-VitaliaFixtureDocuments($fixtures) {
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
    }

    if ($Accion -in @('Estado048','Iniciar048','Verificar048','Credenciales048','Documentos048','PrepararIA048','ActualizarWeb048','ActualizarAplicacion048')) {
        if (!$hasVolume -or !$hasKey) { throw 'No existe una instalación identificada de Vitalia.' }
        if ($Accion -eq 'Iniciar048') {
            Assert-VitaliaEvaluationResume $hasVolume $web
            Invoke-VitaliaDocker ($compose + @('up','-d','--no-build','--pull','never',
                '--wait','--wait-timeout','120','postgres'))
        } elseif (@($existing | Where-Object {
            $_.Config.Labels.'com.docker.compose.service' -eq 'postgres' -and $_.State.Running
        }).Count -ne 1) {
            throw 'La consulta 048 requiere PostgreSQL en ejecución; no se iniciará ni modificará ningún servicio.'
        }
        # La imagen debe contener el candidato. No se construye ni descarga desde esta acción.
        $null = Invoke-VitaliaDocker @('image','inspect','vitalia-backend-evaluacion-047:local')
        $oldKey = $env:VITALIA_047_KEY
        try {
            $env:VITALIA_047_KEY = $key
            $args048 = $compose + @('run','--rm','--no-deps','-T','-e','VITALIA_047_KEY',
                '-e','VITALIA_047_INSTANCE','--entrypoint','node','prepare',
                'dist/database/evaluation-048-upgrade.js','--status')
            $status048 = Invoke-VitaliaDocker $args048 | Out-String | ConvertFrom-Json
        } finally {
            [Environment]::SetEnvironmentVariable('VITALIA_047_KEY',$oldKey,'Process')
        }
        if ($Accion -eq 'Estado048') {
            if ($status048.schema -notin @(47,48) -or $status048.changed) { throw 'Estado 048 no verificable.' }
            $status048 | ConvertTo-Json -Compress
            return
        }
        if ($status048.schema -ne 48 -or !$status048.verified -or $status048.changed) {
            throw 'Esta acción requiere una migración 048 ya aplicada y verificada. No se migró la base.'
        }
        $updateWeb048 = {
            param([scriptblock]$BeforeCopy)
            Assert-VitaliaEvaluationResume $hasVolume $web
            $webContainers = @($existing | Where-Object {
                $_.Config.Labels.'com.docker.compose.service' -ceq 'web'
            })
            if ($webContainers.Count -ne 1) { throw 'Expected one verified web container.' }
            $webContainer = $webContainers[0]
            $built = Join-Path $root 'apps/vitalia/build/web'
            Push-Location (Join-Path $root 'apps/vitalia')
            try {
                & $flutterPath pub get
                if ($LASTEXITCODE -ne 0) { throw 'Flutter dependency installation failed.' }
                & $flutterPath build web --release --no-web-resources-cdn `
                    --dart-define=VITALIA_SIL_MAIN_MODE=true --dart-define=VITALIA_API_SAME_ORIGIN=true `
                    --dart-define=VITALIA_EVALUATION_047=true
                if ($LASTEXITCODE -ne 0) { throw 'Flutter web build failed.' }
                & (Join-Path $PSScriptRoot 'versionar-web.ps1') -WebPath $built
            } finally { Pop-Location }
            if ($BeforeCopy) { & $BeforeCopy }
            if ($webContainer.State.Running) {
                Invoke-VitaliaDocker @('stop', $webContainer.Id)
            }
            # Copiar los recursos al contenedor verificado. PostgreSQL queda fuera de la acción.
            # If copying fails, leave web stopped; rerun this action after fixing it.
            Copy-Item -Path (Join-Path $built '*') -Destination $web -Recurse -Force
            Invoke-VitaliaDocker @('start', $webContainer.Id)
            Invoke-VitaliaDocker @('exec', $webContainer.Id, 'nginx', '-t')
            foreach ($resource in @('index.html','flutter_bootstrap.js','main.dart.js')) {
                $localHash = (Get-FileHash -LiteralPath (Join-Path $web $resource) -Algorithm SHA256).Hash.ToLowerInvariant()
                $servedHash = ((Invoke-VitaliaDocker @('exec', $webContainer.Id, 'sha256sum',
                    "/usr/share/nginx/html/$resource")) | Out-String).Trim().Split(' ')[0]
                if ($localHash -cne $servedHash) {
                    throw "Web container does not serve the expected resource: $resource"
                }
            }
            Write-Host 'Vitalia 048 actualizada. Ejecuta Verificar048 para comprobar los accesos.'
        }
        if ($Accion -eq 'ActualizarWeb048') {
            & $updateWeb048
            return
        }
        if ($Accion -eq 'Documentos048') {
            $oldKey = $env:VITALIA_047_KEY
            try {
                $env:VITALIA_047_KEY = $key
                $fixtures = Invoke-VitaliaDocker ($compose + @('run','--rm','--no-deps','-T',
                    '-e','VITALIA_047_KEY','-e','VITALIA_047_INSTANCE','--entrypoint','node','prepare',
                    'dist/database/evaluation-048-upgrade.js','--fixtures')) | Out-String | ConvertFrom-Json
            } finally {
                [Environment]::SetEnvironmentVariable('VITALIA_047_KEY',$oldKey,'Process')
            }
            Write-VitaliaFixtureDocuments $fixtures
            return
        }
        if ($Accion -in @('Verificar048','Credenciales048')) {
            $oldKey = $env:VITALIA_047_KEY
            try {
                $env:VITALIA_047_KEY = $key
                $credentials = Invoke-VitaliaDocker ($compose + @('run','--rm','--no-deps','-T',
                    '-e','VITALIA_047_KEY','-e','VITALIA_047_INSTANCE','--entrypoint','node','prepare',
                    'dist/database/evaluation-048-upgrade.js','--credentials')) | Out-String | ConvertFrom-Json
            } finally {
                [Environment]::SetEnvironmentVariable('VITALIA_047_KEY',$oldKey,'Process')
            }
            $personalized = Get-VitaliaPersonalizedAccess
            if ($null -ne $personalized) {
                foreach ($role in @('administrador','operador','paciente')) {
                    $credentials.$role.email = $personalized.$role.email
                    $credentials.$role.password = $personalized.$role.password
                }
            }
            if ($Accion -eq 'Credenciales048') {
                $credentials | ConvertTo-Json -Depth 4
                return
            }
            foreach ($service in @('postgres','api','web','publication-worker')) {
                $running = @($existing | Where-Object {
                    $_.State.Running -and $_.Config.Labels.'com.docker.compose.service' -ceq $service
                })
                if ($running.Count -ne 1) { throw "Falta un servicio activo de Vitalia 048: $service." }
                if ($service -eq 'api' -or $service -eq 'publication-worker') {
                    $expectedRole = if ($service -eq 'api') { 'vitalia_eval048_api' } else { 'vitalia_eval048_worker' }
                    if ($running[0].Config.Env -cnotcontains "PGUSER=$expectedRole") {
                        throw "El servicio $service no tiene su rol restringido."
                    }
                }
                if ($service -eq 'publication-worker' -and $running[0].State.Health.Status -cne 'healthy') {
                    throw 'El worker de notificaciones no está saludable; esto no verifica entrega Gmail.'
                }
            }
            Test-VitaliaEvaluationAccess $credentials
            Write-Host 'Vitalia 048 verificada: esquema, servicios restringidos y cuatro accesos.'
            Write-Host 'La aceptación de Gmail requiere una prueba separada.'
            return
        }
        foreach ($name in @('VITALIA_048_API_PASSWORD','VITALIA_048_WORKER_PASSWORD')) {
            $saved[$name] = [Environment]::GetEnvironmentVariable($name,'Process')
        }
        $env:VITALIA_048_API_PASSWORD = $apiPassword048
        $env:VITALIA_048_WORKER_PASSWORD = $workerPassword048
        $runtime048 = $compose + @('-f',(Join-Path $root 'compose.evaluacion-048.yaml'))
        $config048 = Invoke-VitaliaDocker ($runtime048 + $configurationProfiles + @('config','--format','json')) |
            Out-String | ConvertFrom-Json
        Assert-VitaliaEvaluationConfiguration $config048 $instance
        if ($config048.services.api.environment.PGUSER -cne 'vitalia_eval048_api' -or
            $config048.services.api.environment.PGPASSWORD -cne $apiPassword048 -or
            $config048.services.api.environment.VITALIA_048_WORKER_PASSWORD -or
            $config048.services.'publication-worker'.environment.PGUSER -cne 'vitalia_eval048_worker' -or
            $config048.services.'publication-worker'.environment.PGPASSWORD -cne $workerPassword048 -or
            $config048.services.api.environment.VITALIA_SIL_PREADMISSION -cne 'YES' -or
            $config048.services.api.environment.VITALIA_SIL_PUBLICATION_OUTBOX -cne 'YES') {
            throw 'Configuración restringida 048 incorrecta.'
        }
        if ($Accion -eq 'ActualizarAplicacion048') {
            & $updateWeb048 {
                Invoke-VitaliaDocker ($runtime048 + @('build','api'))
                Invoke-VitaliaDocker ($runtime048 + @('up','-d','--no-deps','--no-build','--pull','never',
                    '--wait','--wait-timeout','120','api','publication-worker'))
            }
            return
        }
        if ($Accion -eq 'PrepararIA048') {
            Assert-VitaliaEvaluationResume $hasVolume $web
            Invoke-VitaliaDocker ($runtime048 + @('--profile','ia','up','-d','--no-deps','--wait','--wait-timeout','60','ollama'))
            Invoke-VitaliaDocker ($runtime048 + @('--profile','ia','exec','-T','ollama','ollama','pull','qwen3:4b-instruct'))
            $env:VITALIA_047_OLLAMA = 'YES'
            Invoke-VitaliaDocker ($runtime048 + @('up','-d','--no-build','--pull','never',
                '--wait','--wait-timeout','120','api','web','publication-worker'))
            Set-Content -LiteralPath $localModelMarker -Value 'YES'
            Write-Host 'Ollama preparado para Vitalia 048; verifica los accesos y la fuente de IA.'
            return
        }
        if ($env:VITALIA_047_OLLAMA -eq 'YES') {
            try {
                Invoke-VitaliaDocker ($runtime048 + @('--profile','ia','up','-d','--no-deps','--pull','never','ollama'))
            } catch { Write-Warning 'Ollama no inició. Vitalia conserva la orientación de catálogo.' }
        }
        Invoke-VitaliaDocker ($runtime048 + @('up','-d','--no-build','--pull','never',
            '--wait','--wait-timeout','120','api','web','publication-worker'))
        Write-Host 'Vitalia 048 iniciada en http://127.0.0.1:5173 con roles restringidos.'
        Write-Host 'Ejecuta -Accion Verificar048 para comprobar los accesos.'
        return
    }

    if ($Accion -eq 'ActualizarAplicacion') {
        if (!$hasVolume -or !$hasKey) {
            throw 'No existe la evaluación 047 identificada. No se creó ni modificó ninguna base.'
        }
        Assert-VitaliaEvaluationResume $hasVolume $web
        # Nunca ejecutar --prepare ni --replace-scenario durante una actualización.
        # Verificar primero el volumen y su historial de migraciones.
        Invoke-VitaliaDocker ($compose + @('up','-d','--no-build','--pull','never',
            '--wait','--wait-timeout','120','postgres'))
        $before = Invoke-VitaliaPrepare '--status' | Out-String | ConvertFrom-Json
        if ($before.schema -ne 47 -or !$before.originVerified) {
            throw 'La evaluación 047 no coincide con la instalación registrada. No se actualizó la aplicación.'
        }
        Push-Location (Join-Path $root 'apps\vitalia')
        try {
            & $flutterPath pub get
            if ($LASTEXITCODE -ne 0) { throw 'Falló flutter pub get. No se modificó la base 047.' }
            & $flutterPath build web --release --no-web-resources-cdn "--output=$web" `
                --dart-define=VITALIA_SIL_MAIN_MODE=true --dart-define=VITALIA_API_SAME_ORIGIN=true `
                --dart-define=VITALIA_EVALUATION_047=true
            if ($LASTEXITCODE -ne 0) { throw 'Falló la compilación Flutter. No se modificó la base 047.' }
            & (Join-Path $PSScriptRoot 'versionar-web.ps1') -WebPath $web
        } finally { Pop-Location }
        Invoke-VitaliaDocker ($compose + @('build','api'))
        Invoke-VitaliaDocker ($compose + @('up','-d','--wait','--wait-timeout','120','api','web'))
        $after = Invoke-VitaliaPrepare '--status' | Out-String | ConvertFrom-Json
        if ($after.schema -ne 47 -or !$after.originVerified) {
            throw 'No se pudo verificar el estado 047 tras actualizar la aplicación.'
        }
        Write-Host 'Web y API de Vitalia actualizadas. PostgreSQL 047 no fue reconstruido.'
        Write-Host 'Ejecuta -Accion Verificar para comprobar los accesos.'
        return
    }

    if ($Accion -eq 'ReemplazarEscenario') {
        if (!$hasVolume -or !$hasKey) {
            throw 'No existe una evaluación 047 identificada. Para una nueva instalación usa Preparar.'
        }
        # Solo detiene los dos servicios del proyecto dedicado. Nunca hace
        # docker compose down -v ni borra los volúmenes de Vitalia principal.
        Invoke-VitaliaDocker ($compose + @('stop','web','api'))
        Push-Location (Join-Path $root 'apps\vitalia')
        try {
            & $flutterPath pub get
            if ($LASTEXITCODE -ne 0) { throw 'Falló flutter pub get. No se modificaron los datos 047.' }
            & $flutterPath build web --release --no-web-resources-cdn "--output=$web" `
                --dart-define=VITALIA_SIL_MAIN_MODE=true --dart-define=VITALIA_API_SAME_ORIGIN=true `
                --dart-define=VITALIA_EVALUATION_047=true
            if ($LASTEXITCODE -ne 0) { throw 'Falló la compilación Flutter. No se modificaron los datos 047.' }
            & (Join-Path $PSScriptRoot 'versionar-web.ps1') -WebPath $web
        } finally { Pop-Location }
        Invoke-VitaliaDocker ($compose + @('build','api'))
        Invoke-VitaliaDocker ($compose + @('up','-d','--no-build','--pull','never',
            '--wait','--wait-timeout','120','postgres'))
        $result = Invoke-VitaliaPrepare '--replace-scenario' | Out-String | ConvertFrom-Json
        if ($result.schema -ne 47 -or !$result.originVerified -or
            @($result.inventory | Where-Object { $_.matched -ne $_.expected }).Count -gt 0) {
            throw 'La reconstrucción 047 no coincidió con el inventario autorizado.'
        }
        # Se conservan los tres accesos personalizados cifrados de esta
        # instalación; no se restauran ni se reutilizan los usuarios v1.
        $access = Get-VitaliaPersonalizedAccess
        if ($access) {
            $payload = ConvertTo-Json -InputObject $access -Depth 4 -Compress
            $personalized = Invoke-VitaliaPrepare '--custom-credentials' $payload |
                Out-String | ConvertFrom-Json
            if (!$personalized.personalized -or $personalized.accounts -ne 3) {
                throw 'La reconstrucción fue válida, pero no se pudieron restituir los tres accesos personalizados.'
            }
        }
        Invoke-VitaliaDocker ($compose + @('up','-d','--no-build','--pull','never',
            '--wait','--wait-timeout','120','api','web'))
        Write-Host 'Escenario 047 reemplazado: 2 laboratorios, 4 sedes, 7 operadores, 20 pacientes y 100 órdenes.'
        Write-Host 'Los datos anteriores de 047 se eliminaron. PostgreSQL 046 no fue modificado.'
        return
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
            & (Join-Path $PSScriptRoot 'versionar-web.ps1') -WebPath $web
        } finally { Pop-Location }
        Invoke-VitaliaDocker ($compose + @('build','api'))
        Invoke-VitaliaDocker ($compose + @('up','-d','--wait','--wait-timeout','120','postgres'))
        $metadata = ([object[]](Invoke-VitaliaDocker @('volume','inspect',$volume) | Out-String | ConvertFrom-Json))[0]
        Assert-VitaliaEvaluationVolume $metadata $instance
        Invoke-VitaliaPrepare '--prepare'
        Invoke-VitaliaDocker ($compose + @('up','-d','--wait','--wait-timeout','120','api','web'))
    }

    if ($Accion -eq 'PrepararIA') {
        Assert-VitaliaEvaluationResume $hasVolume $web
        $null = Invoke-VitaliaPrepare '--status'
        Invoke-VitaliaDocker ($compose + @('--profile','ia','up','-d','--no-deps','--wait','--wait-timeout','60','ollama'))
        Invoke-VitaliaDocker ($compose + @('--profile','ia','exec','-T','ollama','ollama','pull','qwen3:4b-instruct'))
        $env:VITALIA_047_OLLAMA = 'YES'
        Invoke-VitaliaDocker ($compose + @('up','-d','--no-build','--pull','never','--wait','--wait-timeout','120','api','web'))
        Set-Content -LiteralPath $localModelMarker -Value 'YES'
        Write-Host 'Ollama local preparado. En el portal, una respuesta generativa admitida indica Modelo de IA local.'
        return
    }

    if ($Accion -eq 'Iniciar') {
        Assert-VitaliaEvaluationResume $hasVolume $web
        Invoke-VitaliaDocker ($compose + @('up','-d','--no-build','--pull','never','--wait','--wait-timeout','120','postgres'))
        $null = Invoke-VitaliaPrepare '--status'
        if ($env:VITALIA_047_OLLAMA -eq 'YES') {
            try {
                Invoke-VitaliaDocker ($compose + @('--profile','ia','up','-d','--no-deps','--pull','never','ollama'))
            } catch {
                Write-Warning 'Ollama no inició. Vitalia continúa con la orientación de catálogo.'
            }
        }
        Invoke-VitaliaDocker ($compose + @('up','-d','--no-build','--pull','never','--wait','--wait-timeout','120','api','web'))
        Write-Host 'Vitalia disponible en http://127.0.0.1:5173.'
        return
    }

    if ($Accion -eq 'PersonalizarCredenciales') {
        if (!$hasVolume -or !$hasKey) {
            throw 'Prepara primero PostgreSQL 047. No se modificarán otras bases.'
        }
        $emails = @{
            administrador = $CorreoAdministrador.Trim().ToLowerInvariant()
            operador = $CorreoOperador.Trim().ToLowerInvariant()
            paciente = $CorreoPaciente.Trim().ToLowerInvariant()
        }
        $access = Get-VitaliaPersonalizedAccess
        if ($null -ne $access) {
            foreach ($role in @('administrador','operador','paciente')) {
                if ($access.$role.email -cne $emails[$role]) {
                    throw 'Existe una configuración cifrada con correos distintos. No se modificaron las cuentas.'
                }
            }
        } else {
            $access = @{}
            foreach ($role in @('administrador','operador','paciente')) {
                $secure = Read-Host "Contraseña de evaluacion para $role" -AsSecureString
                $plain = Convert-VitaliaSecureString $secure
                if ($plain.Length -lt 12 -or $plain.Length -gt 128) {
                    throw 'La contraseña debe tener entre 12 y 128 caracteres. No se modificó la base.'
                }
                $access[$role] = @{email=$emails[$role];password=$plain}
            }
            $serialized = ConvertTo-Json -InputObject $access -Depth 4 -Compress
            $protected = ConvertTo-SecureString $serialized -AsPlainText -Force | ConvertFrom-SecureString
            $file = [IO.File]::Open($accessVault,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write)
            try {
                $data = [Text.Encoding]::UTF8.GetBytes($protected)
                $file.Write($data,0,$data.Length)
            } finally { $file.Dispose() }
        }
        $payload = ConvertTo-Json -InputObject $access -Depth 4 -Compress
        $result = Invoke-VitaliaPrepare '--custom-credentials' $payload |
            Out-String | ConvertFrom-Json
        if ($result.personalized -ne $true -or $result.accounts -ne 3) {
            throw 'No se pudo comprobar la personalización de las tres cuentas.'
        }
        Write-Host 'Credenciales de evaluación actualizadas. Ejecuta -Accion Verificar.'
        return
    }

    if ($Accion -eq 'Documentos') {
        $fixtures = Invoke-VitaliaPrepare '--fixtures' | Out-String | ConvertFrom-Json
        Write-VitaliaFixtureDocuments $fixtures
        return
    }
    $credentials = Invoke-VitaliaPrepare '--credentials' | Out-String | ConvertFrom-Json
    $personalized = Get-VitaliaPersonalizedAccess
    if ($null -ne $personalized) {
        foreach ($role in @('administrador','operador','paciente')) {
            $credentials.$role.email = $personalized.$role.email
            $credentials.$role.password = $personalized.$role.password
        }
    }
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
