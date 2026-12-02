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
$updateStart = $installer.IndexOf("if (\u0024Accion -eq 'ActualizarAplicacion')")
$replaceStart = $installer.IndexOf("if (\u0024Accion -eq 'ReemplazarEscenario')", $updateStart + 1)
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
