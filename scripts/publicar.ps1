# Prepara (y con -Subir publica) el repo PUBLICO Naaach/argamsa-tv desde una lista CERRADA de archivos.
# Cambia IP/usuario/clave por marcadores y se niega a seguir si encuentra claves, datos privados o palabras de scripts\publicar.palabras.txt (solo local).
# Uso: powershell -ExecutionPolicy Bypass -File scripts\publicar.ps1 [-Subir] [-Mensaje "texto"]   (-Test = pruebas)
param(
  [string]$Repo = (Join-Path $env:TEMP "argamsa-tv"),
  [string]$Url = "https://github.com/Naaach/argamsa-tv.git",
  [string]$Mensaje = "Actualizacion",
  [switch]$Subir,
  [switch]$Test
)
$ErrorActionPreference = "Stop"
$raiz = Split-Path $PSScriptRoot

# Lo unico que se publica. Un archivo nuevo que deba subirse se anade AQUI; nada mas entra.
$lista = @("README.md", "AGENTS.md", "CLAUDE.md", "start.bat",
  "scripts\app.ps1", "scripts\tv.ps1", "scripts\faltan.ps1", "scripts\formato.ps1", "scripts\publicar.ps1", "scripts\series.json", "scripts\claves.example.json",
  "docs\plantilla.html", "docs\documentacion.html", "docs\generar.ps1",
  "pi\server.js", "pi\index.html", "pi\test.js", "pi\nginx-tv.conf", "pi\canal-tv.service")

# Datos propios que se cambian por marcadores en la copia (el original local no se toca)
function Marcar([string]$t) {
  $t = $t -replace '192\.168\.\d+\.\d+', 'IP_DE_LA_PI'
  $t = $t -replace '\bnach[o]\b', 'TU_USUARIO'
  $t -replace 'satel[i]te', 'clave-pi'
}

# Lo que NO debe quedar en ningun archivo publicado (devuelve las coincidencias)
function Prohibido([string]$t, [string[]]$palabras) {
  $pat = @('[0-9a-f]{32}', 'eyJ[A-Za-z0-9_-]{20,}', '192\.168\.', '\bnach[o]', '@g[m]ail', 'C:\\Users\\') + $palabras
  foreach ($p in $pat) { if ($p -and $t -match "(?i)$p") { $p } }
}

# Los valores reales de las claves (claves.json y el antiguo tmdb.json) tampoco pueden aparecer en ningun sitio
function Secretos([string[]]$archivos) {
  foreach ($a in $archivos) {
    if (-not (Test-Path -LiteralPath $a)) { continue }
    foreach ($m in [regex]::Matches((Get-Content -LiteralPath $a -Raw), ':\s*"([^"]{6,})"')) {
      if ($m.Groups[1].Value -notmatch 'PEGA_AQUI') { [regex]::Escape($m.Groups[1].Value) }
    }
  }
}

if ($Test) {
  if ((Marcar ('ssh nach' + 'o@IP_DE_LA_PI -i ~/.ssh/satel' + 'ite')) -ne 'ssh TU_USUARIO@IP_DE_LA_PI -i ~/.ssh/clave-pi') { throw "Marcar mal" }
  if (@(Prohibido ('clave ' + ('ab12' * 8)) @()).Count -ne 1) { throw "Prohibido: clave" }
  if (@(Prohibido 'texto normal de la serie' @('prohibida')).Count -ne 0) { throw "Prohibido: falso positivo" }
  if (@(Prohibido 'una palabra Prohibida' @('prohibida')).Count -ne 1) { throw "Prohibido: palabras" }
  $tmp = Join-Path $env:TEMP ("claves-test-" + [guid]::NewGuid() + ".json")
  Set-Content -LiteralPath $tmp -Value '{ "x": { "api_key": "Zq9-secreto-123", "otra": "PEGA_AQUI_LA_CLAVE" } }'
  $sec = @(Secretos @($tmp)); Remove-Item -LiteralPath $tmp
  if ($sec.Count -ne 1 -or @(Prohibido 'mi clave Zq9-secreto-123 aqui' $sec).Count -ne 1) { throw "Secretos mal" }
  foreach ($f in $lista) { if (-not (Test-Path -LiteralPath (Join-Path $raiz $f))) { throw "Falta en la lista: $f" } }
  Write-Host "Test OK"; exit 0
}

$pf = Join-Path $PSScriptRoot "publicar.palabras.txt"
if (-not (Test-Path -LiteralPath $pf)) { throw "Falta scripts\publicar.palabras.txt (lista local de palabras prohibidas); sin ella no se publica." }
$palabras = @(Get-Content -LiteralPath $pf | Where-Object { $_.Trim() }) + @(Secretos @((Join-Path $PSScriptRoot "claves.json"), (Join-Path $PSScriptRoot "tmdb.json")))

if (Test-Path -LiteralPath (Join-Path $Repo ".git")) { git -C $Repo pull --ff-only -q } else { git clone -q $Url $Repo }
if ($LASTEXITCODE -ne 0) { throw "git fallo preparando $Repo" }
# La copia manda: se vacia todo salvo .git y LICENSE, asi lo que ya no esta en la lista desaparece
Get-ChildItem -LiteralPath $Repo -Force | Where-Object { $_.Name -notin ".git", "LICENSE" } | Remove-Item -Recurse -Force

$utf8 = New-Object Text.UTF8Encoding $false
$mal = @(); $total = 0
foreach ($f in $lista) {
  $src = Join-Path $raiz $f; $dst = Join-Path $Repo $f
  $len = (Get-Item -LiteralPath $src).Length; $total += $len
  if ($len -gt 1MB) { $mal += "$f pesa mas de 1 MB"; continue }
  New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null
  $t = Marcar ([IO.File]::ReadAllText($src, [Text.Encoding]::UTF8))
  foreach ($p in (Prohibido $t $palabras)) { $mal += "$f contiene /$p/" }
  [IO.File]::WriteAllText($dst, $t, $utf8)
}
if ($total -gt 5MB) { $mal += "Total mayor de 5 MB" }
# Red de seguridad por si alguien clona y copia a mano
[IO.File]::WriteAllText((Join-Path $Repo ".gitignore"), "TV/`nhls/`nTemp/`n*.avi`n*.mkv`n*.mp4`n*.ts`nscripts/claves.json`nscripts/tmdb.json`nscripts/tmdb-cache/`nscripts/faltan.json`ndocs/faltan.html`nscripts/*.txt`nscripts/*.csv`npi/info.json`npi/canales.json`npi/img/`n.impeccable/`n", $utf8)

if ($mal.Count) { $mal | ForEach-Object { Write-Warning $_ }; throw "NO se publica: arregla el ORIGEN (no el escaner) y repite." }
git -C $Repo add -A
git -C $Repo status --short
if (-not $Subir) { Write-Host "`nPreparado en $Repo (nada subido). Revisa y repite con -Subir."; exit 0 }
git -C $Repo diff --cached --quiet
if ($LASTEXITCODE -eq 0) { Write-Host "Sin cambios."; exit 0 }
git -C $Repo commit -q -m $Mensaje
git -C $Repo push -q origin HEAD
if ($LASTEXITCODE -ne 0) { throw "git push fallo" }
Write-Host "Subido a $Url"
