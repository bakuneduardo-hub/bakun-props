// Placar: nosso modelo x Pinnacle. Roda no GitHub a cada atualizacao.
// 1) guarda as chances de antes do jogo; 2) depois do jogo, anota o resultado real; 3) grava placar.js.
// uso: node conferir.js <pasta do historico>
const fs = require("fs"), path = require("path");
const pasta = process.argv[2] || "historico";
const ESPN = "https://site.api.espn.com/apis/site/v2/sports/basketball/nba";
const janela = arq => fs.existsSync(arq) ? JSON.parse(fs.readFileSync(arq, "utf8").replace(/^\s*window\.\w+\s*=\s*/, "").replace(/;\s*$/, "")) : null;
const ler = arq => fs.existsSync(arq) ? JSON.parse(fs.readFileSync(arq, "utf8")) : {};
// mesmo "dia" do atualizar.ps1: vira as 06:00 de Recife
const hoje = new Date(Date.now() - 9 * 3600e3).toISOString().slice(0, 10);
const avg = a => a.reduce((x, y) => x + y, 0) / (a.length || 1);

function guardar() {
  const D = janela("data.js"), PIN = janela("pinnacle.js");
  if (!D || !PIN) return console.log("Sem pinnacle.js: nada para guardar.");
  // as contas sao recortadas do proprio index.html, para o placar medir o mesmo modelo do site
  const html = fs.readFileSync("index.html", "utf8");
  const ini = html.indexOf("const PESO10"), fim = html.indexOf("// a aba de tentativas");
  if (ini < 0 || fim < ini) throw new Error("nao achei as contas no index.html");
  const { ajuste, chances } = new Function("avg", html.slice(ini, fim) + ";return {ajuste,chances};")(avg);
  const arq = path.join(pasta, hoje + ".json"), dia = ler(arq);
  for (const p of D.jogadores) {
    const G = [].concat(p.jogos || []).map(g => ({ ...g, PR: g.PTS + g.REB, PA: g.PTS + g.AST, RA: g.REB + g.AST }));
    if (G.length < 3) continue;
    for (const s of ["PTS", "REB", "AST", "TRI", "PRA"]) {
      const x = PIN.props[p.nome + "|" + s];
      if (!x) continue;
      const [linha, mais, menos] = x, q = { ...p, jogos: G }, v = G.map(g => g[s]), t = p.temp && p.temp[s];
      const aj = ajuste(q, (D.defesa || {})[p.adv], s);
      const prob = c => +(c.over / (c.over + c.under)).toFixed(4);
      dia[p.nome + "|" + s] = {
        linha, pin: +((1 / mais) / (1 / mais + 1 / menos)).toFixed(4),
        com: prob(chances(v, t, linha, aj.adv * aj.min)), sem: prob(chances(v, t, linha)), lida: PIN.lida
      };
    }
  }
  fs.writeFileSync(arq, JSON.stringify(dia));
  console.log(`Guardadas ${Object.keys(dia).length} props de ${hoje}.`);
}

async function json(url) {
  const r = await fetch(url, { signal: AbortSignal.timeout(30000) });
  if (!r.ok) throw new Error("HTTP " + r.status);
  return r.json();
}
// numeros reais de quem entrou em quadra; null se algum jogo do dia ainda nao acabou
async function resultados(data) {
  const sb = await json(`${ESPN}/scoreboard?dates=${data.replace(/-/g, "")}`);
  const todos = sb.events || [];
  // adiado ou cancelado nao segura o dia
  const fora = e => /POSTPONED|CANCELED/.test(e.status.type.name);
  if (!todos.length || todos.some(e => !fora(e) && e.status.type.state !== "post")) return null;
  const nums = {};
  for (const e of todos.filter(e => !fora(e))) {
    const box = (await json(`${ESPN}/summary?event=${e.id}`)).boxscore;
    for (const time of box.players) {
      const st = time.statistics[0], i = n => st.keys.indexOf(n);
      for (const a of st.athletes) {
        if (a.didNotPlay || !a.stats.length) continue;
        const n = k => parseInt(a.stats[i(k)], 10);
        const PTS = n("points"), REB = n("rebounds"), AST = n("assists");
        const TRI = n("threePointFieldGoalsMade-threePointFieldGoalsAttempted");
        if ([PTS, REB, AST, TRI].some(Number.isNaN)) throw new Error("formato da ESPN mudou: " + st.keys);
        nums[a.athlete.displayName] = { PTS, REB, AST, TRI, PRA: PTS + REB + AST };
      }
    }
  }
  return nums;
}
async function conferir() {
  for (const nome of fs.readdirSync(pasta).filter(f => /^\d{4}-\d\d-\d\d\.json$/.test(f))) {
    const data = nome.slice(0, 10), arq = path.join(pasta, nome), dia = ler(arq);
    if (data >= hoje || Object.values(dia).every(r => "real" in r)) continue;
    const nums = await resultados(data);
    if (!nums) { console.log(data + ": jogos ainda sem final."); continue; }
    // real = null quando nao jogou (a aposta seria anulada)
    for (const [k, r] of Object.entries(dia)) { const [j, s] = k.split("|"); r.real = nums[j] ? nums[j][s] : null; }
    fs.writeFileSync(arq, JSON.stringify(dia));
    console.log(data + ": conferido.");
  }
}

function placar() {
  const linhas = [], dias = new Set();
  for (const nome of fs.readdirSync(pasta).filter(f => /^\d{4}-\d\d-\d\d\.json$/.test(f))) {
    for (const r of Object.values(ler(path.join(pasta, nome)))) {
      if (r.real == null || r.real === r.linha) continue;
      linhas.push({ ...r, saiu: r.real > r.linha ? 1 : 0 }); dias.add(nome);
    }
  }
  const medir = k => ({
    // acertou o lado: quantas vezes o lado mais provavel aconteceu
    acerto: +(avg(linhas.map(r => (r[k] >= 0.5 ? 1 : 0) === r.saiu ? 1 : 0)) * 100).toFixed(1),
    // erro da chance (Brier): menor e melhor
    erro: +avg(linhas.map(r => (r[k] - r.saiu) ** 2)).toFixed(4)
  });
  // onde os dois discordam muito e apontam lados diferentes
  const br = linhas.filter(r => Math.abs(r.com - r.pin) > 0.1 && (r.com >= 0.5) !== (r.pin >= 0.5));
  const saida = {
    dias: dias.size, props: linhas.length, com: medir("com"), sem: medir("sem"), pin: medir("pin"),
    briga: { total: br.length, pinnacle: br.filter(r => (r.pin >= 0.5 ? 1 : 0) === r.saiu).length }
  };
  fs.writeFileSync("placar.js", "window.PLACAR = " + JSON.stringify(saida) + ";");
  console.log(`Placar: ${saida.props} props em ${saida.dias} dia(s).`);
}

(async () => {
  fs.mkdirSync(pasta, { recursive: true });
  // uma falha em um passo nao impede os outros
  try { guardar(); } catch (e) { console.log("::warning::nao guardei as previsoes: " + e.message); }
  try { await conferir(); } catch (e) { console.log("::warning::nao conferi os resultados: " + e.message); }
  placar();
})();
