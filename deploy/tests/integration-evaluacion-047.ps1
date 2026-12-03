$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or !$env:RUNNER_TEMP) {
    throw 'La prueba de integración usa un runner descartable de GitHub.'
}
. (Join-Path $PSScriptRoot '../verificar-evaluacion-047.ps1')

function Invoke-CheckDocker([string[]]$Arguments) {
    $output = & docker @Arguments
    if ($LASTEXITCODE -ne 0) { throw 'Un paso de Docker para evaluación 047 falló.' }
    $output
}

$env:VITALIA_047_KEY = & node -e "process.stdout.write(require('crypto').randomBytes(32).toString('hex'))"
$env:VITALIA_047_INSTANCE = & node -e "process.stdout.write(require('crypto').createHash('sha256').update(process.env.VITALIA_047_KEY).digest('hex').slice(0,32))"
$env:VITALIA_047_PASSWORD = & node -e "process.stdout.write(require('crypto').createHmac('sha256',Buffer.from(process.env.VITALIA_047_KEY,'hex')).update('vitalia-evaluacion-047:postgres').digest('hex'))"
$env:VITALIA_047_WEB = Join-Path $PWD 'apps/vitalia/build/web'
$versioner = Join-Path $PSScriptRoot '../versionar-web.ps1'
# Isolated fixtures prove that a changed build gets a different URL and that
# repeated runs do not modify an already versioned build.
$fixtureWeb = Join-Path $env:RUNNER_TEMP ('vitalia-version-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $fixtureWeb
try {
    $fixtureMain = Join-Path $fixtureWeb 'main.dart.js'
    $fixtureBoot = Join-Path $fixtureWeb 'flutter_bootstrap.js'
    $fixtureIndex = Join-Path $fixtureWeb 'index.html'
    [IO.File]::WriteAllText($fixtureMain, 'first-build')
    [IO.File]::WriteAllText($fixtureBoot, '{"mainJsPath":"main.dart.js"}')
    [IO.File]::WriteAllText($fixtureIndex, '<script src="flutter_bootstrap.js" async></script>')
    & $versioner -WebPath $fixtureWeb
    $firstBoot = [IO.File]::ReadAllText($fixtureBoot)
    $firstIndex = [IO.File]::ReadAllText($fixtureIndex)
    if ($firstBoot -cnotmatch 'main\.dart\.js\?v=[a-f0-9]{64}' -or
        $firstIndex -cnotmatch 'flutter_bootstrap\.js\?v=[a-f0-9]{64}') {
        throw 'Versioned entrypoints missing.'
    }
    & $versioner -WebPath $fixtureWeb
    if ([IO.File]::ReadAllText($fixtureBoot) -cne $firstBoot -or
        [IO.File]::ReadAllText($fixtureIndex) -cne $firstIndex) {
        throw 'Versioning is not idempotent.'
    }
    [IO.File]::WriteAllText($fixtureMain, 'second-build')
    & $versioner -WebPath $fixtureWeb
    if ([IO.File]::ReadAllText($fixtureBoot) -ceq $firstBoot -or
        [IO.File]::ReadAllText($fixtureIndex) -ceq $firstIndex) {
        throw 'Changed compilation reused the old entrypoint URLs.'
    }
} finally { Remove-Item -LiteralPath $fixtureWeb -Recurse -Force }
& $versioner -WebPath $env:VITALIA_047_WEB
$bootContent = [IO.File]::ReadAllText((Join-Path $env:VITALIA_047_WEB 'flutter_bootstrap.js'))
$indexContent = [IO.File]::ReadAllText((Join-Path $env:VITALIA_047_WEB 'index.html'))
$entryVersion = [regex]::Match($bootContent, 'main\.dart\.js\?v=([a-f0-9]{64})')
if (!$entryVersion.Success -or !$indexContent.Contains('flutter_bootstrap.js?v=' + $entryVersion.Groups[1].Value)) {
    throw 'Compiled web entrypoints are not consistently versioned.'
}
$webVersion = $entryVersion.Groups[1].Value

$env:VITALIA_JOURNEY_PLAYWRIGHT = Join-Path $env:RUNNER_TEMP 'vitalia-browser/node_modules/playwright'
$compose = @('compose','--project-name','vitalia-evaluacion-047','--env-file','deploy/evaluacion-047.env','-f','compose.evaluacion-047.yaml')
$null = Invoke-CheckDocker @('volume','create','--label','com.docker.compose.project=vitalia','vitalia_postgres_data')
$legacyMount = 'type=volume,source=vitalia_postgres_data,target=/legacy'
$null = Invoke-CheckDocker @('run','--rm','--mount',$legacyMount,'postgres:16.15-bookworm',
    'sh','-c','printf certificado-046 > /legacy/test-sentinel')
$old = Invoke-CheckDocker @('volume','inspect','vitalia_postgres_data') | Out-String
$config = Invoke-CheckDocker ($compose + @('--profile','maintenance','config','--format','json')) | Out-String | ConvertFrom-Json
Assert-VitaliaEvaluationConfiguration $config $env:VITALIA_047_INSTANCE
Invoke-CheckDocker ($compose + @('build','api'))
Invoke-CheckDocker ($compose + @('up','-d','--wait','--wait-timeout','120','postgres'))
$metadata = ([object[]](Invoke-CheckDocker @('volume','inspect','vitalia-evaluacion-047-postgres-data') | Out-String | ConvertFrom-Json))[0]
Assert-VitaliaEvaluationVolume $metadata $env:VITALIA_047_INSTANCE
$containers = @(Invoke-CheckDocker ($compose + @('ps','-aq')))
$inspected = [object[]](Invoke-CheckDocker (@('inspect') + $containers) | Out-String | ConvertFrom-Json)
Assert-VitaliaEvaluationContainers $inspected $env:VITALIA_047_INSTANCE
$prepare = $compose + @('run','--rm','--no-deps','-T','-e','VITALIA_047_KEY','-e','VITALIA_047_INSTANCE','prepare')
$first = Invoke-CheckDocker ($prepare + @('--prepare')) | Out-String | ConvertFrom-Json
$again = Invoke-CheckDocker ($prepare + @('--prepare')) | Out-String | ConvertFrom-Json
if ($first.schema -ne 47 -or $first.migrations -ne 42 -or !$first.originVerified -or
    ($first | ConvertTo-Json -Depth 8 -Compress) -cne ($again | ConvertTo-Json -Depth 8 -Compress)) {
    throw 'La carga nueva o su repetición no coincidió.'
}
foreach ($entry in $first.inventory) {
    if ($entry.expected -ne $entry.matched) { throw "Inventario incompleto: $($entry.table)." }
}
if (@($first.dependencies).Count -ne 0) { throw 'El escenario inicial contiene referencias externas.' }
Invoke-CheckDocker ($compose + @('up','-d','--wait','--wait-timeout','120','api','web'))
# Los nombres de entrada son estables aunque cambie la compilación Flutter.
foreach ($resource in @('/', '/index.html', "/flutter_bootstrap.js?v=$webVersion", "/main.dart.js?v=$webVersion", '/favicon.png')) {
    $headers = & curl --fail --silent --show-error --head "http://127.0.0.1:5173$resource"
    if ($LASTEXITCODE -ne 0) { throw "No se pudo consultar $resource." }
    $policy = if ($resource -eq '/favicon.png') { 'no-cache, must-revalidate' } else { 'no-store' }
    if (@($headers | Where-Object { $_.Trim() -ieq "Cache-Control: $policy" }).Count -ne 1) {
        throw "Política de actualización incorrecta para $resource."
    }
}
Write-Host 'Política de actualización de Flutter verificada mediante HTTP.'
$credentialsJson = Invoke-CheckDocker ($prepare + @('--credentials')) | Out-String
Test-VitaliaEvaluationAccess ($credentialsJson | ConvertFrom-Json) -InitialDataset
$fixtures = Invoke-CheckDocker ($prepare + @('--fixtures')) | Out-String | ConvertFrom-Json
$freshFixtures = Invoke-CheckDocker ($prepare + @('--fixtures')) | Out-String | ConvertFrom-Json
if ($fixtures.'solicitud-evaluacion.pdf' -ceq $freshFixtures.'solicitud-evaluacion.pdf' -or
    $fixtures.'informe-evaluacion.pdf' -ceq $freshFixtures.'informe-evaluacion.pdf') {
    throw 'Los PDF de ensayo repiten el contenido de la serie anterior.'
}
$registrationEmail = 'paciente-ci-' + [guid]::NewGuid().ToString('N') + '@example.invalid'
$registrationQuery = "SELECT role_code FROM public.vitalia_accounts WHERE email = '$registrationEmail'"
$query = $compose + @('exec','-T','postgres','psql','-U','vitalia_eval047','-d',
    'vitalia_evaluacion_047','-XAt','-v','ON_ERROR_STOP=1','-c',$registrationQuery)
if (@(Invoke-CheckDocker $query).Count -ne 0) {
    throw 'El correo ficticio ya existe antes de abrir el formulario.'
}

# Un segundo proxy simula el ingreso TLS desde un nombre distinto de localhost.
# La web del Compose conserva deploy/nginx.conf y la API solo está en su red privada.
$tlsPath = Join-Path $env:RUNNER_TEMP 'vitalia-047-https'
$null = New-Item -Path $tlsPath -ItemType Directory -Force
& openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=vitalia-evaluacion.test `
    -addext subjectAltName=DNS:vitalia-evaluacion.test `
    -keyout (Join-Path $tlsPath 'key.pem') -out (Join-Path $tlsPath 'cert.pem') 2>$null
if ($LASTEXITCODE -ne 0) { throw 'No se pudo crear el certificado temporal de CI.' }
$tlsContainer = 'vitalia-047-https-ci'
$proxyConfig = Join-Path $PSScriptRoot 'evaluacion-047-https.conf'
try {
    $null = Invoke-CheckDocker @('run','--detach','--rm','--name',$tlsContainer,
        '--network','vitalia-evaluacion-047_default','-p','127.0.0.1:5443:443',
        '--mount',"type=bind,source=$tlsPath,target=/tls,readonly",
        '--mount',"type=bind,source=$proxyConfig,target=/etc/nginx/conf.d/default.conf,readonly",
        'nginx:1.28-alpine')
    $healthy = $false
    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        & curl --fail --silent --insecure --max-time 2 --resolve 'vitalia-evaluacion.test:5443:127.0.0.1' `
            'https://vitalia-evaluacion.test:5443/api/health' | Out-Null
        if ($LASTEXITCODE -eq 0) { $healthy = $true; break }
        Start-Sleep -Seconds 1
    }
    if (!$healthy) { throw 'El proxy HTTPS de CI no está disponible.' }
    $journey = @{ credentials = ($credentialsJson | ConvertFrom-Json); fixtures = $fixtures; registrationEmail = $registrationEmail }
    $result = @($journey | ConvertTo-Json -Depth 6 -Compress | node backend/test/evaluation-047-edge.cjs)
    if ($LASTEXITCODE -ne 0) {
        $result | Write-Host
        throw 'Falló el recorrido Edge de la instalación 047.'
    }
    $journey.receipt = $result[-1] | ConvertFrom-Json
    $result | Select-Object -SkipLast 1 | Write-Host
    $roles = @(Invoke-CheckDocker $query)
    if ($roles.Count -ne 1 -or $roles[0] -cne 'paciente') {
        throw 'PostgreSQL no tiene exactamente una cuenta nueva con rol paciente.'
    }
    Write-Host 'PostgreSQL 047: persistió una sola cuenta paciente después de registro y duplicado.'
} finally {
    & docker stop $tlsContainer 2>$null | Out-Null
}
Assert-VitaliaEvaluationResume $true $env:VITALIA_047_WEB
Invoke-CheckDocker ($compose + @('stop','web','api','postgres'))
Invoke-CheckDocker ($compose + @('up','-d','--no-build','--pull','never','--wait','--wait-timeout','120','postgres'))
$afterRestart = Invoke-CheckDocker ($prepare + @('--status')) | Out-String | ConvertFrom-Json
if ($afterRestart.schema -ne 47 -or !$afterRestart.originVerified) { throw 'Se perdió el escenario 047 al reiniciar.' }
Invoke-CheckDocker ($compose + @('up','-d','--no-build','--pull','never','--wait','--wait-timeout','120','api','web'))
$journey | ConvertTo-Json -Depth 8 -Compress | node backend/test/evaluation-047-edge.cjs --verify-restart
if ($LASTEXITCODE -ne 0) { throw 'Falló la comprobación de persistencia tras reiniciar.' }
if ($old -cne (Invoke-CheckDocker @('volume','inspect','vitalia_postgres_data') | Out-String)) {
    throw 'Cambió la identidad del volumen anterior simulado.'
}
$legacyReadOnly = "$legacyMount,readonly"
$sentinel = Invoke-CheckDocker @('run','--rm','--mount',$legacyReadOnly,'postgres:16.15-bookworm',
    'cat','/legacy/test-sentinel')
if ($sentinel -cne 'certificado-046') { throw 'Cambió el contenido del volumen anterior simulado.' }
# Personalizar las mismas tres identidades, sin alterar roles, pacientes ni informes.
$custom = @{
    administrador = @{email='admin-ci@example.invalid';password='AccesoAdministradorCI047'}
    operador = @{email='operador-ci@example.invalid';password='AccesoOperadorCI047'}
    paciente = @{email='paciente-ci-acceso@example.invalid';password='AccesoPacienteCI047'}
}
$customJson = ConvertTo-Json -InputObject $custom -Compress -Depth 4
$encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($customJson))
$changeArgs = $prepare + @('--custom-credentials')
$changedJson = $encoded | & docker @changeArgs | Out-String
if ($LASTEXITCODE -ne 0) { throw 'No se pudieron cambiar las credenciales de evaluación.' }
$changed = $changedJson | ConvertFrom-Json
if ($changed.personalized -ne $true -or $changed.accounts -ne 3) {
    throw 'La personalización no comprobó las tres cuentas.'
}
$afterAccess = Invoke-CheckDocker ($prepare + @('--status')) | Out-String | ConvertFrom-Json
if ($afterAccess.schema -ne 47 -or !$afterAccess.originVerified -or
    @($afterAccess.inventory | Where-Object { $_.expected -ne $_.matched }).Count -gt 0) {
    throw 'La personalización alteró el inventario o historial de evaluación.'
}
$customCredentials = $credentialsJson | ConvertFrom-Json
foreach ($role in @('administrador','operador','paciente')) {
    $customCredentials.$role.email = $custom[$role].email
    $customCredentials.$role.password = $custom[$role].password
}
Test-VitaliaEvaluationAccess $customCredentials
$nextFixtures = Invoke-CheckDocker ($prepare + @('--fixtures')) | Out-String | ConvertFrom-Json
$fixtureBody = [Text.Encoding]::ASCII.GetString(
    [Convert]::FromBase64String($nextFixtures.'solicitud-evaluacion.pdf'))
if (!$fixtureBody.Contains($custom.paciente.email)) {
    throw 'El PDF ficticio no usa el correo actual del paciente.'
}
Write-Host 'Accesos personalizados: tres roles verificados, historial preservado y PDF coherente.'
# La reconstrucción se limita al proyecto 047, elimina las cuentas creadas
# durante el ensayo y no modifica el volumen simulado de PostgreSQL 046.
Invoke-CheckDocker ($compose + @('stop','web','api'))
$denied = $false
try { $null = Invoke-CheckDocker ($prepare + @('--replace-scenario')) }
catch { $denied = $true }
if (!$denied) { throw 'Se permitió reconstruir 047 sin autorización explícita.' }
$originalProof = $env:VITALIA_047_RESET_PROOF
try {
    $env:VITALIA_047_RESET_PROOF = 'REEMPLAZAR_047_' + $env:VITALIA_047_INSTANCE
    $reset = $compose + @('run','--rm','--no-deps','-T',
        '-e','VITALIA_047_KEY','-e','VITALIA_047_INSTANCE',
        '-e','VITALIA_047_RESET_PROOF','prepare','--replace-scenario')
    $rebuild = Invoke-CheckDocker $reset | Out-String | ConvertFrom-Json
} finally {
    [Environment]::SetEnvironmentVariable('VITALIA_047_RESET_PROOF',$originalProof,'Process')
}
if ($rebuild.schema -ne 47 -or !$rebuild.originVerified -or
    @($rebuild.inventory | Where-Object { $_.expected -ne $_.matched }).Count -ne 0) {
    throw 'La reconstrucción 047 no generó el inventario exacto.'
}
$afterCustom = Invoke-CheckDocker ($prepare + @('--status')) | Out-String | ConvertFrom-Json
if ($afterCustom.schema -ne 47 -or !$afterCustom.originVerified) {
    throw 'No se conservó la marca privada del escenario 047.'
}
$previousAccount = Invoke-CheckDocker ($compose + @('exec','-T','postgres',
    'psql','-U','vitalia_eval047','-d','vitalia_evaluacion_047','-At','-c',
    "SELECT count(*) FROM public.vitalia_accounts WHERE email='$registrationEmail'"))
if ($previousAccount -ne '0') { throw 'Persistió una cuenta de evaluación anterior tras reconstruir 047.' }
$legacyReadOnly = "$legacyMount,readonly"
$sentinel = Invoke-CheckDocker @('run','--rm','--mount',$legacyReadOnly,
    'postgres:16.15-bookworm','cat','/legacy/test-sentinel')
if ($sentinel -cne 'certificado-046') { throw 'La reconstrucción 047 afectó al volumen 046.' }
Invoke-CheckDocker ($compose + @('up','-d','--no-build','--pull','never','--wait','--wait-timeout','120','api','web'))
$afterResetCredentials = Invoke-CheckDocker ($prepare + @('--credentials')) | Out-String | ConvertFrom-Json
Test-VitaliaEvaluationAccess $afterResetCredentials -InitialDataset
Write-Host 'Reemplazo de carga 047: transacción, autorización, 20 pacientes y aislamiento 046 verificados.'
Write-Host 'Compose 047: volumen 046 separado, carga repetible, 20 pacientes, 7 operadores, 4 sedes, 100 órdenes, PDF y sesiones verificados.'

# Ensayo 048 en el mismo volumen sintético, únicamente en el runner descartable.
# No se toca la instalación local ni se autoriza la migración de datos del usuario.
Invoke-CheckDocker ($compose + @('stop','web','api'))
$upgrade = $compose + @('run','--rm','--no-deps','-T','-e','VITALIA_047_KEY',
    '-e','VITALIA_047_INSTANCE','--entrypoint','node','prepare','dist/database/evaluation-048-upgrade.js')
$preflight048 = Invoke-CheckDocker ($upgrade + @('--status')) | Out-String | ConvertFrom-Json
$credentialsBlocked = $false
try { $null = Invoke-CheckDocker ($upgrade + @('--credentials')) }
catch { $credentialsBlocked = $true }
if (!$credentialsBlocked) { throw 'Se permitió consultar accesos 048 antes de migrar.' }
$fixturesBlocked = $false
try { $null = Invoke-CheckDocker ($upgrade + @('--fixtures')) }
catch { $fixturesBlocked = $true }
if (!$fixturesBlocked) { throw 'Se permitió obtener documentos 048 antes de migrar.' }
if ($preflight048.schema -ne 47 -or $preflight048.changed) { throw 'Preflight 048 incorrecto.' }
$denied048 = $false
try { $null = Invoke-CheckDocker ($upgrade + @('--apply')) }
catch { $denied048 = $true }
if (!$denied048) { throw '048 se aplicó sin autorización.' }
$ciDump = '/tmp/vitalia-047-ci-only.dump'
$hostDump = Join-Path $env:RUNNER_TEMP 'vitalia-047-ci-only.dump'
$ownerArgs = $compose + @('exec','-T','postgres')
try {
    # Evidencia real del requisito de respaldo, solo con datos sintéticos en CI.
    Invoke-CheckDocker ($ownerArgs + @('pg_dump','-U','vitalia_eval047','-d','vitalia_evaluacion_047','-Fc','-f',$ciDump))
    $null = Invoke-CheckDocker ($ownerArgs + @('pg_restore','--list',$ciDump))
    $digest = (Invoke-CheckDocker ($ownerArgs + @('sha256sum',$ciDump)) | Out-String).Trim().Split(' ')[0]
    if ($digest -cnotmatch '^[a-f0-9]{64}$') { throw 'No se obtuvo huella del archivo sintético.' }
    $postgresId = (Invoke-CheckDocker ($compose + @('ps','-q','postgres')) | Out-String).Trim()
    if (!$postgresId) { throw 'No se identificó PostgreSQL de CI.' }
    $null = Invoke-CheckDocker @('cp',"${postgresId}:${ciDump}",$hostDump)
    # Archivo exclusivamente sintético; el usuario no root de la imagen debe poder leerlo.
    & chmod 0444 $hostDump
    if ($LASTEXITCODE -ne 0) { throw 'No se pudo preparar evidencia de CI.' }
    if ((Get-FileHash -LiteralPath $hostDump -Algorithm SHA256).Hash.ToLowerInvariant() -cne $digest) {
        throw 'El archivo sintético no coincide con la huella original.'
    }
    $env:VITALIA_MAIN_SIL_APPLY = 'CONFIRMED_AFTER_ISOLATED_TEST'
    $env:VITALIA_MAIN_BACKUP_SHA256 = $digest
    $env:VITALIA_048_UPGRADE_PROOF = 'ACTUALIZAR_048_' + $env:VITALIA_047_INSTANCE
    $apply048 = $compose + @('run','--rm','--no-deps','-T','-e','VITALIA_047_KEY',
        '-e','VITALIA_047_INSTANCE','-e','VITALIA_MAIN_SIL_APPLY','-e','VITALIA_MAIN_BACKUP_SHA256',
        '-e','VITALIA_048_UPGRADE_PROOF','--entrypoint','node','prepare','dist/database/evaluation-048-upgrade.js')
    $missing = $false
    try { $null = Invoke-CheckDocker ($apply048 + @('--apply')) }
    catch { $missing = $true }
    if (!$missing) { throw '048 aceptó una huella sin archivo de respaldo.' }
    $apply048 = $compose + @('run','--rm','--no-deps','-T','-e','VITALIA_047_KEY',
        '-e','VITALIA_047_INSTANCE','-e','VITALIA_MAIN_SIL_APPLY','-e','VITALIA_MAIN_BACKUP_SHA256',
        '-e','VITALIA_048_UPGRADE_PROOF','-v',"${hostDump}:/run/vitalia/backup-047.dump:ro",
        '--entrypoint','node','prepare','dist/database/evaluation-048-upgrade.js')
    $applied = Invoke-CheckDocker ($apply048 + @('--apply')) | Out-String | ConvertFrom-Json
    if ($applied.schema -ne 48 -or !$applied.changed -or !$applied.verified) {
        throw 'Actualización sintética a 048 incorrecta.'
    }
    $confirmed = Invoke-CheckDocker ($upgrade + @('--status')) | Out-String | ConvertFrom-Json
    if ($confirmed.schema -ne 48 -or $confirmed.changed -or !$confirmed.verified) {
        throw 'El historial 048 no se conservó.'
    }
} finally {
    foreach ($variable in @('VITALIA_MAIN_SIL_APPLY','VITALIA_MAIN_BACKUP_SHA256','VITALIA_048_UPGRADE_PROOF')) {
        [Environment]::SetEnvironmentVariable($variable,$null,'Process')
    }
    $null = Invoke-CheckDocker ($ownerArgs + @('rm','-f',$ciDump))
    if (Test-Path -LiteralPath $hostDump) { Remove-Item -LiteralPath $hostDump -Force }
}

$env:VITALIA_048_API_PASSWORD = & node -e "process.stdout.write(require('crypto').createHmac('sha256',Buffer.from(process.env.VITALIA_047_KEY,'hex')).update('vitalia-evaluacion-047:048-api').digest('hex'))"
$env:VITALIA_048_WORKER_PASSWORD = & node -e "process.stdout.write(require('crypto').createHmac('sha256',Buffer.from(process.env.VITALIA_047_KEY,'hex')).update('vitalia-evaluacion-047:048-worker').digest('hex'))"
$access048 = Invoke-CheckDocker ($upgrade + @('--credentials')) | Out-String | ConvertFrom-Json
foreach ($role in @('administrador','operador','operadorBahia','paciente')) {
    if ($access048.$role.email -cne $afterResetCredentials.$role.email -or
        $access048.$role.password -cne $afterResetCredentials.$role.password -or
        $access048.$role.mode -cne $afterResetCredentials.$role.mode) {
        throw 'La actualización 048 alteró la derivación de accesos de evaluación.'
    }
}
Write-Host '048: accesos consultados solo tras verificar historial, sin alterar credenciales.'
$fixtures048 = Invoke-CheckDocker ($upgrade + @('--fixtures')) | Out-String | ConvertFrom-Json
foreach ($name in @('solicitud-evaluacion.pdf','informe-evaluacion.pdf')) {
    $bytes048 = [Convert]::FromBase64String($fixtures048.$name)
    if ($bytes048.Length -lt 100 -or [Text.Encoding]::ASCII.GetString($bytes048,0,5) -cne '%PDF-') {
        throw 'El generador 048 no entregó un PDF válido.'
    }
}
Write-Host '048: generación de documentos sintéticos sin reconstruir ni migrar.'
$runtime048 = $compose + @('-f','compose.evaluacion-048.yaml')
try {
    Invoke-CheckDocker ($runtime048 + @('up','-d','--no-build','--pull','never','--wait','--wait-timeout','120','api','web','publication-worker'))
    Test-VitaliaEvaluationAccess $afterResetCredentials -InitialDataset
    # Conexiones SCRAM reales, no SET ROLE ni adaptadores de transacción.
    $checkRoles = @'
const assert=require('node:assert/strict');
const {Pool}=require('pg');
const {verifyEvaluation048Role}=require('./dist/database/evaluation-048-access');
const db=new Pool();
async function main(){
  assert.ok(!process.env.VITALIA_047_KEY&&!process.env.VITALIA_047_PASSWORD);
  assert.ok(!process.env.VITALIA_048_WORKER_PASSWORD&&!process.env.VITALIA_048_API_PASSWORD);
  const role=process.env.PGUSER;
  await verifyEvaluation048Role(db,role);
  if(role==='vitalia_eval048_api'){
    await db.query('SELECT * FROM public.vitalia_sil_main_pending_admissions LIMIT 1');
    await assert.rejects(db.query('DELETE FROM public.vitalia_sil_main_audit WHERE false'),{code:'42501'});
    await assert.rejects(db.query('CREATE TABLE public.forbidden_ci_048(id int)'),{code:'42501'});
    await assert.rejects(db.query('SELECT * FROM public.vitalia_sil_main_patient_profile_audit'),{code:'42501'});
    await assert.rejects(db.query('DELETE FROM public.vitalia_sil_main_patient_profile_audit WHERE false'),{code:'42501'});
    await assert.rejects(db.query('SELECT * FROM public.vitalia_sil_main_claim_notices(1)'),{code:'42501'});
  }else{
    assert.equal(role,'vitalia_eval048_worker');
    await db.query('SELECT id,email FROM public.vitalia_accounts LIMIT 1');
    await assert.rejects(db.query('SELECT password_hash FROM public.vitalia_accounts LIMIT 1'),{code:'42501'});
    await assert.rejects(db.query('SELECT pdf_data FROM public.vitalia_sil_main_reports LIMIT 1'),{code:'42501'});
    await assert.rejects(db.query('SELECT * FROM public.vitalia_sil_main_pending_admissions'),{code:'42501'});
    await assert.rejects(db.query('SELECT * FROM public.vitalia_sil_main_patient_profile_audit'),{code:'42501'});
  }
}
main().catch(()=>{console.error('Falló la comprobación de roles 048.');process.exitCode=1;})
.finally(async()=>{await db.end();});
'@
    $checkRoles | & docker @runtime048 exec -T api node -
    if ($LASTEXITCODE -ne 0) { throw 'Falló la conexión API restringida 048.' }
    $checkRoles | & docker @runtime048 exec -T publication-worker node -
    if ($LASTEXITCODE -ne 0) { throw 'Falló la conexión worker restringida 048.' }
    # Guardar ficha a través de la API autenticada; solo se registra el nombre del campo.
    $account048 = $afterResetCredentials.paciente
    $login048 = Invoke-RestMethod 'http://127.0.0.1:5173/api/auth/login' -Method Post -ContentType 'application/json' -Body (
        @{email=$account048.email;password=$account048.password;mode=$account048.mode} | ConvertTo-Json -Compress)
    $patient048 = [guid]::Parse($login048.user.id).ToString()
    $headers048 = @{Authorization="Bearer $($login048.token)"}
    try {
        $profile048 = (Invoke-RestMethod 'http://127.0.0.1:5173/api/profile' -Headers $headers048).profile
        if (!$profile048) { throw 'Falta la ficha de la cuenta sintética.' }
        $body048 = @{}
        foreach ($field in @('revision','firstName','additionalNames','firstSurname','secondSurname','birthDate','phone','rut','preferredCommuneCode')) {
            $body048[$field] = $profile048.$field
        }
        $body048.phone = if ($profile048.phone -ceq '+56000000001') { '+56000000002' } else { '+56000000001' }
        $saved048 = (Invoke-RestMethod 'http://127.0.0.1:5173/api/profile' -Method Post -Headers $headers048 -ContentType 'application/json' -Body ($body048 | ConvertTo-Json -Compress)).profile
        if ($saved048.phone -cne $body048.phone) { throw 'No se guardó el contacto.' }
        $body048.revision = $saved048.revision
        $null = Invoke-RestMethod 'http://127.0.0.1:5173/api/profile' -Method Post -Headers $headers048 -ContentType 'application/json' -Body ($body048 | ConvertTo-Json -Compress)
        $audit048 = @(Invoke-CheckDocker ($ownerArgs + @('psql','-U','vitalia_eval047','-d','vitalia_evaluacion_047','-XAt','-v','ON_ERROR_STOP=1','-c',
            "SELECT action || ':' || array_to_string(changed_fields,',') FROM public.vitalia_sil_main_patient_profile_audit WHERE patient_id='$patient048'")))
        if ($audit048.Count -ne 1 -or $audit048[0] -cne 'updated:phone') {
            throw 'La auditoría no contiene exactamente el cambio efectivo esperado.'
        }
    } finally {
        $null = Invoke-RestMethod 'http://127.0.0.1:5173/api/auth/logout' -Method Post -Headers $headers048
    }
    Write-Host '048: edición autónoma de ficha, auditoría sin valores y ausencia de duplicados verificados.'
    # El portal permanece operativo aun sin procesador SMTP.
    Invoke-CheckDocker ($runtime048 + @('stop','publication-worker'))
    Test-VitaliaEvaluationAccess $afterResetCredentials -InitialDataset
    Invoke-CheckDocker ($runtime048 + @('up','-d','--no-deps','--no-build','--wait','--wait-timeout','120','publication-worker'))
    Write-Host '048: credenciales separadas en contenedores y portal disponible sin worker.'
    Invoke-CheckDocker ($runtime048 + @('stop','web','api','publication-worker','postgres'))
    Invoke-CheckDocker ($runtime048 + @('up','-d','--no-build','--pull','never','--wait','--wait-timeout','120','api','web','publication-worker'))
    Test-VitaliaEvaluationAccess $afterResetCredentials -InitialDataset
    Write-Host '048: actualización sintética, cuatro accesos, historial, PDF, restricciones y reinicio verificados.'
} finally {
    [Environment]::SetEnvironmentVariable('VITALIA_048_API_PASSWORD',$null,'Process')
    [Environment]::SetEnvironmentVariable('VITALIA_048_WORKER_PASSWORD',$null,'Process')
}
