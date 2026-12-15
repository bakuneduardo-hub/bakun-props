$ErrorActionPreference = "Continue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$pasta = Split-Path -Parent $MyInvocation.MyCommand.Path
$base = "https://api.balldontlie.io"
$temporada = 2026
$maxChamadas = 30
$pausa = 13
$script:chamadas = 0
$script:faltou = @()
$utf8 = New-Object Text.UTF8Encoding($false)
$destino = Join-Path $pasta "nba-jogos.json"

function Gravar($obj) {
  $json = $obj | ConvertTo-Json -Depth 12 -Compress
  [IO.File]::WriteAllText($destino, $json, $utf8)
}
function Faltou($txt) { $script:faltou += $txt; Write-Host ("FALTOU: " + $txt) }
function P($o, $n) { if ($null -ne $o -and $o.PSObject.Properties[$n]) { return $o.$n } else { return $null } }

# --- sem chave: grava aviso e sai com 0 ---
$chave = $env:BALLDONTLIE_KEY
if ([string]::IsNullOrWhiteSpace($chave)) {
  Gravar ([pscustomobject]@{ ok = $false; motivo = "sem chave" })
  Write-Host "Sem chave: nba-jogos.json gravado com aviso."
  exit 0
}

# --- uma unica funcao para todas as chamadas (so loga caminho e codigo) ---
function Chamar($caminho, $query) {
  $tentativas = @($caminho)
  if ($caminho -like "/nba/*") { $tentativas += $caminho.Substring(4) }   # alternativa sem /nba (docs divergem)
  foreach ($c in $tentativas) {
    $r = Chamar-Uma $c $query
    if ($r.codigo -eq 200) { return $r.json }
    if ($r.codigo -ne 404) { return $null }
  }
  return $null
}
function Chamar-Uma($caminho, $query) {
  $url = $base + $caminho
  if ($query) { $url += "?" + $query }
  for ($t = 1; $t -le 2; $t++) {
    if ($script:chamadas -ge $maxChamadas) { Write-Host ("LIMITE de chamadas: " + $caminho + " nao feita"); return @{ codigo = -1; json = $null } }
    if ($script:chamadas -gt 0) { Start-Sleep -Seconds $pausa }
    $script:chamadas++
    $codigo = 0; $json = $null
    try {
      $resp = Invoke-WebRequest -Uri $url -Headers @{ Authorization = $chave } -UseBasicParsing -TimeoutSec 40
      $codigo = [int]$resp.StatusCode
      $txt = [Text.Encoding]::UTF8.GetString($resp.RawContentStream.ToArray())
      $json = $txt | ConvertFrom-Json
    } catch {
      try { $codigo = [int]$_.Exception.Response.StatusCode } catch { $codigo = 0 }
    }
    Write-Host ("{0} -> {1}" -f $caminho, $codigo)
    if ($codigo -eq 429 -and $t -eq 1) { Start-Sleep -Seconds 65; continue }
    return @{ codigo = $codigo; json = $json }
  }
  return @{ codigo = 429; json = $null }
}
# busca todas as paginas por cursor; devolve lista (ou $null se a 1a pagina falhou)
function Chamar-Todas($caminho, $query) {
  $todos = @(); $cursor = $null; $pag = 0
  while ($true) {
    $q = $query
    if ($null -ne $cursor) { $q += "&cursor=" + $cursor }
    $j = Chamar $caminho $q
    if (-not $j) { if ($pag -eq 0) { return $null } else { break } }
    $pag++
    $todos += @($j.data)
    $meta = P $j "meta"
    $cursor = P $meta "next_cursor"
    if ($null -eq $cursor -or $pag -ge 8) { break }
  }
  return $todos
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

# a) jogos do dia
$jh = Chamar-Todas "/nba/v1/games" ("dates[]=" + $hoje + "&per_page=100")
if ($null -eq $jh) {
  Gravar ([pscustomobject]@{ ok = $false; atualizado = $atualizado; data = $hoje; fonte = "BALLDONTLIE"; motivo = "nao consegui ler os jogos de hoje"; faltou = @("jogos de hoje") })
  Write-Host "ERRO: jogos de hoje indisponiveis."
  exit 0
}
$jogosHoje = @($jh)
if ($jogosHoje.Count -eq 0) {
  Gravar ([pscustomobject]@{ ok = $true; atualizado = $atualizado; data = $hoje; fonte = "BALLDONTLIE"; faltou = @(); jogos = @() })
  Write-Host "Sem jogos hoje."
  exit 0
}
$ids = @{}
foreach ($g in $jogosHoje) { $ids[[int]$g.home_team.id] = $g.home_team; $ids[[int]$g.visitor_team.id] = $g.visitor_team }
$teamQ = (($ids.Keys | Sort-Object | ForEach-Object { "team_ids[]=" + $_ }) -join "&")

# b) jogos da temporada ja terminados (regular + Copa NBA; sem pre-temporada nem playoffs)
$hist = @{}
$hl = Chamar-Todas "/nba/v1/games" ("seasons[]=" + $temporada + "&" + $teamQ + "&per_page=100")
if ($null -eq $hl) { Faltou "historico da temporada (jogos terminados)" }
else {
  foreach ($g in $hl) {
    if ((P $g "status_state") -ne "final") { continue }
    if ((P $g "postseason") -eq $true) { continue }
    if ($null -eq $g.home_team_score -or $null -eq $g.visitor_team_score) { continue }
    $hist[[int]$g.id] = $g
  }
}
$histLista = @($hist.Values | Sort-Object { ToRecife $_.datetime })

# c) classificacao
$stand = @{}
$sl = Chamar-Todas "/nba/v1/standings" ("season=" + $temporada)
if ($null -eq $sl) { Faltou "classificacao (standings)" } else { foreach ($s in $sl) { $stand[[int]$s.team.id] = $s } }

# d) medias dos times (base e avancado)
$medBase = @{}; $medAdv = @{}
foreach ($tipo in @("base", "advanced")) {
  $ml = Chamar-Todas "/nba/v1/team_season_averages/general" ("season=" + $temporada + "&season_type=regular&type=" + $tipo + "&per_page=100")
  if ($null -eq $ml) { Faltou ("medias dos times (" + $tipo + ")"); continue }
  foreach ($m in $ml) { if ($tipo -eq "base") { $medBase[[int]$m.team.id] = $m.stats } else { $medAdv[[int]$m.team.id] = $m.stats } }
}

# e) lesoes + minutos medios (do data.js do atualizar.ps1)
$lesoes = @{}
$ll = Chamar-Todas "/nba/v1/player_injuries" ($teamQ + "&per_page=100")
$lesoesOk = ($null -ne $ll)
if (-not $lesoesOk) { Faltou "desfalques (player_injuries)" }
else {
  foreach ($i in $ll) {
    $pl = P $i "player"; if (-not $pl) { continue }
    $tid = $null
    $tm = P $pl "team"; if ($tm) { $tid = P $tm "id" }
    if ($null -eq $tid) { $tid = P $pl "team_id" }
    if ($null -eq $tid) { continue }
    $k = [int]$tid
    if (-not $lesoes.ContainsKey($k)) { $lesoes[$k] = @() }
    $lesoes[$k] += [pscustomobject]@{ nome = ((P $pl "first_name") + " " + (P $pl "last_name")).Trim(); status = (P $i "status"); descricao = (P $i "description"); volta = (P $i "return_date"); minutos = $null }
  }
}
$minutos = @{}
try {
  $dj = Join-Path $pasta "data.js"
  if (Test-Path $dj) {
    $txt = [IO.File]::ReadAllText($dj, [Text.Encoding]::UTF8)
    $txt = ($txt -replace "^\s*window\.BAKUN\s*=\s*", "").Trim().TrimEnd(";")
    $d = $txt | ConvertFrom-Json
    foreach ($pj in @($d.jogadores)) {
      $mm = @($pj.jogos | ForEach-Object { [double]$_.min })
      if ($mm.Count -gt 0) { $minutos[(NormNome $pj.nome)] = [math]::Round((($mm | Measure-Object -Average).Average), 1) }
    }
  }
} catch { Write-Host "Aviso: nao li data.js (minutos ficam vazios)." }
foreach ($k in @($lesoes.Keys)) {
  foreach ($x in $lesoes[$k]) { $nn = NormNome $x.nome; if ($minutos.ContainsKey($nn)) { $x.minutos = $minutos[$nn] } }
}

# f) linhas (odds) de jogo
$odds = @{}
$oddsOk = $false
$gq = (($jogosHoje | ForEach-Object { "game_ids[]=" + $_.id }) -join "&")
$ol = Chamar-Todas "/nba/v2/odds" ($gq + "&per_page=100")
if ($null -eq $ol) { Faltou "linhas indisponiveis" } else {
  $oddsOk = $true
  foreach ($o in $ol) { $gid = [int]$o.game_id; if (-not $odds.ContainsKey($gid)) { $odds[$gid] = @() }; $odds[$gid] += $o }
}

# --- calculo por time ---
function Rec($lista) { $v = @($lista | Where-Object { $_.w }).Count; return ("{0}-{1}" -f $v, (@($lista).Count - $v)) }
function Time-Dados($tid, $abrev) {
  $meus = @()
  foreach ($g in $histLista) {
    $casa = ([int]$g.home_team.id -eq $tid); $fora = ([int]$g.visitor_team.id -eq $tid)
    if (-not ($casa -or $fora)) { continue }
    $pf = if ($casa) { [int]$g.home_team_score } else { [int]$g.visitor_team_score }
    $pa = if ($casa) { [int]$g.visitor_team_score } else { [int]$g.home_team_score }
    $meus += [pscustomobject]@{ casa = $casa; pf = $pf; pa = $pa; w = ($pf -gt $pa); data = (DataStr $g.date) }
  }
  $r = [ordered]@{}
  $r.time = $abrev
  if ($histLista.Count -gt 0 -or $null -ne $hl) {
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
  if ($s) { $r.posicao = [pscustomobject]@{ conferencia = (P $s.team "conference"); posicao = (P $s "conference_rank") } } else { $r.posicao = $null }
  $r.medias = [pscustomobject]@{ base = $medBase[$tid]; avancado = $medAdv[$tid] }
  if ($lesoesOk) { $r.desfalques = @($lesoes[$tid]) } else { $r.desfalques = $null }
  return [pscustomobject]$r
}

$saidaJogos = @()
foreach ($g in ($jogosHoje | Sort-Object { ToRecife $_.datetime })) {
  $hid = [int]$g.home_team.id; $vid = [int]$g.visitor_team.id
  $conf = @()
  foreach ($h in $histLista) {
    $a = [int]$h.home_team.id; $b = [int]$h.visitor_team.id
    if (($a -eq $hid -and $b -eq $vid) -or ($a -eq $vid -and $b -eq $hid)) {
      $conf += [pscustomobject]@{ data = (DataStr $h.date); casa = $h.home_team.abbreviation; placar_casa = [int]$h.home_team_score; fora = $h.visitor_team.abbreviation; placar_fora = [int]$h.visitor_team_score }
    }
  }
  $linhas = @()
  if ($oddsOk) {
    foreach ($o in @($odds[[int]$g.id])) {
      $ml = SemMargem (P $o "moneyline_home_odds") (P $o "moneyline_away_odds")
      $sp = SemMargem (P $o "spread_home_odds") (P $o "spread_away_odds")
      $tt = SemMargem (P $o "total_over_odds") (P $o "total_under_odds")
      $linhas += [pscustomobject]@{
        casa_de_aposta = (P $o "vendor")
        vencedor = [pscustomobject]@{ odd_casa = (P $o "moneyline_home_odds"); odd_fora = (P $o "moneyline_away_odds"); chance_casa = $ml[0]; chance_fora = $ml[1] }
        handicap = [pscustomobject]@{ valor_casa = (P $o "spread_home_value"); odd_casa = (P $o "spread_home_odds"); valor_fora = (P $o "spread_away_value"); odd_fora = (P $o "spread_away_odds"); chance_casa = $sp[0]; chance_fora = $sp[1] }
        total = [pscustomobject]@{ valor = (P $o "total_value"); odd_over = (P $o "total_over_odds"); odd_under = (P $o "total_under_odds"); chance_over = $tt[0]; chance_under = $tt[1] }
      }
    }
  }
  $saidaJogos += [pscustomobject]@{
    hora = (ToRecife $g.datetime).ToString("HH:mm")
    casa = (Time-Dados $hid $g.home_team.abbreviation)
    fora = (Time-Dados $vid $g.visitor_team.abbreviation)
    confronto = @($conf)
    linhas = $(if ($oddsOk) { @($linhas) } else { "linhas indisponiveis" })
  }
}

Gravar ([pscustomobject]@{ ok = $true; atualizado = $atualizado; data = $hoje; fonte = "BALLDONTLIE"; faltou = @($script:faltou); jogos = @($saidaJogos) })
Write-Host ("PRONTO: {0} jogos, {1} chamadas, {2} itens faltando." -f $saidaJogos.Count, $script:chamadas, @($script:faltou).Count)
exit 0
