function Test-VitaliaEvaluationAccess {
    param([Parameter(Mandatory)]$Credentials, [switch]$InitialDataset,
        [string]$Root = 'http://127.0.0.1:5173')
    if ((Invoke-RestMethod "$root/api/health" -TimeoutSec 10).status -ne 'ok') {
        throw 'La API no respondió con estado saludable.'
    }
    if ((Invoke-WebRequest $root -UseBasicParsing -TimeoutSec 10).StatusCode -ne 200) {
        throw 'El servidor web no entregó la aplicación Flutter.'
    }

    foreach ($name in @('administrador', 'operador', 'operadorBahia', 'paciente')) {
        $account = $Credentials.$name
        $body = @{ email = $account.email; password = $account.password; mode = $account.mode } |
            ConvertTo-Json -Compress
        $login = Invoke-RestMethod "$root/api/auth/login" -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 10
        if (!$login.token -or $login.user.role -ne $account.mode) {
            throw "El acceso con rol $name no coincidió."
        }
        $headers = @{ Authorization = "Bearer $($login.token)" }
        try {
            $sil = "$root/api/sil/main"
            switch ($name) {
                administrador {
                    $overview = Invoke-RestMethod "$sil/administration-overview" -Headers $headers -TimeoutSec 10
                    if (@($overview.laboratories).Count -lt 2) { throw 'El administrador debe ver ambos laboratorios.' }
                }
                paciente {
                    $reports = Invoke-RestMethod "$sil/patient/reports" -Headers $headers -TimeoutSec 10
                    $more = Invoke-RestMethod "$sil/patient/reports?offset=50" -Headers $headers -TimeoutSec 10
                    if (@($reports.reports).Count -lt 50 -or @($more.reports).Count -lt 4) {
                        throw 'Faltan informes históricos para el paciente de evaluación.'
                    }
                    if ($InitialDataset -and $reports.total -ne 54) { throw 'El historial semilla debe tener 54 informes.' }
                    # Un informe recién publicado puede no incluir cifras extraíbles.
                    # No asumir que los dos más recientes sirven para comparación.
                    $ids = @($reports.reports | Select-Object -First 12 | ForEach-Object { $_.id })
                    $comparable = $false
                    for ($index = 0; $index -lt $ids.Count - 1; $index++) {
                        $comparisonBody = @{ reportIds = @($ids[$index], $ids[$index + 1]) } |
                            ConvertTo-Json -Compress
                        $comparison = Invoke-RestMethod "$sil/patient/reports/overview" -Method Post `
                            -Headers $headers -ContentType 'application/json' -Body $comparisonBody -TimeoutSec 45
                        if (@($comparison.statistics | Where-Object { $_.count -ge 2 }).Count -gt 0) {
                            $comparable = $true
                            break
                        }
                    }
                    if (!$comparable) {
                        throw 'No se encontró un par de informes con mediciones comparables en el historial.'
                    }
                    $id = $reports.reports[0].id
                    $download = Invoke-WebRequest "$sil/patient/reports/$id/file" -Headers $headers -UseBasicParsing -TimeoutSec 10
                    if ($download.StatusCode -ne 200 -or $download.Headers['Content-Type'] -notlike 'application/pdf*') {
                        throw 'No se pudo descargar el PDF publicado.'
                    }
                }
                default {
                    $directory = Invoke-RestMethod "$sil/labs" -Headers $headers -TimeoutSec 10
                    $lab = $directory.laboratories[0].id
                    if (!$lab) { throw "Falta el laboratorio del rol $name." }
                    $seen = @{}
                    $offset = 0
                    do {
                        $page = Invoke-RestMethod "$sil/labs/$lab/patients?limit=20&offset=$offset" -Headers $headers -TimeoutSec 10
                        foreach ($item in $page.patients) {
                            if ($seen.ContainsKey($item.id)) { throw 'La paginación repite pacientes.' }
                            $seen[$item.id] = $item.email
                        }
                        $offset += 20
                        if ($offset -gt 2000) { throw 'La paginación excede el límite de verificación.' }
                    } while ($page.hasMore)
                    $minimum = if ($name -eq 'operador') { 12 } else { 8 }
                    if ($seen.Count -lt $minimum -or ($InitialDataset -and $seen.Count -ne $minimum)) {
                        throw "Cantidad de pacientes inesperada en el rol $name."
                    }
                    $email = [string]($seen.Values | Select-Object -First 1)
                    $filter = [uri]::EscapeDataString($email)
                    $match = Invoke-RestMethod "$sil/labs/$lab/patients?limit=20&search=$filter" -Headers $headers -TimeoutSec 10
                    if (@($match.patients).Count -ne 1 -or $match.patients[0].email -ne $email) {
                        throw "Falló el filtro exacto de paciente en el rol $name."
                    }
                }
            }
        } finally {
            $null = Invoke-RestMethod "$root/api/auth/logout" -Method Post -Headers $headers -TimeoutSec 10
        }
        Write-Host "Verificado: $name."
    }
}

function Assert-VitaliaEvaluationVolume {
    param($Volume, [Parameter(Mandatory)][string]$Instance)
    if ($null -eq $Volume) { return }
    if ($Volume.Name -cne 'vitalia-evaluacion-047-postgres-data' -or
        $Volume.Driver -cne 'local' -or ($Volume.Options -and $Volume.Options.PSObject.Properties.Count) -or
        $Volume.Labels.'com.docker.compose.project' -cne 'vitalia-evaluacion-047' -or
        $Volume.Labels.'com.docker.compose.volume' -cne 'postgres_evaluacion_047' -or
        $Volume.Labels.'com.vitalia.evaluation.instance' -cne $Instance) {
        throw 'El volumen existente no pertenece a esta evaluación. Operación bloqueada.'
    }
}

function Assert-VitaliaEvaluationConfiguration {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Instance)
    $services = $Config.services
    if ($services.ollama) {
        $modelMounts = @($services.ollama.volumes)
        $modelVolume = $Config.volumes.ollama_evaluacion_047
        if ($services.ollama.ports -or $services.ollama.network_mode -or
            $services.ollama.privileged -or
            $services.ollama.image -cne 'ollama/ollama:0.40.0' -or
            $modelMounts.Count -ne 1 -or $modelMounts[0].type -cne 'volume' -or
            $modelMounts[0].source -cne 'ollama_evaluacion_047' -or
            $modelMounts[0].target -cne '/root/.ollama' -or
            $modelVolume.name -cne 'vitalia-evaluacion-047-ollama-data' -or
            $modelVolume.external -or $modelVolume.driver_opts -or
            ($modelVolume.driver -and $modelVolume.driver -cne 'local') -or
            $modelVolume.labels.'com.vitalia.evaluation.instance' -cne $Instance) {
            throw 'Ollama debe usar exclusivamente su volumen y red de evaluación, sin puertos publicados.'
        }
    }
    $worker = $services.'publication-worker'
    if ($worker) {
        if ($worker.ports -or $worker.volumes -or $worker.network_mode -or $worker.privileged -or
            $worker.image -cne 'vitalia-backend-evaluacion-047:local' -or
            $worker.labels.'com.vitalia.evaluation.instance' -cne $Instance -or
            $worker.environment.PGDATABASE -cne 'vitalia_evaluacion_047' -or
            $worker.environment.PGHOST -cne 'postgres' -or
            $worker.environment.PGUSER -cne 'vitalia_eval048_worker' -or
            $worker.environment.VITALIA_047_KEY -or $worker.environment.VITALIA_047_PASSWORD -or
            $worker.environment.VITALIA_048_API_PASSWORD -or
            $services.api.environment.PGUSER -cne 'vitalia_eval048_api' -or
            $services.api.environment.VITALIA_048_WORKER_PASSWORD -or
            !$worker.environment.PGPASSWORD -or !$services.api.environment.PGPASSWORD -or
            $worker.environment.PGPASSWORD -ceq $services.api.environment.PGPASSWORD) {
            throw 'Worker 048 debe usar su identidad restringida, sin puertos, volúmenes ni credenciales ajenas.'
        }
    }
    $mounts = @($services.postgres.volumes)
    $ports = @($services.web.ports)
    $expected = $Config.volumes.postgres_evaluacion_047
    if ($Config.name -cne 'vitalia-evaluacion-047' -or
        $expected.name -cne 'vitalia-evaluacion-047-postgres-data' -or
        $expected.external -or $expected.driver_opts -or
        ($expected.driver -and $expected.driver -cne 'local') -or $expected.labels.'com.vitalia.evaluation.instance' -cne $Instance -or
        $mounts.Count -ne 1 -or $mounts[0].type -cne 'volume' -or
        $mounts[0].source -cne 'postgres_evaluacion_047' -or
        $mounts[0].target -cne '/var/lib/postgresql/data' -or
        $services.postgres.environment.POSTGRES_DB -cne 'vitalia_evaluacion_047' -or
        $services.api.environment.PGDATABASE -cne 'vitalia_evaluacion_047' -or
        $services.prepare.environment.PGDATABASE -cne 'vitalia_evaluacion_047' -or
        $services.postgres.ports -or $services.api.ports -or
        $services.api.volumes -or $services.prepare.volumes -or
        $services.postgres.network_mode -or $services.api.network_mode -or $services.web.network_mode -or
        $ports.Count -ne 1 -or $ports[0].host_ip -cne '127.0.0.1' -or
        [string]$ports[0].published -cne '5173' -or $ports[0].target -ne 80) {
        throw 'Compose no coincide con el proyecto, volumen o puerto exclusivo de la evaluación.'
    }
}

function Assert-VitaliaEvaluationContainers {
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Containers,
        [Parameter(Mandatory)][string]$Instance)
    foreach ($container in $Containers) {
        if ($container.Config.Labels.'com.vitalia.evaluation.instance' -cne $Instance) {
            throw 'Existe un contenedor del proyecto con otra identidad. Operación bloqueada.'
        }
        if ($container.Config.Labels.'com.docker.compose.service' -eq 'postgres') {
            $mount = @($container.Mounts)
            if ($mount.Count -ne 1 -or $mount[0].Type -cne 'volume' -or
                $mount[0].Name -cne 'vitalia-evaluacion-047-postgres-data' -or
                $mount[0].Destination -cne '/var/lib/postgresql/data') {
                throw 'El contenedor PostgreSQL existente no monta el volumen dedicado.'
            }
        }
    }
}

function Assert-VitaliaEvaluationPort {
    param([bool]$Listening, [bool]$OwnedByEvaluation)
    if ($Listening -and !$OwnedByEvaluation) {
        throw 'El puerto 5173 está ocupado. Detén explícitamente el servicio web anterior y repite el preflight.'
    }
}

function Assert-VitaliaEvaluationResume {
    param([bool]$HasVolume, [string]$WebPath)
    if (!$HasVolume) { throw 'Falta el volumen de evaluación. Ejecuta Preparar.' }
    foreach ($name in @('index.html', 'main.dart.js')) {
        if (!(Test-Path -LiteralPath (Join-Path $WebPath $name) -PathType Leaf)) {
            throw 'Falta la compilación Flutter Web de evaluación. Ejecuta Preparar.'
        }
    }
}
