# Hakee ravintoloiden lounaslistat ja tallentaa ne tiedostoon sivu/listat.json.
# Toimii Windows PowerShell 5.1:ssa ja PowerShell 7:ssa (GitHub Actions).
# Tiedosto pidetaan ASCII-merkeissa, jotta 5.1 lukee sen oikein ilman BOM-merkkia.

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$utf8 = New-Object System.Text.UTF8Encoding($false)
$outFile = Join-Path $PSScriptRoot 'sivu/listat.json'
$client = New-Object System.Net.Http.HttpClient
$client.Timeout = [TimeSpan]::FromSeconds(40)
[void]$client.DefaultRequestHeaders.TryAddWithoutValidation('User-Agent', 'Mozilla/5.0 (compatible; lounaslista/1.0)')

$zone = [TimeZoneInfo]::FindSystemTimeZoneById($(if ($IsLinux) { 'Europe/Helsinki' } else { 'FLE Standard Time' }))
$today = [TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $zone).Date
$dietPattern = '(?:VEGAN|VEG|VL|Mu|V|K|L|M|G\*?)'

function Get-WebText([string]$Url) {
    for ($try = 1; ; $try++) {
        try { return $utf8.GetString($client.GetByteArrayAsync($Url).GetAwaiter().GetResult()) }
        catch { if ($try -ge 3) { throw }; Start-Sleep -Seconds (3 * $try) }
    }
}

function ConvertTo-PlainText([string]$Html) {
    $text = $Html -replace '(?is)<(script|style|noscript)\b.*?</\1>', ' ' -replace '<[^>]+>', ' '
    $text = [Net.WebUtility]::HtmlDecode($text) -replace '\p{Cf}', ''
    return ($text -replace '\s+', ' ').Trim()
}

# Osa ravintoloista kirjoittaa merkinnat ruoan nimen peraan. Siirretaan ne omaan kenttaansa.
function Split-Diets([string]$Name, $Codes) {
    $all = @($Codes | Where-Object { $_ })
    if ($Name -cmatch "^(.+?)\s+($dietPattern(?:\s*,\s*(?:$dietPattern|\*))*)$") {
        $Name = $Matches[1]
        $all += @($Matches[2] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '*' })
    }
    return $Name, (@($all | Select-Object -Unique) -join ', ')
}

function New-Dish([string]$Name, [string]$Diets, [string]$Price, [bool]$Minor, $Sides) {
    return [ordered]@{ nimi = $Name; dieetit = $Diets; hinta = $Price; lisuke = $Minor; lisukkeet = @($Sides | Where-Object { $_ }) }
}

function Read-Lounastaja($Source) {
    $json = Get-WebText $Source | ConvertFrom-Json
    if (-not $json.success) { throw 'Lounastaja ei palauttanut listaa.' }
    $days = [ordered]@{}
    foreach ($day in $json.data.week.days) {
        $dishes = @()
        if (-not $day.isClosed -and -not $day.isHidden) {
            foreach ($lunch in $day.lunches) {
                $name = ([string]$lunch.title.fi -replace '\s+', ' ').Trim()
                if (-not $name) { continue }
                $codes = @($lunch.allergens | ForEach-Object { $_.abbreviation.fi } | Where-Object { $_ })
                $name, $diets = Split-Diets $name $codes
                $price = ''
                if ($lunch.normalPrice.price) { $price = ('{0} {1}' -f $lunch.normalPrice.price, $lunch.normalPrice.unit.fi).Trim() }
                $minor = (-not $lunch.lunchType) -or ($lunch.lunchType -match '^(Lisuke|J.lkiruoka)')
                $dishes += New-Dish $name $diets $price $minor $null
            }
        }
        $days[$day.dateString] = [ordered]@{ suljettu = [bool]$day.isClosed; ruoat = @($dishes) }
    }
    return $days
}

function Read-Jamix($Source) {
    $json = Get-WebText $Source | ConvertFrom-Json
    $days = [ordered]@{}
    foreach ($kitchen in $json) { foreach ($type in $kitchen.menuTypes) { foreach ($menu in $type.menus) { foreach ($day in $menu.days) {
        $date = [DateTime]::ParseExact([string]$day.date, 'yyyyMMdd', [Globalization.CultureInfo]::InvariantCulture)
        if ($date -lt $today -or $date -gt $today.AddDays(7)) { continue }
        $dishes = @()
        foreach ($option in ($day.mealoptions | Sort-Object orderNumber)) {
            $parts = @($option.menuItems | Sort-Object orderNumber | ForEach-Object {
                $codes = @([string]$_.diets -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -cmatch "^$dietPattern$" })
                $name, $diets = Split-Diets ([string]$_.name -replace '\s+', ' ').Trim() $codes
                [ordered]@{ nimi = ($name -replace '\s+kamu$', ''); dieetit = $diets }
            } | Where-Object { $_.nimi })
            if ($parts.Count -eq 0) { continue }
            $dishes += New-Dish $parts[0].nimi $parts[0].dieetit '' $false @($parts | Select-Object -Skip 1)
        }
        $days[$date.ToString('yyyy-MM-dd')] = [ordered]@{ suljettu = $false; ruoat = @($dishes) }
    } } } }
    return $days
}

function Read-Akhanda($Source) {
    # Sivulla on viisi valilehtea (ma-pe) ilman paivamaaria.
    $html = Get-WebText $Source
    $panels = [regex]::Matches($html, '(?s)<div id="e-n-tab-content-\d+"[^>]*data-tab-index="(\d)".*?(?=<div id="e-n-tab-content-|$)')
    $byWeekday = @{}
    foreach ($panel in $panels) {
        $dishes = @()
        foreach ($heading in [regex]::Matches($panel.Value, '(?s)<h2 class="ile-title"[^>]*>(.*?)</h2>')) {
            $title = ConvertTo-PlainText $heading.Groups[1].Value
            $diets = ''
            if ($title -match '\(([^)]*)\)') {
                $diets = @($Matches[1].ToUpperInvariant() -split '[,\s]+' | Where-Object { $_ -match "^$dietPattern$" }) -join ', '
            }
            $minor = $title -match 'RUOAT|RIISI'
            $name = (($title -replace '\([^)]*\)', ' ') -split '\s*/\s*')[0]
            $name = ($name -replace '\s+', ' ').Trim()
            if (-not $name) { continue }
            $name = $name.Substring(0, 1).ToUpperInvariant() + $name.Substring(1).ToLowerInvariant()
            $dishes += New-Dish $name $diets '' $minor $null
        }
        if ($dishes.Count) { $byWeekday[[int]$panel.Groups[1].Value] = $dishes }
    }
    if ($byWeekday.Count -ne 5) { throw "Viikonpaivia loytyi $($byWeekday.Count), odotettiin 5." }
    $days = [ordered]@{}
    foreach ($offset in 0..6) {
        $date = $today.AddDays($offset)
        $weekday = [int]$date.DayOfWeek
        if ($byWeekday.ContainsKey($weekday)) {
            $days[$date.ToString('yyyy-MM-dd')] = [ordered]@{ suljettu = $false; ruoat = @($byWeekday[$weekday]) }
        }
    }
    return $days
}

$previous = @{}
if (Test-Path $outFile) {
    foreach ($old in ([IO.File]::ReadAllText($outFile, $utf8) | ConvertFrom-Json).ravintolat) { $previous[$old.id] = $old }
}

$failed = 0
$results = @()
$restaurants = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'ravintolat.json'), $utf8) | ConvertFrom-Json
foreach ($r in $restaurants) {
    $entry = [ordered]@{ id = $r.id; nimi = $r.nimi; sivu = $r.sivu; hinta = ''; aika = ''; viikkolista = ($r.tyyppi -eq 'akhanda'); virhe = $false; paivat = [ordered]@{} }

    # Hinta ja lounasaika luetaan ravintolan sivulta. Jos niita ei loydy, ne jatetaan pois.
    try {
        $page = ConvertTo-PlainText (Get-WebText $r.sivu)
        if ($page -match $r.hintaHaku) { $entry.hinta = $Matches[1] }
        if ($page -match $r.aikaHaku) { $entry.aika = ($Matches[1] -replace ':', '.' -replace ' ', '') }
    } catch { Write-Host "::warning::$($r.id): hintaa ja aikaa ei saatu: $($_.Exception.Message)" }

    try {
        switch ($r.tyyppi) {
            'lounastaja' { $entry.paivat = Read-Lounastaja $r.lahde }
            'jamix'      { $entry.paivat = Read-Jamix $r.lahde }
            'akhanda'    { $entry.paivat = Read-Akhanda $r.lahde }
            default      { throw "Tuntematon tyyppi: $($r.tyyppi)" }
        }
        Write-Host "$($r.id): $($entry.paivat.Count) paivaa"
    } catch {
        # Aiemmin haetut paivat ovat yha kayttokelpoisia, koska ne on tallennettu paivamaarittain.
        $failed++
        $entry.virhe = $true
        if ($previous.ContainsKey($r.id)) { $entry.paivat = $previous[$r.id].paivat }
        Write-Host "::warning::$($r.id): haku epaonnistui: $($_.Exception.Message)"
    }
    $results += $entry
}

if ($failed -eq @($restaurants).Count) { throw 'Yhdenkaan ravintolan haku ei onnistunut.' }

$output = [ordered]@{ paivitetty = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); ravintolat = @($results) }
[IO.File]::WriteAllText($outFile, ($output | ConvertTo-Json -Depth 12), $utf8)
Write-Host "Tallennettu: $outFile"
