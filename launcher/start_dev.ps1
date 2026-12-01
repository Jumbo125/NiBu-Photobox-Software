param(
    [Parameter(Mandatory = $true)]
    [string]$BaseDir,

    [switch]$Clean,
    [switch]$Web,
    [switch]$NoPause,
    [switch]$Kiosk
)

# Der Entwicklungsstart verwendet dieselbe PHP-freie Prozesslogik wie der
# normale Launcher. So können die beiden Startwege nicht auseinanderlaufen.
$startScript = Join-Path $PSScriptRoot 'start.ps1'
if (-not (Test-Path -LiteralPath $startScript)) {
    throw "start.ps1 nicht gefunden: $startScript"
}

& $startScript -BaseDir $BaseDir -Clean:$Clean -Web:$Web -NoPause:$NoPause -Kiosk:$Kiosk -DebugConsole
exit $LASTEXITCODE
