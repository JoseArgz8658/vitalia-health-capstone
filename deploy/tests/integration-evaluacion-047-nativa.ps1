$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:OS -ne 'Windows_NT' -or !$env:RUNNER_TEMP) {
    throw 'Ejecuta esta prueba solo en el runner Windows descartable de GitHub.'
}
$temporary = Join-Path $env:RUNNER_TEMP ('pg-native-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory $temporary
$archive = Join-Path $temporary 'postgres.zip'
$postgresZip = 'https://get.enterprisedb.com/postgresql/postgresql-16.16-2-windows-x64-binaries.zip'
Write-Host 'Descargando los binarios oficiales de PostgreSQL 16 para el clúster temporal.'
& curl.exe --fail --silent --show-error --location --retry 2 --connect-timeout 15 --max-time 180 --output $archive $postgresZip
if ($LASTEXITCODE -ne 0) { throw 'No se pudo descargar PostgreSQL 16 en el runner.' }
if ((Get-FileHash $archive -Algorithm SHA256).Hash -ine 'add1de261b150e6923266abee293f05050795e73f5356158aee4221a2170c073') {
    throw 'No coincide la huella de PostgreSQL 16.'
}
& tar.exe -xf $archive -C $temporary
if ($LASTEXITCODE -ne 0) { throw 'No se pudieron extraer los binarios del clúster temporal.' }
$bin = Join-Path $temporary 'pgsql\bin'
$psql = Join-Path $bin 'psql.exe'
$pgctl = Join-Path $bin 'pg_ctl.exe'
$initdb = Join-Path $bin 'initdb.exe'
$cluster = Join-Path $temporary 'data'
$pgPort = 55447
$webPort = 55173
$password = [guid]::NewGuid().ToString('N')
$credential = [pscredential]::new('postgres',(ConvertTo-SecureString $password -AsPlainText -Force))
$temporaryPassword = Join-Path $temporary 'init-password'
[IO.File]::WriteAllText($temporaryPassword, "$password`n")
try {
    & $initdb -D $cluster -U postgres -A scram-sha-256 "--pwfile=$temporaryPassword" --no-locale -E UTF8
    if ($LASTEXITCODE -ne 0) { throw 'initdb falló.' }
} finally { Remove-Item -LiteralPath $temporaryPassword }
& $pgctl -D $cluster -l (Join-Path $temporary 'postgres.log') -o "-h 127.0.0.1 -p $pgPort" -w start
if ($LASTEXITCODE -ne 0) { throw 'No arrancó PostgreSQL 16.' }

function Query-Isolated([string]$Database,[string]$Sql) {
    $previous = $env:PGPASSWORD
    try {
        $env:PGPASSWORD = $password
        $result = & $psql -XqAtw -h 127.0.0.1 -p $pgPort -U postgres -d $Database -v ON_ERROR_STOP=1 -c $Sql
        if ($LASTEXITCODE -ne 0) { throw 'Falló una consulta en el clúster temporal.' }
        $result
    } finally { [Environment]::SetEnvironmentVariable('PGPASSWORD',$previous,'Process') }
}

$installer = Join-Path $PSScriptRoot '../evaluacion-047-nativa.ps1'
$env:LOCALAPPDATA = Join-Path $temporary 'user'
$opts = @{ PuertoPostgres=$pgPort; PuertoWeb=$webPort; PsqlCommand=$psql; CredencialPostgres=$credential }
try {
    Query-Isolated postgres 'CREATE DATABASE vitalia_dev'
    Query-Isolated vitalia_dev "CREATE TABLE sentinel (value text); INSERT INTO sentinel VALUES ('034-intacta')"
    $env:PGDATABASE = 'vitalia_dev'
    $env:PGPASSWORD = 'configuracion-de-desarrollo-ficticia'
    Query-Isolated postgres 'CREATE DATABASE vitalia_evaluacion_047'
    Query-Isolated vitalia_evaluacion_047 "CREATE TABLE sentinel (value text); INSERT INTO sentinel VALUES ('otro-destino')"
    $rejected = $false
    try { & $installer -Accion Preflight @opts } catch {
        if ($_.Exception.Message -notlike '*identidad incompatible*') { throw }
        $rejected = $true
    }
    if (!$rejected) { throw 'El instalador no rechazó una base ajena con el nombre reservado.' }
    Query-Isolated postgres 'ALTER DATABASE vitalia_evaluacion_047 RENAME TO otra_base'
    Query-Isolated postgres 'CREATE ROLE vitalia_native047_app NOLOGIN'
    $rejected = $false
    try { & $installer -Accion Preflight @opts } catch {
        if ($_.Exception.Message -notlike '*identidad incompatible*') { throw }
        $rejected = $true
    }
    if (!$rejected) { throw 'El instalador intentó reutilizar un rol ajeno.' }
    Query-Isolated postgres 'ALTER ROLE vitalia_native047_app RENAME TO rol_vitalia_anterior'
    & $installer -Accion Preflight @opts
    if (Test-Path (Join-Path $env:LOCALAPPDATA 'Vitalia\Evaluacion047Nativa')) {
        throw 'Preflight creó archivos.'
    }
    & $installer -Accion Preparar @opts
    $counts = "SELECT (SELECT count(*) FROM vitalia_sil_main_patients),(SELECT count(*) FROM vitalia_sil_main_staff),(SELECT count(*) FROM vitalia_sil_main_sites),(SELECT count(*) FROM vitalia_sil_main_orders),(SELECT count(*) FROM vitalia_sil_main_pending_requests),(SELECT count(*) FROM vitalia_sil_main_reports WHERE published_at IS NOT NULL)"
    $first = Query-Isolated vitalia_evaluacion_047 $counts
    if ($first -ne '20|7|4|100|12|66') { throw "Carga inicial inesperada: $first." }
    & $installer -Accion Preparar @opts
    if ((Query-Isolated vitalia_evaluacion_047 $counts) -cne $first) { throw 'La segunda preparación duplicó la carga.' }
    if ((Query-Isolated vitalia_dev 'SELECT value FROM sentinel') -cne '034-intacta' -or
        (Query-Isolated otra_base 'SELECT value FROM sentinel') -cne 'otro-destino') {
        throw 'Se alteró una base anterior.'
    }
    if ((Query-Isolated vitalia_evaluacion_047 "SELECT count(*) FROM vitalia_schema_migrations") -ne '42') {
        throw 'Historial de migraciones inesperado.'
    }
    if ((Query-Isolated postgres "SELECT rolcanlogin FROM pg_roles WHERE rolname='rol_vitalia_anterior'") -cne 'f') {
        throw 'El rol existente cambió.'
    }
    $privateConfig = Join-Path $env:LOCALAPPDATA 'Vitalia\Evaluacion047Nativa\instancia.json'
    if ((Get-Content -Raw $privateConfig).Contains($password)) {
        throw 'La configuración persistió la contraseña del superusuario.'
    }
    & $installer -Accion Iniciar -NoAbrir
    & $installer -Accion Verificar
    if ($env:PGDATABASE -cne 'vitalia_dev' -or $env:PGPASSWORD -cne 'configuracion-de-desarrollo-ficticia') {
        throw 'El instalador no restauró el entorno de desarrollo.'
    }
    & $installer -Accion Documentos
    $credentials = & $installer -Accion Credenciales | ConvertFrom-Json
    $documentFolder = Join-Path $env:LOCALAPPDATA 'Vitalia\Evaluacion047Nativa\documentos'
    $fixtures = @{}
    foreach ($name in @('solicitud-evaluacion.pdf','informe-evaluacion.pdf')) {
        $fixtures[$name] = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $documentFolder $name)))
    }
    $registrationEmail = 'paciente-ci-' + [guid]::NewGuid().ToString('N') + '@example.invalid'
    @{ credentials=$credentials; fixtures=$fixtures; nativeRoot="http://127.0.0.1:$webPort";
        registrationEmail=$registrationEmail } |
        ConvertTo-Json -Depth 6 -Compress | node backend/test/evaluation-047-edge.cjs
    if ($LASTEXITCODE -ne 0) { throw 'Falló el recorrido completo de Edge.' }
    & $installer -Accion Detener
    if ((Query-Isolated vitalia_dev 'SELECT value FROM sentinel') -cne '034-intacta') {
        throw 'Detener afectó al servidor PostgreSQL o a la base anterior.'
    }
    $beforeReset = Query-Isolated vitalia_evaluacion_047 (
        "SELECT count(*) FROM public.vitalia_accounts WHERE email='$registrationEmail'")
    if ($beforeReset -ne '1') { throw 'El escenario no tiene la cuenta adicional esperada antes de reconstruir.' }
    $denied = $false
    try { & $installer -Accion ReemplazarEscenario @opts } catch { $denied = $true }
    if (!$denied) { throw 'El instalador nativo permitió reemplazar 047 sin confirmación.' }
    & $installer -Accion ReemplazarEscenario -Confirmacion 'REEMPLAZAR SOLO 047' @opts
    if ((Query-Isolated vitalia_evaluacion_047 $counts) -cne $first) {
        throw 'La reconstrucción nativa no dejó el inventario autorizado.'
    }
    $afterReset = Query-Isolated vitalia_evaluacion_047 (
        "SELECT count(*) FROM public.vitalia_accounts WHERE email='$registrationEmail'")
    if ($afterReset -ne '0') { throw 'La cuenta anterior persistió después de reconstruir 047.' }
    if ((Query-Isolated vitalia_dev 'SELECT value FROM sentinel') -cne '034-intacta' -or
        (Query-Isolated otra_base 'SELECT value FROM sentinel') -cne 'otro-destino') {
        throw 'La reconstrucción 047 cambió una base PostgreSQL ajena.'
    }
    & $installer -Accion Iniciar -NoAbrir
    & $installer -Accion Verificar
    & $installer -Accion Detener
    Write-Host 'Windows nativo: reemplazo transaccional 047, cuentas anteriores retiradas, bases ajenas intactas.'
    Write-Host 'Windows nativo: PostgreSQL 16, carga reproducible, bases protegidas y recorrido Edge verificados.'
} finally {
    try {
        if (Test-Path (Join-Path $env:LOCALAPPDATA 'Vitalia\Evaluacion047Nativa\instancia.json')) {
            & $installer -Accion Detener
        }
    } finally {
        & $pgctl -D $cluster -w stop -m fast
    }
}
