# Rebuilds and recreates the services of one compose stack. Volumes are kept; decompose.ps1 deletes them.
#
#   ./recompose.ps1 svc            asks which service, empty or * means all
#   ./recompose.ps1 svc pax_api    only pax_api
#   ./recompose.ps1 svc *          all services, without asking
#
# Compose: a stack name (svc is svc-pax/compose.yml), a folder with a compose.yml, or a compose file.
param(
	[Parameter(Mandatory, Position = 0)]
	[string]$Compose,

	[Parameter(Position = 1)]
	[string]$Service
)

$ErrorActionPreference = "Stop"

$candidates = @(
	$Compose
	(Join-Path $Compose "compose.yml")
	(Join-Path $PSScriptRoot "$Compose-pax/compose.yml")
	(Join-Path $PSScriptRoot "$Compose/compose.yml")
	(Join-Path $PSScriptRoot $Compose)
)
$composeFile = $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
if (-not $composeFile) {
	throw "No compose file found for '$Compose'."
}
$composeFile = (Resolve-Path -LiteralPath $composeFile).Path
$stackRoot = Split-Path -Parent $composeFile

if (-not $PSBoundParameters.ContainsKey("Service")) {
	$Service = Read-Host "Enter service name (leave empty or * for all)"
}
$Service = "$Service".Trim()
$all = $Service -in "", "*"

$scripts = Join-Path $PSScriptRoot "scripts"
$envFile = Join-Path $PSScriptRoot "+env"
$savedPaxTag = $env:PAX_TAG
$savedImagesSuffix = $env:PAX_IMAGES_SUFFIX

Push-Location $stackRoot
try {
	$envNames = @( & (Join-Path $scripts "env.ps1") -Repo $stackRoot )
	$null = @( & (Join-Path $scripts "secrets.ps1") -Repo $stackRoot )
	$env:PAX_TAG = & (Join-Path $scripts "tag.ps1") -Repo $stackRoot
	# Images built on this machine are named *-local.
	$env:PAX_IMAGES_SUFFIX = "local"

	$composeArgs = @("compose", "--env-file", $envFile, "-f", $composeFile)

	$services = @( docker @composeArgs config --services )
	if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
	if (-not $all -and $Service -notin $services) {
		throw "Service '$Service' is not in $composeFile. Services: $(($services | Sort-Object) -join ', ')"
	}

	Write-Host "$composeFile | tag $env:PAX_TAG | $(if ($all) { 'all services' } else { $Service })"

	# svc-pax copies fresh certificates into its image folders before building.
	if (Test-Path -LiteralPath "OpenSearch/Engine/scripts/build-certificates.ps1") {
		./OpenSearch/Engine/scripts/build-certificates.ps1
		foreach ($target in "PayamaX/Api", "OpenSearch/Engine", "OpenSearch/UI") {
			Copy-Item .tls "./$target/" -Recurse -Force
		}
	}

	$buildArgs = @()
	foreach ($name in $envNames) {
		if (-not [string]::IsNullOrWhiteSpace($name)) {
			$buildArgs += "--build-arg", $name
		}
	}

	if ($all) {
		docker @composeArgs build @buildArgs
		if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
		docker @composeArgs up -d --force-recreate --remove-orphans
	}
	else {
		docker @composeArgs build --with-dependencies @buildArgs $Service
		if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
		docker @composeArgs up -d --force-recreate $Service
	}
	if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
finally {
	Pop-Location
	$env:PAX_TAG = $savedPaxTag
	$env:PAX_IMAGES_SUFFIX = $savedImagesSuffix
}
