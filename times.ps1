$ErrorActionPreference = "Continue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$pasta = Split-Path -Parent $MyInvocation.MyCommand.Path
$espn = "https://site.api.espn.com/apis/site/v2/sports/basketball/nba"
$temporada = 2027   # ESPN: 2027 = temporada 2026-27
$fonte = "ESPN + NBA"
$script:chamadas = 0
$script:faltou = @()
$utf8 = New-Object Text.UTF8Encoding($false)
$destino = Join-Path $pasta "nba-jogos.json"
# siglas da ESPN -> siglas que o nba-jogos.json sempre usou
$siglas = @{ "WSH" = "WAS"; "GS" = "GSW"; "NY" = "NYK"; "SA" = "SAS"; "NO" = "NOP"; "UTAH" = "UTA" }

function Gravar($obj) {
  $json = $obj | ConvertTo-Json -Depth 12 -Compress
  [IO.File]::WriteAllText($destino, $json, $utf8)
}
function Faltou($txt) { $script:faltou += $txt; Write-Host ("FALTOU: " + $txt) }
function P($o, $n) { if ($null -ne $o -and $o.PSObject.Properties[$n]) { return $o.$n } else { return $null } }
function Sigla($a) { if ($siglas.ContainsKey([string]$a)) { return $siglas[[string]$a] } else { return [string]$a } }

# --- uma unica funcao para as chamadas JSON ---
function Chamar($url) {
  for ($t = 1; $t -le 3; $t++) {
    $script:chamadas++
    try {
      $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 40
      $txt = [Text.Encoding]::UTF8.GetString($resp.RawContentStream.ToArray())
      return ($txt | ConvertFrom-Json)
    } catch {
      Write-Host ("Falha {0}/3: {1}" -f $t, ($url -replace "\?.*$", ""))
      Start-Sleep -Seconds 2
    }
  }
  return $null
}

# --- utilidades ---
function DataStr($v) { if ($v -is [datetime]) { return $v.ToString("yyyy-MM-dd") } else { return ([string]$v).Substring(0, 10) } }
function ToRecife($v) {
  if ($v -is [datetime]) { $o = [DateTimeOffset]::new($v.ToUniversalTime(), [TimeSpan]::Zero) }
  else { $o = [DateTimeOffset]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal) }
  return $o.ToOffset([TimeSpan]::FromHours(-3))
}
function NormNome($s) {
  $d = ([string]$s).Normalize([Text.NormalizationForm]::FormD)
  $sb = New-Object Text.StringBuilder
  foreach ($ch in $d.ToCharArray()) { if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch) -ne "NonSpacingMark") { [void]$sb.Append($ch) } }
  return (($sb.ToString().ToLower()) -replace "[^a-z0-9 ]", "").Trim()
}
function ChanceAmericana($o) {
  if ($null -eq $o) { return $null }
  $n = 0.0
  if (-not [double]::TryParse([string]$o, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n)) { return $null }
  if ($n -eq 0) { return $null }
  if ($n -lt 0) { return [math]::Abs($n) / ([math]::Abs($n) + 100) } else { return 100 / ($n + 100) }
}
function SemMargem($a, $b) {
  $pa = ChanceAmericana $a; $pb = ChanceAmericana $b
  if ($null -eq $pa -or $null -eq $pb) { return @($null, $null) }
  $s = $pa + $pb
  return @([math]::Round($pa / $s * 100, 1), [math]::Round($pb / $s * 100, 1))
}

# --- hoje (Recife, UTC-3) ---
$agoraR = [DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromHours(-3))
$hoje = $agoraR.ToString("yyyy-MM-dd")
$ontem = $agoraR.AddDays(-1).ToString("yyyy-MM-dd")
$atualizado = $agoraR.ToString("dd/MM/yyyy HH:mm")

# a) jogos do dia (e linhas, que vem junto no placar)
$sb = Chamar ($espn + "/scoreboard?dates=" + $agoraR.ToString("yyyyMMdd"))
if ($null -eq $sb) {
  Gravar ([pscustomobject]@{ ok = $false; atualizado = $atualizado; data = $hoje; fonte = $fonte; motivo = "nao consegui ler os jogos de hoje"; faltou = @("jogos de hoje") })
  Write-Host "ERRO: jogos de hoje indisponiveis."
  exit 0
}
$jogosHoje = @()
foreach ($ev in @($sb.events)) {
  if ($null -eq $ev) { continue }
  $c = $ev.competitions[0]
  $jogosHoje += [pscustomobject]@{
    quando = (ToRecife $ev.date)
    home = ($c.competitors | Where-Object { $_.homeAway -eq "home" } | Select-Object -First 1).team
    visitor = ($c.competitors | Where-Object { $_.homeAway -eq "away" } | Select-Object -First 1).team
    odds = @(P $c "odds")
  }
}
if ($jogosHoje.Count -eq 0) {
  Gravar ([pscustomobject]@{ ok = $true; atualizado = $atualizado; data = $hoje; fonte = $fonte; faltou = @(); jogos = @() })
  Write-Host "Sem jogos hoje."
  exit 0
}
$times = @{}
foreach ($g in $jogosHoje) { $times[[int]$g.home.id] = $g.home; $times[[int]$g.visitor.id] = $g.visitor }

# b) jogos da temporada regular ja terminados
$hist = @{}
$histOk = $true
foreach ($tid in ($times.Keys | Sort-Object)) {
  $sc = Chamar ($espn + "/teams/" + $tid + "/schedule?season=" + $temporada + "&seasontype=2")
  if ($null -eq $sc) { $histOk = $false; Faltou ("historico da temporada (" + (Sigla $times[$tid].abbreviation) + ")"); continue }
  foreach ($ev in @($sc.events)) {
    $c = $ev.competitions[0]
    if ((P $c.status.type "completed") -ne $true) { continue }
    $h = $c.competitors | Where-Object { $_.homeAway -eq "home" } | Select-Object -First 1
    $v = $c.competitors | Where-Object { $_.homeAway -eq "away" } | Select-Object -First 1
    if ($null -eq (P $h "score") -or $null -eq (P $v "score")) { continue }
    $q = ToRecife $ev.date
    $hist[[string]$ev.id] = [pscustomobject]@{
      quando = $q
      data = $q.ToOffset([TimeSpan]::FromHours(-5)).ToString("yyyy-MM-dd")   # data no fuso dos EUA
      hid = [int]$h.team.id; vid = [int]$v.team.id
      casa = (Sigla $h.team.abbreviation); fora = (Sigla $v.team.abbreviation)
      pcasa = [int]$h.score.value; pfora = [int]$v.score.value
    }
  }
}
$histLista = @($hist.Values | Sort-Object quando)

# c) classificacao
$stand = @{}
$st = Chamar ("https://site.api.espn.com/apis/v2/sports/basketball/nba/standings?season=" + $temporada)
if ($null -eq $st) { Faltou "classificacao (standings)" } else {
  foreach ($conf in $st.children) {
    foreach ($e in $conf.standings.entries) {
      $seed = $e.stats | Where-Object { $_.name -eq "playoffSeed" } | Select-Object -First 1
      $nomeConf = if ($conf.name -like "East*") { "East" } else { "West" }
      if ($seed) { $stand[[int]$e.team.id] = [pscustomobject]@{ conferencia = $nomeConf; posicao = [int]$seed.value } }
    }
  }
}

# d) medias dos times (proprias e do adversario; o avancado e estimado a partir delas)
$medBase = @{}; $medAdv = @{}
$bt = Chamar ("https://site.web.api.espn.com/apis/common/v3/sports/basketball/nba/statistics/byteam?season=" + $temporada + "&seasontype=2&limit=50")
if ($null -eq $bt) { Faltou "medias dos times (base)"; Faltou "medias dos times (advanced)" } else {
  $nomes = @{}
  foreach ($cat in $bt.categories) { if ((P $cat "names") -and -not $nomes.ContainsKey($cat.name)) { $nomes[$cat.name] = @($cat.names) } }
  foreach ($t in $bt.teams) {
    $tid = [int]$t.team.id
    $eu = @{}; $adv = @{}; $vistas = @{}
    foreach ($cat in $t.categories) {
      # cada categoria vem duas vezes: a 1a e do time, a 2a do adversario
      $alvo = if ($vistas.ContainsKey($cat.name)) { $adv } else { $eu }
      $vistas[$cat.name] = $true
      $n = $nomes[$cat.name]
      for ($i = 0; $i -lt $n.Count; $i++) { $alvo[$n[$i]] = $cat.values[$i] }
    }
    try {
      $gp = [int]$eu["gamesPlayed"]; if ($gp -eq 0) { continue }
      $v = @($stand[$tid]); $jf = @($histLista | Where-Object { $_.hid -eq $tid -or $_.vid -eq $tid })
      $w = $null; $l = $null
      $entrada = $st.children.standings.entries | Where-Object { [int]$_.team.id -eq $tid } | Select-Object -First 1
      if ($entrada) {
        $w = [int]($entrada.stats | Where-Object { $_.name -eq "wins" } | Select-Object -First 1).value
        $l = [int]($entrada.stats | Where-Object { $_.name -eq "losses" } | Select-Object -First 1).value
      }
      $pts = [double]$eu["avgPoints"]; $opts = [double]$adv["avgPoints"]
      $fga = [double]$eu["avgFieldGoalsAttempted"]; $fgm = [double]$eu["avgFieldGoalsMade"]
      $fta = [double]$eu["avgFreeThrowsAttempted"]; $f3m = [double]$eu["avgThreePointFieldGoalsMade"]
      $oreb = [double]$eu["avgOffensiveRebounds"]; $dreb = [double]$eu["avgDefensiveRebounds"]; $reb = [double]$eu["avgRebounds"]
      $ast = [double]$eu["avgAssists"]; $tov = [double]$eu["avgTurnovers"]
      $poss = $fga - $oreb + $tov + 0.44 * $fta
      $oposs = [double]$adv["avgFieldGoalsAttempted"] - [double]$adv["avgOffensiveRebounds"] + [double]$adv["avgTurnovers"] + 0.44 * [double]$adv["avgFreeThrowsAttempted"]
      $ritmo = ($poss + $oposs) / 2
      $r1 = { param($x) [math]::Round([double]$x, 1) }
      $r3 = { param($x) [math]::Round([double]$x, 3) }
      $medBase[$tid] = [pscustomobject][ordered]@{
        gp = $gp; w = $w; l = $l; w_pct = $(if ($null -ne $w) { & $r3 ($w / $gp) } else { $null })
        pts = (& $r1 $pts); reb = (& $r1 $reb); ast = (& $r1 $ast); stl = (& $r1 $eu["avgSteals"]); blk = (& $r1 $eu["avgBlocks"]); tov = (& $r1 $tov)
        fgm = (& $r1 $fgm); fga = (& $r1 $fga); fg_pct = (& $r3 ($eu["fieldGoalPct"] / 100))
        fg3m = (& $r1 $f3m); fg3a = (& $r1 $eu["avgThreePointFieldGoalsAttempted"]); fg3_pct = (& $r3 ($eu["threePointFieldGoalPct"] / 100))
        ftm = (& $r1 $eu["avgFreeThrowsMade"]); fta = (& $r1 $fta); ft_pct = (& $r3 ($eu["freeThrowPct"] / 100))
        oreb = (& $r1 $oreb); dreb = (& $r1 $dreb); pf = (& $r1 $eu["avgFouls"]); pfd = (& $r1 $adv["avgFouls"]); blka = (& $r1 $adv["avgBlocks"])
        plus_minus = (& $r1 ($pts - $opts))
      }
      $medAdv[$tid] = [pscustomobject][ordered]@{
        gp = $gp; w = $w; l = $l; estimado = $true
        off_rating = (& $r1 (100 * $pts / $poss)); def_rating = (& $r1 (100 * $opts / $oposs))
        net_rating = (& $r1 (100 * $pts / $poss - 100 * $opts / $oposs)); pace = (& $r1 $ritmo)
        efg_pct = (& $r3 (($fgm + 0.5 * $f3m) / $fga)); ts_pct = (& $r3 ($pts / (2 * ($fga + 0.44 * $fta))))
        ast_pct = (& $r3 ($ast / $fgm)); ast_to = [math]::Round($ast / $tov, 2); ast_ratio = (& $r1 (100 * $ast / ($fga + 0.44 * $fta + $ast + $tov)))
        tm_tov_pct = (& $r3 ($tov / ($fga + 0.44 * $fta + $tov)))
        reb_pct = (& $r3 ($reb / ($reb + [double]$adv["avgRebounds"])))
        oreb_pct = (& $r3 ($oreb / ($oreb + [double]$adv["avgDefensiveRebounds"])))
        dreb_pct = (& $r3 ($dreb / ($dreb + [double]$adv["avgOffensiveRebounds"])))
      }
    } catch { Faltou ("medias do time id " + $tid) }
  }
  # posicao de cada time entre os 30 (campos *_rank, 1 = melhor)
  function Rankear($tab, $campos, $menorEhMelhor) {
    foreach ($c in $campos) {
      foreach ($k in @($tab.Keys)) {
        $meu = $tab[$k].$c
        if ($null -eq $meu) { continue }
        $n = @($tab.Values | Where-Object { if ($menorEhMelhor) { $_.$c -lt $meu } else { $_.$c -gt $meu } }).Count
        $tab[$k] | Add-Member -NotePropertyName ($c + "_rank") -NotePropertyValue ($n + 1) -Force
      }
    }
  }
  Rankear $medBase @("w", "w_pct", "pts", "reb", "ast", "stl", "blk", "fg_pct", "fg3m", "fg3_pct", "ft_pct", "oreb", "dreb", "plus_minus") $false
  Rankear $medBase @("l", "tov", "pf", "blka") $true
  Rankear $medAdv @("off_rating", "net_rating", "pace", "efg_pct", "ts_pct", "reb_pct", "oreb_pct", "dreb_pct", "ast_pct", "ast_to") $false
  Rankear $medAdv @("def_rating", "tm_tov_pct") $true
}

# e) desfalques: 1o o relatorio oficial da NBA (PDF); reserva = ESPN, time por time
function Ler-RelatorioNBA {
  $res = @{}
  try {
    $pdftotext = (Get-Command pdftotext -ErrorAction Stop).Source
    $ano = $temporada - 1
    $pag = Invoke-WebRequest -Uri ("https://official.nba.com/nba-injury-report-{0}-{1}-season/" -f $ano, ($temporada % 100)) -UseBasicParsing -TimeoutSec 40
    $links = @([regex]::Matches($pag.Content, 'https://[^"'']+/Injury-Report_[^"'']+\.pdf') | ForEach-Object { $_.Value })
    if ($links.Count -eq 0) { throw "nenhum PDF na pagina" }
    $url = $links[-1]
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "nba-lesoes.pdf"
    $saida = Join-Path ([IO.Path]::GetTempPath()) "nba-lesoes.txt"
    Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing -TimeoutSec 60
    & $pdftotext -raw -enc UTF-8 $tmp $saida
    Write-Host ("Relatorio oficial: " + ($url -split "/")[-1])
    $dataUS = $agoraR.ToString("MM/dd/yyyy", [Globalization.CultureInfo]::InvariantCulture)
    $porNome = @{}
    foreach ($tid in $times.Keys) { $porNome[[string]$times[$tid].displayName] = $tid }
    $todos = "Atlanta Hawks|Boston Celtics|Brooklyn Nets|Charlotte Hornets|Chicago Bulls|Cleveland Cavaliers|Dallas Mavericks|Denver Nuggets|Detroit Pistons|Golden State Warriors|Houston Rockets|Indiana Pacers|LA Clippers|Los Angeles Lakers|Memphis Grizzlies|Miami Heat|Milwaukee Bucks|Minnesota Timberwolves|New Orleans Pelicans|New York Knicks|Oklahoma City Thunder|Orlando Magic|Philadelphia 76ers|Phoenix Suns|Portland Trail Blazers|Sacramento Kings|San Antonio Spurs|Toronto Raptors|Utah Jazz|Washington Wizards"
    $data = $null; $tid = $null; $ultimo = $null; $ruins = @{}
    foreach ($linha in [IO.File]::ReadAllLines($saida, [Text.Encoding]::UTF8)) {
      $t = $linha.Trim()
      if (-not $t -or $t -match '^(Injury Report:|Page \d+ of|Game Date )') { continue }
      if ($t -match '^(\d\d/\d\d/\d{4})\s*') { $data = $Matches[1]; $t = $t.Substring($Matches[0].Length); $tid = $null; $ultimo = $null }
      $t = $t -replace '^\d\d:\d\d \(ET\)\s*', '' -replace '^[A-Z]{3}@[A-Z]{3}\s*', ''
      if ($t -match ('^(' + $todos + ')\s*')) {
        $nomeTime = $Matches[1]; $t = $t.Substring($Matches[0].Length); $ultimo = $null
        $tid = if ($data -eq $dataUS -and $porNome.ContainsKey($nomeTime)) { $porNome[$nomeTime] } else { $null }
        if ($null -ne $tid -and -not $res.ContainsKey($tid)) { $res[$tid] = @() }
      }
      if ($null -eq $tid -or -not $t) { continue }
      if ($t -match 'NOT YET SUBMITTED') { $ruins[$tid] = "ainda nao enviado"; $ultimo = $null; continue }
      if ($t -cmatch '^(?<ult>[^,]+), (?<pri>.+?) (?<st>Out|Questionable|Doubtful|Probable|Available)(\s+(?<mot>.*))?$') {
        $ultimo = [pscustomobject]@{ nome = ($Matches["pri"] + " " + $Matches["ult"]); status = $Matches["st"]; descricao = [string]$Matches["mot"]; volta = $null; minutos = $null; fonte = "NBA" }
        $res[$tid] += $ultimo
      }
      elseif ($t -cmatch '^[^,/]+, \S+' -and $t -notmatch 'Injury|G League') { $ruins[$tid] = "linha nao reconhecida" }
      elseif ($ultimo) { $ultimo.descricao = ($ultimo.descricao + " " + $t).Trim() }
    }
    foreach ($k in @($ruins.Keys)) { $res.Remove($k); Write-Host ("Relatorio oficial sem o " + (Sigla $times[$k].abbreviation) + " (" + $ruins[$k] + "): usando ESPN") }
  } catch {
    Write-Host ("Relatorio oficial indisponivel: " + $_.Exception.Message)
    return @{}
  }
  return $res
}

$lesoes = @{}; $lesoesOk = @{}
$oficial = Ler-RelatorioNBA
$ei = Chamar ($espn + "/injuries")
$espnLes = @{}
if ($ei) { foreach ($t in $ei.injuries) { $espnLes[[int]$t.id] = @($t.injuries) } }
foreach ($tid in $times.Keys) {
  $deEspn = @()
  if ($espnLes.ContainsKey($tid)) { $deEspn = $espnLes[$tid] }
  if ($oficial.ContainsKey($tid)) {
    $lista = @($oficial[$tid])
    foreach ($x in $lista) {
      $e = $deEspn | Where-Object { (NormNome $_.athlete.displayName) -eq (NormNome $x.nome) } | Select-Object -First 1
      if ($e) { $d = P $e "details"; if ($d) { $x.volta = P $d "returnDate" } }
    }
    $lesoes[$tid] = $lista; $lesoesOk[$tid] = $true
  } elseif ($ei) {
    $lesoes[$tid] = @($deEspn | ForEach-Object {
      $d = P $_ "details"
      [pscustomobject]@{ nome = $_.athlete.displayName; status = $_.status; descricao = [string](P $_ "shortComment"); volta = $(if ($d) { P $d "returnDate" } else { $null }); minutos = $null; fonte = "ESPN" }
    })
    $lesoesOk[$tid] = $true
  } else { Faltou ("desfalques (" + (Sigla $times[$tid].abbreviation) + ")") }
}
$minutos = @{}
try {
  $dj = Join-Path $pasta "data.js"
  if (Test-Path $dj) {
    $txt = [IO.File]::ReadAllText($dj, [Text.Encoding]::UTF8)
    $txt = ($txt -replace "^\s*window\.BAKUN\s*=\s*", "").Trim().TrimEnd(";")
    $d = $txt | ConvertFrom-Json
    foreach ($pj in @($d.jogadores)) {
      if ($pj.extra) { continue }
      $mm = @($pj.jogos | ForEach-Object { [double]$_.min })
      if ($mm.Count -gt 0) { $minutos[(NormNome $pj.nome)] = [math]::Round((($mm | Measure-Object -Average).Average), 1) }
    }
  }
} catch { Write-Host "Aviso: nao li data.js (minutos ficam vazios)." }
foreach ($k in @($lesoes.Keys)) {
  foreach ($x in $lesoes[$k]) { $nn = NormNome $x.nome; if ($minutos.ContainsKey($nn)) { $x.minutos = $minutos[$nn] } }
}

# f) linhas (odds): leitura do placar da ESPN
function Num($v) {
  if ($null -eq $v) { return $null }
  if ([string]$v -match '^(EVEN|PK)$') { return 100 }
  $n = 0
  if ([int]::TryParse([string]$v, [Globalization.NumberStyles]::AllowLeadingSign, [Globalization.CultureInfo]::InvariantCulture, [ref]$n)) { return $n }
  return $null
}
function Atual($o, $mercado, $lado, $campo) { return (P (P (P (P $o $mercado) $lado) "close") $campo) }
function Valor($v) {
  if ($null -eq $v) { return $null }
  $t = ([string]$v) -replace '^[ou]', '' -replace '^\+', ''
  if ($t -match '^(EVEN|PK)$') { return "0" }
  return $t
}

# --- calculo por time ---
function Rec($lista) { $v = @($lista | Where-Object { $_.w }).Count; return ("{0}-{1}" -f $v, (@($lista).Count - $v)) }
function Time-Dados($tid, $abrev) {
  $meus = @()
  foreach ($g in $histLista) {
    $casa = ($g.hid -eq $tid); $fora = ($g.vid -eq $tid)
    if (-not ($casa -or $fora)) { continue }
    $pf = if ($casa) { $g.pcasa } else { $g.pfora }
    $pa = if ($casa) { $g.pfora } else { $g.pcasa }
    $meus += [pscustomobject]@{ casa = $casa; pf = $pf; pa = $pa; w = ($pf -gt $pa); data = $g.data }
  }
  $r = [ordered]@{}
  $r.time = $abrev
  if ($histOk -or $meus.Count -gt 0) {
    $r.campanha = Rec $meus
    $r.casa_fora = [pscustomobject]@{ casa = (Rec @($meus | Where-Object { $_.casa })); fora = (Rec @($meus | Where-Object { -not $_.casa })) }
    $u = @($meus | Select-Object -Last 10)
    $saldo = $null
    if ($u.Count -gt 0) { $saldo = [math]::Round((($u | ForEach-Object { $_.pf - $_.pa } | Measure-Object -Average).Average), 1) }
    $r.ultimos10 = [pscustomobject]@{ campanha = (Rec $u); saldo_medio = $saldo; jogos = $u.Count }
    $r.jogou_ontem = (@($meus | Where-Object { $_.data -eq $ontem }).Count -gt 0)
    $pfm = $null; $pam = $null
    if ($meus.Count -gt 0) { $pfm = [math]::Round((($meus | Measure-Object -Property pf -Average).Average), 1); $pam = [math]::Round((($meus | Measure-Object -Property pa -Average).Average), 1) }
    $r.pontos_jogos = [pscustomobject]@{ feitos = $pfm; sofridos = $pam }
  } else { $r.campanha = $null; $r.casa_fora = $null; $r.ultimos10 = $null; $r.jogou_ontem = $null }
  $s = $stand[$tid]
  if ($s) { $r.posicao = $s } else { $r.posicao = $null }
  $r.medias = [pscustomobject]@{ base = $medBase[$tid]; avancado = $medAdv[$tid] }
  if ($lesoesOk[$tid]) { $r.desfalques = @($lesoes[$tid]) } else { $r.desfalques = $null }
  return [pscustomobject]$r
}

$saidaJogos = @()
foreach ($g in ($jogosHoje | Sort-Object quando)) {
  $hid = [int]$g.home.id; $vid = [int]$g.visitor.id
  $conf = @()
  foreach ($h in $histLista) {
    if (($h.hid -eq $hid -and $h.vid -eq $vid) -or ($h.hid -eq $vid -and $h.vid -eq $hid)) {
      $conf += [pscustomobject]@{ data = $h.data; casa = $h.casa; placar_casa = $h.pcasa; fora = $h.fora; placar_fora = $h.pfora }
    }
  }
  $linhas = @()
  foreach ($o in $g.odds) {
    if ($null -eq $o -or $null -eq (P $o "provider")) { continue }
    $mh = Num (Atual $o "moneyline" "home" "odds"); $ma = Num (Atual $o "moneyline" "away" "odds")
    $sh = Num (Atual $o "pointSpread" "home" "odds"); $sa = Num (Atual $o "pointSpread" "away" "odds")
    $to = Num (Atual $o "total" "over" "odds"); $tu = Num (Atual $o "total" "under" "odds")
    $ml = SemMargem $mh $ma; $sp = SemMargem $sh $sa; $tt = SemMargem $to $tu
    $linhas += [pscustomobject]@{
      casa_de_aposta = (([string]$o.provider.name) -replace "\s", "").ToLower()
      vencedor = [pscustomobject]@{ odd_casa = $mh; odd_fora = $ma; chance_casa = $ml[0]; chance_fora = $ml[1] }
      handicap = [pscustomobject]@{ valor_casa = (Valor (Atual $o "pointSpread" "home" "line")); odd_casa = $sh; valor_fora = (Valor (Atual $o "pointSpread" "away" "line")); odd_fora = $sa; chance_casa = $sp[0]; chance_fora = $sp[1] }
      total = [pscustomobject]@{ valor = (Valor (Atual $o "total" "over" "line")); odd_over = $to; odd_under = $tu; chance_over = $tt[0]; chance_under = $tt[1] }
    }
  }
  if ($linhas.Count -eq 0) { Faltou ("linhas: " + (Sigla $g.visitor.abbreviation) + " @ " + (Sigla $g.home.abbreviation)) }
  $saidaJogos += [pscustomobject]@{
    hora = $g.quando.ToString("HH:mm")
    casa = (Time-Dados $hid (Sigla $g.home.abbreviation))
    fora = (Time-Dados $vid (Sigla $g.visitor.abbreviation))
    confronto = @($conf)
    linhas = $(if ($linhas.Count -gt 0) { @($linhas) } else { "linhas indisponiveis" })
  }
}

Gravar ([pscustomobject]@{ ok = $true; atualizado = $atualizado; data = $hoje; fonte = $fonte; faltou = @($script:faltou); jogos = @($saidaJogos) })
foreach ($j in $saidaJogos) {
  Write-Host ("{0} @ {1} {2} | campanha {3} / {4} | medias {5} | desfalques {6}({7}) / {8}({9}) | casas de linha: {10}" -f $j.fora.time, $j.casa.time, $j.hora, $j.fora.campanha, $j.casa.campanha, $(if ($j.fora.medias.base -and $j.casa.medias.base) { "ok" } else { "FALTA" }), @($j.fora.desfalques).Count, (($j.fora.desfalques.fonte | Select-Object -Unique) -join "+"), @($j.casa.desfalques).Count, (($j.casa.desfalques.fonte | Select-Object -Unique) -join "+"), $(if ($j.linhas -is [string]) { 0 } else { @($j.linhas).Count }))
}
Write-Host ("PRONTO: {0} jogos, {1} chamadas, {2} itens faltando." -f $saidaJogos.Count, $script:chamadas, @($script:faltou).Count)
exit 0
