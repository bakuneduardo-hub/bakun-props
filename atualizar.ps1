$ErrorActionPreference = "Continue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$base = "https://site.api.espn.com/apis/site/v2/sports/basketball/nba"
$web  = "https://site.web.api.espn.com/apis/common/v3/sports/basketball/nba"
$pasta = Split-Path -Parent $MyInvocation.MyCommand.Path

function Get-Json($url) {
  for ($i = 1; $i -le 3; $i++) {
    try {
      $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 30
      $txt = [Text.Encoding]::UTF8.GetString($resp.RawContentStream.ToArray())
      return ($txt | ConvertFrom-Json)
    } catch { Start-Sleep -Milliseconds 800 }
  }
  return $null
}
function Num($x) { $o = 0; if ([int]::TryParse([string]$x, [ref]$o)) { return $o } else { return 0 } }
function ToLocal($v) {
  if ($v -is [datetime]) { $o = [DateTimeOffset]::new($v.ToUniversalTime(), [TimeSpan]::Zero) }
  else { $o = [DateTimeOffset]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal) }
  return $o.ToOffset([TimeSpan]::FromHours(-3))
}
function Ler-Jogos($g) {
  $idx = @{}
  for ($i = 0; $i -lt $g.names.Count; $i++) { $idx[$g.names[$i]] = $i }
  $st = $g.seasonTypes | Where-Object { $_.displayName -match "Regular Season" } | Select-Object -First 1
  if (-not $st) { return @() }
  $lista = @()
  foreach ($cat in $st.categories) {
    foreach ($e in $cat.events) {
      $prop = $g.events.PSObject.Properties[[string]$e.eventId]
      if (-not $prop) { continue }
      $info = $prop.Value
      $s = $e.stats
      $min = Num $s[$idx["minutes"]]
      if ($min -le 0) { continue }
      $dt = ToLocal $info.gameDate
      $tri = Num (([string]$s[$idx["threePointFieldGoalsMade-threePointFieldGoalsAttempted"]] -split "-")[0])
      $trit = Num (([string]$s[$idx["threePointFieldGoalsMade-threePointFieldGoalsAttempted"]] -split "-")[1])
      $pts = Num $s[$idx["points"]]; $reb = Num $s[$idx["totalRebounds"]]; $ast = Num $s[$idx["assists"]]
      $stl = Num $s[$idx["steals"]]; $blk = Num $s[$idx["blocks"]]
      $lista += [pscustomobject]@{ ts = $dt.ToUnixTimeSeconds(); d = $dt.ToString("d/M"); opp = $info.opponent.abbreviation; home = ($info.atVs -eq "vs"); min = $min; PTS = $pts; REB = $reb; AST = $ast; TRI = $tri; TRIT = $trit; PRA = ($pts + $reb + $ast); STL = $stl; BLK = $blk; res = $info.gameResult }
    }
  }
  # resumo da temporada inteira (media e desvio padrao) para a odd justa
  $script:temp = [ordered]@{ n = $lista.Count }
  foreach ($k in "PTS","REB","AST","TRI","TRIT","PRA","PR","PA","RA") {
    $v = @(foreach ($j in $lista) { switch ($k) { "PR" { $j.PTS + $j.REB } "PA" { $j.PTS + $j.AST } "RA" { $j.REB + $j.AST } default { $j.$k } } })
    if ($v.Count -eq 0) { continue }
    $m = ($v | Measure-Object -Average).Average
    $q = 0.0; foreach ($x in $v) { $q += ($x - $m) * ($x - $m) }
    $dp = if ($v.Count -gt 1) { [Math]::Sqrt($q / ($v.Count - 1)) } else { 0 }
    $script:temp[$k] = @([Math]::Round($m, 3), [Math]::Round($dp, 3))
  }
  # duplo-duplo: so os jogos em que a 2a maior estatistica chegou a 6 podem contar (mesmo com o ajuste do dia)
  $script:temp["dd"] = @(foreach ($j in $lista) {
    $cinco = @($j.PTS, $j.REB, $j.AST, $j.STL, $j.BLK)
    if (@($cinco | Where-Object { $_ -ge 6 }).Count -ge 2) { , $cinco }
  })
  if ($lista.Count -gt 0) { $script:temp["min"] = [Math]::Round(($lista | Measure-Object -Property min -Average).Average, 3) }
  return @($lista | Sort-Object ts -Descending | Select-Object -First 10 | Sort-Object ts)
}
# quanto cada time cede em relacao a media da liga (1.05 = cede 5% a mais), com uma chamada so
function Ler-Defesa($ano) {
  $def = @{}
  try {
    $bt = Get-Json "$web/statistics/byteam?season=$ano&seasontype=2&limit=50"
    $nomes = @{}
    foreach ($cat in $bt.categories) { if ($cat.names -and -not $nomes.ContainsKey($cat.name)) { $nomes[$cat.name] = @($cat.names) } }
    $cede = @{}
    foreach ($t in $bt.teams) {
      $adv = @{}; $vistas = @{}; $gp = 0
      foreach ($cat in $t.categories) {
        # cada categoria vem duas vezes: a 1a e do time, a 2a do adversario
        $n = $nomes[$cat.name]
        if ($vistas.ContainsKey($cat.name)) { for ($i = 0; $i -lt $n.Count; $i++) { $adv[$n[$i]] = $cat.values[$i] } }
        else { $i = [Array]::IndexOf($n, "gamesPlayed"); if ($i -ge 0) { $gp = $cat.values[$i] } }
        $vistas[$cat.name] = $true
      }
      $cede[$t.team.abbreviation] = @{ gp = $gp; PTS = $adv["avgPoints"]; REB = $adv["avgRebounds"]; AST = $adv["avgAssists"]; TRI = $adv["avgThreePointFieldGoalsMade"]; TRIT = $adv["avgThreePointFieldGoalsAttempted"]; STL = $adv["avgSteals"]; BLK = $adv["avgBlocks"] }
    }
    if ($cede.Count -lt 30) { throw "so $($cede.Count) times" }
    foreach ($k in "PTS","REB","AST","TRI","TRIT","STL","BLK") {
      $liga = ($cede.Values | ForEach-Object { [double]$_[$k] } | Measure-Object -Average).Average
      if (-not $liga) { if ($k -in "TRIT","STL","BLK") { continue }; throw "sem $k" }
      foreach ($time in $cede.Keys) {
        # com menos de 10 jogos o numero ainda nao diz nada
        if ($cede[$time].gp -lt 10 -or -not $cede[$time][$k]) { continue }
        if (-not $def.ContainsKey($time)) { $def[$time] = @{} }
        $def[$time][$k] = [Math]::Round($cede[$time][$k] / $liga, 4)
      }
    }
  } catch { Write-Host "Aviso: nao li as defesas ($($_.Exception.Message))."; return @{} }
  return $def
}

# sem data, a ESPN segue mostrando os jogos de ontem ate o comeco da tarde daqui: pede a data.
# O dia vira as 06:00 de Recife, para o jogo que passa da meia-noite continuar na lista.
$dia = if ($args.Count -gt 0) { $args[0] } else { [DateTimeOffset]::UtcNow.AddHours(-9).ToString("yyyyMMdd") }
$sb = Get-Json "$base/scoreboard?dates=$dia"
# de madrugada (antes das 06:00): se os jogos de ontem ja acabaram todos, mostra os de hoje
$hoje = [DateTimeOffset]::UtcNow.AddHours(-3).ToString("yyyyMMdd")
if ($args.Count -eq 0 -and $dia -ne $hoje -and $sb -and -not @($sb.events | Where-Object { $_ -and $_.status.type.state -ne "post" }).Count) {
  $novo = Get-Json "$base/scoreboard?dates=$hoje"
  if ($novo -and $novo.events) { $dia = $hoje; $sb = $novo }
}
# dia sem jogo: fica com o que a ESPN mostrar por padrao, como antes
if ($args.Count -eq 0 -and (-not $sb -or -not $sb.events)) { $sb = Get-Json "$base/scoreboard" }
if (-not $sb -or -not $sb.events) { Write-Host "ERRO: nao consegui ler os jogos do dia."; exit 1 }

$jogos = @(); $players = @(); $n = 0
foreach ($ev in $sb.events) {
  $comp = $ev.competitions[0]
  $tcasa = $comp.competitors | Where-Object { $_.homeAway -eq "home" } | Select-Object -First 1
  $tfora = $comp.competitors | Where-Object { $_.homeAway -eq "away" } | Select-Object -First 1
  $hora = (ToLocal $ev.date).ToString("HH:mm")
  $label = $tfora.team.abbreviation + " @ " + $tcasa.team.abbreviation
  $jogos += [pscustomobject]@{ label = $label; hora = $hora }
  foreach ($t in @(@{ c = $tcasa; o = $tfora; casa = $true }, @{ c = $tfora; o = $tcasa; casa = $false })) {
    $rost = Get-Json ("$base/teams/" + $t.c.team.id + "/roster")
    if (-not $rost) { Write-Host ("Falhou elenco " + $t.c.team.abbreviation); continue }
    $atl = @($rost.athletes)
    if ($atl.Count -gt 0 -and $atl[0].items) { $atl = @($atl | ForEach-Object { $_.items }) }
    foreach ($a in $atl) {
      $n++
      Write-Host ("[{0}] {1} ({2})" -f $n, $a.displayName, $t.c.team.abbreviation)
      $g = Get-Json ("$web/athletes/" + $a.id + "/gamelog")
      Start-Sleep -Milliseconds 120
      # todo mundo do elenco entra na lista; sem leitura ou sem jogo, entra sem numeros
      $jg = @(); $script:temp = $null; $falha = $null -eq $g
      if ($falha) { Write-Host ("Falhou historico " + $a.displayName) }
      elseif ($g.names) { $jg = @(Ler-Jogos $g) }
      $mm = if ($jg.Count) { ($jg | Measure-Object -Property min -Average).Average } else { 0 }
      $inj = ""
      if ($a.injuries -and @($a.injuries).Count -gt 0) { try { $inj = [string]$a.injuries[0].status } catch {} }
      # jogador novo na lista so com jogo de temporada passada: entra sem numeros, para nao dar odd velha
      if ($jg.Count -lt 3 -or $mm -lt 12) {
        $ano = $sb.leagues[0].season.year
        $st = $g.seasonTypes | Where-Object { $_.displayName -match "Regular Season" } | Select-Object -First 1
        if ($st -and -not ([string]$st.displayName).StartsWith(("{0}-{1:00}" -f ($ano - 1), ($ano % 100)))) { $jg = @(); $mm = 0; $script:temp = $null }
      }
      $p = [ordered]@{ nome = $a.displayName; time = $t.c.team.abbreviation; pos = $a.position.abbreviation; adv = $t.o.team.abbreviation; casa = $t.casa; jogoLabel = $label; hora = $hora; lesao = $inj; jogos = $jg; temp = $script:temp }
      # extra = pouco jogo, pouco minuto ou sem leitura (o times.ps1 ignora estes)
      if ($jg.Count -lt 3 -or $mm -lt 12) { $p.extra = $true }
      if ($falha) { $p.falha = $true }
      $players += [pscustomobject]$p
    }
  }
}
$agora = [DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromHours(-3)).ToString("dd/MM/yyyy HH:mm")
$saida = [pscustomobject]@{ atualizado = $agora; jogos = $jogos; jogadores = $players; defesa = (Ler-Defesa $sb.leagues[0].season.year) }
$json = $saida | ConvertTo-Json -Depth 6 -Compress
[IO.File]::WriteAllText((Join-Path $pasta "data.js"), "window.BAKUN = $json;", (New-Object Text.UTF8Encoding($false)))
Write-Host ""
Write-Host ("PRONTO: {0} jogos, {1} jogadores." -f @($jogos).Count, @($players).Count)
# leitura toda quebrada: falha, para o site anterior continuar no ar
if (@($players | Where-Object { -not $_.extra }).Count -eq 0) { exit 1 }
