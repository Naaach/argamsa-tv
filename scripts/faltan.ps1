# Cruza TV\ con TMDB y dice que capitulos faltan: scripts\faltan.json y docs\faltan.html
# Windows PowerShell 5.1, solo ASCII. No toca TV\ ni la Pi.
param([switch]$Abrir, [switch]$Test)
$ErrorActionPreference = "Stop"
$raiz = Split-Path $PSScriptRoot
$exts = ".mkv",".mp4",".avi",".m4v",".mov"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.Web
# Se reutilizan EpId/PlanOrden de tv.ps1 sin ejecutarlo
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot "tv.ps1"), [ref]$null, [ref]$null)
$ast.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] }, $false) |
  Where-Object { "Slug","EpId","PlanOrden" -contains $_.Name } | ForEach-Object { Invoke-Expression $_.Extent.Text }

function Esc([string]$s) { [Web.HttpUtility]::HtmlEncode($s) }
function Id([int]$t, [int]$e) { "s{0:d2}e{1:d2}" -f $t, $e }

# $temps: lista de @{ n; eps = @(@{ e; titulo; fecha }) }. Cuenta solo temporada > 0, con fecha y no futura.
function Cruce([string]$carpeta, [string]$nombre, [int]$tmdb, $temps, $tengo, [datetime]$hoy) {
  $ts = foreach ($t in ($temps | Where-Object { $_.n -gt 0 } | Sort-Object { $_.n })) {
    $eps = @($t.eps | Where-Object { $_.fecha -and [datetime]::ParseExact($_.fecha, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) -le $hoy } | Sort-Object { $_.e } |
      ForEach-Object { $i = Id $t.n $_.e; [pscustomobject]@{ id = $i; e = $_.e; titulo = $_.titulo; sinopsis = "$($_.sinopsis)"; ok = ($tengo -contains $i) } })
    [pscustomobject]@{ n = $t.n; eps = $eps; tengo = @($eps | Where-Object ok).Count; total = $eps.Count; faltan = @($eps | Where-Object { -not $_.ok } | ForEach-Object id) }
  }
  $ts = @($ts | Where-Object { $_.total })
  [pscustomobject]@{ carpeta = $carpeta; nombre = $nombre; tmdb = $tmdb; ts = $ts
    tengo = [int](($ts | Measure-Object tengo -Sum).Sum); total = [int](($ts | Measure-Object total -Sum).Sum); faltan = @($ts | ForEach-Object { $_.faltan }) }
}

# Forma EXACTA que lee la app
function AJson($series, [string]$fecha) {
  $lista = @($series | ForEach-Object { [ordered]@{ carpeta = $_.carpeta; nombre = $_.nombre; tmdb = $_.tmdb; tengo = $_.tengo; total = $_.total; faltan = @($_.faltan)
    temporadas = @($_.ts | ForEach-Object { [ordered]@{ n = $_.n; tengo = $_.tengo; total = $_.total; faltan = @($_.faltan) } }) } })
  ConvertTo-Json -InputObject ([ordered]@{ generado = $fecha; series = $lista }) -Depth 6
}

# Datos para la web y la guia de la Pi (pi\info.json = /srv/tv/data/info.json): titulos y sinopsis de todos los capitulos emitidos.
# $meta: carpeta -> @{ sinopsis; anio; poster }
function AInfo($series, $meta) {
  $ss = [ordered]@{}; $es = [ordered]@{}
  foreach ($x in $series) {
    $k = Slug $x.carpeta; $m = $meta[$x.carpeta]
    $ss[$k] = [ordered]@{ nombre = $x.nombre; sinopsis = "$($m.sinopsis)"; anio = "$($m.anio)"; poster = "$($m.poster)"; imdb = $m.imdb }
    foreach ($t in $x.ts) { foreach ($p in $t.eps) {
      $r = "$($p.sinopsis)"; if ($r.Length -gt 200) { $r = $r.Substring(0, 197).TrimEnd() + "..." }
      $es["$k/$($p.id)"] = [ordered]@{ t = "$($p.titulo)"; s = $r } } }
  }
  ConvertTo-Json -InputObject ([ordered]@{ series = $ss; eps = $es }) -Depth 5 -Compress
}

function AHtml($series, $errores, [string]$fecha, $meta = @{}) {
  $T = ($series | Measure-Object tengo -Sum).Sum; $N = ($series | Measure-Object total -Sum).Sum
  $pct = { param($a, $b) if ($b) { [int][Math]::Floor(100 * $a / $b) } else { 0 } }
  $h = New-Object Text.StringBuilder
  [void]$h.AppendLine(@"
<!DOCTYPE html>
<html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="dark">
<title>Que falta - Argamasa TV</title>
<style>
  :root{color-scheme:dark;--fondo:#0b0c11;--panel:#14151c;--alto:#20222d;--texto:#f4f4f7;--suave:#a9adbd;--amarillo:#ffd23f;--rojo:#ff7b8c;--curva:cubic-bezier(.16,1,.3,1)}
  *{box-sizing:border-box}
  body{margin:0;background:var(--fondo);color:var(--texto);font:16px/1.5 "Segoe UI Variable Text",system-ui,sans-serif;padding:16px 16px 48px}
  main{max-width:860px;margin:0 auto}
  ::selection{background:var(--amarillo);color:#111}
  h1{font-size:clamp(1.6rem,6vw,2.4rem);line-height:1.15;margin:12px 0 4px;text-wrap:balance}
  .sub{color:var(--suave);margin:0}
  .total{margin:20px 0 8px;font-variant-numeric:tabular-nums}
  .bar{height:10px;border-radius:999px;background:var(--alto);overflow:hidden}
  .bar i{display:block;height:100%;border-radius:999px;background:var(--amarillo)}
  .acciones{display:flex;gap:8px;margin:18px 0 12px}
  button{font:inherit;color:var(--texto);background:var(--alto);border:0;border-radius:999px;padding:10px 16px;min-height:44px;cursor:pointer;transition:background-color .2s}
  button:hover{background:#2a2d3a}
  button:focus-visible,summary:focus-visible{outline:2px solid var(--amarillo);outline-offset:2px}
  details{background:var(--panel);border-radius:16px;margin:10px 0}
  summary{list-style:none;cursor:pointer;padding:14px 16px;border-radius:16px;display:grid;grid-template-columns:1fr auto 20px;gap:4px 12px;align-items:center;min-height:56px}
  summary::-webkit-details-marker{display:none}
  summary:hover{background:#ffffff08}
  summary b{font-size:1.1rem;font-weight:600}
  summary .n{color:var(--suave);font-variant-numeric:tabular-nums}
  summary .bar{grid-column:1/-1}
  summary::after{content:"";grid-row:1;grid-column:3;width:10px;height:10px;border-right:2px solid var(--suave);border-bottom:2px solid var(--suave);transform:rotate(45deg) translateY(-3px);transition:transform .3s var(--curva);justify-self:center}
  details[open]>summary::after{transform:rotate(225deg)}
  .cuerpo{padding:0 16px 16px}
  details details{background:var(--alto);border-radius:12px;margin:8px 0}
  details details>summary{grid-template-columns:1fr auto 20px;padding:10px 14px;min-height:44px;border-radius:12px}
  details details>summary b{font-size:1rem}
  details details .cuerpo{padding:0 14px 14px}
  .grid{display:flex;flex-wrap:wrap;gap:4px}
  .grid span{width:36px;height:32px;line-height:32px;text-align:center;font-size:13px;border-radius:8px;cursor:default;background:var(--amarillo);color:#111;font-weight:600;font-variant-numeric:tabular-nums}
  .grid span.f{background:transparent;color:var(--rojo);border:2px dashed var(--rojo);line-height:28px}
  ul{margin:.4em 0 0;padding-left:1.3em;color:var(--suave)}
  li{margin:2px 0}
  .aviso{background:#3a3320;border-radius:12px;padding:10px 14px;margin:10px 0}
  .ok{color:var(--amarillo);font-weight:600;margin:0}
  @media (prefers-reduced-motion:reduce){*{transition:none!important}}
</style></head><body><main>
<h1>Lo que falta</h1>
<p class="sub">Generado: $(Esc $fecha) &middot; datos de TMDB</p>
<p class="total"><b>$T de $N capitulos</b> ($(& $pct $T $N)%) &middot; faltan $($N - $T)</p>
<div class="bar"><i style="width:$(& $pct $T $N)%"></i></div>
<div class="acciones"><button type="button" id="abrir">Abrir todo</button><button type="button" id="cerrar">Cerrar todo</button></div>
"@)
  foreach ($e in $errores) { [void]$h.AppendLine("<div class=""aviso"">No se pudo consultar <b>$(Esc $e.carpeta)</b>: $(Esc $e.msg)</div>") }
  foreach ($s in $series) {
    $falta = if ($s.faltan.Count) { "faltan $($s.faltan.Count)" } else { "completa" }
    [void]$h.AppendLine("<details><summary><b>$(Esc $s.nombre)</b><span class=""n"">$($s.tengo) / $($s.total) &middot; $falta</span><div class=""bar""><i style=""width:$(& $pct $s.tengo $s.total)%""></i></div></summary><div class=""cuerpo"">")
    $im = $meta[$s.carpeta].imdb
    if ($im) {
      $dif = if ([int]$im.temporadas -and [int]$im.temporadas -ne [int]$im.tmdbTemporadas) { " &middot; <b>temporadas distintas:</b> TMDB $($im.tmdbTemporadas), IMDb $(Esc $im.temporadas)" } else { "" }
      [void]$h.AppendLine("<p class=""sub"">IMDb $(Esc $im.nota) &middot; $(Esc $im.votos) votos$dif</p>")
    }
    if (-not $s.faltan.Count) { [void]$h.AppendLine("<p class=""ok"">Completa.</p>") }
    foreach ($t in $s.ts) {
      $ab = if ($t.faltan.Count) { " open" } else { "" }
      [void]$h.AppendLine("<details$ab><summary><b>Temporada $($t.n)</b><span class=""n"">$($t.tengo) / $($t.total)</span></summary><div class=""cuerpo""><div class=""grid"">")
      foreach ($p in $t.eps) { [void]$h.AppendLine("<span class=""$(if ($p.ok) { 'v' } else { 'f' })"" title=""$(Esc ($p.id.ToUpper() + ' - ' + $p.titulo))$(if (-not $p.ok) { ' (falta)' })"">$($p.e)</span>") }
      [void]$h.AppendLine("</div>")
      if ($t.faltan.Count) {
        [void]$h.AppendLine("<ul>")
        foreach ($p in ($t.eps | Where-Object { -not $_.ok })) { [void]$h.AppendLine("<li>$(Esc ($p.id.ToUpper() + ' - ' + $p.titulo))</li>") }
        [void]$h.AppendLine("</ul>")
      }
      [void]$h.AppendLine("</div></details>")
    }
    [void]$h.AppendLine("</div></details>")
  }
  [void]$h.AppendLine("</main><script>for(const [i,o] of [['abrir',true],['cerrar',false]])document.getElementById(i).onclick=()=>document.querySelectorAll('details').forEach(d=>d.open=o);</script></body></html>")
  $h.ToString()
}

if ($Test) {
  $hoy = [datetime]'2026-12-15'
  $temps = @(
    @{ n = 0; eps = @(@{ e = 1; titulo = "Especial"; fecha = "2000-01-01" }) },
    @{ n = 1; eps = @(@{ e = 1; titulo = "Uno <b>"; fecha = "2000-01-01" }, @{ e = 2; titulo = "Dos"; fecha = "2000-01-08" }, @{ e = 3; titulo = "Sin fecha"; fecha = $null }) },
    @{ n = 2; eps = @(@{ e = 1; titulo = "Futuro"; fecha = "2027-01-01" }) })
  $r = Cruce "X" "Serie X" 1 $temps @("s01e01", "s01e99", "s00e01") $hoy
  if ($r.tengo -ne 1 -or $r.total -ne 2 -or "$($r.faltan)" -ne "s01e02" -or $r.ts.Count -ne 1) { throw "Cruce mal" }
  $j = AJson @($r) "2026-12-15 10:00" | ConvertFrom-Json
  $s = $j.series[0]
  if ($j.generado -ne "2026-12-15 10:00" -or $s.carpeta -ne "X" -or $s.tmdb -ne 1 -or $s.tengo -ne 1 -or $s.total -ne 2 -or @($s.faltan).Count -ne 1 -or $s.faltan[0] -ne "s01e02" -or $s.temporadas[0].n -ne 1 -or $s.temporadas[0].total -ne 2) { throw "Json mal" }
  $c = Cruce "Y" "Y" 2 @(@{ n = 1; eps = @(@{ e = 1; titulo = "a"; fecha = "2000-01-01" }) }) @("s01e01") $hoy
  if ((AJson @($c) "f") -notmatch '"faltan":\s*\[\s*\]') { throw "faltan vacio mal" }
  $inf = AInfo @($r) @{ X = @{ sinopsis = "s"; anio = "2000"; poster = "/p.jpg" } } | ConvertFrom-Json
  if ($inf.eps.'x/s01e02'.t -ne "Dos" -or $inf.series.x.poster -ne "/p.jpg") { throw "Info mal" }
  $h2 = AHtml @($r) @() "f" @{ X = @{ imdb = @{ nota = "8.5"; votos = "1,000"; temporadas = "3"; tmdbTemporadas = 1 } } }
  if ($h2 -notmatch 'IMDb 8.5' -or $h2 -notmatch 'temporadas distintas') { throw "Html imdb mal" }
  $html = AHtml @($r) @(@{ carpeta = "Z&"; msg = "x" }) "f"
  if ($html -notmatch 'S01E01 - Uno &lt;b&gt;' -or $html -match 'Uno <b>' -or $html -notmatch 'Z&amp;') { throw "Html mal" }
  Write-Host "Test OK"; exit 0
}

# ---- Ejecucion real ----
# Todas las claves viven en scripts\claves.json (no se sube nunca). Sin la de OMDb todo funciona, solo sin notas de IMDb.
$kf = Join-Path $PSScriptRoot "claves.json"
if (-not (Test-Path -LiteralPath $kf)) { throw "Falta scripts\claves.json (copia claves.example.json y pon tus claves)" }
$claves = Get-Content -LiteralPath $kf -Raw | ConvertFrom-Json
$cfg = $claves.tmdb
$omdbKey = "$($claves.omdb.api_key)"; if ($omdbKey -match 'PEGA_AQUI' -or $omdbKey.Length -lt 4) { $omdbKey = "" }
$cache = Join-Path $PSScriptRoot "tmdb-cache"; New-Item -ItemType Directory -Force $cache | Out-Null
function Tmdb([string]$ruta) {
  $f = Join-Path $cache (($ruta -replace '[^a-z0-9]+', '-').Trim('-') + ".json")
  if (-not ((Test-Path -LiteralPath $f) -and ((Get-Date) - (Get-Item -LiteralPath $f).LastWriteTime).TotalHours -lt 24)) {
    try {
      $wc = New-Object Net.WebClient; $wc.Encoding = [Text.Encoding]::UTF8
      $txt = $wc.DownloadString("https://api.themoviedb.org/3/${ruta}?language=es-ES&api_key=$($cfg.api_key)")
    } catch { $st = ""; if ($_.Exception.Response) { $st = " (HTTP " + [int]$_.Exception.Response.StatusCode + ")" }; throw "fallo la peticion a /$ruta$st" }
    [IO.File]::WriteAllText($f, $txt, (New-Object Text.UTF8Encoding $false))
  }
  [IO.File]::ReadAllText($f, [Text.Encoding]::UTF8) | ConvertFrom-Json
}

# IMDb a traves de OMDb: nota y votos de la serie (cache 7 dias; la clave no sale en ningun mensaje)
function Omdb([string]$imdb) {
  if (-not $omdbKey -or -not $imdb) { return $null }
  $f = Join-Path $cache "omdb-$imdb.json"
  if (-not ((Test-Path -LiteralPath $f) -and ((Get-Date) - (Get-Item -LiteralPath $f).LastWriteTime).TotalDays -lt 7)) {
    try {
      $wc = New-Object Net.WebClient; $wc.Encoding = [Text.Encoding]::UTF8
      $txt = $wc.DownloadString("https://www.omdbapi.com/?i=$imdb&apikey=$omdbKey")
    } catch { Write-Warning "OMDb: fallo la peticion de $imdb"; return $null }
    if ($txt -notmatch '"Response":"True"') { Write-Warning "OMDb: respuesta sin datos para $imdb (clave o limite diario?)"; return $null }
    [IO.File]::WriteAllText($f, $txt, (New-Object Text.UTF8Encoding $false))
  }
  [IO.File]::ReadAllText($f, [Text.Encoding]::UTF8) | ConvertFrom-Json
}

$plan = @(PlanOrden (Join-Path $raiz "TV"))
$mapa = Get-Content -LiteralPath (Join-Path $PSScriptRoot "series.json") -Raw | ConvertFrom-Json
$hoy = (Get-Date).Date; $fecha = Get-Date -Format "yyyy-MM-dd HH:mm"
$series = @(); $errores = @(); $meta = @{}
foreach ($p in $mapa.PSObject.Properties) {
  try {
    $tengo = @($plan | Where-Object { $_.Serie -eq $p.Name -and $_.Id -match '^s\d\de\d+$' } | ForEach-Object Id | Sort-Object -Unique)
    # series.json: 615, o { "id": 615, "grupo": "<grupo de episodios de TMDB>", "hasta": 4 }: las temporadas 1..hasta salen del grupo (p.ej. orden DVD) y el resto de la numeracion normal
    $tid = if ($p.Value.id) { [int]$p.Value.id } else { [int]$p.Value }
    $hasta = if ($p.Value.grupo) { [int]$p.Value.hasta } else { 0 }
    $tv = Tmdb "tv/$tid"
    $temps = @(foreach ($s in ($tv.seasons | Where-Object { $_.season_number -gt $hasta })) {
      $d = Tmdb "tv/$tid/season/$($s.season_number)"
      @{ n = [int]$s.season_number; eps = @($d.episodes | ForEach-Object { @{ e = [int]$_.episode_number; titulo = "$($_.name)"; sinopsis = "$($_.overview)"; fecha = "$($_.air_date)" } }) }
    })
    if ($hasta) {
      $gr = Tmdb "tv/episode_group/$($p.Value.grupo)"
      $temps += @($gr.groups | Where-Object { $_.order -ge 1 -and $_.order -le $hasta } | ForEach-Object {
        @{ n = [int]$_.order; eps = @($_.episodes | ForEach-Object { @{ e = [int]$_.order + 1; titulo = "$($_.name)"; sinopsis = "$($_.overview)"; fecha = "$($_.air_date)" } }) } })
    }
    $series += Cruce $p.Name $tv.name $tid @($temps) $tengo $hoy
    $meta[$p.Name] = @{ sinopsis = "$($tv.overview)"; anio = "$($tv.first_air_date)".Split('-')[0]; poster = ""; imdb = $null }
    $ext = Tmdb "tv/$tid/external_ids"
    $o = Omdb "$($ext.imdb_id)"
    if ($o -and $o.imdbRating -and $o.imdbRating -ne "N/A") {
      $meta[$p.Name].imdb = @{ id = "$($ext.imdb_id)"; nota = "$($o.imdbRating)"; votos = "$($o.imdbVotes)"; temporadas = "$($o.totalSeasons)"; tmdbTemporadas = @($temps | Where-Object { $_.n -gt 0 }).Count }
    }
    if ($tv.poster_path) {
      $img = Join-Path $raiz "pi\img\poster\$(Slug $p.Name).jpg"
      New-Item -ItemType Directory -Force (Split-Path $img) | Out-Null
      if (-not (Test-Path -LiteralPath $img)) { try { (New-Object Net.WebClient).DownloadFile("https://image.tmdb.org/t/p/w342$($tv.poster_path)", $img) } catch {} }
      if (Test-Path -LiteralPath $img) { $meta[$p.Name].poster = "/media/_img/poster/$(Slug $p.Name).jpg" }
      # icono del canal: el poster de TMDB entero (154 px), sin recortar
      $ico = Join-Path $raiz "pi\img\icono\$(Slug $p.Name).jpg"
      if (-not (Test-Path -LiteralPath $ico)) {
        New-Item -ItemType Directory -Force (Split-Path $ico) | Out-Null
        try { (New-Object Net.WebClient).DownloadFile("https://image.tmdb.org/t/p/w154$($tv.poster_path)", $ico); Write-Host "Icono nuevo: pi\img\icono\$(Slug $p.Name).jpg (subelo a /srv/tv/media/_img/icono/)" } catch {}
      }
    }
  } catch { $errores += @{ carpeta = $p.Name; msg = $_.Exception.Message } }
}
[IO.File]::WriteAllText((Join-Path $PSScriptRoot "faltan.json"), (AJson $series $fecha), (New-Object Text.UTF8Encoding $false))
[IO.File]::WriteAllText((Join-Path $raiz "pi\info.json"), (AInfo $series $meta), (New-Object Text.UTF8Encoding $false))
$out = Join-Path $raiz "docs\faltan.html"
[IO.File]::WriteAllText($out, (AHtml $series $errores $fecha $meta), (New-Object Text.UTF8Encoding $false))
foreach ($s in $series) { "{0,-16} {1,4} / {2,-4} faltan {3}" -f $s.carpeta, $s.tengo, $s.total, $s.faltan.Count }
foreach ($e in $errores) { "ERROR $($e.carpeta): $($e.msg)" }
"Listo: scripts\faltan.json, docs\faltan.html y pi\info.json"
if ($Abrir) { Start-Process $out }
