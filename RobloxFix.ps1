#Requires -Version 5.1
<#
.SYNOPSIS
    roblox-fix-image — проверка IPv4 для tr.rbxcdn.com, обновление hosts и запуск Roblox.

.DESCRIPTION
    1) Узнаёт актуальный IPv4 домена tr.rbxcdn.com через 9.9.9.9 (Resolve-DnsName),
       при неудаче — через DNS-over-HTTPS (Quad9 / Cloudflare / Google).
    2) Сверяет результат с записью в C:\Windows\System32\drivers\etc\hosts.
    3) Если IP отличается или записи нет — обновляет hosts (с резервной копией)
       и сбрасывает DNS-кэш (ipconfig /flushdns).
    4) Запускает Roblox (Microsoft Store / RobloxPlayerBeta.exe / протокол roblox://).

.PARAMETER Domain
    Домен для проверки. По умолчанию tr.rbxcdn.com.

.PARAMETER DnsServer
    DNS-сервер для первичного запроса. По умолчанию 9.9.9.9 (Quad9).

.PARAMETER NoLaunch
    Не запускать Roblox после проверки/обновления.

.PARAMETER Force
    Обновить hosts даже если IP совпадает.

.EXAMPLE
    .\RobloxFix.ps1
    Проверить, обновить при необходимости и запустить Roblox.

.EXAMPLE
    .\RobloxFix.ps1 -NoLaunch
    Только проверить и обновить hosts, без запуска Roblox.
#>
[CmdletBinding()]
param(
    [string]$Domain    = 'tr.rbxcdn.com',
    [string]$DnsServer = '9.9.9.9',
    [switch]$NoLaunch,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

# ─────────────────────────────────────────────────────────────
# 0. Права администратора (для записи в hosts)
# ─────────────────────────────────────────────────────────────
function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-Admin)) {
    Write-Host '[i] Нужны права администратора — перезапускаю с повышением...' -ForegroundColor Yellow
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    if ($Domain -ne 'tr.rbxcdn.com') { $argList += @('-Domain', $Domain) }
    if ($DnsServer -ne '9.9.9.9')    { $argList += @('-DnsServer', $DnsServer) }
    if ($NoLaunch) { $argList += '-NoLaunch' }
    if ($Force)    { $argList += '-Force' }
    Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Verb RunAs
    exit 0
}

# ─────────────────────────────────────────────────────────────
# Утилиты вывода
# ─────────────────────────────────────────────────────────────
function Write-Title {
    Write-Host ''
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host '   roblox-fix-image' -ForegroundColor Cyan
    Write-Host '   Проверка IPv4: ' -NoNewline -ForegroundColor Cyan
    Write-Host $Domain -ForegroundColor White
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host ''
}

function Write-Step { param([int]$Num, [int]$Total, [string]$Text)
    Write-Host "[$Num/$Total] $Text" -ForegroundColor White }
function Write-Ok   { param([string]$Text) Write-Host "  [OK]  $Text" -ForegroundColor Green }
function Write-Info { param([string]$Text) Write-Host "  [i]   $Text" -ForegroundColor Gray }
function Write-Warn { param([string]$Text) Write-Host "  [!]   $Text" -ForegroundColor Yellow }
function Write-Err  { param([string]$Text) Write-Host "  [X]   $Text" -ForegroundColor Red }

# ─────────────────────────────────────────────────────────────
# Получение актуального IPv4: 9.9.9.9 -> DoH
# ─────────────────────────────────────────────────────────────
function Get-Ipv4ByServer {
    param([string]$Server)
    $records = Resolve-DnsName -Name $Domain -Type A -Server $Server -DnsOnly -ErrorAction Stop |
        Where-Object { $_.Type -eq 'A' -and $_.IPAddress -match '^\d{1,3}(\.\d{1,3}){3}$' } |
        Select-Object -ExpandProperty IPAddress -Unique
    return @($records)
}

function Get-Ipv4ByDoh {
    param([string]$Url)
    $r = Invoke-RestMethod -Uri $Url -Headers @{ Accept = 'application/dns-json' } -TimeoutSec 10 -ErrorAction Stop
    return @($r.Answer | ForEach-Object { $_.data } |
        Where-Object { $_ -match '^\d{1,3}(\.\d{1,3}){3}$' } |
        Select-Object -Unique)
}

function Get-ActualIpv4 {
    $errors = @()

    # 1) Классический DNS-запрос к 9.9.9.9
    try {
        $ips = @(Get-Ipv4ByServer -Server $DnsServer)
        if ($ips.Count -gt 0) { return @{ Ips = $ips; Source = "DNS $DnsServer" } }
        $errors += "$DnsServer — пустой ответ"
    } catch { $errors += "$DnsServer — $($_.Exception.Message)" }

    # 2) DNS-over-HTTPS (если UDP/53 недоступен или перехвачен)
    $doh = @(
        @{ Name = 'Quad9 DoH';      Url = "https://dns.quad9.net/dns-query?name=$Domain&type=A" },
        @{ Name = 'Cloudflare DoH'; Url = "https://cloudflare-dns.com/dns-query?name=$Domain&type=A" },
        @{ Name = 'Google DoH';     Url = "https://dns.google/resolve?name=$Domain&type=A" }
    )
    foreach ($d in $doh) {
        try {
            $ips = @(Get-Ipv4ByDoh -Url $d.Url)
            if ($ips.Count -gt 0) { return @{ Ips = $ips; Source = $d.Name } }
            $errors += "$($d.Name) — пустой ответ"
        } catch { $errors += "$($d.Name) — $($_.Exception.Message)" }
    }

    throw "Не удалось получить IPv4 для $Domain. Попытки: $($errors -join '; ')"
}

# ─────────────────────────────────────────────────────────────
# Работа с hosts
# ─────────────────────────────────────────────────────────────
$HostsPath = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'

function Get-HostsEntries {
    param([string[]]$Lines, [string]$Name)
    $found = @()
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $raw = $Lines[$i]
        $trimmed = $raw.Trim()
        if ($trimmed -eq '' -or $trimmed.StartsWith('#')) { continue }
        $code = ($raw -split '#', 2)[0].Trim()
        if ($code -eq '') { continue }
        $parts = @($code -split '\s+' | Where-Object { $_ -ne '' })
        if ($parts.Count -ge 2) {
            $names = @($parts[1..($parts.Count - 1)])
            if ($names -contains $Name) {
                $found += [pscustomobject]@{ Index = $i; Ip = $parts[0]; Names = $names }
            }
        }
    }
    return $found
}

function Update-Hosts {
    param([string[]]$Lines, $Entries, [string]$NewIp, [string]$Name)

    # Резервная копия
    $stamp  = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = "$HostsPath.bak-$stamp"
    Copy-Item -LiteralPath $HostsPath -Destination $backup -Force
    Write-Info "Резервная копия: $backup"

    $newLines = [System.Collections.Generic.List[string]]::new()
    foreach ($l in $Lines) { $newLines.Add($l) }

    if ($Entries.Count -gt 0) {
        # Заменяем первую запись (сохраняя остальные имена из строки), дубликаты удаляем
        $first  = $Entries[0]
        $others = @($first.Names | Where-Object { $_ -ne $Name })
        $line   = "$NewIp`t$Name"
        if ($others.Count -gt 0) { $line += ' ' + ($others -join ' ') }
        $newLines[$first.Index] = $line
        for ($k = $Entries.Count - 1; $k -ge 1; $k--) {
            $newLines.RemoveAt($Entries[$k].Index)
        }
    } else {
        $newLines.Add("$NewIp`t$Name")
    }

    $item = Get-Item -LiteralPath $HostsPath -ErrorAction SilentlyContinue
    if ($item -and $item.IsReadOnly) { $item.IsReadOnly = $false }

    [System.IO.File]::WriteAllLines($HostsPath, $newLines)
    return $backup
}

function Clear-DnsCache {
    & ipconfig /flushdns | Out-Null
    Clear-DnsClientCache -ErrorAction SilentlyContinue
}

# ─────────────────────────────────────────────────────────────
# Запуск Roblox
# ─────────────────────────────────────────────────────────────
function Start-Roblox {
    $tried = @()

    # Способ 1: Microsoft Store (Appx)
    try {
        $pkg = Get-AppxPackage -Name '*Roblox*' -ErrorAction Stop | Select-Object -First 1
        if ($pkg) {
            Start-Process -FilePath "shell:AppsFolder\$($pkg.PackageFamilyName)!App"
            return "Microsoft Store: $($pkg.Name)"
        }
        $tried += 'Appx: пакет не найден'
    } catch { $tried += "Appx: $($_.Exception.Message)" }

    # Способ 2: классический клиент
    try {
        $exe = Get-ChildItem -Path "$env:LOCALAPPDATA\Roblox\Versions\*\RobloxPlayerBeta.exe" -ErrorAction Stop |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($exe) {
            Start-Process -FilePath $exe.FullName
            return "RobloxPlayerBeta.exe ($($exe.FullName))"
        }
        $tried += 'Player: exe не найден'
    } catch { $tried += "Player: $($_.Exception.Message)" }

    # Способ 3: протокол roblox://
    try {
        Start-Process -FilePath 'roblox://'
        return 'протокол roblox://'
    } catch { $tried += "roblox:// — $($_.Exception.Message)" }

    throw "Не удалось запустить Roblox. $($tried -join '; ')"
}

# ═════════════════════════════════════════════════════════════
# Основной сценарий
# ═════════════════════════════════════════════════════════════
Write-Title

# [1/4] Актуальный IPv4
Write-Step 1 4 "Запрашиваю IPv4 для $Domain через $DnsServer / DoH..."
try {
    $actual = Get-ActualIpv4
} catch {
    Write-Err $_.Exception.Message
    Write-Err 'Проверьте интернет и попробуйте ещё раз.'
    exit 1
}
$actualIps = @($actual.Ips)
$newIp = $actualIps[0]
Write-Ok "Актуальный IPv4: $($actualIps -join ', ')  (источник: $($actual.Source))"

# [2/4] Чтение hosts
Write-Step 2 4 "Читаю $HostsPath ..."
if (-not (Test-Path -LiteralPath $HostsPath)) {
    Write-Err "Файл hosts не найден: $HostsPath"
    exit 1
}
try {
    $lines = [System.IO.File]::ReadAllLines($HostsPath)
} catch {
    Write-Err "Не удалось прочитать hosts: $($_.Exception.Message)"
    exit 1
}
$entries = @(Get-HostsEntries -Lines $lines -Name $Domain)
if ($entries.Count -eq 0) {
    Write-Warn "Записи для $Domain в hosts нет"
} else {
    foreach ($e in $entries) { Write-Info "Найдено в hosts: $($e.Ip)  $Domain" }
}

# [3/4] Сравнение и обновление
Write-Step 3 4 'Сверяю с hosts...'
$hostsIp     = if ($entries.Count -gt 0) { $entries[0].Ip } else { $null }
$needsUpdate = $Force -or ($null -eq $hostsIp) -or (-not ($actualIps -contains $hostsIp))

if (-not $needsUpdate) {
    Write-Ok "IP в hosts ($hostsIp) совпадает с актуальным — обновление не требуется"
} else {
    if ($Force -and $hostsIp -eq $newIp) { Write-Info 'Режим -Force: перезаписываю запись' }
    elseif ($null -eq $hostsIp)          { Write-Info "Добавляю запись: $newIp  $Domain" }
    else                                 { Write-Info "Заменяю $hostsIp -> $newIp" }

    try {
        $null = Update-Hosts -Lines $lines -Entries $entries -NewIp $newIp -Name $Domain
        Write-Ok 'hosts обновлён'
    } catch {
        Write-Err "Не удалось обновить hosts: $($_.Exception.Message)"
        exit 1
    }

    Write-Info 'Сбрасываю DNS-кэш...'
    Clear-DnsCache
    Write-Ok 'DNS-кэш сброшен (ipconfig /flushdns)'

    # Проверка: системный резолвер теперь должен отдавать новый IP
    try {
        $check = @(Resolve-DnsName -Name $Domain -Type A -ErrorAction Stop |
            Where-Object { $_.Type -eq 'A' } |
            Select-Object -ExpandProperty IPAddress -Unique)
        if ($check -contains $newIp) { Write-Ok "Проверка: $Domain -> $($check -join ', ')" }
        else { Write-Warn "Проверка: резолвер вернул $($check -join ', ') (ожидался $newIp)" }
    } catch { Write-Warn "Проверка резолвера: $($_.Exception.Message)" }
}

# [4/4] Запуск Roblox
$launchInfo = $null
if ($NoLaunch) {
    Write-Info 'Пропускаю запуск Roblox (-NoLaunch)'
} else {
    Write-Step 4 4 'Запускаю Roblox...'
    Start-Sleep -Seconds 1
    try {
        $launchInfo = Start-Roblox
        Write-Ok "Roblox запущен: $launchInfo"
    } catch {
        Write-Err $_.Exception.Message
        Write-Info 'Запустите Roblox вручную: ярлык на рабочем столе или меню «Пуск».'
    }
}

# Итог
Write-Host ''
Write-Host '------------------------------------------------------------' -ForegroundColor Cyan
Write-Host 'ИТОГ' -ForegroundColor Cyan
Write-Host "  Домен:          $Domain"
Write-Host "  Актуальный IP:  $($actualIps -join ', ')  ($($actual.Source))"
Write-Host "  В hosts было:   $(if ($hostsIp) { $hostsIp } else { '(записи не было)' })"
Write-Host "  Действие:       $(if ($needsUpdate) { 'hosts обновлён -> ' + $newIp } else { 'без изменений' })"
if ($launchInfo) { Write-Host "  Roblox:         запущен ($launchInfo)" }
Write-Host '------------------------------------------------------------' -ForegroundColor Cyan
Write-Host ''

exit 0
