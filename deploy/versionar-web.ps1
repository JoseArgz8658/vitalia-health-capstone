param(
    [Parameter(Mandatory)][string]$WebPath
)

$ErrorActionPreference = 'Stop'
$main = Join-Path $WebPath 'main.dart.js'
$bootstrap = Join-Path $WebPath 'flutter_bootstrap.js'
$index = Join-Path $WebPath 'index.html'
foreach ($file in @($main, $bootstrap, $index)) {
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) {
        throw "Missing Flutter web resource: $file"
    }
}

$boot = [IO.File]::ReadAllText($bootstrap)
$html = [IO.File]::ReadAllText($index)
$mainPattern = '"mainJsPath"\s*:\s*"main\.dart\.js(?:\?v=[a-f0-9]+)?"'
$bootPattern = 'src="flutter_bootstrap\.js(?:\?v=[a-f0-9]+)?"'
if ([regex]::Matches($boot, $mainPattern).Count -ne 1 -or
    [regex]::Matches($html, $bootPattern).Count -ne 1) {
    throw 'Unexpected Flutter entrypoints. No files were modified.'
}

# Normalize existing version tags so running twice gives the same result.
$normalBoot = [regex]::Replace($boot, $mainPattern, '"mainJsPath":"main.dart.js"')
$normalHtml = [regex]::Replace($html, $bootPattern, 'src="flutter_bootstrap.js"')
$mainHash = (Get-FileHash -LiteralPath $main -Algorithm SHA256).Hash.ToLowerInvariant()
$sha = [Security.Cryptography.SHA256]::Create()
try {
    $bytes = [Text.Encoding]::UTF8.GetBytes($mainHash + "\n" + $normalBoot + "\n" + $normalHtml)
    $version = ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-','').ToLowerInvariant()
} finally { $sha.Dispose() }

$newBoot = [regex]::Replace($normalBoot, $mainPattern, ('"mainJsPath":"main.dart.js?v=' + $version + '"'))
$newHtml = [regex]::Replace($normalHtml, $bootPattern, ('src="flutter_bootstrap.js?v=' + $version + '"'))
$utf8 = New-Object System.Text.UTF8Encoding($false)
# Publish the bootstrap first; index.html must never reference a missing file.
if ($boot -cne $newBoot) { [IO.File]::WriteAllText($bootstrap, $newBoot, $utf8) }
if ($html -cne $newHtml) { [IO.File]::WriteAllText($index, $newHtml, $utf8) }
Write-Host "Flutter web version: $version"
