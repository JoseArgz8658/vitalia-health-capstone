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
$credentialsJson = Invoke-CheckDocker ($prepare + @('--credentials')) | Out-String
Test-VitaliaEvaluationAccess ($credentialsJson | ConvertFrom-Json) -InitialDataset
$fixtures = Invoke-CheckDocker ($prepare + @('--fixtures')) | Out-String | ConvertFrom-Json
@{ credentials = ($credentialsJson | ConvertFrom-Json); fixtures = $fixtures } |
    ConvertTo-Json -Depth 6 -Compress | node backend/test/evaluation-047-edge.cjs
if ($LASTEXITCODE -ne 0) { throw 'Falló el recorrido Edge de la instalación 047.' }
if ($old -cne (Invoke-CheckDocker @('volume','inspect','vitalia_postgres_data') | Out-String)) {
    throw 'Cambió la identidad del volumen anterior simulado.'
}
$legacyReadOnly = "$legacyMount,readonly"
$sentinel = Invoke-CheckDocker @('run','--rm','--mount',$legacyReadOnly,'postgres:16.15-bookworm',
    'cat','/legacy/test-sentinel')
if ($sentinel -cne 'certificado-046') { throw 'Cambió el contenido del volumen anterior simulado.' }
Write-Host 'Compose 047: volumen 046 separado, carga repetible, 132 pacientes, PDF y sesiones verificados.'
