param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot "config.json"),
    [int]$IntervalSeconds = 0,
    [switch]$Once,
    [switch]$NoBrowser,
    [switch]$NoAlarm,
    [switch]$NoMenu
)

$ErrorActionPreference = "Stop"
# No PowerShell 5.1 a barra de progresso do Invoke-WebRequest deixa cada consulta muito mais lenta
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$script:NotifyIcon = $null

function Remove-Diacritics {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return "" }
    $normalized = $Text.Normalize([System.Text.NormalizationForm]::FormD)
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $normalized.ToCharArray()) {
        if ([System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch) -ne [System.Globalization.UnicodeCategory]::NonSpacingMark) {
            [void]$sb.Append($ch)
        }
    }
    return $sb.ToString().Normalize([System.Text.NormalizationForm]::FormC)
}

function Test-PatternMatch {
    param(
        [string]$Value,
        [array]$Patterns
    )
    if ($null -eq $Patterns -or $Patterns.Count -eq 0) { return $true }
    $cleanValue = Remove-Diacritics $Value
    foreach ($pattern in $Patterns) {
        if ([string]::IsNullOrWhiteSpace($pattern)) { continue }
        $cleanPattern = Remove-Diacritics $pattern.Trim()
        if ($cleanValue.IndexOf($cleanPattern, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return $true
        }
    }
    return $false
}

function Load-Config {
    param([string]$Path)
    if (-not (Test-Path $Path)) {
        throw "Arquivo de configuracao nao encontrado: $Path"
    }
    $raw = Get-Content -Path $Path -Raw -Encoding UTF8
    return ($raw | ConvertFrom-Json)
}

function Get-EventPage {
    param([string]$Url)

    $headers = @{
        "User-Agent"      = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        "Accept"          = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
        "Accept-Language" = "pt-BR,pt;q=0.9,en-US;q=0.8,en;q=0.7"
        "Cache-Control"   = "no-cache"
    }

    $response = Invoke-WebRequest -Uri $Url -Headers $headers -UseBasicParsing -TimeoutSec 20
    $finalUri = ""
    if ($response.BaseResponse -and $response.BaseResponse.ResponseUri) {
        $finalUri = $response.BaseResponse.ResponseUri.AbsoluteUri
    }

    $html = $response.Content
    if ($response.RawContentStream -and $response.RawContentStream.CanSeek) {
        try {
            $response.RawContentStream.Position = 0
            $reader = New-Object System.IO.StreamReader($response.RawContentStream, [System.Text.Encoding]::UTF8)
            $decoded = $reader.ReadToEnd()
            if (-not [string]::IsNullOrEmpty($decoded)) {
                $html = $decoded
            }
        } catch {
            # Fallback para $response.Content caso o stream nao possa ser relido
        }
    }

    return [PSCustomObject]@{
        StatusCode = [int]$response.StatusCode
        FinalUri   = $finalUri
        Html       = $html
    }
}

function Extract-BootstrapData {
    param([string]$Html)

    $marker = "App.bootstrapData("
    $startIdx = $Html.IndexOf($marker)
    if ($startIdx -lt 0) {
        return $null
    }

    $jsonStart = $startIdx + $marker.Length
    $lineEnd = $Html.IndexOf(");", $jsonStart)
    if ($lineEnd -lt 0) {
        return $null
    }

    $jsonText = $Html.Substring($jsonStart, $lineEnd - $jsonStart)
    return ($jsonText | ConvertFrom-Json)
}

function Get-ComboKey {
    param([object]$Combo, [int]$Index)
    if ($null -ne $Combo.id -and "$($Combo.id)" -ne "") {
        return "combo|$($Combo.id)"
    }
    if ($null -ne $Combo.name -and "$($Combo.name)" -ne "") {
        return "combo|$($Combo.name)"
    }
    return "combo|idx_$Index"
}

function Get-EventSnapshot {
    param(
        [object]$Bootstrap,
        [object]$Config
    )

    $data = $Bootstrap.model.data
    $items = @{}
    $watchedItems = @{}

    # @($null) gera um array com 1 elemento nulo; os filtros evitam itens/combos fantasmas
    foreach ($show in @($data.shows | Where-Object { $null -ne $_ })) {
        $showMatch = Test-PatternMatch -Value $show.name -Patterns $Config.WatchDays
        foreach ($sector in @($show.sectors | Where-Object { $null -ne $_ })) {
            $sectorMatch = Test-PatternMatch -Value $sector.name -Patterns $Config.WatchSectors
            foreach ($rate in @($sector.rates | Where-Object { $null -ne $_ })) {
                $rateMatch = Test-PatternMatch -Value $rate.name -Patterns $Config.WatchRates
                $key = "$($show.id)|$($sector.id)|$($rate.id)"

                $availNum = -1
                if ($null -ne $rate.availability -and "$($rate.availability)" -ne "") {
                    $availNum = [int]$rate.availability
                }
                $maxNum = 0
                if ($null -ne $rate.max -and "$($rate.max)" -ne "") {
                    $maxNum = [int]$rate.max
                }

                $entry = [PSCustomObject]@{
                    Key          = $key
                    ShowId       = $show.id
                    ShowName     = $show.name
                    ShowAvail    = [bool]$show.available
                    SectorId     = $sector.id
                    SectorName   = $sector.name
                    RateId       = $rate.id
                    RateName     = $rate.name
                    Price        = $rate.price
                    Available    = [bool]$rate.available
                    Availability = $availNum
                    Max          = $maxNum
                    RunningLow   = [bool]$rate.runningLow
                    Watched      = ($showMatch -and $sectorMatch -and $rateMatch)
                }
                $items[$key] = $entry
                if ($entry.Watched) {
                    $watchedItems[$key] = $entry
                }
            }
        }
    }

    $combos = @{}
    $idx = 0
    foreach ($combo in @($data.combos | Where-Object { $null -ne $_ })) {
        $cKey = Get-ComboKey -Combo $combo -Index $idx
        $cName = if (-not [string]::IsNullOrWhiteSpace($combo.name)) { $combo.name } else { "Combo #$($idx + 1)" }
        $cAvail = if ($null -ne $combo.available) { [bool]$combo.available } else { $true }
        $combos[$cKey] = [PSCustomObject]@{
            Key       = $cKey
            Id        = $combo.id
            Name      = $cName
            Available = $cAvail
        }
        $idx++
    }

    return [PSCustomObject]@{
        SalesStatus  = $data.salesStatus
        OnSale       = [bool]$data.onSale
        Items        = $items
        WatchedItems = $watchedItems
        Combos       = $combos
    }
}

function Compare-Snapshots {
    param(
        [object]$Previous,
        [object]$Current,
        [object]$Config
    )

    $alerts = New-Object System.Collections.Generic.List[string]
    $watchCombos = if ($null -ne $Config.WatchCombos) { [bool]$Config.WatchCombos } else { $true }

    if ($null -eq $Previous) {
        if ($Config.AlertOnInitialMatch) {
            if ($watchCombos) {
                foreach ($combo in $Current.Combos.Values) {
                    if ($combo.Available) {
                        $alerts.Add("[PRIORIDADE COMBO] DISPONIVEL: $($combo.Name)")
                    }
                }
            }
            foreach ($item in $Current.WatchedItems.Values) {
                if ($item.Available) {
                    $alerts.Add("[INGRESSO] DISPONIVEL: $($item.ShowName) | $($item.SectorName) | $($item.RateName) (R`$$($item.Price), max=$($item.Max))")
                }
            }
        }
        return $alerts
    }

    if ($watchCombos) {
        foreach ($cKey in $Current.Combos.Keys) {
            $currCombo = $Current.Combos[$cKey]
            if (-not $Previous.Combos.ContainsKey($cKey)) {
                if ($currCombo.Available) {
                    $alerts.Add("[PRIORIDADE COMBO] NOVO COMBO DISPONIVEL: $($currCombo.Name)")
                } else {
                    $alerts.Add("[PRIORIDADE COMBO] NOVO COMBO LISTADO: $($currCombo.Name) (aguardando disponibilidade)")
                }
            } else {
                $prevCombo = $Previous.Combos[$cKey]
                if ($currCombo.Available -and -not $prevCombo.Available) {
                    $alerts.Add("[PRIORIDADE COMBO] COMBO LIBERADO: $($currCombo.Name)")
                }
            }
        }
    }

    if ($Current.OnSale -and -not $Previous.OnSale) {
        $alerts.Add("VENDAS ATIVADAS (onSale mudou para true, status=$($Current.SalesStatus))")
    }

    foreach ($key in $Current.WatchedItems.Keys) {
        $curr = $Current.WatchedItems[$key]
        if (-not $Previous.WatchedItems.ContainsKey($key)) {
            if ($curr.Available) {
                $alerts.Add("[INGRESSO] NOVO DISPONIVEL: $($curr.ShowName) | $($curr.SectorName) | $($curr.RateName) (R`$$($curr.Price), max=$($curr.Max))")
            }
            continue
        }

        $prev = $Previous.WatchedItems[$key]
        if ($curr.Available -and -not $prev.Available) {
            $alerts.Add("[INGRESSO] ABRIU: $($curr.ShowName) | $($curr.SectorName) | $($curr.RateName) (R`$$($curr.Price), max=$($curr.Max))")
        }
        elseif (-not $Config.AlertOnStockIncrease) {
            # Oscilacao de estoque em setor que ja esta aberto: so alerta se AlertOnStockIncrease = true
            continue
        }
        elseif ($curr.Available -and $curr.Max -gt $prev.Max) {
            $alerts.Add("[INGRESSO] AUMENTOU ESTOQUE: $($curr.ShowName) | $($curr.SectorName) | $($curr.RateName) (max $($prev.Max) -> $($curr.Max))")
        }
        elseif ($curr.Available -and $curr.Availability -gt $prev.Availability -and $prev.Availability -ge 0) {
            $alerts.Add("[INGRESSO] AUMENTOU QTD: $($curr.ShowName) | $($curr.SectorName) | $($curr.RateName) (qtd $($prev.Availability) -> $($curr.Availability))")
        }
    }

    if (-not $Config.AlertOnChangesOnly -and $alerts.Count -eq 0) {
        if ($watchCombos) {
            foreach ($combo in $Current.Combos.Values) {
                if ($combo.Available) {
                    $alerts.Add("[PRIORIDADE COMBO] DISPONIVEL: $($combo.Name)")
                }
            }
        }
        foreach ($item in $Current.WatchedItems.Values) {
            if ($item.Available) {
                $alerts.Add("[INGRESSO] DISPONIVEL: $($item.ShowName) | $($item.SectorName) | $($item.RateName) (R`$$($item.Price), max=$($item.Max))")
            }
        }
    }

    return $alerts
}

function Show-StatusTable {
    param(
        [object]$Snapshot,
        [switch]$Plain
    )

    if ($Snapshot.Combos.Count -gt 0) {
        Write-Host "  [COMBOS / PASSES]" -ForegroundColor Yellow
        foreach ($combo in $Snapshot.Combos.Values) {
            $cTag = if ($combo.Available) { "DISPONIVEL" } else { "ESGOTADO" }
            $cColor = if ($combo.Available) { "Green" } else { "DarkGray" }
            Write-Host "    - $($combo.Name): $cTag" -ForegroundColor $cColor
        }
    }

    $grouped = $Snapshot.Items.Values | Sort-Object ShowName, SectorName, RateName | Group-Object ShowName
    foreach ($showGroup in $grouped) {
        $anyAvail = ($showGroup.Group | Where-Object { $_.Available }).Count -gt 0
        $showColor = if ($anyAvail) { "Green" } else { "DarkGray" }
        Write-Host "  $($showGroup.Name)" -ForegroundColor $showColor

        $sectors = $showGroup.Group | Group-Object SectorName
        foreach ($secGroup in $sectors) {
            $anyWatched = (-not $Plain) -and (($secGroup.Group | Where-Object { $_.Watched }).Count -gt 0)
            $parts = foreach ($r in $secGroup.Group) {
                $tag = if ($r.Available) {
                    if ($r.RunningLow -or ($r.Availability -ge 0 -and $r.Availability -le 2)) {
                        "ULTIMOS (max=$($r.Max))"
                    } else {
                        "DISPONIVEL (max=$($r.Max))"
                    }
                } else {
                    "ESGOTADO"
                }
                $mark = if ($r.Watched -and -not $Plain) { "*" } else { "" }
                "$mark$($r.RateName): $tag [R`$$($r.Price)]"
            }
            $secAvail = ($secGroup.Group | Where-Object { $_.Available }).Count -gt 0
            $secColor = if ($secAvail -and $anyWatched) { "Green" } elseif ($anyWatched) { "White" } elseif ($secAvail) { "Cyan" } else { "DarkGray" }
            $prefix = if ($anyWatched) { "[ALVO] " } else { "" }
            Write-Host ("    - {0}{1}: {2}" -f $prefix, $secGroup.Name, ($parts -join " | ")) -ForegroundColor $secColor
        }
    }
}

function Play-AlarmTone {
    param([switch]$Async)
    $wavPath = "C:\Windows\Media\Alarm01.wav"
    if (Test-Path $wavPath) {
        try {
            $player = New-Object System.Media.SoundPlayer($wavPath)
            $player.Load()
            if ($Async) {
                $player.Play()
            } else {
                $player.PlaySync()
                $player.Dispose()
            }
            return
        } catch {
            # Fallback para beep caso SoundPlayer falhe
        }
    }

    try {
        [System.Media.SystemSounds]::Exclamation.Play()
        [console]::Beep(1046, 160)
        [console]::Beep(1318, 160)
        [console]::Beep(1568, 260)
    } catch {
        Write-Host "`a" -NoNewline
    }
}

function Invoke-ContinuousAlarm {
    param([switch]$SkipContinuous)

    $canWaitKey = $false
    if (-not $SkipContinuous) {
        try {
            $canWaitKey = (-not [Console]::IsInputRedirected)
        } catch {
            $canWaitKey = $false
        }
    }

    if (-not $canWaitKey) {
        Play-AlarmTone -Async
        return
    }

    try {
        while ([Console]::KeyAvailable) {
            [void][Console]::ReadKey($true)
        }
    } catch {
        Play-AlarmTone -Async
        return
    }

    Write-Host "  [ALARME ATIVO] Pressione QUALQUER TECLA para silenciar e continuar monitorando..." -ForegroundColor Black -BackgroundColor Yellow

    $wavPath = "C:\Windows\Media\Alarm01.wav"
    $loopPlayer = $null
    if (Test-Path $wavPath) {
        try {
            $loopPlayer = New-Object System.Media.SoundPlayer($wavPath)
            $loopPlayer.Load()
            $loopPlayer.PlayLooping()
        } catch {
            $loopPlayer = $null
        }
    }

    try {
        while ($true) {
            if ($null -eq $loopPlayer) {
                Play-AlarmTone
            }
            for ($i = 0; $i -lt 10; $i++) {
                try {
                    if ($null -ne $script:NotifyIcon) {
                        [System.Windows.Forms.Application]::DoEvents()
                    }
                } catch {}
                try {
                    if ([Console]::KeyAvailable) {
                        while ([Console]::KeyAvailable) {
                            [void][Console]::ReadKey($true)
                        }
                        Write-Host "  [OK] Alarme silenciado. Retomando monitoramento..." -ForegroundColor Cyan
                        return
                    }
                } catch {
                    return
                }
                Start-Sleep -Milliseconds 100
            }
        }
    }
    finally {
        if ($null -ne $loopPlayer) {
            try { $loopPlayer.Stop() } catch {}
            try { $loopPlayer.Dispose() } catch {}
        }
    }
}

function Show-WindowsBalloon {
    param(
        [string]$Title,
        [string]$Message
    )

    $trimmed = if ($Message.Length -gt 240) { $Message.Substring(0, 237) + "..." } else { $Message }

    # 1. Tenta Toast nativo do Windows 10/11 (aparece na Central de Notificacoes)
    try {
        [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
        [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
        $safeTitle = [System.Security.SecurityElement]::Escape($Title)
        $safeBody = [System.Security.SecurityElement]::Escape($trimmed)
        $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
        $xml.LoadXml("<toast scenario=`"alarm`"><visual><binding template=`"ToastGeneric`"><text>$safeTitle</text><text>$safeBody</text></binding></visual></toast>")
        $toast = [Windows.UI.Notifications.ToastNotification]::new($xml)
        $appId = "{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe"
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show($toast)
    } catch {
        # Continua para fallback via NotifyIcon se Toast nativo nao estiver disponivel
    }

    # 2. Fallback/complemento na bandeja do sistema com bombeamento de eventos WinForms
    try {
        if ($null -eq $script:NotifyIcon) {
            Add-Type -AssemblyName System.Windows.Forms
            Add-Type -AssemblyName System.Drawing
            $script:NotifyIcon = New-Object System.Windows.Forms.NotifyIcon
            $script:NotifyIcon.Icon = [System.Drawing.SystemIcons]::Warning
            $script:NotifyIcon.Text = "Monitor IEM Rio 2027"
            $script:NotifyIcon.Visible = $true
        }
        $script:NotifyIcon.ShowBalloonTip(15000, $Title, $trimmed, [System.Windows.Forms.ToolTipIcon]::Warning)
        [System.Windows.Forms.Application]::DoEvents()
    } catch {
        # Nao interrompe o monitor se notificacao grafica falhar
    }
}

function Send-ExternalAlerts {
    param(
        [object]$Config,
        [string]$Title,
        [string]$Body
    )

    $fullText = "**$Title**`n$Body`n$($Config.Url)"

    if (-not [string]::IsNullOrWhiteSpace($Config.DiscordWebhookUrl)) {
        try {
            $payload = @{ content = "@everyone $fullText" } | ConvertTo-Json
            Invoke-RestMethod -Uri $Config.DiscordWebhookUrl -Method Post -ContentType "application/json; charset=utf-8" -Body ([System.Text.Encoding]::UTF8.GetBytes($payload)) | Out-Null
            Write-Host "  [OK] Notificacao enviada para o Discord." -ForegroundColor DarkGreen
        } catch {
            Write-Host "  [AVISO] Falha ao enviar Discord webhook: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Config.NtfyUrl)) {
        try {
            $headers = @{
                "Title"    = $Title
                "Priority" = "5"
                "Tags"     = "rotating_light,tickets"
                "Click"    = $Config.Url
                "Actions"  = "view, Abrir Ticketmaster, $($Config.Url), clear=true"
            }
            Invoke-RestMethod -Uri $Config.NtfyUrl -Method Post -Headers $headers -Body ([System.Text.Encoding]::UTF8.GetBytes("$Body`n$($Config.Url)")) | Out-Null
            Write-Host "  [OK] Notificacao enviada para o ntfy (iPhone)." -ForegroundColor DarkGreen
        } catch {
            Write-Host "  [AVISO] Falha ao enviar ntfy: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Config.TelegramBotToken) -and -not [string]::IsNullOrWhiteSpace($Config.TelegramChatId)) {
        try {
            $tgUrl = "https://api.telegram.org/bot$($Config.TelegramBotToken)/sendMessage"
            $payload = @{
                chat_id = $Config.TelegramChatId
                text    = "$Title`n$Body`n$($Config.Url)"
            } | ConvertTo-Json
            Invoke-RestMethod -Uri $tgUrl -Method Post -ContentType "application/json; charset=utf-8" -Body ([System.Text.Encoding]::UTF8.GetBytes($payload)) | Out-Null
        } catch {
            Write-Host "  [AVISO] Falha ao enviar Telegram: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
}

function Trigger-Alert {
    param(
        [object]$Config,
        [string]$Title,
        [string[]]$Messages,
        [ref]$LastBrowserOpen,
        [switch]$SkipBrowser,
        [switch]$SkipContinuousAlarm
    )

    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $joined = $Messages -join "`n"
    $logPath = Join-Path $PSScriptRoot "alerts.log"
    Add-Content -Path $logPath -Encoding UTF8 -Value "[$timestamp] $Title`n$joined`n---"

    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host "[$timestamp] $Title" -ForegroundColor Yellow
    foreach ($msg in $Messages) {
        Write-Host "  >> $msg" -ForegroundColor Green
    }
    Write-Host "  Link: $($Config.Url)" -ForegroundColor White
    Write-Host "============================================================" -ForegroundColor Yellow

    if ($Config.CopyUrlToClipboard) {
        try {
            Set-Clipboard -Value $Config.Url
        } catch {
            # Ignora erro de clipboard em sessoes sem UI
        }
    }

    if ($Config.OpenBrowserOnAlert -and -not $SkipBrowser) {
        $cooldown = [TimeSpan]::FromMinutes([Math]::Max(1, [int]$Config.CooldownMinutes))
        if ($null -eq $LastBrowserOpen.Value -or ((Get-Date) - $LastBrowserOpen.Value) -ge $cooldown) {
            Start-Process $Config.Url
            $LastBrowserOpen.Value = Get-Date
        }
    }

    if ($Config.ShowWindowsNotification) {
        Show-WindowsBalloon -Title $Title -Message ($Messages -join " | ")
    }

    Send-ExternalAlerts -Config $Config -Title $Title -Body $joined

    if ($Config.PlaySound) {
        $useContinuous = ([bool]$Config.ContinuousAlarm) -and (-not $SkipContinuousAlarm)
        Invoke-ContinuousAlarm -SkipContinuous:(-not $useContinuous)
    }

    Write-Host ""
}

function Set-ConfigValue {
    param([object]$Config, [string]$Name, $Value)
    if ($Config.PSObject.Properties.Name -contains $Name) {
        $Config.$Name = $Value
    } else {
        $Config | Add-Member -NotePropertyName $Name -NotePropertyValue $Value
    }
}

function Get-ShortDayLabel {
    param([string]$ShowName)
    # "IEM Rio 2027 - 07/05/2027 (Sexta-Feira)" -> "Sexta-Feira 07/05"
    $label = $ShowName
    $m = [regex]::Match($ShowName, "\(([^)]+)\)")
    if ($m.Success) { $label = $m.Groups[1].Value }
    $d = [regex]::Match($ShowName, "(\d{2}/\d{2})/\d{4}")
    if ($d.Success) { $label = "$label $($d.Groups[1].Value)" }
    return $label
}

function Read-YesNo {
    param([string]$Question, [bool]$Default)
    $hint = if ($Default) { "S/n" } else { "s/N" }
    while ($true) {
        $answer = Read-Host "$Question [$hint]"
        if ([string]::IsNullOrWhiteSpace($answer)) { return $Default }
        $first = $answer.Trim().Substring(0, 1).ToLowerInvariant()
        if ($first -eq "s" -or $first -eq "y") { return $true }
        if ($first -eq "n") { return $false }
        Write-Host "  Resposta invalida. Digite S (sim) ou N (nao)." -ForegroundColor Red
    }
}

function Read-MultiChoice {
    param(
        [string]$Title,
        [object[]]$Options,   # objetos com Name e Hint
        [object[]]$Current    # selecao atual (vazio = todos)
    )

    $Current = @($Current | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") })
    $currentLabel = if ($Current.Count -eq 0) { "Todos" } else { $Current -join ", " }

    Write-Host ""
    Write-Host $Title -ForegroundColor Yellow
    Write-Host "   [0] Todos"
    for ($i = 0; $i -lt $Options.Count; $i++) {
        $selected = ($Current.Count -gt 0) -and (Test-PatternMatch -Value $Options[$i].Name -Patterns $Current)
        $mark = if ($selected) { "x" } else { " " }
        $hint = if ($Options[$i].Hint) { "  ($($Options[$i].Hint))" } else { "" }
        Write-Host ("   [{0}] [{1}] {2}{3}" -f ($i + 1), $mark, $Options[$i].Name, $hint)
    }

    while ($true) {
        $answer = Read-Host "  Numeros separados por virgula, ex.: 1,3 (Enter = manter: $currentLabel)"
        if ([string]::IsNullOrWhiteSpace($answer)) { return , $Current }
        $answer = $answer.Trim()
        if ($answer -eq "0" -or $answer -match "^(?i)(t|todos)$") { return , @() }

        $picked = New-Object System.Collections.Generic.List[string]
        $valid = $true
        foreach ($token in ($answer -split "[,;\s]+" | Where-Object { $_ })) {
            $from = 0; $to = 0
            if ($token -match "^(\d+)-(\d+)$") {
                $from = [int]$Matches[1]; $to = [int]$Matches[2]
            } elseif ($token -match "^\d+$") {
                $from = [int]$token; $to = $from
            } else {
                $valid = $false; break
            }
            if ($from -lt 1 -or $to -gt $Options.Count -or $from -gt $to) { $valid = $false; break }
            for ($n = $from; $n -le $to; $n++) {
                $name = $Options[$n - 1].Name
                if (-not $picked.Contains($name)) { $picked.Add($name) }
            }
        }

        if ($valid -and $picked.Count -gt 0) { return , $picked.ToArray() }
        Write-Host "  Opcao invalida. Use numeros de 1 a $($Options.Count), 0 para todos ou Enter para manter." -ForegroundColor Red
    }
}

function Test-InteractiveConsole {
    try {
        if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { return $false }
        $null = [Console]::KeyAvailable
        $null = [Console]::WindowWidth
        return $true
    } catch {
        return $false
    }
}

function Read-MenuKey {
    return [Console]::ReadKey($true)
}

function Write-MenuLine {
    param(
        [int]$Row,
        [string]$Text,
        [switch]$Highlight,
        [string]$Color = "Gray"
    )
    $width = [Math]::Max(20, [Console]::WindowWidth - 1)
    if ($Text.Length -gt $width) { $Text = $Text.Substring(0, $width - 3) + "..." }
    [Console]::SetCursorPosition(0, $Row)
    if ($Highlight) {
        Write-Host $Text.PadRight($width) -NoNewline -ForegroundColor Black -BackgroundColor Cyan
    } else {
        Write-Host $Text.PadRight($width) -NoNewline -ForegroundColor $Color
    }
}

function Select-Checklist {
    param(
        [string]$Title,
        [object[]]$Options,   # objetos com Name e Hint
        [object[]]$Current    # selecao atual (vazio = todos)
    )

    $Current = @($Current | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") })
    $count = $Options.Count
    $checked = New-Object bool[] $count
    for ($i = 0; $i -lt $count; $i++) {
        $checked[$i] = ($Current.Count -eq 0) -or (Test-PatternMatch -Value $Options[$i].Name -Patterns $Current)
    }

    # Linhas: 0 = Todos | 1..count = opcoes | count+1 = PRONTO | count+2 = mensagem
    $rowPronto = $count + 1
    $totalRows = $count + 3
    if ($totalRows + 3 -gt [Console]::WindowHeight) {
        throw "Janela pequena demais para o menu com setas."
    }

    Write-Host ""
    Write-Host $Title -ForegroundColor Yellow
    Write-Host "  Setas = mover | Enter ou Espaco = marcar/desmarcar | Enter em PRONTO = confirmar | Esc = manter anterior" -ForegroundColor DarkGray
    for ($i = 0; $i -lt $totalRows; $i++) { Write-Host "" }
    $top = [Console]::CursorTop - $totalRows

    $pos = 0
    $message = ""
    $confirmed = $false
    $keepPrevious = $false
    $cursorWasVisible = $true
    try { $cursorWasVisible = [Console]::CursorVisible } catch {}

    try {
        try { [Console]::CursorVisible = $false } catch {}
        while (-not $confirmed) {
            $allChecked = -not ($checked -contains $false)
            $mark = if ($allChecked) { "x" } else { " " }
            $prefix = if ($pos -eq 0) { " > " } else { "   " }
            Write-MenuLine -Row $top -Text "$prefix[$mark] Todos" -Highlight:($pos -eq 0) -Color "White"

            for ($i = 0; $i -lt $count; $i++) {
                $row = $i + 1
                $mark = if ($checked[$i]) { "x" } else { " " }
                $prefix = if ($pos -eq $row) { " > " } else { "   " }
                $hint = if ($Options[$i].Hint) { "  ($($Options[$i].Hint))" } else { "" }
                $color = if ($checked[$i]) { "Green" } else { "Gray" }
                Write-MenuLine -Row ($top + $row) -Text "$prefix[$mark] $($Options[$i].Name)$hint" -Highlight:($pos -eq $row) -Color $color
            }

            $prefix = if ($pos -eq $rowPronto) { " > " } else { "   " }
            Write-MenuLine -Row ($top + $rowPronto) -Text "$prefix    [ PRONTO ]" -Highlight:($pos -eq $rowPronto) -Color "Cyan"
            Write-MenuLine -Row ($top + $rowPronto + 1) -Text "  $message" -Color "Red"

            $key = Read-MenuKey
            $message = ""
            switch ($key.Key) {
                "UpArrow"   { $pos = ($pos - 1 + $count + 2) % ($count + 2) }
                "DownArrow" { $pos = ($pos + 1) % ($count + 2) }
                "Home"      { $pos = 0 }
                "End"       { $pos = $rowPronto }
                "Escape"    { $keepPrevious = $true; $confirmed = $true }
                { $_ -eq "Enter" -or $_ -eq "Spacebar" } {
                    if ($pos -eq $rowPronto) {
                        if ($checked -contains $true) {
                            $confirmed = $true
                        } else {
                            $message = "Marque pelo menos uma opcao (ou Todos) antes de confirmar."
                        }
                    } elseif ($pos -eq 0) {
                        # Se falta marcar algum, marca todos; se todos ja estao marcados, desmarca todos
                        $newValue = ($checked -contains $false)
                        for ($i = 0; $i -lt $count; $i++) { $checked[$i] = $newValue }
                    } else {
                        $checked[$pos - 1] = -not $checked[$pos - 1]
                    }
                }
            }
        }
    }
    finally {
        try { [Console]::CursorVisible = $cursorWasVisible } catch {}
        try { [Console]::SetCursorPosition(0, $top + $totalRows) } catch {}
    }

    if ($keepPrevious) {
        $label = if ($Current.Count -eq 0) { "Todos" } else { $Current -join ", " }
        Write-Host "  -> Mantido: $label" -ForegroundColor DarkCyan
        return , $Current
    }

    if (-not ($checked -contains $false)) {
        Write-Host "  -> Selecionado: Todos" -ForegroundColor DarkCyan
        return , @()
    }

    $result = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $count; $i++) {
        if ($checked[$i]) { $result.Add($Options[$i].Name) }
    }
    Write-Host "  -> Selecionado: $($result -join ', ')" -ForegroundColor DarkCyan
    return , $result.ToArray()
}

function Select-YesNo {
    param([string]$Question, [bool]$Default)

    Write-Host ""
    Write-Host $Question -ForegroundColor Yellow
    Write-Host "  Setas = trocar | Enter = confirmar | S ou N tambem funcionam" -ForegroundColor DarkGray
    Write-Host ""
    $row = [Console]::CursorTop - 1

    $choice = $Default
    $cursorWasVisible = $true
    try { $cursorWasVisible = [Console]::CursorVisible } catch {}

    try {
        try { [Console]::CursorVisible = $false } catch {}
        while ($true) {
            $width = [Math]::Max(20, [Console]::WindowWidth - 1)
            [Console]::SetCursorPosition(0, $row)
            Write-Host "".PadRight($width) -NoNewline
            [Console]::SetCursorPosition(0, $row)
            Write-Host "     " -NoNewline
            if ($choice) { Write-Host "[ Sim ]" -NoNewline -ForegroundColor Black -BackgroundColor Cyan } else { Write-Host "  Sim  " -NoNewline }
            Write-Host "     " -NoNewline
            if (-not $choice) { Write-Host "[ Nao ]" -NoNewline -ForegroundColor Black -BackgroundColor Cyan } else { Write-Host "  Nao  " -NoNewline }

            $key = Read-MenuKey
            if ($key.Key -in @("LeftArrow", "RightArrow", "UpArrow", "DownArrow", "Tab")) { $choice = -not $choice; continue }
            if ($key.Key -eq "S" -or $key.Key -eq "Y") { $choice = $true; break }
            if ($key.Key -eq "N") { $choice = $false; break }
            if ($key.Key -eq "Escape") { $choice = $Default; break }
            if ($key.Key -eq "Enter") { break }
        }
    }
    finally {
        try { [Console]::CursorVisible = $cursorWasVisible } catch {}
        try { [Console]::SetCursorPosition(0, $row + 1) } catch {}
    }

    $label = if ($choice) { "Sim" } else { "Nao" }
    Write-Host "  -> $label" -ForegroundColor DarkCyan
    return $choice
}

function Get-YesNo {
    param([string]$Question, [bool]$Default)
    if ($script:UseArrowMenu) {
        try { return (Select-YesNo -Question $Question -Default $Default) }
        catch { $script:UseArrowMenu = $false; Write-Host "  (Menu com setas indisponivel: $($_.Exception.Message) Usando digitacao.)" -ForegroundColor DarkGray }
    }
    return (Read-YesNo -Question $Question -Default $Default)
}

function Get-MultiChoice {
    param([string]$Title, [object[]]$Options, [object[]]$Current)
    if ($script:UseArrowMenu) {
        try { return , (Select-Checklist -Title $Title -Options $Options -Current $Current) }
        catch { $script:UseArrowMenu = $false; Write-Host "  (Menu com setas indisponivel: $($_.Exception.Message) Usando digitacao.)" -ForegroundColor DarkGray }
    }
    return , (Read-MultiChoice -Title $Title -Options $Options -Current $Current)
}

function Invoke-StartupMenu {
    param(
        [object]$Config,
        [string]$SelectionPath
    )

    $selectionKeys = @("WatchCombos", "WatchDays", "WatchSectors", "WatchRates", "AlertOnInitialMatch")

    # A ultima selecao feita no menu vira o padrao (Enter = manter)
    if (Test-Path $SelectionPath) {
        try {
            $last = Get-Content -Path $SelectionPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($k in $selectionKeys) {
                if ($last.PSObject.Properties.Name -contains $k) {
                    Set-ConfigValue -Config $Config -Name $k -Value $last.$k
                }
            }
        } catch {
            Write-Host "Nao foi possivel ler a ultima selecao ($SelectionPath). Usando o arquivo de configuracao." -ForegroundColor Yellow
        }
    }

    Write-Host "=================== O QUE VOCE QUER MONITORAR? ===================" -ForegroundColor Cyan
    Write-Host "Consultando a pagina para listar dias, setores e tipos de ingresso..."

    $bootstrap = $null
    try {
        $page = Get-EventPage -Url $Config.Url
        $bootstrap = Extract-BootstrapData -Html $page.Html
    } catch {
        Write-Host "  Falha ao consultar a pagina: $($_.Exception.Message)" -ForegroundColor Red
    }
    if ($null -eq $bootstrap -or $null -eq $bootstrap.model -or $null -eq $bootstrap.model.data) {
        Write-Host "Nao foi possivel ler as opcoes da pagina agora. O monitor vai usar a selecao salva." -ForegroundColor Yellow
        Write-Host ""
        return
    }

    $allFilter = [PSCustomObject]@{ WatchDays = @(); WatchSectors = @(); WatchRates = @() }
    $snapshot = Get-EventSnapshot -Bootstrap $bootstrap -Config $allFilter
    $items = @($snapshot.Items.Values)

    Write-Host ""
    Write-Host "Situacao atual da pagina:" -ForegroundColor White
    Show-StatusTable -Snapshot $snapshot -Plain

    # Opcoes na ordem em que aparecem na pagina
    $dayOptions = New-Object System.Collections.Generic.List[object]
    $sectorOptions = New-Object System.Collections.Generic.List[object]
    $rateOptions = New-Object System.Collections.Generic.List[object]
    $seenDays = @{}; $seenSectors = @{}; $seenRates = @{}
    foreach ($show in @($bootstrap.model.data.shows | Where-Object { $null -ne $_ })) {
        if (-not $seenDays.ContainsKey("$($show.name)")) {
            $seenDays["$($show.name)"] = $true
            $openSectors = @($items | Where-Object { $_.ShowName -eq $show.name -and $_.Available } | Select-Object -ExpandProperty SectorName -Unique)
            $hint = if ($openSectors.Count -gt 0) { "disponivel: $($openSectors -join ', ')" } else { "esgotado" }
            $dayOptions.Add([PSCustomObject]@{ Name = "$($show.name)"; Hint = $hint })
        }
        foreach ($sector in @($show.sectors | Where-Object { $null -ne $_ })) {
            if (-not $seenSectors.ContainsKey("$($sector.name)")) {
                $seenSectors["$($sector.name)"] = $true
                $openDays = @($items | Where-Object { $_.SectorName -eq $sector.name -and $_.Available } | Select-Object -ExpandProperty ShowName -Unique | ForEach-Object { Get-ShortDayLabel $_ })
                $hint = if ($openDays.Count -gt 0) { "disponivel: $($openDays -join ', ')" } else { "esgotado em todos os dias" }
                $sectorOptions.Add([PSCustomObject]@{ Name = "$($sector.name)"; Hint = $hint })
            }
            foreach ($rate in @($sector.rates | Where-Object { $null -ne $_ })) {
                if (-not $seenRates.ContainsKey("$($rate.name)")) {
                    $seenRates["$($rate.name)"] = $true
                    $rateOptions.Add([PSCustomObject]@{ Name = "$($rate.name)"; Hint = "" })
                }
            }
        }
    }

    $openCombos = @($snapshot.Combos.Values | Where-Object { $_.Available })
    $comboNote = if ($snapshot.Combos.Count -eq 0) { " (nenhum combo na pagina agora; avisa se aparecer)" } else { " ($($openCombos.Count) de $($snapshot.Combos.Count) disponivel(is) agora)" }
    $comboDefault = if ($null -ne $Config.WatchCombos) { [bool]$Config.WatchCombos } else { $true }

    $script:UseArrowMenu = Test-InteractiveConsole
    Write-Host ""
    if ($script:UseArrowMenu) {
        Write-Host "Use as SETAS para navegar e ENTER para marcar. A ultima escolha ja vem marcada." -ForegroundColor DarkCyan
    } else {
        Write-Host "Responda as perguntas abaixo. Enter mantem a opcao entre colchetes/ultima escolha." -ForegroundColor DarkCyan
    }
    $watchCombos = Get-YesNo -Question "Monitorar Combos / Passes?$comboNote" -Default $comboDefault
    $days = Get-MultiChoice -Title "Quais DIAS voce quer monitorar?" -Options $dayOptions.ToArray() -Current @($Config.WatchDays)
    $sectors = Get-MultiChoice -Title "Quais SETORES voce quer monitorar?" -Options $sectorOptions.ToArray() -Current @($Config.WatchSectors)
    $rates = Get-MultiChoice -Title "Quais TIPOS de ingresso?" -Options $rateOptions.ToArray() -Current @($Config.WatchRates)
    $initial = Get-YesNo -Question "Se algum ingresso escolhido JA estiver disponivel agora, avisar imediatamente?" -Default ([bool]$Config.AlertOnInitialMatch)

    Set-ConfigValue -Config $Config -Name "WatchCombos" -Value $watchCombos
    Set-ConfigValue -Config $Config -Name "WatchDays" -Value $days
    Set-ConfigValue -Config $Config -Name "WatchSectors" -Value $sectors
    Set-ConfigValue -Config $Config -Name "WatchRates" -Value $rates
    Set-ConfigValue -Config $Config -Name "AlertOnInitialMatch" -Value $initial

    try {
        $toSave = [ordered]@{
            WatchCombos         = $watchCombos
            WatchDays           = @($days)
            WatchSectors        = @($sectors)
            WatchRates          = @($rates)
            AlertOnInitialMatch = $initial
        }
        $json = $toSave | ConvertTo-Json
        [System.IO.File]::WriteAllText($SelectionPath, $json, (New-Object System.Text.UTF8Encoding $false))
    } catch {
        Write-Host "  [AVISO] Nao foi possivel salvar a selecao: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    Write-Host ""
    Write-Host "Selecao salva. Na proxima vez, basta apertar Enter para repetir." -ForegroundColor Green
    Write-Host "==================================================================" -ForegroundColor Cyan
    Write-Host ""
}

$resolvedConfigPath = $ConfigPath
if (-not $PSBoundParameters.ContainsKey("ConfigPath")) {
    $localConfig = Join-Path $PSScriptRoot "config.local.json"
    if (Test-Path $localConfig) {
        $resolvedConfigPath = $localConfig
    }
}

$config = Load-Config -Path $resolvedConfigPath
if ($IntervalSeconds -gt 0) {
    $config.IntervalSeconds = $IntervalSeconds
}
$interval = [Math]::Max(5, [int]$config.IntervalSeconds)

Write-Host "Monitor Ticketmaster - IEM Rio 2027" -ForegroundColor Cyan
Write-Host ""

# Menu de selecao a cada inicio (pulado com -NoMenu, -Once ou quando nao ha teclado, ex.: agendador de tarefas)
$isInteractive = $false
try { $isInteractive = -not [Console]::IsInputRedirected } catch { $isInteractive = $false }
if (-not $NoMenu -and -not $Once -and $isInteractive) {
    Invoke-StartupMenu -Config $config -SelectionPath (Join-Path $PSScriptRoot "ultima-selecao.json")
}

$watchCombos =if ($null -ne $config.WatchCombos) { [bool]$config.WatchCombos } else { $true }
$daysLabel = if ($config.WatchDays.Count -gt 0) { $config.WatchDays -join ', ' } else { "Todos" }
$sectorsLabel = if ($config.WatchSectors.Count -gt 0) { $config.WatchSectors -join ', ' } else { "Todos" }
$ratesLabel = if ($config.WatchRates.Count -gt 0) { $config.WatchRates -join ', ' } else { "Todos" }
$ntfyStatus = if ([string]::IsNullOrWhiteSpace($config.NtfyUrl)) { "nao configurado" } else { "ativo" }
$discordStatus = if ([string]::IsNullOrWhiteSpace($config.DiscordWebhookUrl)) { "nao configurado" } else { "ativo" }

Write-Host "Config: $(Split-Path -Leaf $resolvedConfigPath)"
Write-Host "URL: $($config.Url)"
Write-Host "Intervalo: ${interval}s | Alarme continuo: $($config.ContinuousAlarm) | Pressione Ctrl+C para encerrar."
Write-Host "Prioridades -> Combos: $watchCombos | Dias: $daysLabel | Setor: $sectorsLabel | Tipos: $ratesLabel" -ForegroundColor Yellow
Write-Host "Celular/Discord -> ntfy: $ntfyStatus | Discord: $discordStatus" -ForegroundColor DarkCyan
Write-Host ""

$previousSnapshot = $null
$lastBrowserOpen = $null
$consecutiveAnomalies = 0
$consecutiveErrors = 0

try {
    while ($true) {
        $now = Get-Date -Format "HH:mm:ss"
        try {
            $page = Get-EventPage -Url $config.Url
            $consecutiveErrors = 0
            $bootstrap = $null
            try {
                $bootstrap = Extract-BootstrapData -Html $page.Html
            } catch {
                $bootstrap = $null
            }

            if ($null -eq $bootstrap -or $null -eq $bootstrap.model -or $null -eq $bootstrap.model.data) {
                $consecutiveAnomalies++
                $isQueue = ("$($page.FinalUri)" -match "queue") -or ("$($page.Html)" -match "queue-it\.net/.*\?c=")
                if ($isQueue) {
                    $reason = "Fila virtual ativa na Ticketmaster (URL final: $($page.FinalUri)). Provavel abertura de vendas."
                } else {
                    $reason = "Pagina sem os dados do evento (HTTP $($page.StatusCode), URL final: $($page.FinalUri)). Pode ser verificacao anti-bot temporaria ou mudanca na pagina."
                }
                Write-Host "[$now] [ATENCAO] $reason" -ForegroundColor Magenta
                # Fila: alerta na hora. Outras anomalias: so a partir da 2a seguida (evita alarme por resposta isolada) e depois a cada 20.
                $shouldAlert = if ($isQueue) { $consecutiveAnomalies -eq 1 -or ($consecutiveAnomalies % 20 -eq 0) } else { $consecutiveAnomalies -eq 2 -or ($consecutiveAnomalies -gt 2 -and $consecutiveAnomalies % 20 -eq 0) }
                if ($shouldAlert) {
                    Trigger-Alert -Config $config -Title "Alteracao/Fila detectada na Ticketmaster" -Messages @($reason) -LastBrowserOpen ([ref]$lastBrowserOpen) -SkipBrowser:$NoBrowser -SkipContinuousAlarm:($NoAlarm -or $Once)
                }
            }
            else {
                $consecutiveAnomalies = 0
                $currentSnapshot = Get-EventSnapshot -Bootstrap $bootstrap -Config $config
                $alerts = Compare-Snapshots -Previous $previousSnapshot -Current $currentSnapshot -Config $config

                if ($null -eq $previousSnapshot) {
                    Write-Host "[$now] Estado inicial carregado (status=$($currentSnapshot.SalesStatus), onSale=$($currentSnapshot.OnSale)):" -ForegroundColor White
                    Show-StatusTable -Snapshot $currentSnapshot
                    Write-Host ""
                }
                else {
                    # Conta por lugar (dia + setor): um setor conta como disponivel se qualquer tipo monitorado nele estiver a venda
                    $places = @($currentSnapshot.WatchedItems.Values | Group-Object { "$($_.ShowId)|$($_.SectorId)" })
                    $openPlaces = @($places | Where-Object { @($_.Group | Where-Object { $_.Available }).Count -gt 0 })
                    $openLabels = @($openPlaces | ForEach-Object { "$(Get-ShortDayLabel $_.Group[0].ShowName) - $($_.Group[0].SectorName)" })
                    $openText = if ($openLabels.Count -gt 0) { " ($($openLabels -join '; '))" } else { "" }
                    Write-Host "[$now] Verificado OK | Setores monitorados com ingresso: $($openPlaces.Count)/$($places.Count)$openText | Combos: $($currentSnapshot.Combos.Count)" -ForegroundColor Gray
                }

                if ($alerts.Count -gt 0) {
                    Trigger-Alert -Config $config -Title "Ingressos IEM Rio 2027 Liberados!" -Messages $alerts -LastBrowserOpen ([ref]$lastBrowserOpen) -SkipBrowser:$NoBrowser -SkipContinuousAlarm:($NoAlarm -or $Once)
                    Show-StatusTable -Snapshot $currentSnapshot
                    Write-Host ""
                }

                $previousSnapshot = $currentSnapshot
            }
        }
        catch {
            $consecutiveErrors++
            Write-Host "[$now] [ERRO] Falha ao consultar pagina ($consecutiveErrors seguida(s)): $($_.Exception.Message)" -ForegroundColor Red
            # Avisa (sem abrir navegador nem alarme continuo) quando o monitor fica "cego" por varias tentativas seguidas
            if ($consecutiveErrors -eq 6 -or ($consecutiveErrors -gt 6 -and $consecutiveErrors % 40 -eq 0)) {
                try {
                    Trigger-Alert -Config $config -Title "Monitor sem acesso a Ticketmaster" -Messages @("$consecutiveErrors falhas seguidas ao consultar a pagina. Ultimo erro: $($_.Exception.Message). Verifique sua internet ou abra o link manualmente.") -LastBrowserOpen ([ref]$lastBrowserOpen) -SkipBrowser -SkipContinuousAlarm
                } catch {
                    Write-Host "[$now] [ERRO] Falha ao enviar aviso: $($_.Exception.Message)" -ForegroundColor Red
                }
            }
        }

        if ($Once) { break }
        Start-Sleep -Seconds $interval
    }
}
finally {
    if ($null -ne $script:NotifyIcon) {
        $script:NotifyIcon.Visible = $false
        $script:NotifyIcon.Dispose()
    }
}
