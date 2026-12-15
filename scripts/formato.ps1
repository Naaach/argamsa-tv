# Revisar formato: ensena cada video 4:3 o 5:4 tal cual, en 4:3 y en 16:9, y apunta lo que decidas.
# Solo ASCII (Windows PowerShell 5.1); los acentos van como &#...; en el XAML.
param([switch]$Test, [string]$Foto)  # -Foto: captura la primera pregunta y sale sin guardar nada
$raiz = Split-Path $PSScriptRoot
$exts = ".mkv",".mp4",".avi",".m4v",".mov"
# Se reutilizan las funciones de tv.ps1 sin ejecutarlo
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot "tv.ps1"), [ref]$null, [ref]$null)
$ast.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] }, $false) |
  Where-Object { "Slug","EpId","PlanOrden","Lista","Ocupado" -contains $_.Name } | ForEach-Object { Invoke-Expression $_.Extent.Text }

# Proporcion con la que se ve ahora (ancho / alto)
function Proporcion([int]$w, [int]$h, [string]$sar) {
  $s = 1.0
  if ($sar -match '^(\d+):(\d+)$' -and [double]$Matches[1] -gt 0 -and [double]$Matches[2] -gt 0) { $s = [double]$Matches[1] / [double]$Matches[2] }
  if ($h -le 0) { return 0.0 }
  return $w * $s / $h
}
function Sospechoso([int]$w, [int]$h, [string]$sar) { $p = Proporcion $w $h $sar; return ($p -gt 0 -and $p -lt 1.5) }

# Una pregunta por serie, temporada y tamano. Primero los mas apretados (5:4), luego las series que mezclan formatos
function Grupos($videos) {
  $mezcla = @($videos | Where-Object { -not $_.Mal } | ForEach-Object { $_.Rel.Split('/')[0] } | Sort-Object -Unique)
  $videos | Where-Object Mal | Group-Object { "$($_.Rel.Substring(0, $_.Rel.LastIndexOf('e'))) $($_.Tam)" } |
    Sort-Object @{e={ -not ($_.Group[0].Forma -gt 0 -and $_.Group[0].Forma -lt 1.3) }}, @{e={ $mezcla -notcontains $_.Group[0].Rel.Split('/')[0] }}, Name | ForEach-Object { ,@($_.Group | Sort-Object Rel) }
}

# Guarda la decision. $forma = "16:9", "4:3" o "" (bien como esta); $carpeta = donde estan las listas
function Decidir($grupo, [string]$forma, [string]$carpeta) {
  $rels = @($grupo | ForEach-Object { $_.Rel })
  $poner = @{ "" = @("formato-ok.txt"); "16:9" = @("panoramicos.txt","rehacer.txt"); "4:3" = @("cuatrotercios.txt","rehacer.txt") }[$forma]
  foreach ($l in "formato-ok.txt","panoramicos.txt","cuatrotercios.txt","rehacer.txt") {
    $f = Join-Path $carpeta $l
    if ($poner -contains $l) { Set-Content -LiteralPath $f -Value @(@(Lista $f) + $rels | Sort-Object -Unique) }
    elseif ($forma -and $l -ne "rehacer.txt" -and (Test-Path -LiteralPath $f)) { Set-Content -LiteralPath $f -Value @(Lista $f | Where-Object { $rels -notcontains $_ }) }
  }
}

if ($Test) {
  if (-not (Sospechoso 960 720 "1:1") -or -not (Sospechoso 720 576 "N/A") -or (Sospechoso 640 480 "33:25") -or (Sospechoso 1280 720 "1:1")) { throw "Sospechoso mal" }
  $v = @("a/s01e01 1","b/s01e01 1","b/s01e02 1","b/s02e01 0") | ForEach-Object { $p = $_.Split(' '); [pscustomobject]@{ Rel = $p[0]; Tam = "x"; Mal = $p[1] -eq "1" } }
  $g = @(Grupos $v)
  if ($g.Count -ne 2 -or $g[0].Count -ne 2 -or $g[0][0].Rel -ne "b/s01e01") { throw "Grupos mal" }
  $d = Join-Path $env:TEMP ("tv-test-" + [guid]::NewGuid()); New-Item -ItemType Directory $d | Out-Null
  Decidir $g[0] "4:3" $d; Decidir $g[1] "" $d; Decidir $g[0] "16:9" $d
  if (@(Lista "$d\cuatrotercios.txt").Count) { throw "Decidir no quita la forma anterior" }
  $ok = "$(Lista "$d\panoramicos.txt")" -eq "b/s01e01 b/s01e02" -and "$(Lista "$d\rehacer.txt")" -eq "b/s01e01 b/s01e02" -and "$(Lista "$d\formato-ok.txt")" -eq "a/s01e01"
  Remove-Item -LiteralPath $d -Recurse -Force
  if (-not $ok) { throw "Decidir mal" }
  Write-Host "Test OK"; exit 0
}

Add-Type -AssemblyName PresentationFramework
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
  Title="Revisar formato - Argamasa TV" Width="1280" Height="560" Background="#0E0F14" FontFamily="Segoe UI" WindowStartupLocation="CenterScreen">
  <Window.Resources>
    <Style TargetType="TextBlock"><Setter Property="Foreground" Value="#F2F2F5"/></Style>
    <Style TargetType="Button"><Setter Property="Padding" Value="22,10"/><Setter Property="Margin" Value="0,0,12,0"/><Setter Property="FontSize" Value="14"/></Style>
  </Window.Resources>
  <DockPanel Margin="20">
    <StackPanel DockPanel.Dock="Top" Margin="0,0,0,14">
      <TextBlock x:Name="Titulo" Text="Analizando videos..." FontSize="22" FontWeight="Bold"/>
      <TextBlock x:Name="Detalle" Text=" " Foreground="#A9ADBD" TextWrapping="Wrap"/>
    </StackPanel>
    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,16,0,0">
      <Button x:Name="Bien" Content="1 &#183; Bien como est&#225;" IsEnabled="False"/>
      <Button x:Name="Cuatro" Content="2 &#183; Rehacer en 4:3" IsEnabled="False"/>
      <Button x:Name="Ancho" Content="3 &#183; Rehacer en 16:9" IsEnabled="False" Background="#FFD23F" FontWeight="Bold"/>
      <Button x:Name="Otra" Content="Otro fotograma" IsEnabled="False"/>
      <Button x:Name="Luego" Content="Decidir luego" IsEnabled="False"/>
      <CheckBox x:Name="Todos" IsChecked="True" VerticalAlignment="Center" Foreground="#F2F2F5"/>
    </StackPanel>
    <Grid>
      <Grid.ColumnDefinitions><ColumnDefinition Width="3*"/><ColumnDefinition Width="12"/><ColumnDefinition Width="3*"/><ColumnDefinition Width="12"/><ColumnDefinition Width="4*"/></Grid.ColumnDefinitions>
      <DockPanel><TextBlock DockPanel.Dock="Top" Text="Como est&#225;" Margin="0,0,0,6"/><Image x:Name="Antes"/></DockPanel>
      <DockPanel Grid.Column="2"><TextBlock DockPanel.Dock="Top" Text="En 4:3" Margin="0,0,0,6"/><Image x:Name="Medio"/></DockPanel>
      <DockPanel Grid.Column="4"><TextBlock DockPanel.Dock="Top" Text="En 16:9" Margin="0,0,0,6"/><Image x:Name="Despues"/></DockPanel>
    </Grid>
  </DockPanel>
</Window>
'@
$win = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $xaml))
$ui = @{}
"Titulo","Detalle","Bien","Cuatro","Medio","Ancho","Otra","Luego","Todos","Antes","Despues" | ForEach-Object { $ui[$_] = $win.FindName($_) }

# Deja que la ventana se repinte mientras se analiza
function Pintar { $win.Dispatcher.Invoke([Action]{}, [Windows.Threading.DispatcherPriority]::Background) }

function Foto1([string]$file, [double]$seg, [string]$filtro) {
  $png = Join-Path $env:TEMP "formato-$PID.png"
  Remove-Item -LiteralPath $png -ErrorAction SilentlyContinue
  & ffmpeg -nostdin -loglevel quiet -y -ss ([int]$seg) -i $file -frames:v 1 -vf $filtro $png
  if (-not (Test-Path -LiteralPath $png)) { return $null }
  $b = New-Object Windows.Media.Imaging.BitmapImage
  $b.BeginInit(); $b.CacheOption = 'OnLoad'; $b.CreateOptions = 'IgnoreImageCache'; $b.UriSource = [Uri]$png; $b.EndInit()
  return $b
}

# Lo ya marcado no se vuelve a preguntar: se dice cuanto falta por rehacer
function Pendientes {
  $n = @(Lista (Join-Path $PSScriptRoot "rehacer.txt")).Count
  if ($n) { "Ya marcados y sin rehacer: $n (pulsa Empezar en la aplicacion)." }
}

function Mostrar {
  if ($script:n -ge $script:grupos.Count) {
    $ui.Titulo.Text = "No queda nada por revisar"
    $ui.Detalle.Text = "$(Pendientes)"
    "Bien","Cuatro","Ancho","Otra","Luego" | ForEach-Object { $ui[$_].IsEnabled = $false }
    $ui.Todos.Visibility = 'Collapsed'; $ui.Antes.Source = $null; $ui.Medio.Source = $null; $ui.Despues.Source = $null
    return
  }
  $g = $script:grupos[$script:n]; $v = $g[0]
  $ui.Titulo.Text = "$($v.Serie) - temporada $([int]($v.Rel -replace '.*/s(\d+)e.*','$1'))"
  $ui.Detalle.Text = "$($v.Rel.ToUpper())  ($($v.Tam))   -   pregunta $($script:n + 1) de $($script:grupos.Count)   $(Pendientes)"
  $ui.Todos.Content = "Aplicar a los $($g.Count) cap$([char]0xED)tulos de la temporada con este tama$([char]0xF1)o"
  $ui.Todos.Visibility = if ($g.Count -gt 1) { 'Visible' } else { 'Collapsed' }
  $seg = $v.Dur * $script:donde
  $ui.Antes.Source = Foto1 $v.File $seg "scale='trunc(iw*sar/2)*2':ih,setsar=1,scale=-2:360"
  # si ya es 4:3 no hay nada que cambiar con ese boton
  $ui.Cuatro.IsEnabled = [Math]::Abs($v.Forma - 4/3) -gt 0.02
  $ui.Medio.Source = Foto1 $v.File $seg "scale=480:360,setsar=1"
  $ui.Despues.Source = Foto1 $v.File $seg "scale=640:360,setsar=1"
}

function Siguiente($forma) {
  $g = $script:grupos[$script:n]
  if ($ui.Todos.IsChecked) { $ahora = $g; $resto = @() } else { $ahora = @($g[0]); $resto = @($g | Select-Object -Skip 1) }
  if ($null -ne $forma) {
    if ($forma) {
      if ((Ocupado "canal-tv") -or (Ocupado "canal-tv-subir")) {
        [void][Windows.MessageBox]::Show("Para primero la conversion y la subida.", "Argamasa TV"); return
      }
      # una conversion vieja esperando a subirse se descarta para que se vuelva a hacer
      foreach ($v in $ahora) {
        $h = Join-Path $raiz ("hls\" + $v.Rel.Replace('/','\'))
        if (Test-Path -LiteralPath $h) { Remove-Item -LiteralPath $h -Recurse -Force }
      }
    }
    Decidir $ahora $forma $PSScriptRoot
  }
  if ($resto.Count) { $script:grupos[$script:n] = $resto } else { $script:n++ }
  $script:donde = 0.3
  Mostrar
}

$ui.Bien.Add_Click({ Siguiente "" })
$ui.Cuatro.Add_Click({ Siguiente "4:3" })
$ui.Ancho.Add_Click({ Siguiente "16:9" })
$ui.Luego.Add_Click({ Siguiente $null })
$ui.Otra.Add_Click({ $script:donde = ($script:donde + 0.17) % 0.9; Mostrar })
$win.Add_KeyDown({ param($s, $e)
  if (-not $ui.Bien.IsEnabled) { return }
  if ($e.Key -eq 'D1' -or $e.Key -eq 'NumPad1') { Siguiente "" }
  if (($e.Key -eq 'D2' -or $e.Key -eq 'NumPad2') -and $ui.Cuatro.IsEnabled) { Siguiente "4:3" }
  if ($e.Key -eq 'D3' -or $e.Key -eq 'NumPad3') { Siguiente "16:9" }
})

$win.Add_ContentRendered({
  $hechos = @("panoramicos.txt","cuatrotercios.txt","formato-ok.txt" | ForEach-Object { Lista (Join-Path $PSScriptRoot $_) })
  $plan = @(PlanOrden (Join-Path $raiz "TV") | Where-Object A)
  $i = 0
  $videos = foreach ($p in $plan) {
    if ($i++ % 20 -eq 0) { $ui.Detalle.Text = "$i de $($plan.Count)"; Pintar }
    if (-not $win.IsVisible) { return }
    $rel = "$(Slug $p.Serie)/$($p.Id)"
    $j = (& ffprobe -v error -select_streams v:0 -show_entries "stream=width,height,sample_aspect_ratio:format=duration" -of json $p.De) -join "" | ConvertFrom-Json
    $st = @($j.streams)[0]
    if (-not $st) { continue }   # ilegible
    $mal = (Sospechoso $st.width $st.height $st.sample_aspect_ratio)
    if ($mal -and $hechos -contains $rel) { continue }
    [pscustomobject]@{ Rel = $rel; Serie = $p.Serie; File = $p.De; Tam = "$($st.width)x$($st.height)"; Forma = (Proporcion $st.width $st.height $st.sample_aspect_ratio); Dur = [double]$j.format.duration; Mal = $mal }
  }
  $script:grupos = @(Grupos $videos); $script:n = 0; $script:donde = 0.3
  "Bien","Ancho","Otra","Luego" | ForEach-Object { $ui[$_].IsEnabled = $true }   # "Cuatro" lo activa Mostrar
  Mostrar
  if ($Foto) {
    Pintar; Start-Sleep -Milliseconds 500; Pintar
    $img = New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$win.ActualWidth), ([int]$win.ActualHeight), 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
    $img.Render($win)
    $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($img))
    $f = [IO.File]::Create($Foto); $enc.Save($f); $f.Close()
    $win.Close()
  }
})
[void]$win.ShowDialog()
