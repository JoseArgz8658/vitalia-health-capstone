$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\verificar-evaluacion-047.ps1')
$instance = 'synthetic-instance'

function Expect-Rejected([scriptblock]$Code) {
    try { & $Code }
    catch { return }
    throw 'Se aceptó una configuración que debía bloquearse.'
}
function New-VolumeMetadata {
    [pscustomobject]@{Name='vitalia-evaluacion-047-postgres-data';Driver='local';Options=$null;
        Labels=[pscustomobject]@{
            'com.docker.compose.project'='vitalia-evaluacion-047'
            'com.docker.compose.volume'='postgres_evaluacion_047'
            'com.vitalia.evaluation.instance'=$instance
        }}
}
$valid = New-VolumeMetadata
Assert-VitaliaEvaluationVolume $null $instance
Assert-VitaliaEvaluationVolume $valid $instance

$old = New-VolumeMetadata
$old.Name = 'vitalia_postgres_data'
$old.Labels.'com.docker.compose.project' = 'vitalia'
Expect-Rejected { Assert-VitaliaEvaluationVolume $old $instance }
Expect-Rejected { Assert-VitaliaEvaluationVolume $valid 'otra-identidad' }
$alias = New-VolumeMetadata
$alias.Options = [pscustomobject]@{type='none';o='bind';device='/datos/046'}
Expect-Rejected { Assert-VitaliaEvaluationVolume $alias $instance }
$foreignContainer = [pscustomobject]@{Config=[pscustomobject]@{Labels=$old.Labels};Mounts=@()}
Expect-Rejected { Assert-VitaliaEvaluationContainers @($foreignContainer) 'otra-identidad' }
$wrongMount = [pscustomobject]@{
    Config=[pscustomobject]@{Labels=[pscustomobject]@{
        'com.vitalia.evaluation.instance'=$instance
        'com.docker.compose.service'='postgres'
    }}
    Mounts=@([pscustomobject]@{Type='volume';Name='vitalia_postgres_data';Destination='/var/lib/postgresql/data'})
}
Expect-Rejected { Assert-VitaliaEvaluationContainers @($wrongMount) $instance }
Assert-VitaliaEvaluationPort $false $false
Assert-VitaliaEvaluationPort $true $true
Expect-Rejected { Assert-VitaliaEvaluationPort $true $false }
$tokens = $null
$errors = $null
$null = [System.Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $PSScriptRoot '..\evaluacion-047.ps1'),[ref]$tokens,[ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$installer = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\evaluacion-047.ps1') -Raw
$updateStart = $installer.IndexOf('if ($Accion -eq ''ActualizarAplicacion'')')
$replaceStart = $installer.IndexOf('if ($Accion -eq ''ReemplazarEscenario'')', $updateStart + 1)
if ($updateStart -lt 0 -or $replaceStart -le $updateStart) {
    throw 'Falta la acción independiente de actualización no destructiva.'
}
$updateBlock = $installer.Substring($updateStart, $replaceStart - $updateStart)
if ($updateBlock -match "Invoke-VitaliaPrepare\s+'--(?:prepare|replace-scenario)'") {
    throw 'La actualización no puede ejecutar operaciones de carga o reemplazo de datos.'
}
if ($updateBlock -notmatch "Invoke-VitaliaPrepare\s+'--status'") {
    throw 'La actualización debe verificar el esquema y la instancia existente.'
}
Write-Host 'Actualización web/API: sin reconstrucción y con verificación 047.'
Write-Host 'Preflight: rechaza el volumen anterior, alias bind, identidades ajenas y montajes incorrectos.'

$web = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
try {
    $null = New-Item -ItemType Directory -Path $web
    Expect-Rejected { Assert-VitaliaEvaluationResume $false $web }
    Expect-Rejected { Assert-VitaliaEvaluationResume $true $web }
    foreach ($file in @('index.html','main.dart.js')) {
        Set-Content -LiteralPath (Join-Path $web $file) -Value 'fixture'
    }
    Assert-VitaliaEvaluationResume $true $web
} finally {
    Remove-Item -LiteralPath $web -Recurse
}

$modelConfig = [pscustomobject]@{
    name='vitalia-evaluacion-047'
    services=[pscustomobject]@{
        postgres=[pscustomobject]@{environment=@{POSTGRES_DB='vitalia_evaluacion_047'};
            volumes=@([pscustomobject]@{type='volume';source='postgres_evaluacion_047';target='/var/lib/postgresql/data'})}
        api=[pscustomobject]@{environment=@{PGDATABASE='vitalia_evaluacion_047'}}
        prepare=[pscustomobject]@{environment=@{PGDATABASE='vitalia_evaluacion_047'}}
        web=[pscustomobject]@{ports=@([pscustomobject]@{host_ip='127.0.0.1';published='5173';target=80})}
        ollama=[pscustomobject]@{image='ollama/ollama:0.40.0';ports=$null;
            volumes=@([pscustomobject]@{type='volume';source='ollama_evaluacion_047';target='/root/.ollama'})}
    }
    volumes=[pscustomobject]@{
        postgres_evaluacion_047=[pscustomobject]@{name='vitalia-evaluacion-047-postgres-data';
            labels=@{'com.vitalia.evaluation.instance'=$instance}}
        ollama_evaluacion_047=[pscustomobject]@{name='vitalia-evaluacion-047-ollama-data';
            labels=@{'com.vitalia.evaluation.instance'=$instance}}
    }
}
Assert-VitaliaEvaluationConfiguration $modelConfig $instance
$modelConfig.services.ollama.ports = @([pscustomobject]@{published='11434'})
Expect-Rejected { Assert-VitaliaEvaluationConfiguration $modelConfig $instance }
$modelConfig.services.ollama.ports = $null
$modelConfig.services.ollama.volumes[0].source='postgres_evaluacion_047'
Expect-Rejected { Assert-VitaliaEvaluationConfiguration $modelConfig $instance }
Write-Host 'Ollama: rechaza publicación de puertos y montaje del volumen PostgreSQL.'

# Ejecuta la derivación real con una clave sintética, sin invocar Docker.
$syntax = [System.Management.Automation.Language.Parser]::ParseInput($installer, [ref]$null, [ref]$null)
$credentialBranch = $syntax.Find({
    param($node)
    $node -is [System.Management.Automation.Language.IfStatementAst] -and
        $node.Extent.Text.Contains('vitalia-evaluacion-047:048-api') -and
        $node.Extent.Text.Contains('vitalia-evaluacion-047:048-worker')
}, $true)
if (!$credentialBranch) { throw 'Falta la derivación de credenciales 048.' }
& {
    function Get-VitaliaHex([byte[]]$Bytes) { [BitConverter]::ToString($Bytes).Replace('-', '').ToLowerInvariant() }
    $derive048 = [scriptblock]::Create($credentialBranch.Extent.Text)
    $hmac = [Security.Cryptography.HMACSHA256]::new([byte[]]::new(32))
    try {
        foreach ($Accion in @('ActualizarAplicacion048','Iniciar048','PrepararIA048')) {
            $apiPassword048 = $workerPassword048 = $null
            . $derive048
            if ($apiPassword048 -cnotmatch '^[a-f0-9]{64}$' -or
                $workerPassword048 -cnotmatch '^[a-f0-9]{64}$' -or
                $apiPassword048 -ceq $workerPassword048) {
                throw "La acción $Accion requiere dos credenciales derivadas distintas."
            }
        }
    } finally { $hmac.Dispose() }
}
Write-Host '048: actualización, inicio y preparación de IA derivan sus credenciales de API y worker.'

# Las acciones candidatas nunca aplican la migración ni reconstruyen la base.
$start048 = $installer.IndexOf("if (" + '$Accion' + " -in @('Estado048','Iniciar048','Verificar048','Credenciales048','Documentos048','PrepararIA048','ActualizarWeb048','ActualizarAplicacion048'))")
if ($start048 -lt 0 -or $updateStart -le $start048) { throw 'Faltan acciones de estado y arranque 048.' }
$block048 = $installer.Substring($start048,$updateStart-$start048)
if ($block048 -match '--(?:apply|prepare|replace-scenario)\b') {
    throw 'Estado o inicio 048 no deben migrar ni reconstruir.'
}
if ($block048 -notmatch 'evaluation-048-upgrade\.js' -or
    $block048 -notmatch 'compose\.evaluacion-048\.yaml' -or
    $block048 -notmatch 'vitalia_eval048_api' -or
    $block048 -notmatch 'schema -ne 48') {
    throw 'Falta una protección del arranque restringido 048.'
}
if ($block048 -notmatch '--credentials' -or $block048 -notmatch 'Test-VitaliaEvaluationAccess' -or
    $block048 -notmatch 'Get-VitaliaPersonalizedAccess' -or $block048 -notmatch 'State.Health.Status') {
    throw 'Falta verificar los servicios y accesos 048 sin migrar.'
}
if ($block048 -notmatch '--fixtures' -or $block048 -notmatch 'Write-VitaliaFixtureDocuments' -or
    $block048 -notmatch 'qwen3:4b-instruct' -or $block048 -notmatch 'publication-worker') {
    throw 'Falta compatibilidad 048 de documentos o IA.'
}
Write-Host '048: consulta, accesos, documentos, IA y arranque condicionados al historial verificado.'

# La actualización web 048 debe conservar la identidad y el estado de la
# instalación. No puede reconstruir imágenes ni iniciar otros servicios.
$webUpdateStart = $block048.IndexOf('$updateWeb048 = {')
$webOnlyStart = $block048.IndexOf("if (" + '$Accion' + " -eq 'ActualizarWeb048')")
$webUpdateEnd = $block048.IndexOf("if (" + '$Accion' + " -eq 'Documentos048')")
if ($webUpdateStart -lt 0 -or $webOnlyStart -le $webUpdateStart -or $webUpdateEnd -le $webOnlyStart) {
    throw 'Falta la actualización exclusiva de la web 048.'
}
$webUpdate = $block048.Substring($webUpdateStart,$webOnlyStart-$webUpdateStart)
$webOnly = $block048.Substring($webOnlyStart,$webUpdateEnd-$webOnlyStart)
if ($webUpdate -match "('--apply'|'--prepare'|'--replace-scenario'|'up'|'build','api'|'down'|'--remove-orphans')" -or
    $webUpdate -notmatch 'Assert-VitaliaEvaluationResume' -or
    $webUpdate -notmatch 'versionar-web\.ps1' -or
    $webUpdate -notmatch 'sha256sum' -or
    !$webUpdate.Contains('Invoke-VitaliaDocker @(''stop'', $webContainer.Id)') -or
    !$webUpdate.Contains('Invoke-VitaliaDocker @(''start'', $webContainer.Id)') -or
    $webOnly -notmatch '& \$updateWeb048\s+return') {
    throw 'La actualización web 048 debe limitarse al contenedor web verificado.'
}
$appUpdateStart = $block048.IndexOf("if (" + '$Accion' + " -eq 'ActualizarAplicacion048')")
$appUpdateEnd = $block048.IndexOf("if (" + '$Accion' + " -eq 'PrepararIA048')")
if ($appUpdateStart -lt 0 -or $appUpdateEnd -le $appUpdateStart) { throw 'Falta actualización de aplicación 048.' }
$appUpdate = $block048.Substring($appUpdateStart,$appUpdateEnd-$appUpdateStart)
if ($appUpdate -notmatch "'build','api'" -or $appUpdate -notmatch "'--no-deps'" -or
    $appUpdate -notmatch "'api','publication-worker'" -or
    $appUpdate -match "'postgres'|'prepare'|'down'|'--remove-orphans'") {
    throw 'ActualizarAplicacion048 debe conservar el servicio y el volumen PostgreSQL.'
}
Write-Host '048: actualización web y reinicio de API/worker sin reconstrucción de PostgreSQL.'

# La configuración candidata separa el proceso SMTP y las credenciales.
$modelConfig.services.ollama.volumes[0].source='ollama_evaluacion_047'
$modelConfig.services.api.environment.PGUSER='vitalia_eval048_api'
$modelConfig.services.api.environment.PGPASSWORD='api-synthetic'
$modelConfig.services | Add-Member -NotePropertyName 'publication-worker' -NotePropertyValue ([pscustomobject]@{
    image='vitalia-backend-evaluacion-047:local'
    labels=@{'com.vitalia.evaluation.instance'=$instance}
    environment=@{PGHOST='postgres';PGDATABASE='vitalia_evaluacion_047';PGUSER='vitalia_eval048_worker';PGPASSWORD='worker-synthetic'}
    ports=$null
})
Assert-VitaliaEvaluationConfiguration $modelConfig $instance
$modelConfig.services.'publication-worker'.ports=@([pscustomobject]@{published='3001'})
Expect-Rejected { Assert-VitaliaEvaluationConfiguration $modelConfig $instance }
$modelConfig.services.'publication-worker'.ports=$null
$modelConfig.services.'publication-worker'.environment.PGPASSWORD='api-synthetic'
Expect-Rejected { Assert-VitaliaEvaluationConfiguration $modelConfig $instance }
$modelConfig.services.'publication-worker'.environment.PGPASSWORD='worker-synthetic'
$modelConfig.services.api.environment.VITALIA_048_WORKER_PASSWORD='worker-synthetic'
Expect-Rejected { Assert-VitaliaEvaluationConfiguration $modelConfig $instance }
Write-Host '048: rechaza puertos del worker y credenciales compartidas.'
