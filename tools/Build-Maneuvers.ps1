param(
    [Parameter(Mandatory = $true)][string]$GtfsZip,
    [Parameter(Mandatory = $true)][string]$OsrmBaseUrl,
    [Parameter(Mandatory = $true)][string]$OutputFile,
    [string]$Profile = "driving",
    [string]$EngineVersion = "unknown",
    [string]$OsmDataDate = "unknown",
    [string]$OsrmResponseFixture = "",
    [string]$ShapeIdFilter = "",
    [int]$MaxTracePoints = 900,
    [double]$MapMatchRadiusMeters = 15.0,
    [double]$MaxNullTracepointRatio = 0.10,
    [double]$MinMatchConfidence = 0.75,
    [double]$MaxP95DeviationMeters = 25.0,
    [double]$MaxDeviationMeters = 75.0,
    [double]$MinLengthRatio = 0.85,
    [double]$MaxLengthRatio = 1.18
)

$ErrorActionPreference = "Stop"
$culture = [System.Globalization.CultureInfo]::InvariantCulture

function Distance-Meters($a, $b) {
    $earth = 6371000.0
    $lat1 = [Math]::PI * [double]$a.lat / 180.0
    $lat2 = [Math]::PI * [double]$b.lat / 180.0
    $dLat = $lat2 - $lat1
    $dLon = [Math]::PI * ([double]$b.lon - [double]$a.lon) / 180.0
    $value = [Math]::Sin($dLat / 2.0) * [Math]::Sin($dLat / 2.0) +
        [Math]::Cos($lat1) * [Math]::Cos($lat2) *
        [Math]::Sin($dLon / 2.0) * [Math]::Sin($dLon / 2.0)
    return $earth * 2.0 * [Math]::Atan2([Math]::Sqrt($value), [Math]::Sqrt(1.0 - $value))
}

function Polyline-Length($points) {
    $sum = 0.0
    for ($i = 0; $i + 1 -lt $points.Count; $i++) {
        $sum += Distance-Meters $points[$i] $points[$i + 1]
    }
    return $sum
}

function Point-To-Segment-Meters($point, $a, $b) {
    $earth = 6371000.0
    $meanLat = [Math]::PI * (([double]$a.lat + [double]$b.lat + [double]$point.lat) / 3.0) / 180.0
    $x1 = [Math]::PI * ([double]$a.lon - [double]$point.lon) / 180.0 * [Math]::Cos($meanLat) * $earth
    $y1 = [Math]::PI * ([double]$a.lat - [double]$point.lat) / 180.0 * $earth
    $x2 = [Math]::PI * ([double]$b.lon - [double]$point.lon) / 180.0 * [Math]::Cos($meanLat) * $earth
    $y2 = [Math]::PI * ([double]$b.lat - [double]$point.lat) / 180.0 * $earth
    $dx = $x2 - $x1
    $dy = $y2 - $y1
    $lengthSquared = $dx * $dx + $dy * $dy
    $fraction = if ($lengthSquared -le 0.0) { 0.0 } else { -($x1 * $dx + $y1 * $dy) / $lengthSquared }
    $fraction = [Math]::Max(0.0, [Math]::Min(1.0, $fraction))
    return [Math]::Sqrt([Math]::Pow($x1 + $fraction * $dx, 2) + [Math]::Pow($y1 + $fraction * $dy, 2))
}

function Point-To-Polyline-Meters($point, $line) {
    $best = [double]::MaxValue
    for ($i = 0; $i + 1 -lt $line.Count; $i++) {
        $distance = Point-To-Segment-Meters $point $line[$i] $line[$i + 1]
        if ($distance -lt $best) { $best = $distance }
    }
    return $best
}

function Project-Point-To-Ordered-Polyline($point, $line, [double]$expectedDistance, [double]$minimumDistance) {
    $best = $null
    $bestScore = [double]::MaxValue
    $prefix = 0.0
    for ($i = 0; $i + 1 -lt $line.Count; $i++) {
        $a = $line[$i]
        $b = $line[$i + 1]
        $segmentLength = Distance-Meters $a $b
        $earth = 6371000.0
        $meanLat = [Math]::PI * (([double]$a.lat + [double]$b.lat + [double]$point.lat) / 3.0) / 180.0
        $x1 = [Math]::PI * ([double]$a.lon - [double]$point.lon) / 180.0 * [Math]::Cos($meanLat) * $earth
        $y1 = [Math]::PI * ([double]$a.lat - [double]$point.lat) / 180.0 * $earth
        $x2 = [Math]::PI * ([double]$b.lon - [double]$point.lon) / 180.0 * [Math]::Cos($meanLat) * $earth
        $y2 = [Math]::PI * ([double]$b.lat - [double]$point.lat) / 180.0 * $earth
        $dx = $x2 - $x1
        $dy = $y2 - $y1
        $lengthSquared = $dx * $dx + $dy * $dy
        $fraction = if ($lengthSquared -le 0.0) { 0.0 } else { -($x1 * $dx + $y1 * $dy) / $lengthSquared }
        $fraction = [Math]::Max(0.0, [Math]::Min(1.0, $fraction))
        $routeDistance = $prefix + $fraction * $segmentLength
        if ($routeDistance + 20.0 -ge $minimumDistance) {
            $distance = [Math]::Sqrt([Math]::Pow($x1 + $fraction * $dx, 2) + [Math]::Pow($y1 + $fraction * $dy, 2))
            # Kolejnosc i oczekiwany postep rozstrzygaja nakladajace sie odcinki trasy.
            $score = $distance + 0.05 * [Math]::Abs($routeDistance - $expectedDistance)
            if ($score -lt $bestScore) {
                $bestScore = $score
                $best = [pscustomobject]@{
                    routeDistanceMeters = $routeDistance
                    deviationMeters = $distance
                }
            }
        }
        $prefix += $segmentLength
    }
    return $best
}

function Sample-Points($points, [int]$maximum) {
    if ($points.Count -le $maximum) { return @($points) }
    $sample = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $maximum; $i++) {
        $index = [int][Math]::Round($i * ($points.Count - 1.0) / ($maximum - 1.0))
        $sample.Add($points[$index])
    }
    return $sample.ToArray()
}

function Percentile($values, [double]$percentile) {
    if ($values.Count -eq 0) { return [double]::PositiveInfinity }
    $sorted = @($values | Sort-Object)
    $index = [int][Math]::Ceiling(($sorted.Count - 1) * $percentile)
    return [double]$sorted[[Math]::Max(0, [Math]::Min($sorted.Count - 1, $index))]
}

function Supported-Maneuver($maneuver) {
    if ($maneuver.type -eq "roundabout" -or $maneuver.type -eq "rotary") {
        return $null -ne $maneuver.exit -and [int]$maneuver.exit -gt 0
    }
    if ($maneuver.type -eq "continue") {
        if (@("left", "right", "sharp left", "sharp right") -notcontains $maneuver.modifier) { return $false }
        if ($null -eq $maneuver.bearing_before -or $null -eq $maneuver.bearing_after) { return $false }
        $angle = [Math]::Abs((([double]$maneuver.bearing_after - [double]$maneuver.bearing_before + 540) % 360) - 180)
        return $angle -ge 40
    }
    if (@("turn", "fork", "end of road", "on ramp", "off ramp") -notcontains $maneuver.type) {
        return $false
    }
    return @("uturn", "left", "right", "slight left", "slight right", "sharp left", "sharp right") -contains $maneuver.modifier
}

function Reject-Shape([string]$reason, $stats = $null) {
    return [ordered]@{
        status = "rejected"
        reason = $reason
        stats = $stats
        maneuvers = @()
    }
}

$resolvedGtfs = (Resolve-Path -LiteralPath $GtfsZip).Path
$resolvedOutput = [System.IO.Path]::GetFullPath($OutputFile)
$outputDirectory = Split-Path -Parent $resolvedOutput
if (-not (Test-Path -LiteralPath $outputDirectory)) {
    New-Item -ItemType Directory -Force -Path $outputDirectory | Out-Null
}

Add-Type -AssemblyName System.IO.Compression.FileSystem
$temp = Join-Path ([System.IO.Path]::GetTempPath()) ("navigator-maneuvers-" + [Guid]::NewGuid().ToString("N"))
$extract = Join-Path $temp "gtfs"
New-Item -ItemType Directory -Force -Path $extract | Out-Null

try {
    [System.IO.Compression.ZipFile]::ExtractToDirectory($resolvedGtfs, $extract)
    $shapeFile = Join-Path $extract "shapes.txt"
    if (-not (Test-Path -LiteralPath $shapeFile)) { throw "GTFS nie zawiera shapes.txt" }

    $groups = @{}
    foreach ($row in (Import-Csv -LiteralPath $shapeFile)) {
        $id = [string]$row.shape_id
        if (-not $groups.ContainsKey($id)) {
            $groups[$id] = New-Object System.Collections.Generic.List[object]
        }
        $groups[$id].Add([pscustomobject]@{
            sequence = [int]$row.shape_pt_sequence
            lat = [double]::Parse($row.shape_pt_lat, $culture)
            lon = [double]::Parse($row.shape_pt_lon, $culture)
        })
    }

    $sha = (Get-FileHash -LiteralPath $resolvedGtfs -Algorithm SHA256).Hash.ToLowerInvariant()
    $shapeResults = @{}
    $approved = 0
    $rejected = 0
    $number = 0
    $base = $OsrmBaseUrl.TrimEnd("/")
    $tripFile = Join-Path $extract "trips.txt"
    $tripShapeIds = @{}
    if (Test-Path -LiteralPath $tripFile) {
        foreach ($trip in (Import-Csv -LiteralPath $tripFile)) {
            $tripShapeId = [string]$trip.shape_id
            if (-not [string]::IsNullOrWhiteSpace($tripShapeId)) {
                $tripShapeIds[$tripShapeId] = $true
            }
        }
    }

    # Audytuj tylko shape_id faktycznie przypisane do kursów. Zachowaj też
    # kursowe shape_id bez wierszy w shapes.txt jako jawnie odrzucone.
    $shapeIds = if ($tripShapeIds.Count -gt 0) {
        @($tripShapeIds.Keys | Sort-Object)
    } else {
        @($groups.Keys | Sort-Object)
    }
    if (-not [string]::IsNullOrWhiteSpace($ShapeIdFilter)) {
        $shapeIds = @($shapeIds | Where-Object { $_ -eq $ShapeIdFilter })
        if ($shapeIds.Count -ne 1) { throw "Nie znaleziono shape_id: $ShapeIdFilter" }
    }
    if (-not [string]::IsNullOrWhiteSpace($OsrmResponseFixture) -and $shapeIds.Count -ne 1) {
        throw "OsrmResponseFixture jest przeznaczony wylacznie do testu jednego shape_id"
    }

    foreach ($shapeId in $shapeIds) {
        $number++
        Write-Progress -Activity "Audyt manewrow GTFS" -Status "$number / $($shapeIds.Count): $shapeId" -PercentComplete (100 * $number / $shapeIds.Count)
        if (-not $groups.ContainsKey($shapeId)) {
            $shapeResults[$shapeId] = Reject-Shape "kurs GTFS wskazuje shape_id bez geometrii"
            $rejected++
            continue
        }
        $raw = @($groups[$shapeId] | Sort-Object sequence)
        if ($raw.Count -lt 2) {
            $shapeResults[$shapeId] = Reject-Shape "mniej niz 2 punkty GTFS"
            $rejected++
            continue
        }

        try {
            $trace = Sample-Points $raw $MaxTracePoints
            $coordinateParts = foreach ($point in $trace) {
                ([double]$point.lon).ToString("0.000000", $culture) + "," + ([double]$point.lat).ToString("0.000000", $culture)
            }
            $coordinates = [string]::Join(";", $coordinateParts)
            $radiusText = $MapMatchRadiusMeters.ToString("0.0", $culture)
            $radiuses = [string]::Join(";", @($radiusText) * $trace.Count)
            $instructionWaypoints = "0;$($trace.Count - 1)"
            $url = "$base/match/v1/$Profile/$coordinates" +
                "?steps=true&geometries=geojson&overview=full&annotations=false&gaps=split&tidy=false&radiuses=$radiuses&waypoints=$instructionWaypoints"
            if ([string]::IsNullOrWhiteSpace($OsrmResponseFixture)) {
                $response = Invoke-RestMethod -Method Get -Uri $url -TimeoutSec 90
            } else {
                $response = Get-Content -LiteralPath $OsrmResponseFixture -Raw | ConvertFrom-Json
            }
            if ($response.code -ne "Ok") { throw "OSRM: $($response.code)" }
            if ($null -eq $response.matchings -or $response.matchings.Count -ne 1) {
                $shapeResults[$shapeId] = Reject-Shape "OSRM rozdzielil przebieg na kilka nieciaglych dopasowan"
                $rejected++
                continue
            }

            $nullTracepoints = 0
            foreach ($tracepoint in $response.tracepoints) {
                if ($null -eq $tracepoint) { $nullTracepoints++ }
            }
            $nullRatio = if ($trace.Count -gt 0) { $nullTracepoints / [double]$trace.Count } else { 1.0 }
            $matching = $response.matchings[0]
            $confidence = if ($null -ne $matching.confidence) { [double]$matching.confidence } else { 0.0 }
            $matched = @($matching.geometry.coordinates | ForEach-Object {
                [pscustomobject]@{ lon = [double]$_[0]; lat = [double]$_[1] }
            })
            if ($matched.Count -lt 2) { throw "OSRM zwrocil pusta geometrie" }

            $rawValidation = Sample-Points $raw 240
            $matchedValidation = Sample-Points $matched 320
            $deviations = New-Object System.Collections.Generic.List[double]
            foreach ($point in $rawValidation) {
                $deviations.Add((Point-To-Polyline-Meters $point $matchedValidation))
            }
            foreach ($point in $matchedValidation) {
                $deviations.Add((Point-To-Polyline-Meters $point $rawValidation))
            }
            $p95 = Percentile $deviations 0.95
            $maximum = [double]($deviations | Measure-Object -Maximum).Maximum
            $gtfsLength = Polyline-Length $raw
            $matchedLength = Polyline-Length $matched
            $lengthRatio = if ($gtfsLength -gt 0) { $matchedLength / $gtfsLength } else { 0.0 }
            $stepTypeCounts = @{}
            $omittedTurnSteps = New-Object System.Collections.Generic.List[object]
            foreach ($leg in $matching.legs) {
                foreach ($step in $leg.steps) {
                    $kind = [string]$step.maneuver.type
                    if (-not $stepTypeCounts.ContainsKey($kind)) { $stepTypeCounts[$kind] = 0 }
                    $stepTypeCounts[$kind]++
                    if ($kind -ne "depart" -and $kind -ne "arrive" -and
                        -not (Supported-Maneuver $step.maneuver) -and $omittedTurnSteps.Count -lt 30) {
                        $omittedTurnSteps.Add([ordered]@{
                            type = $kind
                            modifier = [string]$step.maneuver.modifier
                            exit = $step.maneuver.exit
                            bearingBefore = $step.maneuver.bearing_before
                            bearingAfter = $step.maneuver.bearing_after
                        })
                    }
                }
            }
            $validationMode = "sampled"
            if ($maximum -gt $MaxDeviationMeters -and $p95 -le $MaxP95DeviationMeters -and
                $nullRatio -le $MaxNullTracepointRatio -and $confidence -ge $MinMatchConfidence -and
                $lengthRatio -ge $MinLengthRatio -and $lengthRatio -le $MaxLengthRatio) {
                # A coarse polyline can cut across a legitimate sharp bend. Verify every
                # original point against the complete opposite geometry before rejecting.
                $exactDeviations = New-Object System.Collections.Generic.List[double]
                foreach ($point in $raw) {
                    $exactDeviations.Add((Point-To-Polyline-Meters $point $matched))
                }
                foreach ($point in $matched) {
                    $exactDeviations.Add((Point-To-Polyline-Meters $point $raw))
                }
                $p95 = Percentile $exactDeviations 0.95
                $maximum = [double]($exactDeviations | Measure-Object -Maximum).Maximum
                $validationMode = "full"
            }
            $stats = [ordered]@{
                gtfsPoints = $raw.Count
                tracePoints = $trace.Count
                matchedPoints = $matched.Count
                nullTracepointRatio = [Math]::Round($nullRatio, 4)
                matchConfidence = [Math]::Round($confidence, 4)
                p95DeviationMeters = [Math]::Round($p95, 2)
                maxDeviationMeters = [Math]::Round($maximum, 2)
                gtfsLengthMeters = [Math]::Round($gtfsLength, 1)
                matchedLengthMeters = [Math]::Round($matchedLength, 1)
                lengthRatio = [Math]::Round($lengthRatio, 4)
                validationMode = $validationMode
                osrmStepTypes = $stepTypeCounts
                omittedTurnSteps = $omittedTurnSteps.ToArray()
            }

            $failure = $null
            if ($nullRatio -gt $MaxNullTracepointRatio) { $failure = "zbyt wiele niedopasowanych punktow OSRM" }
            elseif ($confidence -lt $MinMatchConfidence) { $failure = "zbyt niska pewnosc dopasowania OSRM" }
            elseif ($p95 -gt $MaxP95DeviationMeters) { $failure = "95 percent przebiegu jest zbyt daleko od GTFS" }
            elseif ($maximum -gt $MaxDeviationMeters) { $failure = "maksymalna rozbieznosc drogi i GTFS jest zbyt duza" }
            elseif ($lengthRatio -lt $MinLengthRatio -or $lengthRatio -gt $MaxLengthRatio) { $failure = "dlugosc drogi OSRM nie zgadza sie z GTFS" }
            if ($null -ne $failure) {
                $shapeResults[$shapeId] = Reject-Shape $failure $stats
                $rejected++
                continue
            }

            $maneuvers = New-Object System.Collections.Generic.List[object]
            $distanceFromStart = 0.0
            $maneuverIndex = 0
            $previousRouteDistance = 0.0
            $suppressedManeuvers = 0
            foreach ($leg in $matching.legs) {
                foreach ($step in $leg.steps) {
                    $maneuver = $step.maneuver
                    if (Supported-Maneuver $maneuver) {
                        $maneuverPoint = [pscustomobject]@{
                            lat = [double]$maneuver.location[1]
                            lon = [double]$maneuver.location[0]
                        }
                        $expectedRouteDistance = if ($matchedLength -gt 0.0) {
                            $distanceFromStart * $gtfsLength / $matchedLength
                        } else { $distanceFromStart }
                        $projection = Project-Point-To-Ordered-Polyline $maneuverPoint $raw $expectedRouteDistance $previousRouteDistance
                        if ($null -eq $projection) {
                            throw "nie mozna bezpiecznie przypisac manewru do kolejnosci GTFS"
                        }
                        # A turn that is farther than the phone's projection limit or
                        # moves backward along the GTFS sequence must stay silent.
                        if ($projection.deviationMeters -gt 55.0 -or
                            $projection.routeDistanceMeters + 0.5 -lt $previousRouteDistance) {
                            $suppressedManeuvers++
                            $distanceFromStart += [double]$step.distance
                            continue
                        }
                        $maneuvers.Add([ordered]@{
                            id = "$shapeId-$maneuverIndex"
                            lat = [Math]::Round([double]$maneuver.location[1], 7)
                            lon = [Math]::Round([double]$maneuver.location[0], 7)
                            type = [string]$maneuver.type
                            modifier = [string]$maneuver.modifier
                            exit = if ($null -ne $maneuver.exit) { [int]$maneuver.exit } else { 0 }
                            bearingBefore = if ($null -ne $maneuver.bearing_before) { [int]$maneuver.bearing_before } else { -1 }
                            bearingAfter = if ($null -ne $maneuver.bearing_after) { [int]$maneuver.bearing_after } else { -1 }
                            roadName = [string]$step.name
                            distanceFromStartMeters = [Math]::Round($distanceFromStart, 1)
                            routeDistanceMeters = [Math]::Round([double]$projection.routeDistanceMeters, 1)
                            routeProjectionDeviationMeters = [Math]::Round([double]$projection.deviationMeters, 2)
                            stepDistanceMeters = [Math]::Round([double]$step.distance, 1)
                        })
                        $previousRouteDistance = [double]$projection.routeDistanceMeters
                        $maneuverIndex++
                    }
                    $distanceFromStart += [double]$step.distance
                }
            }

            $stats.suppressedManeuvers = $suppressedManeuvers

            $shapeResults[$shapeId] = [ordered]@{
                status = "approved"
                reason = "geometria zgodna"
                stats = $stats
                maneuvers = $maneuvers.ToArray()
            }
            $approved++
        } catch {
            $shapeResults[$shapeId] = Reject-Shape ("blad dopasowania w linii " + $_.InvocationInfo.ScriptLineNumber + ": " + $_.Exception.Message)
            $rejected++
        }
    }

    $document = [ordered]@{
        schema = 2
        gtfsSha256 = $sha
        generatedAtUtc = [DateTime]::UtcNow.ToString("o")
        engine = [ordered]@{
            name = "OSRM"
            version = $EngineVersion
            profile = $Profile
            osmDataDate = $OsmDataDate
            endpoint = $base
        }
        dataSources = [ordered]@{
            osmAttribution = "© OpenStreetMap contributors"
            osmLicense = "Open Database License (ODbL) v1.0"
            osmCopyrightUrl = "https://www.openstreetmap.org/copyright"
            processing = "GTFS shapes matched to the OpenStreetMap road network; only audited shapes receive maneuver instructions."
        }
        thresholds = [ordered]@{
            mapMatchRadiusMeters = $MapMatchRadiusMeters
            maxNullTracepointRatio = $MaxNullTracepointRatio
            minMatchConfidence = $MinMatchConfidence
            maxP95DeviationMeters = $MaxP95DeviationMeters
            maxDeviationMeters = $MaxDeviationMeters
            minLengthRatio = $MinLengthRatio
            maxLengthRatio = $MaxLengthRatio
        }
        summary = [ordered]@{
            totalShapes = $shapeIds.Count
            approvedShapes = $approved
            rejectedShapes = $rejected
        }
        shapes = $shapeResults
    }

    $temporaryOutput = $resolvedOutput + ".tmp"
    $json = $document | ConvertTo-Json -Depth 20 -Compress
    [System.IO.File]::WriteAllText($temporaryOutput, $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $temporaryOutput -Destination $resolvedOutput -Force
    Write-Host "Gotowe: $resolvedOutput"
    Write-Host "GTFS SHA-256: $sha"
    Write-Host "Zatwierdzone: $approved, odrzucone: $rejected"
} finally {
    Write-Progress -Activity "Audyt manewrow GTFS" -Completed
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
}

