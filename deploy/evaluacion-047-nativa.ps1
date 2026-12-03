param(
    [ValidateSet('Preflight','Preparar','Iniciar','Verificar','Credenciales','Documentos','Detener','ReemplazarEscenario')]
    [string]$Accion = 'Preflight',
    [ValidateRange(1,65535)][int]$PuertoPostgres = 5432,
    [ValidateRange(1,65535)][int]$PuertoWeb = 5173,
    [string]$FlutterCommand = 'flutter',
    [string]$PsqlCommand = 'psql',
    [pscredential]$CredencialPostgres,
    [switch]$NoAbrir,
    [switch]$NuevaSerie,
    [string]$Confirmacion
)

$ErrorActionPreference = 'Stop'
if ($Accion -eq 'ReemplazarEscenario' -and $Confirmacion -cne 'REEMPLAZAR SOLO 047') {
    throw 'La reconstrucción de todos los registros 047 requiere -Confirmacion "REEMPLAZAR SOLO 047".'
}
if ($NuevaSerie -and $Accion -ne 'Documentos') { throw '-NuevaSerie requiere -Accion Documentos.' }
if ($env:OS -ne 'Windows_NT' -or !$env:LOCALAPPDATA) { throw 'Se requiere Windows y una sesión de usuario local.' }
. (Join-Path $PSScriptRoot 'verificar-evaluacion-047.ps1')
$root = Split-Path $PSScriptRoot -Parent
$backend = Join-Path $root 'backend'
$state = Join-Path $env:LOCALAPPDATA 'Vitalia\Evaluacion047Nativa'
$settingsFile = Join-Path $state 'instancia.json'
$processFile = Join-Path $state 'proceso.json'
$runtime = Join-Path $state 'runtime'
$cliRelative = 'backend\dist\database\evaluation-047-native-cli.js'
$cli = Join-Path $runtime $cliRelative

function Write-PrivateFile($Path, $Value) {
    $temp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::WriteAllText($temp, ($Value | ConvertTo-Json -Compress))
    try { [IO.File]::Move($temp, $Path) }
    finally { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp } }
}

function Get-OwnedProcess($Record = $null) {
    if (!$Record) {
        if (!(Test-Path -LiteralPath $processFile -PathType Leaf)) { return }
        $Record = Get-Content -LiteralPath $processFile -Raw | ConvertFrom-Json
    }
    if (([int]$record.pid) -lt 1 -or $record.marker -cnotmatch '^vitalia-native047-[0-9a-f-]{36}$') {
        throw 'El registro del proceso no es válido.'
    }
    $process = Get-Process -Id ([int]$record.pid) -ErrorAction SilentlyContinue
    if (!$process) { return }
    $details = Get-CimInstance Win32_Process -Filter "ProcessId = $([int]$record.pid)"
    if (!$details -or $details.ExecutablePath -ne $record.executable -or
        (!$details.CommandLine) -or !$details.CommandLine.EndsWith(' ' + $record.marker, [StringComparison]::Ordinal) -or
        !$details.CreationDate -or
        [Math]::Abs(($process.StartTime.ToUniversalTime() - $details.CreationDate.ToUniversalTime()).TotalSeconds) -gt 1) {
        return
    }
    $process
}

function Test-OwnedListener {
    $running = Get-OwnedProcess
    if (!$running) { return $false }
    $listeners = @(Get-NetTCPConnection -LocalPort $PuertoWeb -State Listen -ErrorAction SilentlyContinue)
    $listeners.Count -eq 1 -and $listeners[0].OwningProcess -eq $running.Id -and
        $listeners[0].LocalAddress -eq '127.0.0.1'
}

function Test-WebPort {
    $used = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()
    if (@($used | Where-Object Port -eq $PuertoWeb).Count -gt 0 -and !(Test-OwnedListener)) {
        throw "El puerto web $PuertoWeb está ocupado por otro proceso. Selecciona un puerto libre antes de preparar la evaluación."
    }
}

function Invoke-CleanNative([scriptblock]$Run, [hashtable]$Add = @{}) {
    $saved = @{}
    foreach ($entry in (Get-ChildItem Env: | Where-Object Name -Match '^(PG|VITALIA_|NODE_OPTIONS$|NODE_PATH$)')) {
        $saved[$entry.Name] = $entry.Value
        Remove-Item -LiteralPath ('Env:' + $entry.Name)
    }
    try {
        foreach ($name in $Add.Keys) { [Environment]::SetEnvironmentVariable($name, [string]$Add[$name], 'Process') }
        & $Run
        if ($LASTEXITCODE -ne 0) { throw 'El comando nativo terminó con error. Revisa el mensaje anterior.' }
    } finally {
        foreach ($name in $Add.Keys) { Remove-Item -LiteralPath ('Env:' + $name) -ErrorAction SilentlyContinue }
        foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
    }
}

function Invoke-EvaluationNative([string]$Command, $Admin = $null, [string]$CommandPath = $cli) {
    if (!(Test-Path -LiteralPath $CommandPath -PathType Leaf)) { throw 'Primero ejecuta Preparar para compilar el backend.' }
    $payload = @{
        port = $PuertoPostgres; webPort = $PuertoWeb; key = $key; state = $state
    }
    if ($Admin) {
        $payload.admin = @{ user = $Admin.UserName; password = $Admin.GetNetworkCredential().Password }
    }
    if ($Command -eq '--replace-scenario') { $payload.replaceConfirmation = $Confirmacion }
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json -Compress)))
    (Invoke-CleanNative { $encoded | & $node.Source $CommandPath $Command }) | ConvertFrom-Json
}

function Resolve-Edge {
    $edge = Get-Command 'msedge.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($edge) { return $edge.Source }
    foreach ($directory in @(${env:ProgramFiles(x86)}, $env:ProgramFiles, $env:LOCALAPPDATA)) {
        if (!$directory) { continue }
        $candidate = Join-Path $directory 'Microsoft\Edge\Application\msedge.exe'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    throw 'No se encontró Microsoft Edge.'
}

function Test-PostgresPreflight($Admin, $Instance) {
    $psql = Get-Command $PsqlCommand -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (!$psql -and $PsqlCommand -eq 'psql') {
        $psql = Get-Command (Join-Path $env:ProgramFiles 'PostgreSQL\16\bin\psql.exe') -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    if (!$psql) { throw 'Agrega psql de PostgreSQL 16 al PATH o indica -PsqlCommand con su ruta.' }
    $sql = @'
BEGIN READ ONLY;
SELECT json_build_object(
  'valid', current_database() = 'postgres' AND inet_server_addr() = '127.0.0.1'::inet
    AND current_setting('server_version_num')::integer BETWEEN 160000 AND 169999 AND rolsuper,
  'destination', (SELECT json_build_object('owner',pg_get_userbyid(datdba),
      'label',shobj_description(oid,'pg_database'),'open',datallowconn)
      FROM pg_database WHERE datname='vitalia_evaluacion_047'),
  'roles', (SELECT COALESCE(json_agg(json_build_object('label',shobj_description(oid,'pg_authid'),
    'restricted',rolcanlogin AND NOT (rolsuper OR rolcreatedb OR rolcreaterole OR rolinherit OR rolreplication OR rolbypassrls)
    AND NOT EXISTS (SELECT FROM pg_auth_members WHERE member=pg_roles.oid))), '[]'::json)
    FROM pg_roles WHERE rolname IN ('vitalia_native047_owner','vitalia_native047_app'))
) FROM pg_roles WHERE rolname=current_user;
COMMIT;
'@
    $reply = (Invoke-CleanNative {
        $sql | & $psql.Source -XqAtw -h 127.0.0.1 -p $PuertoPostgres -d postgres -U $Admin.UserName -v ON_ERROR_STOP=1
    } @{ PGPASSWORD = $Admin.GetNetworkCredential().Password; PGCONNECT_TIMEOUT = '4'; PGOPTIONS = '-c search_path=pg_catalog -c statement_timeout=5000' }) |
        ConvertFrom-Json
    if (!$reply.valid) { throw 'Se requiere PostgreSQL 16 local y un administrador autorizado para crear la base y los roles.' }
    $label = "vitalia-native047:$Instance"
    if (@($reply.roles | Where-Object { !$Instance -or $_.label -cne $label -or !$_.restricted }).Count -gt 0 -or
        @($reply.roles).Count -eq 1 -or
        ($reply.destination -and (!$Instance -or $reply.destination.label -cne $label -or
            $reply.destination.owner -cne 'vitalia_native047_owner' -or !$reply.destination.open -or @($reply.roles).Count -ne 2))) {
        throw 'La base o los roles dedicados existen con una identidad incompatible. Instalación bloqueada.'
    }
    $reply
}

$lease = $null
if ($Accion -ne 'Preflight') {
    if ($Accion -eq 'Preparar') { $null = New-Item -ItemType Directory -Path $state -Force }
    if (!(Test-Path -LiteralPath $state -PathType Container)) { throw 'Primero ejecuta Preparar.' }
    $lease = [IO.File]::Open((Join-Path $state 'operacion.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
}
try {
    $key = $null
    $instance = ''
    if (Test-Path -LiteralPath $settingsFile -PathType Leaf) {
        $settings = Get-Content -LiteralPath $settingsFile -Raw | ConvertFrom-Json
        if (($PSBoundParameters.ContainsKey('PuertoPostgres') -and $PuertoPostgres -ne $settings.pgPort) -or
            ($PSBoundParameters.ContainsKey('PuertoWeb') -and $PuertoWeb -ne $settings.webPort)) {
            throw 'Los puertos indicados difieren de la configuración privada de esta instancia.'
        }
        $PuertoPostgres = [int]$settings.pgPort
        $PuertoWeb = [int]$settings.webPort
        $key = [pscredential]::new('evaluacion', ($settings.protectedKey | ConvertTo-SecureString)).GetNetworkCredential().Password
        if ($key -cnotmatch '^[a-f0-9]{64}$') { throw 'La clave protegida de evaluación es inválida.' }
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            $instance = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($key)))).Replace('-','').ToLowerInvariant().Substring(0,32)
        } finally { $sha.Dispose() }
    } elseif ($Accion -notin @('Preflight','Preparar')) {
        throw 'Falta la configuración privada de evaluación. Ejecuta Preparar.'
    }

    if ($Accion -eq 'Detener') {
        $running = Get-OwnedProcess
        if ($running) {
            Stop-Process -InputObject $running -ErrorAction Stop
            if (!$running.WaitForExit(5000)) { throw 'El proceso identificado aún se está cerrando.' }
        }
        if (Test-Path -LiteralPath $processFile) { Remove-Item -LiteralPath $processFile }
        Write-Host 'La evaluación nativa está detenida.'
        return
    }

    if ($PuertoWeb -eq $PuertoPostgres) { throw 'El puerto web debe ser distinto al de PostgreSQL.' }
    $node = Get-Command node -CommandType Application | Select-Object -First 1
    if ((Invoke-CleanNative { & $node.Source '--version' }) -notmatch '^v(2[2-9]|[3-9]\d)\.') {
        throw 'Se requiere Node.js 22 o posterior.'
    }
    $url = "http://127.0.0.1:$PuertoWeb"
    if ($Accion -in @('Preflight','Preparar','Iniciar','Verificar','ReemplazarEscenario')) { Test-WebPort }
    if ($Accion -in @('Preflight','Preparar','ReemplazarEscenario')) {
        $npm = Get-Command npm.cmd -CommandType Application | Select-Object -First 1
        $flutter = Get-Command $FlutterCommand -CommandType Application | Select-Object -First 1
        $null = Resolve-Edge
        if (!$CredencialPostgres) {
            $CredencialPostgres = Get-Credential -UserName 'postgres' -Message 'Administrador de PostgreSQL local para verificar el destino 047'
        }
        if (!$CredencialPostgres -or !$CredencialPostgres.Password.Length) { throw 'Se requiere la credencial autorizada de PostgreSQL.' }
        $catalog = Test-PostgresPreflight $CredencialPostgres $instance
        if ($Accion -eq 'Preflight') {
            if ($catalog.destination -and (Test-Path -LiteralPath $cli -PathType Leaf)) {
                $null = Invoke-EvaluationNative '--status'
            }
            Write-Host "Preflight correcto. PostgreSQL 16 local en $PuertoPostgres. Web: $url."
            return
        }
        if ($Accion -eq 'ReemplazarEscenario' -and !(Test-Path -LiteralPath $settingsFile -PathType Leaf)) {
            throw 'No existe una instalación 047 identificada. Ejecuta Preparar primero.'
        }
        if (Get-OwnedProcess) { throw 'Detén la evaluación nativa antes de reconstruir.' }
        $candidate = Join-Path $state ('preparando-' + [guid]::NewGuid().ToString('N'))
        $candidateBackend = Join-Path $candidate 'backend'
        $candidateFlutter = Join-Path $candidate 'flutter'
        $null = New-Item -ItemType Directory -Path $candidateBackend,$candidateFlutter
        try {
            foreach ($name in @('src','database','package.json','package-lock.json','tsconfig.json')) {
                Copy-Item -LiteralPath (Join-Path $backend $name) -Destination $candidateBackend -Recurse
            }
            Push-Location $candidateBackend
            try {
                Invoke-CleanNative { & $npm.Source ci }
                Invoke-CleanNative { & $npm.Source run build }
            } finally { Pop-Location }

            $flutterProject = Join-Path $root 'apps\vitalia'
            foreach ($name in @('lib','web','assets','pubspec.yaml','pubspec.lock')) {
                Copy-Item -LiteralPath (Join-Path $flutterProject $name) -Destination $candidateFlutter -Recurse
            }
            $webCandidate = Join-Path $candidate 'web'
            Push-Location $candidateFlutter
            try {
                & $flutter.Source build web --release --no-web-resources-cdn "--output=$webCandidate" `
                    --dart-define=VITALIA_SIL_MAIN_MODE=true --dart-define=VITALIA_API_SAME_ORIGIN=true `
                    --dart-define=VITALIA_EVALUATION_047=true
                if ($LASTEXITCODE -ne 0) { throw 'Falló la compilación Flutter Web.' }
                & (Join-Path $PSScriptRoot 'versionar-web.ps1') -WebPath $webCandidate
            } finally { Pop-Location }
            Remove-Item -LiteralPath $candidateFlutter -Recurse

            if (!$key) {
                $bytes = New-Object byte[] 32
                $random = [Security.Cryptography.RandomNumberGenerator]::Create()
                try { $random.GetBytes($bytes) } finally { $random.Dispose() }
                $key = ([BitConverter]::ToString($bytes)).Replace('-','').ToLowerInvariant()
                Write-PrivateFile $settingsFile @{
                    protectedKey = ConvertTo-SecureString $key -AsPlainText -Force | ConvertFrom-SecureString
                    pgPort = $PuertoPostgres; webPort = $PuertoWeb
                }
            }
            $command = if ($Accion -eq 'ReemplazarEscenario') { '--replace-scenario' } else { '--prepare' }
            $result = Invoke-EvaluationNative $command $CredencialPostgres (Join-Path $candidate $cliRelative)
            if ($result.schema -ne 47 -or !$result.originVerified) { throw 'No se pudo verificar la carga 047.' }
            $previous = "$candidate-anterior"
            if (Test-Path -LiteralPath $runtime) { [IO.Directory]::Move($runtime, $previous) }
            try { [IO.Directory]::Move($candidate, $runtime) }
            catch {
                if (Test-Path -LiteralPath $previous) { [IO.Directory]::Move($previous, $runtime) }
                throw
            }
            if (Test-Path -LiteralPath $previous) { Remove-Item -LiteralPath $previous -Recurse }
        } finally {
            if (Test-Path -LiteralPath $candidate) { Remove-Item -LiteralPath $candidate -Recurse }
        }
        if ($Accion -eq 'ReemplazarEscenario') {
            Write-Host 'Escenario 047 reconstruido: 2 laboratorios, 4 sedes, 7 operadores, 20 pacientes y 100 órdenes.'
            Write-Host 'Los registros anteriores de 047 se eliminaron. Las otras bases PostgreSQL permanecen sin cambios.'
        } else {
            Write-Host "Evaluación 047 preparada en PostgreSQL local. Para abrirla ejecuta Iniciar ($url)."
        }
        return
    }

    if ($Accion -eq 'Iniciar') {
        $edge = if (!$NoAbrir) { Resolve-Edge }
        if (!(Get-OwnedProcess)) {
            $null = Invoke-EvaluationNative '--status'
            if (Test-Path -LiteralPath $processFile) { Remove-Item -LiteralPath $processFile }
            $record = Invoke-EvaluationNative '--start'
            try { Write-PrivateFile $processFile $record }
            catch {
                $started = Get-OwnedProcess $record
                if ($started) { Stop-Process -InputObject $started }
                throw
            }
        }
        $healthy = $false
        for ($i = 0; $i -lt 25; $i++) {
            if (!(Get-OwnedProcess)) { break }
            try {
                if ((Test-OwnedListener) -and (Invoke-RestMethod "$url/api/health" -TimeoutSec 2).status -eq 'ok') {
                    $healthy = $true
                    break
                }
            } catch { }
            Start-Sleep -Milliseconds 400
        }
        if (!$healthy) {
            $owned = Get-OwnedProcess
            if ($owned) { Stop-Process -InputObject $owned }
            throw "Vitalia no arrancó. Revisa $state\backend.log."
        }
        if ($edge) { Start-Process -FilePath $edge -ArgumentList $url }
        Write-Host "Vitalia 047 nativa disponible en $url."
        return
    }

    if ($Accion -eq 'Documentos') {
        $fixtures = Invoke-EvaluationNative '--fixtures'
        $directory = Join-Path $state 'documentos'
        if ($NuevaSerie) { $directory = Join-Path $directory ([guid]::NewGuid().ToString('N')) }
        $null = New-Item -ItemType Directory -Path $directory -Force
        foreach ($name in @('solicitud-evaluacion.pdf','informe-evaluacion.pdf')) {
            $path = Join-Path $directory $name
            if (!(Test-Path -LiteralPath $path)) {
                [IO.File]::WriteAllBytes($path, [Convert]::FromBase64String($fixtures.$name))
            }
        }
        Write-Host "PDF ficticios disponibles en $directory."
        return
    }
    $credentials = Invoke-EvaluationNative '--credentials'
    if ($Accion -eq 'Credenciales') {
        $credentials | ConvertTo-Json -Depth 4
        return
    }
    if (!(Test-OwnedListener)) { throw 'Primero inicia la evaluación nativa.' }
    Test-VitaliaEvaluationAccess $credentials -Root $url
    Write-Host "Esquema 047, carga sintética y acceso de los tres roles verificados en $url."
} finally {
    if ($lease) { $lease.Dispose() }
}
