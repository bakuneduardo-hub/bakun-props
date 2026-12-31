# Le as props da NBA no pinnapi (1 consulta por atualizacao) e grava pinnacle.js, um arquivo a parte.
# Nao mexe no data.js. Sem chave ou com erro, nao grava nada e o site segue como antes.
param([string]$Arquivo)  # para teste: usa uma resposta ja salva, sem gastar consulta
$ErrorActionPreference = "Stop"
$pasta = Split-Path -Parent $MyInvocation.MyCommand.Path
$TIPOS = @{ "Points" = "PTS"; "Rebounds" = "REB"; "Assists" = "AST"; "Threes Made" = "TRI"; "Pts & Rebs & Asts" = "PRA" }

if ($Arquivo) { $r = Get-Content -Raw -Encoding UTF8 $Arquivo | ConvertFrom-Json }
else {
  if (-not $env:PINNAPI_KEY) { Write-Host "Sem chave do pinnapi: pulando."; exit 0 }
  $chave = $env:PINNAPI_KEY.Trim().Trim('"', "'")
  try { $r = Invoke-RestMethod -Uri "https://pinnapi.com/kit/v1/markets?sport_id=3&event_type=prematch&include_specials=1" -Headers @{ "x-portal-apikey" = $chave } -TimeoutSec 60 }
  catch {
    # so o codigo do erro (nunca a chave); aparece como aviso na pagina da execucao no GitHub
    $cod = [int]$_.Exception.Response.StatusCode
    Write-Host "::warning::pinnapi nao respondeu: HTTP $cod ($($_.Exception.GetType().Name), chave com $($chave.Length) caracteres)"
    exit 1
  }
}

# mesmo "dia" do atualizar.ps1 (vira as 06:00 de Recife), para nao mostrar odd do jogo de amanha
$hoje = [DateTimeOffset]::UtcNow.AddHours(-9).ToString("yyyyMMdd")
$props = [ordered]@{}
foreach ($e in $r.events) {
  if ($e.league_name -ne "NBA" -or $e.special_category -ne "Player Props") { continue }
  if ($e.special -notmatch '^(.*?)\s+Total (.+)$') { continue }
  $nome = $Matches[1]; $tipo = $TIPOS[$Matches[2]]
  if (-not $tipo) { continue }
  if (([DateTimeOffset]$e.starts).ToUniversalTime().AddHours(-9).ToString("yyyyMMdd") -ne $hoje) { continue }
  $m = @($e.special_markets.num_0)[0]
  $mais = $m.prices | Where-Object { $_.name -eq "Over" } | Select-Object -First 1
  $menos = $m.prices | Where-Object { $_.name -eq "Under" } | Select-Object -First 1
  if (-not ($mais.price -gt 1 -and $menos.price -gt 1)) { continue }
  $props["$nome|$tipo"] = @($mais.points, $mais.price, $menos.price)
}
if ($props.Count -eq 0) { Write-Host "Pinnacle sem props de hoje: nada gravado."; exit 0 }

$lida = [DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromHours(-3)).ToString("dd/MM HH:mm")
$json = [pscustomobject]@{ lida = $lida; props = $props } | ConvertTo-Json -Depth 5 -Compress
[IO.File]::WriteAllText((Join-Path $pasta "pinnacle.js"), "window.PINNA = $json;", (New-Object Text.UTF8Encoding($false)))
Write-Host ("Pinnacle: {0} props gravadas." -f $props.Count)
