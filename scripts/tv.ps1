param(
  [string]$Source    = (Join-Path (Split-Path $PSScriptRoot) "TV"),
  [string]$Dest      = (Join-Path (Split-Path $PSScriptRoot) "hls"),
  [string]$Remote    = "TU_USUARIO@IP_DE_LA_PI",
  [string]$RemoteDir = "/srv/tv/media",
  [string]$RemoteCat = "/srv/tv/data/catalogo.json",
  [string]$Key       = "$env:USERPROFILE\.ssh\clave-pi",
  [int]$Crf = 18,
  [int]$Max = -1,      # -1 = preguntar, 0 = solo listar
  [int]$Cada = 10,     # minutos entre revisiones de TV\ al pedir "todos"; 0 = no vigilar
  [int]$Paralelo = 2,  # capitulos que se convierten a la vez
  [ValidateSet("","baja","alta")][string]$Potencia = "",  # "" = preguntar
  [switch]$Subir,      # ventana de subida: la abre sola la ventana principal
  [switch]$Todo,       # sin preguntas: ordena, convierte todo y vigila (lo usa app.ps1)
  [switch]$SinSubida,  # no abrir la ventana de subida (la lanza app.ps1)
  [switch]$Enlazar,    # deja enlaces en las rutas originales de lo ya movido (usa renombrados.csv) y sale
  [switch]$Test
)
$exts = ".mkv",".mp4",".avi",".m4v",".mov"

function Slug([string]$s) {
  $n = $s.Normalize([Text.NormalizationForm]::FormD)
  $n = -join ($n.ToCharArray() | Where-Object { [Globalization.CharUnicodeInfo]::GetUnicodeCategory($_) -ne 'NonSpacingMark' })
  return ($n.ToLower() -replace '[^a-z0-9]+','-').Trim('-')
}

# El servidor ordena los episodios por este id, por eso se saca siempre como sXXeYY
function EpId([string]$name) {
  foreach ($re in '(?i)s(\d{1,2})[ ._-]?e(\d{1,3})',            # S10E13
                  '(?i)(?<!\d)(\d{1,2})x(\d{1,3})(?!\d)',       # 9x03
                  '(?i)cap\.?\s?(\d{1,2})(\d\d)(?!\d)',         # Cap.901
                  '(?i)(?<![a-z0-9])s(\d\d)(\d\d)(?!\d)',       # S1014
                  '(?<![0-9A-Za-z&#])([1-9])(\d\d)(?![0-9A-Za-z])',
                  '(?i)[a-z](\d{1,2})(\d\d)(?= *(?:[\[`]|$))') {   # Futu804 [web], RckMrty111 `web, PFami1315 [web]
    if ($name -match $re) { return ("s{0:d2}e{1:d2}" -f [int]$Matches[1], [int]$Matches[2]) }
  }
  return (Slug $name)
}

# Las series nuevas entran en el primer canal, y cada serie tiene ademas su canal en orden
function AddSeries($cfg, $series) {
  $ya = @($cfg.canales | ForEach-Object { $_.bloques } | ForEach-Object { $_.serie })
  $nuevas = @($series | Where-Object { $ya -notcontains $_ })
  foreach ($n in $nuevas) { $cfg.canales[0].bloques = @($cfg.canales[0].bloques) + [pscustomobject]@{ serie = $n; episodios = 1 } }
  foreach ($n in $series) {
    if (@($cfg.canales | ForEach-Object { $_.id }) -contains $n) { continue }
    $cfg.canales = @($cfg.canales) + [pscustomobject]@{ id = $n; nombre = $n; orden = $true; bloques = @([pscustomobject]@{ serie = $n; episodios = 1 }) }
    if ($nuevas -notcontains $n) { $nuevas += $n }
  }
  return $nuevas
}

# Destino de cada video: <Serie>\Temporada NN\<Serie> - SxxEyy.ext  (A vacio = no se toca ni se envia)
function PlanOrden([string]$root) {
  $vistos = @{}; $base = (Get-Item -LiteralPath $root).FullName.TrimEnd('\')
  # manual.csv (Archivo,Id): lo que se pone a mano en Id manda sobre el nombre del archivo
  $man = @{}; $mf = Join-Path $root 'manual.csv'
  if (Test-Path -LiteralPath $mf) { foreach ($r in Import-Csv -LiteralPath $mf -Encoding UTF8) {
    $m = EpId "$($r.Id)"; if ($m -match '^s\d\de\d+$') { $man[$r.Archivo] = $m } } }
  # enlaces.csv: rutas originales que Ordenar dejo como enlace (el cliente de intercambio sigue viendolas); no son videos nuevos
  $enl = @{}; $ef = Join-Path $root 'enlaces.csv'
  if (Test-Path -LiteralPath $ef) { foreach ($r in Import-Csv -LiteralPath $ef -Encoding UTF8) { $enl[$r.Original] = $true } }
  foreach ($s in (Get-ChildItem -LiteralPath $root -Directory | Sort-Object Name)) {
    # los ya ordenados van primero: si hay un repetido, se queda fuera el nuevo
    foreach ($f in (Get-ChildItem -LiteralPath $s.FullName -File -Recurse | Where-Object { $exts -contains $_.Extension.ToLower() } |
                    Sort-Object @{e={ $_.BaseName -notmatch ' - S\d\dE\d\d+$' }}, FullName)) {
      if ($enl[$f.FullName.Substring($base.Length + 1)] -or ($f.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
      # a veces el archivo trae mal el numero: manda el de la carpeta [Cap.802]
      $nom = if ($f.BaseName -notmatch ' - S\d\dE\d\d+$' -and $f.Directory.Name -match '(?i)cap\.\d{3,4}\]') { $f.Directory.Name } else { $f.BaseName }
      $id = EpId $nom; $a = $null
      $rel = $f.FullName.Substring($base.Length + 1)
      if ($man[$rel]) { $id = $man[$rel] }; $motivo = ""
      if ($id -notmatch '^s(\d\d)e\d+$') { $motivo = "sin numero de capitulo" }
      else {
        $temp = $Matches[1]
        if ($vistos["$($s.Name)/$id"]) { $motivo = "repetido ($($id.ToUpper()))" }
        else {
          $vistos["$($s.Name)/$id"] = $true
          $a = Join-Path $s.FullName ("Temporada {0}\{1} - {2}{3}" -f $temp, $s.Name, $id.ToUpper(), $f.Extension.ToLower())
        }
      }
      [pscustomobject]@{ Serie = $s.Name; Id = $id; De = $f.FullName; A = $a; Motivo = $motivo }
    }
  }
}

# Apunta en manual.csv los videos con problema (Id vacio) para rellenarlos a mano; no repite ni toca los ya apuntados
function Pendientes($plan, [string]$root) {
  $base = (Get-Item -LiteralPath $root).FullName.TrimEnd('\'); $mf = Join-Path $root 'manual.csv'
  $ya = @(); if (Test-Path -LiteralPath $mf) { $ya = @(Import-Csv -LiteralPath $mf -Encoding UTF8 | ForEach-Object { $_.Archivo }) }
  $nuevos = @($plan | Where-Object Motivo | ForEach-Object { $_.De.Substring($base.Length + 1) } | Where-Object { $ya -notcontains $_ })
  if ($nuevos.Count -eq 0) { return }
  $nuevos | ForEach-Object { [pscustomobject]@{ Archivo = $_; Id = "" } } | Export-Csv -LiteralPath $mf -Append -NoTypeInformation -Encoding UTF8
  Write-Host "$($nuevos.Count) videos sin identificar. Rellena la columna Id (ej. S08E02) en $mf" -ForegroundColor Yellow
}

# Deja en la ruta original un enlace hacia el archivo ya ordenado, para que el cliente de intercambio siga encontrandolo con su nombre de siempre.
# Primero enlace duro (sin permisos de administrador y sin gastar espacio; mismo disco); si no, simbolico (pide administrador o modo desarrollador).
function Enlazar([string]$original, [string]$nuevo, [string]$root) {
  if (Test-Path -LiteralPath $original) { return $false }
  $base = (Get-Item -LiteralPath $root).FullName.TrimEnd('\')
  try {
    New-Item -ItemType Directory -Force (Split-Path $original) -ErrorAction Stop | Out-Null
    try { New-Item -ItemType HardLink -Path $original -Target $nuevo -ErrorAction Stop | Out-Null; $tipo = "duro" }
    catch { New-Item -ItemType SymbolicLink -Path $original -Target $nuevo -ErrorAction Stop | Out-Null; $tipo = "simbolico" }
  } catch { Write-Warning "No pude dejar el enlace en: $original"; return $false }
  [pscustomobject]@{ Original = $original.Substring($base.Length + 1); Nuevo = $nuevo.Substring($base.Length + 1); Tipo = $tipo } |
    Export-Csv -LiteralPath (Join-Path $root 'enlaces.csv') -Append -NoTypeInformation -Encoding UTF8
  return $true
}

# Enlaces para todo lo que ya se movio antes (renombrados.csv); sigue las cadenas A->B->C hasta el archivo que existe
function EnlazarAntiguos([string]$root, [string]$csv) {
  $mapa = @{}; $n = 0
  foreach ($r in Import-Csv -LiteralPath $csv -Encoding UTF8) { $mapa[$r.Antes] = $r.Despues }
  $medios = @{}; foreach ($x in $mapa.Values) { $medios[$x] = $true }   # un paso intermedio (A->B->C) no era un nombre original: no lleva enlace
  foreach ($a in @($mapa.Keys)) {
    if ($medios[$a]) { continue }
    $d = $mapa[$a]; $v = 0
    while (-not (Test-Path -LiteralPath $d) -and $mapa.ContainsKey($d) -and $v++ -lt 10) { $d = $mapa[$d] }
    if ((Test-Path -LiteralPath $d) -and $a.StartsWith($root) -and (Enlazar $a $d $root)) { $n++ }
  }
  return $n
}

# Mueve sin sobrescribir nunca y apunta cada cambio en $log
function Ordenar($plan, [string]$root, [string]$log) {
  foreach ($p in $plan) {
    if (-not $p.A -or $p.De -eq $p.A) { continue }
    if (Test-Path -LiteralPath $p.A) { Write-Warning "Ya existe, no se mueve: $($p.De)"; continue }
    try {
      New-Item -ItemType Directory -Force (Split-Path $p.A) -ErrorAction Stop | Out-Null
      Move-Item -LiteralPath $p.De -Destination $p.A -ErrorAction Stop
    } catch { Write-Warning "No se pudo mover (en uso?): $($p.De)"; continue }
    [pscustomobject]@{ Antes = $p.De; Despues = $p.A } | Export-Csv -LiteralPath $log -Append -NoTypeInformation -Encoding UTF8
    [void](Enlazar $p.De $p.A $root)
    $p.De = $p.A
  }
  # solo se borran carpetas totalmente vacias
  Get-ChildItem -LiteralPath $root -Directory -Recurse | Sort-Object { $_.FullName.Length } -Descending |
    Where-Object { $_.Parent.FullName -ne (Get-Item -LiteralPath $root).FullName -or $_.Name -like 'Temporada *' } |
    Where-Object { -not (Get-ChildItem -LiteralPath $_.FullName -Force) } | ForEach-Object { Remove-Item -LiteralPath $_.FullName }
}

# Borra del PC las conversiones que ya estan en la Pi y los restos a medias. $subidos = lista de "serie/sXXeYY"
function Limpiar([string]$dest, $subidos) {
  if (-not (Test-Path -LiteralPath $dest)) { return }
  foreach ($s in (Get-ChildItem -LiteralPath $dest -Directory)) {
    foreach ($e in (Get-ChildItem -LiteralPath $s.FullName -Directory)) {
      if ($e.Name -like '*.tmp' -or $subidos -contains "$($s.Name)/$($e.Name)") { Remove-Item -LiteralPath $e.FullName -Recurse -Force }
    }
    if (-not (Get-ChildItem -LiteralPath $s.FullName -Force)) { Remove-Item -LiteralPath $s.FullName }
  }
}

# Codificador de video: la grafica NVIDIA (NVENC) si la hay, si no el procesador
# NVENC necesita unos 3 puntos mas que libx264 (18 -> cq 21)
function VideoArgs([bool]$gpu, [int]$crf) {
  if ($gpu) { "-c:v","h264_nvenc","-preset","p6","-tune","hq","-rc","vbr","-cq","$($crf + 3)","-b:v","0","-spatial-aq","1","-temporal-aq","1","-multipass","fullres","-no-scenecut","1","-forced-idr","1" }
  else { "-c:v","libx264","-preset","medium","-tune","animation","-crf","$crf","-sc_threshold","0" }
}

# La cola de subida son las carpetas ya convertidas (sin .tmp), la mas antigua primero
function Cola([string]$dest) {
  if (-not (Test-Path -LiteralPath $dest)) { return }
  Get-ChildItem -LiteralPath $dest -Directory | ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Directory } |
    Where-Object { $_.Name -notlike '*.tmp' } | Sort-Object CreationTime | ForEach-Object { "$($_.Parent.Name)/$($_.Name)" }
}

# Un video se puede usar si nadie lo esta escribiendo y lleva 2 minutos sin cambiar
function Listo([string]$file) {
  if ((Get-Item -LiteralPath $file).LastWriteTime -gt (Get-Date).AddMinutes(-2)) { return $false }
  try { [IO.File]::Open($file, 'Open', 'Read', 'Read').Close(); return $true } catch { return $false }
}

# $true si otro proceso tiene ese mutex
function Ocupado([string]$nombre) {
  $m = New-Object Threading.Mutex($false, $nombre)
  try { $libre = $m.WaitOne(0) } catch [Threading.AbandonedMutexException] { $libre = $true }
  if ($libre) { $m.ReleaseMutex() }
  $m.Dispose()
  return (-not $libre)
}

function Segmentos([string]$dir) {
  $m = Join-Path $dir "index.m3u8"
  if (-not (Test-Path -LiteralPath $m)) { return }
  foreach ($x in [regex]::Matches((Get-Content -LiteralPath $m -Raw), '#EXTINF:([\d.]+)')) {
    [double]::Parse($x.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture)
  }
}

# Start-Process no pone comillas solo (ningun argumento lleva comillas ni acaba en \)
function Citar($a) { ($a | ForEach-Object { "`"$_`"" }) -join ' ' }

# Potencia baja: ffmpeg solo puede usar 1 de cada 4 nucleos (es lo que baja la temperatura)
function Mascara([int]$nucleos) { ([long]1 -shl [Math]::Max(1, [Math]::Floor($nucleos / 4))) - 1 }

# Videos con la forma mal guardada (salen aplastados): panoramicos.txt van en 16:9 y cuatrotercios.txt en 4:3.
# rehacer.txt: ya estan en la Pi y hay que reemplazarlos
$panoramicos = Join-Path $PSScriptRoot "panoramicos.txt"
$cuatrotercios = Join-Path $PSScriptRoot "cuatrotercios.txt"
$rehacer = Join-Path $PSScriptRoot "rehacer.txt"
function Lista([string]$f) { if (Test-Path -LiteralPath $f) { Get-Content -LiteralPath $f | ForEach-Object { $_.Trim() } | Where-Object { $_ } } }
function Quitar([string]$f, [string]$rel) { Set-Content -LiteralPath $f -Value @(Lista $f | Where-Object { $_ -ne $rel }) }

# Maximo 1080 de alto sin agrandar; $forma = "16:9" o "4:3" para forzarla, "" = la del video
function Escala([string]$forma) {
  $medio = @{ "16:9" = "8/9"; "4:3" = "2/3" }[$forma]   # mitad de la proporcion: el ancho sale par
  if ($medio) { "scale=w='trunc(min(1080,ih)*$medio)*2':h='trunc(min(1080,ih)/2)*2',setsar=1" }
  else { "scale=-2:'trunc(min(1080,ih)/2)*2'" }
}

# Lanza ffmpeg para un capitulo y no espera a que termine
function Arrancar($e, [string]$dest, $video) {
  $out = Join-Path $dest $e.Rel.Replace('/','\')
  $durSrc = 0.0
  [void][double]::TryParse((& ffprobe -v error -show_entries format=duration -of csv=p=0 $e.File), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$durSrc)
  $tmp = "$out.tmp"
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Force $tmp | Out-Null

  # Audio: castellano si esta marcado, si no la primera pista
  $aIdx = 0; $k = 0
  $j = (& ffprobe -v error -select_streams a -show_entries stream=index:stream_tags=language -of json $e.File) -join "" | ConvertFrom-Json
  foreach ($st in $j.streams) { if ($st.tags.language -eq "spa") { $aIdx = $k; break }; $k++ }

  $forma = ""
  if (@(Lista $panoramicos) -contains $e.Rel) { $forma = "16:9" } elseif (@(Lista $cuatrotercios) -contains $e.Rel) { $forma = "4:3" }

  # Para movil y TV: H.264 8 bits, max 1080p sin agrandar, tope de bitrate, volumen igualado
  # A estereo ANTES de loudnorm: con 6 canales es 3 veces mas lento y frena toda la conversion
  $a = @("-hide_banner","-loglevel","fatal","-nostats","-y","-i",$e.File,
    "-map","0:v:0","-map","0:a:${aIdx}?","-sn",
    "-vf",("bwdif=mode=send_frame:deint=interlaced," + (Escala $forma))) + $video + @(
    "-maxrate","6000k","-bufsize","12000k",
    "-pix_fmt","yuv420p","-profile:v","high","-level","4.0","-force_key_frames","expr:gte(t,n_forced*6)",
    "-af","aformat=channel_layouts=stereo,loudnorm=I=-16:TP=-1.5:LRA=11","-c:a","aac","-b:a","160k","-ac","2","-ar","48000",
    "-f","hls","-hls_time","6","-hls_playlist_type","vod","-hls_segment_filename",(Join-Path $tmp "seg_%03d.ts"),(Join-Path $tmp "index.m3u8"))
  $proc = Start-Process ffmpeg -ArgumentList (Citar $a) -NoNewWindow -PassThru
  $null = $proc.Handle   # sin esto PowerShell 5.1 no da el ExitCode
  if ($Potencia -eq "baja") {
    # si ffmpeg ya ha terminado (archivo roto) no hay nada que frenar
    try { $proc.PriorityClass = "Idle"; $proc.ProcessorAffinity = [IntPtr](Mascara ([Environment]::ProcessorCount)) } catch {}
  }
  [pscustomobject]@{ E = $e; Proc = $proc; Tmp = $tmp; Out = $out; DurSrc = $durSrc }
}

# Convierte la cola, $n a la vez, y devuelve los que fallan.
# $revisar (opcional) se llama al acabar cada video y devuelve @{ Cola = lo que falta ahora }, o nada para seguir igual
function Convertir($cola, [string]$dest, $video, [int]$n, $alTerminar = {}, $revisar = $null) {
  $cola = @($cola); $sig = 0; $hechos = 0; $activos = @()
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($hechos -lt $cola.Count) {
    while ($sig -lt $cola.Count -and $activos.Count -lt [Math]::Max(1, $n)) {
      $e = $cola[$sig]; $sig++
      $marca = if (@(Lista $rehacer) -contains $e.Rel) { " (reemplazo)" }
      Write-Host "[$sig/$($cola.Count)] convirtiendo $($e.Rel)$marca  <-  $($e.Name)" -ForegroundColor Cyan
      $activos += Arrancar $e $dest $video
    }
    Start-Sleep -Milliseconds 500
    foreach ($c in @($activos | Where-Object { $_.Proc.HasExited })) {
      $activos = @($activos | Where-Object { $_ -ne $c }); $hechos++
      # Se da por bueno solo si dura casi como el original (un corte a medias no vale)
      if ($c.Proc.ExitCode -ne 0 -or $c.DurSrc -le 0 -or (@(Segmentos $c.Tmp) | Measure-Object -Sum).Sum -lt 0.95 * $c.DurSrc) {
        Write-Warning "FALLO al convertir (archivo danado o incompleto?): $($c.E.Name)"; $c.E
      } else {
        Move-Item -LiteralPath $c.Tmp $c.Out
        $eta = [timespan]::FromSeconds($sw.Elapsed.TotalSeconds / $hechos * ($cola.Count - $hechos))
        Write-Host ("Listo {0}   {1}/{2}, quedan ~{3:d\d\ hh\:mm}h" -f $c.E.Rel, $hechos, $cola.Count, $eta) -ForegroundColor Green
        [void](& $alTerminar)
      }
      if ($revisar) {
        $r = & $revisar
        if ($r) {
          $empezados = @($cola[0..($sig - 1)])
          $cola = $empezados + @($r.Cola | Where-Object { $empezados.Rel -notcontains $_.Rel })
        }
      }
    }
  }
}

if ($Test) {
  $casos = @{ "S10E13"="s10e13"; "Padre 9x03 HDTV"="s09e03"; "Temp.9 [HDTV][Cap.901][Spanish]"="s09e01"
    "S1014"="s10e14"; "402_La Pipa [By X]"="s04e02"; "South.Park.101"="s01e01"
    "South Park - 414 - Acci&#706532;e"="s04e14"; "Los Simpsons [720p][Cap.113][AC3 5.1]"="s01e13"; "Futu804 [web]"="s08e04"; 'RckMrty111 `web]'="s01e11"; "Sin numero"="sin-numero"; "PdrMdns803"="s08e03"; "PFami1315 [web]"="s13e15"; "PFam1318 [web]"="s13e18" }
  foreach ($c in $casos.GetEnumerator()) { if ((EpId $c.Key) -ne $c.Value) { throw "EpId '$($c.Key)' = $(EpId $c.Key), esperaba $($c.Value)" } }
  $cfg = '{"canales":[{"id":"c","bloques":[{"serie":"a","episodios":2}]}]}' | ConvertFrom-Json
  $nuevas = @(AddSeries $cfg @("a","b"))
  if ("$nuevas" -ne "b a" -or $cfg.canales[0].bloques.Count -ne 2 -or $cfg.canales[0].bloques[0].episodios -ne 2) { throw "AddSeries mal" }
  if ("$($cfg.canales.id)" -ne "c a b" -or -not $cfg.canales[1].orden -or @(AddSeries $cfg @("a","b")).Count -ne 0) { throw "AddSeries canal por serie mal" }
  $d = Join-Path $env:TEMP ("tv-test-" + [guid]::NewGuid())
  New-Item -ItemType Directory -Force "$d\Serie\carpeta [x]" | Out-Null
  "a","b" | ForEach-Object { Set-Content -LiteralPath "$d\Serie\carpeta [x]\$_ Cap.901.AVI" $_ }
  Set-Content -LiteralPath "$d\Serie\carpeta [x]\nota.txt" x
  $plan = @(PlanOrden $d); Ordenar $plan $d "$d\log.csv"
  $ok = (Test-Path "$d\Serie\Temporada 09\Serie - S09E01.avi") -and @($plan | Where-Object Motivo -like 'repetido*').Count -eq 1 -and
        (Test-Path -LiteralPath "$d\Serie\carpeta [x]\nota.txt") -and @(PlanOrden $d | Where-Object { $_.A -and $_.A -ne $_.De }).Count -eq 0 -and
        (Test-Path -LiteralPath "$d\Serie\carpeta [x]\a Cap.901.AVI") -and (Get-Content -LiteralPath "$d\Serie\carpeta [x]\a Cap.901.AVI") -eq "a" -and @(PlanOrden $d | Where-Object Motivo -like "repetido*").Count -eq 1
  Remove-Item -LiteralPath $d -Recurse -Force
  if (-not $ok) { throw "Ordenar mal" }
  $d = Join-Path $env:TEMP ("tv-test-" + [guid]::NewGuid()); $d = (New-Item -ItemType Directory -Force $d).FullName
  New-Item -ItemType Directory -Force "$d\S\orig [x]" | Out-Null; New-Item -ItemType Directory -Force "$d\S\Temporada 01" | Out-Null
  Set-Content -LiteralPath "$d\S\Temporada 01\S - S01E02.avi" dos
  @([pscustomobject]@{ Antes = "$d\S\orig [x]\v.avi"; Despues = "$d\S\medio.avi" }, [pscustomobject]@{ Antes = "$d\S\medio.avi"; Despues = "$d\S\Temporada 01\S - S01E02.avi" }) | Export-Csv -LiteralPath "$d\r.csv" -NoTypeInformation -Encoding UTF8
  $n = EnlazarAntiguos $d "$d\r.csv"
  $ok = $n -eq 1 -and (Get-Content -LiteralPath "$d\S\orig [x]\v.avi") -eq "dos" -and -not (Test-Path -LiteralPath "$d\S\medio.avi") -and @(PlanOrden $d | Where-Object { $_.A -and $_.A -ne $_.De }).Count -eq 0
  Remove-Item -LiteralPath $d -Recurse -Force
  if (-not $ok) { throw "EnlazarAntiguos mal" }
  $d = Join-Path $env:TEMP ("tv-test-" + [guid]::NewGuid())
  New-Item -ItemType Directory -Force "$d\Serie\raro" | Out-Null
  Set-Content -LiteralPath "$d\Serie\raro\sin numero.avi" x
  Pendientes @(PlanOrden $d) $d; Pendientes @(PlanOrden $d) $d
  $csv = @(Import-Csv -LiteralPath "$d\manual.csv" -Encoding UTF8)
  $sin = $csv.Count -eq 1 -and $csv[0].Archivo -eq "Serie\raro\sin numero.avi" -and @(PlanOrden $d)[0].A -eq $null
  $csv[0].Id = "S8E2"; $csv | Export-Csv -LiteralPath "$d\manual.csv" -NoTypeInformation -Encoding UTF8
  $con = @(PlanOrden $d)[0].A -like "*\Serie\Temporada 08\Serie - S08E02.avi"
  Remove-Item -LiteralPath $d -Recurse -Force
  if (-not ($sin -and $con)) { throw "manual.csv mal" }
  $d = Join-Path $env:TEMP ("tv-test-" + [guid]::NewGuid())
  "a\s01e01","a\s01e02","a\s01e03.tmp","b\s01e01" | ForEach-Object { New-Item -ItemType Directory -Force "$d\$_" | Out-Null }
  Limpiar $d @("a/s01e01","b/s01e01")
  $ok = (Test-Path "$d\a\s01e02") -and -not (Test-Path "$d\a\s01e01") -and -not (Test-Path "$d\a\s01e03.tmp") -and -not (Test-Path "$d\b")
  Remove-Item -LiteralPath $d -Recurse -Force
  if (-not $ok) { throw "Limpiar mal" }
  if ((VideoArgs $true 23)[1] -ne "h264_nvenc" -or (VideoArgs $false 23)[1] -ne "libx264") { throw "VideoArgs mal" }
  if ((VideoArgs $true 18) -notcontains "21") { throw "VideoArgs calidad mal" }
  $d = Join-Path $env:TEMP ("tv-test-" + [guid]::NewGuid())
  "a\s01e02","a\s01e03.tmp" | ForEach-Object { New-Item -ItemType Directory -Force "$d\$_" | Out-Null }
  $f = "$d\v.mkv"; Set-Content -LiteralPath $f x
  $reciente = Listo $f
  (Get-Item -LiteralPath $f).LastWriteTime = (Get-Date).AddHours(-1)
  $w = [IO.File]::Open($f, 'Open', 'Write', 'Read'); $abierto = Listo $f; $w.Close()
  $ok = "$(Cola $d)" -eq "a/s01e02" -and -not $reciente -and -not $abierto -and (Listo $f)
  Remove-Item -LiteralPath $d -Recurse -Force
  if (-not $ok) { throw "Cola/Listo mal" }
  $d = Join-Path $env:TEMP ("tv test [x] " + [guid]::NewGuid())
  New-Item -ItemType Directory -Force $d | Out-Null
  & ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc=d=7:s=320x240" -f lavfi -i "sine=d=7" "$d\v 1.mkv"
  Set-Content -LiteralPath "$d\roto.mkv" x
  $cola = @(@("a/s01e01","v 1.mkv"), @("a/s01e02","roto.mkv"), @("a/s01e03","v 1.mkv") | ForEach-Object { [pscustomobject]@{ Rel = $_[0]; Name = $_[1]; File = "$d\$($_[1])" } })
  $mal = @(Convertir $cola "$d\hls" @(VideoArgs $false 23) 2)
  $ok = "$($mal.Rel)" -eq "a/s01e02" -and (@(Cola "$d\hls" | Sort-Object) -join " ") -eq "a/s01e01 a/s01e03"
  Remove-Item -LiteralPath $d -Recurse -Force
  if (-not $ok) { throw "Convertir mal" }
  # un video anadido a mitad entra en la cola, y los ya empezados no se repiten
  $d = Join-Path $env:TEMP ("tv-test-" + [guid]::NewGuid())
  New-Item -ItemType Directory -Force $d | Out-Null
  & ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc=d=7:s=320x240" -f lavfi -i "sine=d=7" "$d\v.mkv"
  $dos = @("a/s01e01","a/s01e02" | ForEach-Object { [pscustomobject]@{ Rel = $_; Name = "v.mkv"; File = "$d\v.mkv" } })
  $mal = @(Convertir @($dos[0]) "$d\hls" @(VideoArgs $false 23) 1 {} { @{ Cola = $dos } })
  $ok = $mal.Count -eq 0 -and (@(Cola "$d\hls" | Sort-Object) -join " ") -eq "a/s01e01 a/s01e02"
  Remove-Item -LiteralPath $d -Recurse -Force
  if (-not $ok) { throw "Revisar mal" }
  if ((Mascara 16) -ne 15 -or (Mascara 2) -ne 1) { throw "Mascara mal" }
  # lo marcado sale en 16:9 o 4:3, y el resto no cambia
  $d = Join-Path $env:TEMP ("tv-test-" + [guid]::NewGuid())
  New-Item -ItemType Directory -Force $d | Out-Null
  & ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc=d=7:s=320x240" -f lavfi -i "sine=d=7" "$d\v.mkv"
  $panoramicos = "$d\p.txt"; Set-Content -LiteralPath $panoramicos "a/s01e01","b/s01e01"
  $cuatrotercios = "$d\c.txt"; Set-Content -LiteralPath $cuatrotercios "a/s01e03"
  & ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc=d=7:s=300x240" -f lavfi -i "sine=d=7" "$d\w.mkv"
  $dos = @("a/s01e01","a/s01e02" | ForEach-Object { [pscustomobject]@{ Rel = $_; Name = "v.mkv"; File = "$d\v.mkv" } })
  $dos = @($dos) + [pscustomobject]@{ Rel = "a/s01e03"; Name = "w.mkv"; File = "$d\w.mkv" }
  [void]@(Convertir $dos "$d\hls" @(VideoArgs $false 23) 2)
  $anchos = @("s01e01","s01e02","s01e03" | ForEach-Object { & ffprobe -v error -select_streams v:0 -show_entries stream=width -of csv=p=0 "$d\hls\a\$_\seg_000.ts" | Select-Object -First 1 })
  Quitar $panoramicos "a/s01e01"
  $ok = "$anchos" -eq "426 320 320" -and "$(Lista $panoramicos)" -eq "b/s01e01"
  Remove-Item -LiteralPath $d -Recurse -Force
  if (-not $ok) { throw "Panoramico mal: $anchos" }
  Write-Host "Test OK"; exit 0
}

if ($Enlazar) {
  $n = EnlazarAntiguos (Get-Item -LiteralPath $Source).FullName.TrimEnd('\') (Join-Path $PSScriptRoot "renombrados.csv")
  Write-Host "Enlaces creados en las rutas originales: $n (registro: TV\enlaces.csv)"; exit 0
}

foreach ($t in "ffmpeg","ffprobe","ssh","scp") {
  if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { Write-Host "Falta $t (ffmpeg: winget install Gyan.FFmpeg)"; exit 1 }
}
if (-not (Test-Path $Key)) {
  Write-Host "No existe la clave $Key. Crea una con:  ssh-keygen -t ed25519 -f `"$Key`""; exit 1
}
$unico = New-Object Threading.Mutex($false, $(if ($Subir) { "canal-tv-subir" } else { "canal-tv" }))
if ($Max -ne 0) {
  try { $mio = $unico.WaitOne(0) } catch [Threading.AbandonedMutexException] { $mio = $true }
  if (-not $mio) { Write-Host "Ya hay otra ventana $(if ($Subir) { 'subiendo' } else { 'convirtiendo. Cierrala primero' })."; exit 1 }
}

if (-not $Subir) {
# estar en la lista de ffmpeg no basta: se prueba a codificar de verdad
& ffmpeg -hide_banner -loglevel quiet -f lavfi -i "color=s=256x256:d=0.1" -c:v h264_nvenc -f null - | Out-Null
$gpu = $LASTEXITCODE -eq 0
$video = @(VideoArgs $gpu $Crf)
Write-Host ("Video: " + $(if ($gpu) { "grafica NVIDIA (NVENC)" } else { "procesador (libx264)" }))

if ($Todo) { $Max = [int]::MaxValue }

# --- 1) Revisar y ordenar lo nuevo ---
$plan = @(PlanOrden $Source)
$mover = @($plan | Where-Object { $_.A -and $_.De -ne $_.A })
$plan | Where-Object Motivo | ForEach-Object { Write-Warning "$($_.Motivo), no se toca ni se envia: $($_.De)" }
Pendientes $plan $Source
if ($mover.Count -gt 0 -and $Max -lt 0) {
  $txt = Join-Path $PSScriptRoot "plan-orden.txt"
  $mover | ForEach-Object { "$($_.De)`r`n   -> $($_.A)" } | Set-Content -LiteralPath $txt -Encoding UTF8
  Write-Host "`n$($mover.Count) videos por renombrar y mover. Ejemplos:"
  $mover | Select-Object -First 5 | ForEach-Object { Write-Host "  $(Split-Path $_.De -Leaf)  ->  $($_.A.Substring($Source.Length + 1))" }
  Write-Host "Lista completa: $txt"
  if ((Read-Host "Ordenar ahora? (s/N)") -eq "s") { Ordenar $plan $Source (Join-Path $PSScriptRoot "renombrados.csv") }
  else { $noOrdenar = $true }
}
}

$sshOpt = @("-i",$Key,"-o","BatchMode=yes","-o","ConnectTimeout=10")

& ssh -n @sshOpt $Remote "true"
if ($LASTEXITCODE -ne 0) {
  if ($Todo -or $Subir) { Write-Host "No se pudo conectar con la Pi."; exit 1 }   # sin consola no hay donde escribir
  Write-Host "No entra con la clave. Te pido la contrasena UNA vez para instalarla..."
  Get-Content "$Key.pub" | & ssh $Remote "mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
  & ssh -n @sshOpt $Remote "true"
  if ($LASTEXITCODE -ne 0) { Write-Host "No se pudo conectar con la Pi."; exit 1 }
}

# --- Que hay en la Pi ---
# El catalogo bueno es el de la Pi: se trae y se quitan los que ya no estan
$tmpCat = Join-Path $env:TEMP "catalogo-tv-$PID.json"
function LeerPi {
  $script:enPi = @{}
  $lista = & ssh -n @sshOpt $Remote "mkdir -p $RemoteDir && cd $RemoteDir && find . -mindepth 3 -maxdepth 3 -name '*.ts' -size +0 ! -path '*.part/*' | cut -d/ -f2,3 | sort | uniq -c"
  if ($LASTEXITCODE -ne 0) { Write-Warning "No pude leer la Pi."; return $false }
  foreach ($l in $lista) { $n, $rel = $l.Trim() -split ' ', 2; $script:enPi[$rel] = [int]$n }
  $nuevo = [ordered]@{}
  & ssh -n @sshOpt $Remote "test -f $RemoteCat"
  if ($LASTEXITCODE -eq 0) {
    & scp @sshOpt -q "${Remote}:$RemoteCat" $tmpCat
    if ($LASTEXITCODE -ne 0) { Write-Warning "No pude leer el catalogo de la Pi."; return $false }
    $old = Get-Content -LiteralPath $tmpCat -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    foreach ($p in $old.PSObject.Properties) { if ($script:enPi[$p.Name] -eq @($p.Value.segs).Count) { $nuevo[$p.Name] = $p.Value } }
  }
  $script:cat = $nuevo
  return $true
}

function Publicar($rel) {
  $segs = @(Segmentos (Join-Path $Dest $rel))
  if ($segs.Count -eq 0) { return $true }
  $cat[$rel] = [ordered]@{ serie = $rel.Split('/')[0]; dur = [math]::Round(($segs | Measure-Object -Sum).Sum,3); segs = $segs }
  [IO.File]::WriteAllText($tmpCat, ($cat | ConvertTo-Json -Depth 5 -Compress), (New-Object Text.UTF8Encoding($false)))
  & scp @sshOpt -q $tmpCat "${Remote}:$RemoteCat.tmp" | Out-Host
  if ($LASTEXITCODE -ne 0) { return $false }
  & ssh -n @sshOpt $Remote "mv $RemoteCat.tmp $RemoteCat" | Out-Host
  return ($LASTEXITCODE -eq 0)
}

# canales.json vive en la Pi: se trae, se anaden las series nuevas y se sube (con copia .bak)
function ActualizarCanales {
  if ($cat.Count -eq 0) { return }
  $rc = $RemoteCat -replace '[^/]+$','canales.json'
  $tmp = Join-Path $env:TEMP "canales-tv.json"
  & scp @sshOpt -q "${Remote}:$rc" $tmp
  if ($LASTEXITCODE -ne 0) { Write-Warning "No pude leer canales.json"; return }
  $cfg = Get-Content -LiteralPath $tmp -Raw -Encoding UTF8 | ConvertFrom-Json
  $nuevas = @(AddSeries $cfg @($cat.Values | ForEach-Object { $_.serie } | Sort-Object -Unique))
  if ($nuevas.Count -eq 0) { return }
  [IO.File]::WriteAllText($tmp, ($cfg | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
  & scp @sshOpt -q $tmp "${Remote}:$rc.tmp"
  if ($LASTEXITCODE -eq 0) { & ssh -n @sshOpt $Remote "cp $rc $rc.bak && mv $rc.tmp $rc" }
  if ($LASTEXITCODE -eq 0) { Write-Host "Anadido a canales: $($nuevas -join ', ')" } else { Write-Warning "No pude subir canales.json" }
}

# Registro de lo que hay en la Pi (solo informativo: la verdad siempre es la Pi)
function Registro { @($cat.Keys | Sort-Object) | Set-Content -LiteralPath (Join-Path $PSScriptRoot "en-la-pi.txt") -Encoding UTF8 }

# scp -r con % (trozos .ts ya en la Pi) y aviso si se queda parado. Devuelve el codigo de salida de scp
function EnviarConBarra($out, $dest, $total, $rel) {
  $p = Start-Process scp -ArgumentList (@($sshOpt) + @("-q","-r","`"$out`"","`"${Remote}:$dest`"")) -NoNewWindow -PassThru
  $ult = -1; $desde = Get-Date
  while (-not $p.WaitForExit(5000)) {
    $n = [int](& ssh -n @sshOpt $Remote "find $dest -name '*.ts' -size +0 2>/dev/null | wc -l")
    if ($n -ne $ult) { $ult = $n; $desde = Get-Date }
    $quieto = [int]((Get-Date) - $desde).TotalSeconds
    $pct = if ($total -gt 0) { [Math]::Min(100, [int](100 * $n / $total)) } else { 0 }
    Write-Host "Progreso $rel $pct% ($n/$total) sin avance ${quieto}s"   # lo lee app.ps1 (Subir va a un log, Write-Progress no sale)
  }
  return $p.ExitCode
}

# --- Ventana de subida: vacia la cola mientras la principal siga abierta ---
# Es la unica que escribe en la Pi (videos, catalogo y canales)
function Subida {
  if (-not (LeerPi)) { return }
  # capitulos que estan enteros en la Pi pero no llegaron al catalogo
  foreach ($rel in @($enPi.Keys)) {
    if (-not $cat.Contains($rel) -and @(Segmentos (Join-Path $Dest $rel)).Count -eq $enPi[$rel]) { [void](Publicar $rel) }
  }
  Registro
  ActualizarCanales
  $avisado = $false
  while ($true) {
    $sigue = Ocupado "canal-tv"   # se mira antes que la cola, para no dejarse el ultimo
    $cola = @(Cola $Dest); $fallos = 0
    foreach ($rel in $cola) {
      $out = Join-Path $Dest $rel
      if (-not $cat.Contains($rel) -or @(Lista $rehacer) -contains $rel) {
        Write-Host "`nSubiendo $rel" -ForegroundColor Cyan
        $rd = "$RemoteDir/$rel"
        & ssh -n @sshOpt $Remote "rm -rf $rd.part && mkdir -p $RemoteDir/$($rel.Split('/')[0])"
        if ($LASTEXITCODE -eq 0) { $LASTEXITCODE = (EnviarConBarra $out "$rd.part" @(Segmentos $out).Count $rel) }
        if ($LASTEXITCODE -eq 0) { & ssh -n @sshOpt $Remote "rm -rf $rd && mv $rd.part $rd" }
        $alli = 0
        if ($LASTEXITCODE -eq 0) { $alli = [int](& ssh -n @sshOpt $Remote "find $rd -name '*.ts' -size +0 | wc -l") }
        if ($alli -ne @(Segmentos $out).Count -or -not (Publicar $rel)) { Write-Warning "FALLO al enviar $rel (se reintenta)"; $fallos++; continue }
        if (@(Lista $rehacer) -contains $rel) { Quitar $rehacer $rel }
        Write-Host "OK en la Pi: $rel  (quedan $(@(Cola $Dest).Count - 1) en cola)" -ForegroundColor Green
      }
      Remove-Item -LiteralPath $out -Recurse -Force
      Registro
      ActualizarCanales
      $avisado = $false
    }
    if (-not $sigue -and ($fallos -gt 0 -or $cola.Count -eq 0)) { break }
    if ($fallos -gt 0) { Start-Sleep 60 }
    elseif ($cola.Count -eq 0) {
      if (-not $avisado) { Write-Host "Cola vacia, esperando..."; $avisado = $true }
      Start-Sleep 10
    }
  }
  Write-Host "`nSubida terminada. En cola sin enviar: $(@(Cola $Dest).Count)"
  & ssh -n @sshOpt $Remote "du -sh $RemoteDir; df -h / | tail -1; vcgencmd get_throttled"
}
if ($Subir) { Subida; $unico.ReleaseMutex(); return }

function AbrirSubida {
  if ($SinSubida -or (Ocupado "canal-tv-subir")) { return }
  $a = "-NoProfile -NoExit -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Subir -Dest `"$Dest`" -Remote $Remote -RemoteDir $RemoteDir -RemoteCat $RemoteCat -Key `"$Key`""
  Start-Process powershell -ArgumentList $a
}

# --- Que falta ---
# Falta lo que no este en la Pi ni en la cola. Uno de cada serie por turno.
function Faltan($plan, [switch]$Callado) {
  $script:piOk = $false
  $todos = foreach ($p in $plan) {
    if (-not $p.A) { continue }
    $slug = Slug $p.Serie
    [pscustomobject]@{ Serie = $slug; Rel = "$slug/$($p.Id)"; File = $p.De; Name = (Split-Path $p.De -Leaf); Orden = 0 }
  }
  $todos = @($todos | Sort-Object Rel)
  $orden = @{}; foreach ($e in $todos) { $e.Orden = [int]$orden[$e.Serie]; $orden[$e.Serie] = 1 + $e.Orden }
  # la cola se lee antes que la Pi: lo que se suba entre medias ya sale en el catalogo
  $enCola = @(Cola $Dest)
  if (-not (LeerPi)) { return }
  $script:piOk = $true
  if (-not $Callado) { Write-Host "" }
  $otraVez = @(Lista $rehacer)   # se lee despues de la cola: la subida quita de aqui antes de vaciarla
  $todos | Where-Object { -not $Callado } | Group-Object Serie | ForEach-Object {
    $f = @($_.Group | Where-Object { -not $cat.Contains($_.Rel) -or $otraVez -contains $_.Rel }).Count
    Write-Host ("{0,-20} {1,4} en el PC   {2,4} por enviar" -f $_.Name, $_.Count, $f)
  }
  $todos | Where-Object { (-not $cat.Contains($_.Rel) -or $otraVez -contains $_.Rel) -and $enCola -notcontains $_.Rel } |
    Sort-Object @{e={ $otraVez -notcontains $_.Rel }}, Orden, Serie   # los que hay que rehacer, primero
}

# restos a medias de una ejecucion cortada
if ($Max -ne 0) { Limpiar $Dest @() }

$faltan = @(Faltan $plan)
Write-Host ("`nPor convertir: {0}   En cola de subida: {1}" -f $faltan.Count, @(Cola $Dest).Count)
if ($Max -eq 0) { exit 0 }

$vigilar = $false
if ($Max -lt 0) {
  $r = Read-Host "Cuantos convierto y envio? (Enter = todos y vigilar la carpeta, 0 = salir)"
  if ($r -eq "") { $Max = [int]::MaxValue; $vigilar = $Cada -gt 0 } elseif ($r -match '^[1-9]\d*$') { $Max = [int]$r } else { exit 0 }
}

if ($Todo) { $vigilar = $Cada -gt 0 }
if (-not $Potencia) {
  $Potencia = "alta"
  if (-not $Todo -and ($vigilar -or $Max -ne [int]::MaxValue)) {
    if ((Read-Host "Potencia? (1 = baja, en segundo plano; Enter = alta, a tope)") -eq "1") { $Potencia = "baja" }
  }
}
if ($Potencia -eq "baja") { $Paralelo = 1 }
Write-Host "Potencia $Potencia"

# --- Convertir; la otra ventana va subiendo ---
AbrirSubida
$malos = @{}   # los que fallaron no se reintentan hasta que cambie el archivo
function Marca($file) { $f = Get-Item -LiteralPath $file; "$file|$($f.Length)|$($f.LastWriteTimeUtc.Ticks)" }
function Convertibles($lista) {
  $lista | Where-Object { (Test-Path -LiteralPath $_.File) -and (Listo $_.File) -and -not $malos[(Marca $_.File)] }
}
# Vuelve a mirar TV\: ordena lo nuevo (solo lo que ya no se esta escribiendo) y calcula que falta
function Revisar {
  $plan = @(PlanOrden $Source)
  Pendientes $plan $Source
  if (-not $noOrdenar) {
    $nuevos = @($plan | Where-Object { $_.A -and $_.A -ne $_.De -and (Listo $_.De) })
    if ($nuevos.Count -gt 0) {
      Write-Host "Ordenando $($nuevos.Count) videos nuevos"
      Ordenar $nuevos $Source (Join-Path $PSScriptRoot "renombrados.csv")
    }
  }
  $f = @(Faltan $plan -Callado)
  if ($piOk) { @{ Cola = @(Convertibles $f) } }
}
$revisar = $null
if ($vigilar) { $revisar = { Revisar } }
if ($Todo) { $r = Revisar; $faltan = @(if ($r) { $r.Cola }) }   # ordenar antes de empezar
while ($true) {
  $cola = @(Convertibles $faltan | Select-Object -First $Max)
  if ($cola.Count -gt 0) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $fallos = @(Convertir $cola $Dest $video $Paralelo { AbrirSubida } $revisar)   # reabre la subida si se cerro
    foreach ($e in $fallos) { $malos[(Marca $e.File)] = $true }
    Write-Host ("`nTerminado en {0:d\d\ hh\:mm\:ss}, fallos: {1}" -f $sw.Elapsed, $fallos.Count)
    $fallos | ForEach-Object { Write-Host "  - $($_.Name)" }
  }
  if (-not $vigilar) { break }
  Write-Host "`nVuelvo a mirar TV\ en $Cada min (cierra la ventana para salir)."
  Start-Sleep ($Cada * 60)
  $r = Revisar
  $faltan = @(if ($r) { $r.Cola })
}
$unico.ReleaseMutex()
