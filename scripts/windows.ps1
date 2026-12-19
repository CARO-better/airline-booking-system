param([ValidateSet('start','stop','desktop','build')][string]$Action='start', [switch]$NoBrowser)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
Set-Location -LiteralPath $root
function Find-Tool($name, $toolHome) {
    if($toolHome) {
        $installed = Join-Path $toolHome "bin\$name"
        if(Test-Path -LiteralPath $installed -PathType Leaf) { return $installed }
    }
    $command = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if($command) { return $command.Source }
    return $null
}
$java=Find-Tool 'java.exe' $env:JAVA_HOME
$maven=Find-Tool 'mvn.cmd' $env:MAVEN_HOME
$runtime=Join-Path $root 'runtime'
$logs=Join-Path $root 'logs'
$airlineJar=Join-Path $root 'airline-server\target\airline-server-1.0.0-SNAPSHOT.jar'
$centralJar=Join-Path $root 'central-server\target\central-server-1.0.0-SNAPSHOT.jar'
$services=@(
    @{Name='airline-a';Port=8081;Code='A';Discount=10;AirName=('"\u695a\u5929\u822a\u7a7a"' | ConvertFrom-Json)},
    @{Name='airline-b';Port=8082;Code='B';Discount=8;AirName=('"\u4e1c\u6d77\u822a\u7a7a"' | ConvertFrom-Json)},
    @{Name='airline-c';Port=8083;Code='C';Discount=12;AirName=('"\u957f\u6c5f\u822a\u7a7a"' | ConvertFrom-Json)},
    @{Name='central';Port=8080}
)
function OwnedProcess($service) {
    $pidFile=Join-Path $runtime ($service.Name+'.pid')
    if(Test-Path -LiteralPath $pidFile) {
        $savedId=[int](Get-Content -LiteralPath $pidFile -Raw).Trim()
        $proc=Get-CimInstance Win32_Process -Filter "ProcessId=$savedId"
        if($proc -and $proc.Name -eq 'java.exe' -and $proc.CommandLine.Contains($root) -and $proc.CommandLine.Contains("--server.port=$($service.Port)")) { return $proc }
    }
    return $null
}
function Ready($port) {
    try { return (Invoke-WebRequest "http://127.0.0.1:$port/health" -UseBasicParsing -TimeoutSec 2).StatusCode -eq 200 } catch { return $false }
}
function BuildProject {
    if(!$maven) { throw 'Maven not found. Add Maven to PATH or set MAVEN_HOME.' }
    & $maven '-Dmaven.repo.local=.local/maven-repository' -B -ntp package
    if($LASTEXITCODE -ne 0) { throw 'Build failed.' }
}
try {
    if($Action -eq 'stop') {
        foreach($service in $services) {
            $proc=OwnedProcess $service
            if($proc) { Stop-Process -Id $proc.ProcessId -Force; Write-Host "Stopped $($service.Name)" }
            $pidFile=Join-Path $runtime ($service.Name+'.pid')
            if(Test-Path -LiteralPath $pidFile) { Remove-Item -LiteralPath $pidFile }
        }
        exit 0
    }
    if(!$java) { throw 'Java not found. Add Java to PATH or set JAVA_HOME.' }
    if($Action -eq 'build') { BuildProject; exit 0 }
    if(!(Test-Path -LiteralPath $airlineJar) -or !(Test-Path -LiteralPath $centralJar)) { BuildProject }
    New-Item -ItemType Directory -Force -Path $runtime,$logs | Out-Null
    foreach($service in $services) {
        if(!(OwnedProcess $service)) {
            $listener=Get-NetTCPConnection -State Listen -LocalPort $service.Port -ErrorAction SilentlyContinue
            if($listener) { throw "Port $($service.Port) is occupied by another application. No existing process was stopped." }
        }
    }
    foreach($service in $services) {
        if(OwnedProcess $service) { continue }
        $dbDir=Join-Path $runtime $service.Name
        New-Item -ItemType Directory -Force -Path $dbDir | Out-Null
        $dbPath=(Join-Path $dbDir 'db').Replace('\','/')
        $jar=$airlineJar
        if($service.Name -eq 'central') { $jar=$centralJar }
        $javaArgs=@('-jar',('"'+$jar+'"'),"--server.port=$($service.Port)",'--server.address=127.0.0.1',('--spring.datasource.url="jdbc:h2:file:'+ $dbPath +';MODE=PostgreSQL;DB_CLOSE_ON_EXIT=FALSE"'))
        if($service.Code) { $javaArgs+=@("--airline.code=$($service.Code)","--airline.name=$($service.AirName)","--airline.own-discount=$($service.Discount)") }
        $proc=Start-Process -FilePath $java -ArgumentList $javaArgs -WorkingDirectory $root -WindowStyle Hidden -RedirectStandardOutput (Join-Path $logs ($service.Name+'.log')) -RedirectStandardError (Join-Path $logs ($service.Name+'.error.log')) -PassThru
        Set-Content -LiteralPath (Join-Path $runtime ($service.Name+'.pid')) -Value $proc.Id
    }
    $deadline=(Get-Date).AddSeconds(90)
    foreach($service in $services) {
        while(!(Ready $service.Port)) {
            if(!(OwnedProcess $service)) { throw "$($service.Name) exited. See logs folder." }
            if((Get-Date) -gt $deadline) { throw 'Startup timed out. See logs folder.' }
            Start-Sleep -Milliseconds 500
        }
        Write-Host "Ready: $($service.Name) ($($service.Port))"
    }
    if($Action -eq 'desktop') {
        $desktopJar=Join-Path $root 'thick-client\target\thick-client-1.0.0-SNAPSHOT.jar'
        $dependencyDir=Join-Path $root 'thick-client\target\dependency'
        if(!(Test-Path -LiteralPath $desktopJar)) { BuildProject }
        New-Item -ItemType Directory -Force -Path $dependencyDir | Out-Null
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive=[IO.Compression.ZipFile]::OpenRead($centralJar)
        try {
            foreach($entry in $archive.Entries) {
                if($entry.FullName.StartsWith('BOOT-INF/lib/') -and $entry.Name.EndsWith('.jar')) {
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,(Join-Path $dependencyDir $entry.Name),$true)
                }
            }
        } finally { $archive.Dispose() }
        & $java '-Dcentral.url=http://127.0.0.1:8080' -cp "$desktopJar;$dependencyDir\*" com.example.airline.thick.ThickClientApplication
        if($LASTEXITCODE -ne 0) { throw 'Desktop client failed.' }
    } else {
        Write-Host 'Open http://127.0.0.1:8080 | Demo: WUH -> PEK, 2026-11-15, 2 passengers'
        if(!$NoBrowser) { Start-Process 'http://127.0.0.1:8080' }
    }
} catch { Write-Host $_ -ForegroundColor Red; exit 1 }
