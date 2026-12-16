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
    # Linkin sivulla lounaslista on noscript-lohkossa, joten sita ei saa poistaa.
    $text = $Html -replace '(?is)<(script|style)\b.*?</\1>', ' ' -replace '<[^>]+>', ' '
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

# Ruokarivin merkinnat eri kirjoitustavoilla: "(L, G)", "M/G", "G.L".
$codeWord = '(?:\*|VEGAN|VEG|Veg|VE|Ve|VL|VS|Mu|MU|SG|ILM|V|K|L|M|G|A)'
$codeRun = "$codeWord(?:\s*[,/.]\s*$codeWord)*"
$linePattern = "(?<nimi>.+?)(?:\s*\(\s*(?<koodit>$codeRun)\s*\)|\s+(?<koodit>$codeRun)(?=\s*(?:$|,|\()|\s+(?:ja|sek.)\s))(?:\s*\((?i:saatavana)\s+(?<saatavana>[^)]*)\))?"

# Sivulle jaavat vain selitteessa olevat merkinnat. Muut (esim. A, ILM, VS) jatetaan pois.
function Format-Diets([string]$Text) {
    $codes = @($Text -split '[,/.\s]+' | ForEach-Object { if ($_ -eq 'Mu') { 'Mu' } else { $_.ToUpperInvariant() } } |
        Where-Object { $_ -cmatch '^(VEGAN|VEG|VE|VL|Mu|V|K|L|M|G)$' } | Select-Object -Unique)
    return $codes -join ', '
}

# Purkaa rivin osiin: "Lohta (M/G) ja kastiketta (L/G)" -> kaksi osaa merkintoineen.
function Split-Line([string]$Line) {
    $parts = @()
    $end = 0
    foreach ($m in [regex]::Matches($Line, $linePattern)) {
        $diets = Format-Diets $m.Groups['koodit'].Value
        if ($m.Groups['saatavana'].Success) { $diets = "$diets (saatavana $(Format-Diets $m.Groups['saatavana'].Value))".Trim() }
        $parts += [ordered]@{ nimi = $m.Groups['nimi'].Value; dieetit = $diets }
        $end = $m.Index + $m.Length
    }
    $rest = $Line.Substring($end).Trim(' ', ',')
    if ($rest) {
        if ($parts.Count -and $rest -cmatch '^\p{Ll}') { $parts[-1].nimi += ", $rest" }
        else { $parts += [ordered]@{ nimi = $rest; dieetit = '' } }
    }
    foreach ($part in $parts) {
        $name = ($part.nimi -replace '^[\s,]*(?:(?:ja|sek.)\s+)?', '' -replace '\s+', ' ').Trim(' ', ',')
        if ($name) { $part.nimi = $name.Substring(0, 1).ToUpperInvariant() + $name.Substring(1) } else { $part.nimi = '' }
    }
    return @($parts | Where-Object { $_.nimi })
}

# Yksi rivi = yksi ruoka, jonka muut osat naytetaan lisukkeina. Rivilla voi olla myos hinta.
function ConvertTo-Dish([string]$Line) {
    $price = ''
    if ($Line -match '^(.*?)\s*(\d+)[.,](\d\d)\s*\p{Sc}\s*$') { $Line = $Matches[1]; $price = "$($Matches[2]),$($Matches[3]) $([char]0x20AC)" }
    $parts = @(Split-Line $Line)
    if ($parts.Count) { New-Dish $parts[0].nimi $parts[0].dieetit $price $false @($parts | Select-Object -Skip 1) }
}

function New-Day($Dishes, [bool]$Closed) { return [ordered]@{ suljettu = $Closed; ruoat = @($Dishes | Where-Object { $_ }) } }

function Get-Paragraphs([string]$Html) {
    foreach ($m in [regex]::Matches($Html, '(?is)<p\b[^>]*>(.*?)</p>')) {
        foreach ($piece in ($m.Groups[1].Value -split '(?i)<br\s*/?>')) { $text = ConvertTo-PlainText $piece; if ($text) { $text } }
    }
}

# Linkki ja Ratamestari: jokaisella paivalla on oma lohko, jossa on paivamaara.
function Read-DatedBlocks([string]$Source, [string]$BlockPattern, [string]$SkipPattern) {
    $days = [ordered]@{}
    foreach ($block in [regex]::Matches((Get-WebText $Source), $BlockPattern)) {
        $lines = @(Get-Paragraphs $block.Groups['sisalto'].Value | Where-Object { $_ -notmatch $SkipPattern })
        $closed = @($lines | Where-Object { $_ -match '^suljettu\b' }).Count -gt 0
        $dishes = @()
        if (-not $closed) { $dishes = @($lines | ForEach-Object { ConvertTo-Dish $_ }) }
        $days[$block.Groups['pvm'].Value] = New-Day $dishes $closed
    }
    if ($days.Count -eq 0) { throw 'Sivulta ei loytynyt lounaspaivia.' }
    return $days
}

# Iso Paja ja Piano: otsikko "Maanantai 14.12" ilman vuotta, ruoat sen jalkeen.
function Read-HeadedDays([string]$Source, [string]$LineTag) {
    $found = [ordered]@{}
    $key = $null
    foreach ($m in [regex]::Matches((Get-WebText $Source), '(?is)<(h[1-6]|p|li)\b[^>]*>(.*?)</\1>')) {
        $tag = $m.Groups[1].Value.ToLowerInvariant()
        $text = ConvertTo-PlainText $m.Groups[2].Value
        if (-not $text) { continue }
        if ($text -match '^(?:maanantai|tiistai|keskiviikko|torstai|perjantai|lauantai|sunnuntai)\s+(\d{1,2})\.\s*(\d{1,2})\.?(?:\d{4})?$') {
            # Vuodeksi valitaan se, jolla paiva on lahimpana tata paivaa.
            $day = [int]$Matches[1]; $month = [int]$Matches[2]
            $date = @(-1, 0, 1 | ForEach-Object { try { [DateTime]::new($today.Year + $_, $month, $day) } catch { } } | Sort-Object { [Math]::Abs(($_ - $today).TotalDays) })[0]
            $key = $date.ToString('yyyy-MM-dd')
            $found[$key] = @()
        }
        elseif ($tag -ne $LineTag) { $key = $null }
        elseif ($key) {
            if ($tag -eq 'p') { $found[$key] += @(Get-Paragraphs $m.Value) } else { $found[$key] += $text }
        }
    }
    if ($found.Count -eq 0) { throw 'Sivulta ei loytynyt lounaspaivia.' }
    return $found
}

function Read-Piano($Source) {
    $found = Read-HeadedDays $Source 'li'
    $days = [ordered]@{}
    foreach ($key in $found.Keys) {
        $closed = @($found[$key] | Where-Object { $_ -match '^suljettu\b' }).Count -gt 0
        $dishes = @()
        if (-not $closed) { $dishes = @($found[$key] | ForEach-Object { ConvertTo-Dish $_ }) }
        $days[$key] = New-Day $dishes $closed
    }
    return $days
}

function Read-IsoPaja($Source) {
    $found = Read-HeadedDays $Source 'p'
    $streetPrice = ''
    if ((ConvertTo-PlainText (Get-WebText $Source)) -match 'Street Kitchen lounas / (\d+,\d\d)') { $streetPrice = "$($Matches[1]) $([char]0x20AC)" }
    $days = [ordered]@{}
    foreach ($key in $found.Keys) {
        $groups = [ordered]@{}
        $group = 'Buffet'
        $open = ''
        $closed = $false
        foreach ($line in $found[$key]) {
            if ($line -match '^suljettu\b') { $closed = $true; break }
            if ($line -match '^(Buffet|Vege|Street Kitchen|Aamupuuro)(?: Menu)?$') { $group = $Matches[1]; $open = ''; continue }
            # Pilkkuun paattyva rivi jatkuu seuraavalla rivilla.
            $line = "$open $line".Trim()
            if ($line.EndsWith(',')) { $open = $line; continue }
            $open = ''
            if (-not $groups.Contains($group)) { $groups[$group] = @() }
            $groups[$group] += @(Split-Line $line)
        }
        $dishes = @()
        foreach ($name in $groups.Keys) {
            # Aamupuuro ei kuulu lounaaseen.
            if ($name -eq 'Aamupuuro' -or $closed) { continue }
            $parts = @($groups[$name])
            $dish = New-Dish $parts[0].nimi $parts[0].dieetit $(if ($name -eq 'Street Kitchen') { $streetPrice } else { '' }) $false @($parts | Select-Object -Skip 1)
            $dish.ryhma = $name
            $dishes += $dish
        }
        $days[$key] = New-Day $dishes $closed
    }
    return $days
}

function Read-Antell($Source) {
    $html = Get-WebText $Source
    # Viikon valilehdilla ei ole paivamaaria, joten ne lasketaan otsikosta "14. - 18.12.2026 Lounas - viikko 51".
    if ((ConvertTo-PlainText $html) -notmatch '(\d{1,2})\.(\d{1,2})\.(\d{4})\s+Lounas . viikko \d+') { throw 'Viikon paivamaaria ei loytynyt.' }
    $last = [DateTime]::new([int]$Matches[3], [int]$Matches[2], [int]$Matches[1])
    $monday = $last.AddDays(-(([int]$last.DayOfWeek + 6) % 7))
    $names = 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'
    $days = [ordered]@{}
    foreach ($panel in [regex]::Matches($html, '(?s)<section id="panel-(\w+)".*?</section>')) {
        $index = [Array]::IndexOf($names, $panel.Groups[1].Value)
        if ($index -lt 0) { continue }
        $dishes = @()
        $minor = $false
        foreach ($m in [regex]::Matches($panel.Value, '(?s)<h5>(?<otsikko>.*?)</h5>|class="accordion__button"[^>]*>(?<nimi>.*?)</button>|special-diets">(?<koodit>.*?)</div>')) {
            if ($m.Groups['otsikko'].Success) { $minor = (ConvertTo-PlainText $m.Groups['otsikko'].Value) -notmatch '^P..ruoaksi' }
            elseif ($m.Groups['nimi'].Success) { $dishes += New-Dish ((ConvertTo-PlainText $m.Groups['nimi'].Value) -replace '\s*#\s*$', '') '' '' $minor $null }
            elseif ($dishes.Count) { $dishes[-1].dieetit = Format-Diets (ConvertTo-PlainText $m.Groups['koodit'].Value) }
        }
        # Kahvi on listalla joka paiva, joten sita ei toisteta.
        $dishes = @($dishes | Where-Object { $_.nimi -notmatch '^(Luomu)?kahvi$' })
        $days[$monday.AddDays($index).ToString('yyyy-MM-dd')] = New-Day $dishes $false
    }
    if ($days.Count -eq 0) { throw 'Sivulta ei loytynyt lounaspaivia.' }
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
    $entry = [ordered]@{ id = $r.id; nimi = $r.nimi; sivu = $r.sivu; osoite = $r.osoite; hinta = ''; aika = ''; aikaPe = ''; viikkolista = ($r.tyyppi -eq 'akhanda'); virhe = $false; paivat = [ordered]@{} }

    # Hinta ja lounasaika luetaan ravintolan sivulta. Jos niita ei loydy, ne jatetaan pois.
    try {
        $page = ConvertTo-PlainText (Get-WebText $r.sivu)
        if ($page -match $r.hintaHaku) { $entry.hinta = $Matches[1]; if ($entry.hinta -notmatch ',') { $entry.hinta += ',00' } }
        if ($page -match $r.aikaHaku) { $entry.aika = ($Matches[1] -replace ':', '.' -replace ' ', '') }
        if ($r.aikaPeHaku -and $page -match $r.aikaPeHaku) { $entry.aikaPe = ($Matches[1] -replace ':', '.' -replace ' ', '') }
    } catch { Write-Host "::warning::$($r.id): hintaa ja aikaa ei saatu: $($_.Exception.Message)" }

    try {
        switch ($r.tyyppi) {
            'lounastaja' { $entry.paivat = Read-Lounastaja $r.lahde }
            'jamix'      { $entry.paivat = Read-Jamix $r.lahde }
            'akhanda'    { $entry.paivat = Read-Akhanda $r.lahde }
            'isopaja'    { $entry.paivat = Read-IsoPaja $r.lahde }
            'piano'      { $entry.paivat = Read-Piano $r.lahde }
            'antell'     { $entry.paivat = Read-Antell $r.lahde }
            'compass'    { $entry.paivat = Read-DatedBlocks $r.lahde '(?s)<article>\s*<h3>\s*<time datetime="(?<pvm>\d{4}-\d\d-\d\d)">.*?</h3>(?<sisalto>.*?)</article>' '^Lounas tarjolla|buffet.*\p{Sc}' }
            'ratamestari' { $entry.paivat = Read-DatedBlocks $r.lahde '(?s)<details class="vlink-lounas__day[^>]*data-date="(?<pvm>\d{4}-\d\d-\d\d)"[^>]*>(?<sisalto>.*?)</details>' '^$' }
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
