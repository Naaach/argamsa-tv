# Ventana de Argamasa TV: lanza tv.ps1 (convertir y subir) sin consolas y ensena como va.
# Solo ASCII (Windows PowerShell 5.1); los acentos van como &#...; en el XAML.
param([switch]$Test, [string]$Foto)  # -Foto: guarda una captura de la ventana con datos de ejemplo
$raiz = Split-Path $PSScriptRoot
$hls = Join-Path $raiz "hls"
$tv = Join-Path $PSScriptRoot "tv.ps1"
$clave = "$env:USERPROFILE\.ssh\clave-pi"

# Traduce una linea de tv.ps1 a lo que hay que cambiar en la ventana
function Leer([string]$l) {
  if ($l -match 'convirtiendo (\S+( \(reemplazo\))?)\s+<-') { return @{ Estado = "Convirtiendo"; Log = "Empieza $($Matches[1])" } }
  if ($l -match '^Listo (\S+)\s+(\d+)/(\d+), quedan ~(.+)$') { return @{ Hechos = [int]$Matches[2]; Total = [int]$Matches[3]; Resto = $Matches[4]; Log = "Listo $($Matches[1])" } }
  if ($l -match '^Subiendo (\S+)') { return @{ Estado = "Subiendo $($Matches[1])"; Log = "Subiendo $($Matches[1])" } }
  if ($l -match '^Progreso (\S+) (\d+)% \((\d+)/(\d+)\) sin avance (\d+)s') { $q = if ([int]$Matches[5] -ge 30) { " - SIN AVANCE $($Matches[5])s" } else { "" }; return @{ Estado = "Subiendo $($Matches[1]) $($Matches[2])% ($($Matches[3])/$($Matches[4]))$q" } }
  if ($l -match '^OK en la Pi: (\S+)') { return @{ Log = "En la Pi: $($Matches[1])" } }
  if ($l -match '^Cola vacia') { return @{ Estado = "Esperando videos convertidos" } }
  if ($l -match '^Vuelvo a mirar') { return @{ Estado = "Todo convertido. Esperando videos nuevos" } }
  if ($l -match '^Subida terminada') { return @{ Estado = "Subida terminada"; Log = $l } }
  if ($l -match '^(ADVERTENCIA|WARNING|Ya hay otra|No se pudo|Falta |No existe)') { return @{ Log = $l; Aviso = $true } }
  if ($l -match '^(Ordenando|Anadido|Video:|Potencia|Por convertir)') { return @{ Log = $l } }
}

# faltan.json -> filas para la lista (solo lectura; sin archivo o roto = $null)
function Filas([string]$ruta) {
  if (-not (Test-Path -LiteralPath $ruta)) { return $null }
  try { $j = Get-Content -LiteralPath $ruta -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return $null }
  if (-not $j -or $null -eq $j.series) { return $null }
  [pscustomobject]@{ Generado = $j.generado; Filas = @($j.series | ForEach-Object {
    $f = @($_.faltan)
    [pscustomobject]@{ Nombre = $_.nombre; Tengo = [int]$_.tengo; Total = [int]$_.total; Faltan = $f.Count; Ids = $f
      Temps = @($_.temporadas | ForEach-Object { "Temporada $($_.n): $($_.tengo)/$($_.total)" + $(if (@($_.faltan).Count) { "   faltan " + (@($_.faltan) -join ", ") }) }) }
  }) }
}

# Procesos que dejo una ventana anterior (los lanza Lanzar, por cmd): bloquean los de esta
function Sobras($procesos) {
  $procesos | Where-Object { $_.Name -eq 'cmd.exe' -and $_.CommandLine -match 'tv\.ps1"? -(Todo|Subir)' }
}

if ($Test) {
  $p = @([pscustomobject]@{ Name = "cmd.exe"; CommandLine = 'cmd /d /c "powershell -File "D:\x\tv.ps1" -Todo -SinSubida > "a.log""' },
         [pscustomobject]@{ Name = "powershell.exe"; CommandLine = 'powershell -NoExit -File "D:\x\tv.ps1" -Subir' })
  if (@(Sobras $p).Count -ne 1) { throw "Sobras mal" }
  $a = Leer "Listo futurama/s03e17   156/368, quedan ~0d 02:50h"
  if ($a.Hechos -ne 156 -or $a.Total -ne 368 -or $a.Resto -ne "0d 02:50h") { throw "Leer Listo mal" }
  if ((Leer "[157/368] convirtiendo southpark/s04e01  <-  x.avi").Estado -ne "Convirtiendo") { throw "Leer convirtiendo mal" }
  if (-not (Leer "ADVERTENCIA: FALLO al convertir").Aviso -or (Leer "[mpeg4 @ 01] marker")) { throw "Leer ruido mal" }
  if ((Leer "[1/9] convirtiendo a/s01e01 (reemplazo)  <-  x.avi").Log -ne "Empieza a/s01e01 (reemplazo)") { throw "Leer reemplazo mal" }
  $tj = Join-Path $env:TEMP "argamasa-faltan-test.json"
  '{"generado":"2026-01-02 03:04","series":[{"carpeta":"F","nombre":"Futurama","tmdb":615,"tengo":1,"total":2,"faltan":["s01e02"],"temporadas":[{"n":1,"tengo":1,"total":2,"faltan":["s01e02"]}]},{"carpeta":"G","nombre":"G","tmdb":1,"tengo":0,"total":0,"faltan":[],"temporadas":[]}]}' | Set-Content -LiteralPath $tj -Encoding UTF8
  $r = Filas $tj; Remove-Item -LiteralPath $tj
  if ($r.Filas.Count -ne 2 -or $r.Filas[0].Faltan -ne 1 -or $r.Filas[0].Ids[0] -ne "s01e02" -or $r.Filas[0].Temps[0] -ne "Temporada 1: 1/2   faltan s01e02" -or $r.Filas[1].Faltan -ne 0) { throw "Filas mal" }
  if ($null -ne (Filas (Join-Path $env:TEMP "no-existe-faltan.json"))) { throw "Filas sin archivo mal" }
  Write-Host "Test OK"; exit 0
}

Add-Type -AssemblyName PresentationFramework
$errores = Join-Path $env:TEMP "argamasa-error.log"
$una = New-Object Threading.Mutex($false, "canal-tv-app")
if (-not $Foto) {
  try { $mia = $una.WaitOne(0) } catch [Threading.AbandonedMutexException] { $mia = $true }
  if (-not $mia) { [void][Windows.MessageBox]::Show("Argamasa TV ya esta abierta. Mira en la barra de tareas.", "Argamasa TV"); exit }
}
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
  Title="Argamasa TV" Width="980" Height="660" MinWidth="760" MinHeight="480" Background="#0E0F14" FontFamily="Segoe UI" WindowStartupLocation="CenterScreen">
  <Window.Resources>
    <Style TargetType="TextBlock"><Setter Property="Foreground" Value="#F2F2F5"/></Style>
    <Style TargetType="RadioButton"><Setter Property="Foreground" Value="#F2F2F5"/><Setter Property="VerticalContentAlignment" Value="Center"/><Setter Property="Margin" Value="0,0,16,0"/></Style>
    <Style TargetType="ProgressBar"><Setter Property="Height" Value="8"/><Setter Property="Foreground" Value="#FFD23F"/><Setter Property="Background" Value="#2A2D3A"/><Setter Property="BorderThickness" Value="0"/></Style>
    <Style TargetType="ListBox"><Setter Property="Background" Value="Transparent"/><Setter Property="BorderThickness" Value="0"/><Setter Property="Foreground" Value="#C9CCD8"/><Setter Property="ScrollViewer.HorizontalScrollBarVisibility" Value="Disabled"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/></Style>
    <Style x:Key="Panel" TargetType="Border"><Setter Property="Background" Value="#1A1C25"/><Setter Property="CornerRadius" Value="12"/><Setter Property="Padding" Value="18"/></Style>
  </Window.Resources>
  <DockPanel Margin="18">
    <StackPanel DockPanel.Dock="Top" Orientation="Horizontal" Margin="0,0,0,12">
      <RadioButton x:Name="VerCanal" Content="Conversi&#243;n" IsChecked="True"/>
      <RadioButton x:Name="VerSeries" Content="Mis series"/>
    </StackPanel>
    <DockPanel DockPanel.Dock="Top" Margin="0,0,0,16">
      <Button x:Name="Boton" DockPanel.Dock="Right" Content="Empezar" Padding="28,10" FontSize="15" FontWeight="Bold" Background="#FFD23F" Foreground="#111111" BorderThickness="0"/>
      <Button x:Name="EstadoPi" DockPanel.Dock="Right" Content="Estado de la Pi" Padding="14,10" Margin="0,0,12,0" ToolTip="Resumen de la Raspberry por SSH: temperatura, voltaje, memoria, disco, Wi-Fi"/>
      <Button x:Name="SoloSubir" DockPanel.Dock="Right" Content="Solo subir" Padding="14,10" Margin="0,0,12,0" ToolTip="Sube a la Pi lo que ya est&#225; convertido y pendiente, sin convertir nada m&#225;s"/>
      <Button x:Name="Formato" DockPanel.Dock="Right" Content="Revisar formato" Padding="14,10" Margin="0,0,12,0" ToolTip="Para videos que salen aplastados. Con la conversi&#243;n parada"/>
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" Margin="0,0,12,0">
        <TextBlock Text="Potencia" VerticalAlignment="Center" Foreground="#A9ADBD" Margin="0,0,12,0"/>
        <RadioButton x:Name="Alta" Content="Alta" IsChecked="True" ToolTip="A tope: dos cap&#237;tulos a la vez"/>
        <RadioButton x:Name="Baja" Content="Baja" ToolTip="En segundo plano: se calienta menos y tarda m&#225;s"/>
      </StackPanel>
      <TextBlock FontSize="26" FontWeight="Bold">Argamasa <Run Foreground="#FFD23F">TV</Run></TextBlock>
    </DockPanel>
    <Grid>
    <Grid x:Name="VistaCanal">
      <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="16"/><ColumnDefinition/></Grid.ColumnDefinitions>
      <Border Style="{StaticResource Panel}">
        <DockPanel>
          <StackPanel DockPanel.Dock="Top">
            <TextBlock Text="CONVERSI&#211;N" FontWeight="Bold" Foreground="#FFD23F"/>
            <TextBlock x:Name="CEstado" Text="Parado" FontSize="19" Margin="0,4,0,10" TextWrapping="Wrap"/>
            <ProgressBar x:Name="Barra"/>
            <TextBlock x:Name="CResto" Text=" " Foreground="#A9ADBD" Margin="0,6,0,8"/>
            <ListBox x:Name="CAhora" MinHeight="56"/>
            <TextBlock Text="Actividad" Foreground="#A9ADBD" Margin="0,10,0,4"/>
          </StackPanel>
          <ListBox x:Name="CLog"/>
        </DockPanel>
      </Border>
      <Border Grid.Column="2" Style="{StaticResource Panel}">
        <DockPanel>
          <StackPanel DockPanel.Dock="Top">
            <TextBlock Text="SUBIDA A LA PI" FontWeight="Bold" Foreground="#FFD23F"/>
            <TextBlock x:Name="SEstado" Text="Parado" FontSize="19" Margin="0,4,0,10" TextWrapping="Wrap"/>
            <TextBlock x:Name="SCola" Text="En cola: 0" Foreground="#A9ADBD" Margin="0,0,0,8"/>
            <ListBox x:Name="SLista" Height="90"/>
            <TextBlock Text="Actividad" Foreground="#A9ADBD" Margin="0,10,0,4"/>
          </StackPanel>
          <ListBox x:Name="SLog"/>
        </DockPanel>
      </Border>
    </Grid>
    <Border x:Name="VistaSeries" Style="{StaticResource Panel}" Visibility="Collapsed">
      <DockPanel>
        <DockPanel DockPanel.Dock="Top" Margin="0,0,0,10">
          <Button x:Name="VerFalta" DockPanel.Dock="Right" Content="Ver lo que falta" Padding="14,8" Margin="12,0,0,0"/>
          <Button x:Name="Actualizar" DockPanel.Dock="Right" Content="Actualizar" Padding="14,8" Background="#FFD23F" Foreground="#111111" BorderThickness="0" FontWeight="Bold"/>
          <StackPanel>
            <TextBlock Text="MIS SERIES" FontWeight="Bold" Foreground="#FFD23F"/>
            <TextBlock x:Name="FEstado" Text="Sin datos, pulsa Actualizar" Foreground="#A9ADBD" Margin="0,4,0,0" TextWrapping="Wrap"/>
          </StackPanel>
        </DockPanel>
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="1.4*"/><ColumnDefinition Width="16"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <ListBox x:Name="FLista"/>
          <DockPanel Grid.Column="2">
            <TextBlock x:Name="FTitulo" DockPanel.Dock="Top" Text=" " FontSize="19" FontWeight="Bold" Margin="0,0,0,8" TextWrapping="Wrap"/>
            <ListBox x:Name="FDetalle"/>
          </DockPanel>
        </Grid>
      </DockPanel>
    </Border>
    </Grid>
  </DockPanel>
</Window>
'@
$win = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $xaml))
$ui = @{}
"Boton","Formato","SoloSubir","EstadoPi","Alta","Baja","CEstado","Barra","CResto","CAhora","CLog","SEstado","SCola","SLista","SLog","VerCanal","VerSeries","VistaCanal","VistaSeries","VerFalta","Actualizar","FEstado","FLista","FTitulo","FDetalle" | ForEach-Object { $ui[$_] = $win.FindName($_) }

$oem = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
$conv = @{ P = $null; Log = Join-Path $env:TEMP "argamasa-convertir.log"; Pos = 0; Resto = ""; Estado = "CEstado"; Lista = "CLog" }
$sub = @{ P = $null; Log = Join-Path $env:TEMP "argamasa-subir.log"; Pos = 0; Resto = ""; Estado = "SEstado"; Lista = "SLog" }

function Vivo($t) { $t.P -and -not $t.P.HasExited }
function Apuntar($lista, [string]$texto, [bool]$aviso) {
  $i = New-Object Windows.Controls.TextBlock
  $i.Text = "$(Get-Date -Format HH:mm)  $texto"; $i.TextWrapping = "Wrap"
  if ($aviso) { $i.Foreground = "#FF8A7A" }
  $ui[$lista].Items.Insert(0, $i)
  while ($ui[$lista].Items.Count -gt 200) { $ui[$lista].Items.RemoveAt(200) }
}

# cmd redirige todo (tambien ffmpeg) a un archivo; sin ventana
function Lanzar($t, [string]$argumentos) {
  Set-Content -LiteralPath $t.Log -Value $null
  $t.Pos = 0; $t.Resto = ""
  $linea = "/d /c `"powershell -NoProfile -ExecutionPolicy Bypass -File `"$tv`" $argumentos > `"$($t.Log)`" 2>&1`""
  $t.P = Start-Process cmd.exe -ArgumentList $linea -WindowStyle Hidden -PassThru
}

function Seguir($t) {
  if (-not (Test-Path -LiteralPath $t.Log)) { return }
  $f = [IO.File]::Open($t.Log, 'Open', 'Read', 'ReadWrite')
  [void]$f.Seek($t.Pos, 'Begin')
  $r = New-Object IO.StreamReader($f, $oem)
  $texto = $t.Resto + $r.ReadToEnd(); $t.Pos = $f.Position; $r.Close()
  $lineas = $texto -split "`r?`n"; $t.Resto = $lineas[-1]
  foreach ($l in ($lineas | Select-Object -SkipLast 1)) {
    $x = Leer $l
    if (-not $x) { continue }
    if ($x.Estado) { $ui[$t.Estado].Text = $x.Estado }
    if ($x.Total) { $ui.Barra.Maximum = $x.Total; $ui.Barra.Value = $x.Hechos; $ui.CResto.Text = "$($x.Hechos) de $($x.Total), quedan ~$($x.Resto)" }
    if ($x.Log) { Apuntar $t.Lista $x.Log ([bool]$x.Aviso) }
  }
}

# Lo que se esta convirtiendo y la cola se ven en hls\ (cada trozo son 6 s)
function MirarDisco {
  $ui.CAhora.Items.Clear(); $ui.SLista.Items.Clear()
  $otraVez = @(Get-Content -LiteralPath (Join-Path $PSScriptRoot "rehacer.txt") -ErrorAction SilentlyContinue)
  $caps = @(Get-ChildItem -LiteralPath $hls -Directory -ErrorAction SilentlyContinue | ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Directory -ErrorAction SilentlyContinue })
  foreach ($c in ($caps | Where-Object Name -like '*.tmp')) {
    $min = [Math]::Floor(@(Get-ChildItem -LiteralPath $c.FullName -Filter *.ts -ErrorAction SilentlyContinue).Count * 6 / 60)
    [void]$ui.CAhora.Items.Add("$($c.Parent.Name)  $(($c.Name -replace '\.tmp$').ToUpper())  -  $min min hechos$(if ($otraVez -contains "$($c.Parent.Name)/$($c.Name -replace '\.tmp$')") { '  (reemplazo)' })")
  }
  $cola = @($caps | Where-Object Name -notlike '*.tmp' | Sort-Object CreationTime)
  $ui.SCola.Text = "En cola: $($cola.Count)"
  foreach ($c in $cola) { [void]$ui.SLista.Items.Add("$($c.Parent.Name)  $($c.Name.ToUpper())$(if ($otraVez -contains "$($c.Parent.Name)/$($c.Name)") { '  (reemplazo)' })") }
}

function Parar {
  foreach ($t in $conv, $sub) {
    if (Vivo $t) { & taskkill.exe /PID $t.P.Id /T /F | Out-Null }   # solo el arbol que ha lanzado esta ventana
    $t.P = $null
  }
}

# $false si hay sobras y el usuario prefiere no pararlas
function Limpio {
  $s = @(Sobras (Get-CimInstance Win32_Process -Filter "Name='cmd.exe'"))
  if ($s.Count -eq 0) { return $true }
  $r = [Windows.MessageBox]::Show("Sigue en marcha una conversion o subida de una ventana anterior. Pararla? Lo que este a medias se repite.", "Argamasa TV", "YesNo", "Question")
  if ($r -ne "Yes") { return $false }
  foreach ($x in $s) { & taskkill.exe /PID $x.ProcessId /T /F | Out-Null }
  Start-Sleep -Seconds 1
  return $true
}

function Poner([bool]$enMarcha) {
  $ui.Boton.Content = if ($enMarcha) { "Parar" } else { "Empezar" }
  $ui.Alta.IsEnabled = -not $enMarcha; $ui.Baja.IsEnabled = -not $enMarcha; $ui.Formato.IsEnabled = -not $enMarcha
  $ui.SoloSubir.IsEnabled = -not $enMarcha -and -not (Vivo $sub)   # con la conversion en marcha ya sube la otra ventana
}

$reloj = New-Object Windows.Threading.DispatcherTimer
$reloj.Interval = [TimeSpan]::FromSeconds(2)
$script:vueltas = 0
$reloj.Add_Tick({
  Seguir $conv; Seguir $sub; MirarDisco
  if (-not $conv.P) {
    # "Solo subir": al terminar la subida se vuelve a habilitar el boton
    if ($script:soloSubir -and -not (Vivo $sub)) { $script:soloSubir = $false; $ui.SoloSubir.IsEnabled = $true; $sub.P = $null; if ($ui.SEstado.Text -notmatch 'Subida terminada') { $ui.SEstado.Text = "Subida terminada" } }
    return
  }
  $script:vueltas++
  if (Vivo $conv) {
    # la subida arranca cuando la conversion ya esta en marcha, y se reabre si se cae
    if ($script:vueltas % 15 -eq 3 -and -not (Vivo $sub)) { Lanzar $sub "-Subir" }   # reintenta cada 30 s
  } elseif (-not (Vivo $sub)) {
    $conv.P = $null; Poner $false
    $ui.CEstado.Text = "Se ha parado. Mira Actividad"; $ui.SEstado.Text = "Parado"
  }
})

$ui.Boton.Add_Click({
  if ($conv.P) {
    Parar; Poner $false
    $ui.CEstado.Text = "Parado"; $ui.SEstado.Text = "Parado"; MirarDisco
  } else {
    if (-not (Limpio)) { return }
    $potencia = if ($ui.Baja.IsChecked) { "baja" } else { "alta" }
    $script:vueltas = 0
    $ui.CEstado.Text = "Revisando videos..."; $ui.SEstado.Text = "Preparando..."
    Lanzar $conv "-Todo -SinSubida -Potencia $potencia"
    Poner $true
  }
})

$ui.SoloSubir.Add_Click({
  if ($conv.P -or (Vivo $sub)) { return }
  if (-not (Limpio)) { return }
  $script:soloSubir = $true; $ui.SoloSubir.IsEnabled = $false
  $ui.SEstado.Text = "Subiendo lo pendiente..."
  Lanzar $sub "-Subir"
})

$ui.EstadoPi.Add_Click({
  $ui.EstadoPi.IsEnabled = $false; $win.Cursor = [Windows.Input.Cursors]::Wait
  $cmd = 'echo "Encendida hace: $(uptime -p | sed s/up\ //)"; echo "Carga: $(cut -d" " -f1-3 /proc/loadavg)"; vcgencmd measure_temp; free -m | awk "/Mem/{print \"Memoria: \"\$3\" de \"\$2\" MB\"}"; df -h /srv/tv | awk "NR==2{print \"Disco: \"\$3\" de \"\$2\" (\"\$5\")\"}"; du -sh /srv/tv/media | cut -f1 | sed "s/^/Videos: /"; t=$(vcgencmd get_throttled | cut -d= -f2); echo "Energia: $t $([ "$t" = 0x0 ] && echo OK || echo "(0x1 = subvoltaje ahora, 0x10000 = hubo subvoltaje)")"; echo "Subvoltajes hoy: $(journalctl -k --since today --no-pager 2>/dev/null | grep -c Undervoltage)"; echo "Wi-Fi (senal): $(awk "/wlan0/{print \$4\" dBm\"}" /proc/net/wireless)"; echo "Canal-tv: $(systemctl is-active canal-tv)"; echo "Espectadores: $(ss -tn state established sport = :80 2>/dev/null | tail -n +2 | wc -l) conexiones"'
  $o = try { $cmd | & ssh -i $clave -o BatchMode=yes -o ConnectTimeout=8 TU_USUARIO@IP_DE_LA_PI "sh -s" 2>&1 | Out-String } catch { "Error: $_" }
  $win.Cursor = $null; $ui.EstadoPi.IsEnabled = $true
  if (-not $o.Trim()) { $o = "No hay respuesta de la Pi." }
  [void][Windows.MessageBox]::Show($o.Trim(), "Estado de la Pi")
})

$ui.Formato.Add_Click({
  Start-Process powershell -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'formato.ps1')`""
})

# Mis series: faltan.json lo escribe faltan.ps1; aqui solo se lee
$fJson = Join-Path $PSScriptRoot "faltan.json"
$fHtml = Join-Path $raiz "docs\faltan.html"
$fal = @{ P = $null }
function MostrarSeries($datos) {
  $ui.FLista.Items.Clear(); $ui.FDetalle.Items.Clear(); $ui.FTitulo.Text = " "
  if (-not $datos) { $ui.FEstado.Text = "Sin datos, pulsa Actualizar"; return }
  $ui.FEstado.Text = "Actualizado $($datos.Generado)"
  foreach ($r in $datos.Filas) {
    $g = New-Object Windows.Controls.Grid; $g.Margin = "0,0,0,10"; $g.Tag = $r
    $g.ColumnDefinitions.Add((New-Object Windows.Controls.ColumnDefinition)); $g.ColumnDefinitions.Add((New-Object Windows.Controls.ColumnDefinition -Property @{ Width = "Auto" }))
    foreach ($n in 0, 1, 2) { $g.RowDefinitions.Add((New-Object Windows.Controls.RowDefinition -Property @{ Height = "Auto" })) }
    $a = New-Object Windows.Controls.TextBlock; $a.Text = $r.Nombre; $a.FontWeight = "SemiBold"; $a.Foreground = "#F2F2F5"
    $b = New-Object Windows.Controls.TextBlock; $b.Text = "$($r.Tengo)/$($r.Total)   $(if ($r.Faltan) { "faltan $($r.Faltan)" } else { 'completa' })"; $b.Foreground = "#A9ADBD"; $b.Margin = "12,0,0,0"
    $p = New-Object Windows.Controls.ProgressBar; $p.Maximum = [Math]::Max($r.Total, 1); $p.Value = $r.Tengo; $p.Margin = "0,4,0,0"
    [Windows.Controls.Grid]::SetColumn($b, 1); [Windows.Controls.Grid]::SetRow($p, 1); [Windows.Controls.Grid]::SetColumnSpan($p, 2)
    foreach ($x in $a, $b, $p) { [void]$g.Children.Add($x) }
    [void]$ui.FLista.Items.Add($g)
  }
}
function CargarSeries { MostrarSeries (Filas $fJson) }
$ui.FLista.Add_SelectionChanged({
  $ui.FDetalle.Items.Clear()
  $g = $ui.FLista.SelectedItem
  if (-not $g) { return }
  $r = $g.Tag; $ui.FTitulo.Text = $r.Nombre
  foreach ($t in $r.Temps) { $i = New-Object Windows.Controls.TextBlock; $i.Text = $t; $i.TextWrapping = "Wrap"; $i.Margin = "0,0,0,4"; [void]$ui.FDetalle.Items.Add($i) }
  if ($r.Ids.Count) { $i = New-Object Windows.Controls.TextBlock; $i.Text = "Faltan: " + ($r.Ids -join ", "); $i.TextWrapping = "Wrap"; $i.Foreground = "#FFD23F"; $i.Margin = "0,8,0,0"; [void]$ui.FDetalle.Items.Add($i) }
})
function Cambiar { $s = [bool]$ui.VerSeries.IsChecked; $ui.VistaSeries.Visibility = if ($s) { "Visible" } else { "Collapsed" }; $ui.VistaCanal.Visibility = if ($s) { "Collapsed" } else { "Visible" } }
$ui.VerCanal.Add_Checked({ Cambiar }); $ui.VerSeries.Add_Checked({ Cambiar })
$ui.Actualizar.Add_Click({
  $s = Join-Path $PSScriptRoot "faltan.ps1"
  if (-not (Test-Path -LiteralPath $s)) { $ui.FEstado.Text = "Falta scripts\faltan.ps1"; return }
  $ui.Actualizar.IsEnabled = $false; $ui.FEstado.Text = "Actualizando... (puede tardar un poco)"
  $fal.P = Start-Process powershell -WindowStyle Hidden -PassThru -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$s`""
})
$ui.VerFalta.Add_Click({
  if (Test-Path -LiteralPath $fHtml) { Start-Process $fHtml } else { $ui.FEstado.Text = "Aun no hay docs\faltan.html, pulsa Actualizar" }
})
$relojF = New-Object Windows.Threading.DispatcherTimer
$relojF.Interval = [TimeSpan]::FromSeconds(2)
$relojF.Add_Tick({
  if (-not $fal.P -or -not $fal.P.HasExited) { return }
  $mal = $fal.P.ExitCode; $fal.P = $null; $ui.Actualizar.IsEnabled = $true
  CargarSeries
  if ($mal) { $ui.FEstado.Text = "faltan.ps1 ha fallado (codigo $mal). " + $ui.FEstado.Text }
})
$relojF.Start()

$win.Add_Closing({
  param($s, $e)
  if ((Vivo $conv) -or (Vivo $sub)) {
    $r = [Windows.MessageBox]::Show("Se va a parar la conversion y la subida. Lo que este a medias se repite la proxima vez. Cerrar?", "Argamasa TV", "YesNo", "Question")
    if ($r -ne "Yes") { $e.Cancel = $true; return }
    Parar
  }
})

MirarDisco; CargarSeries
if ($Foto) {
  if ($Foto -match 'series') { $ui.VerSeries.IsChecked = $true }
  Poner $true
  $ui.CEstado.Text = "Convirtiendo"; $ui.Barra.Maximum = 344; $ui.Barra.Value = 120; $ui.CResto.Text = "120 de 344, quedan ~0d 02:50h"
  $ui.SEstado.Text = "Subiendo southpark/s04e04"
  Apuntar "CLog" "Listo futurama/s03e17" $false; Apuntar "CLog" "ADVERTENCIA: FALLO al convertir: SouthPark - S04E03.avi" $true
  Apuntar "SLog" "En la Pi: thesimpsons/s03e13" $false
  $win.Add_ContentRendered({
    $c = $win.Content
    $img = New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$win.ActualWidth), ([int]$win.ActualHeight), 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
    $img.Render($win)
    $png = New-Object Windows.Media.Imaging.PngBitmapEncoder
    $png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($img))
    $f = [IO.File]::Create($Foto); $png.Save($f); $f.Close()
    $win.Close()
  })
  $conv.P = $null
} else { $reloj.Start(); $win.Add_ContentRendered({ [void](Limpio) }) }
# un error no debe cerrar la ventana dejando la conversion sola
$win.Dispatcher.Add_UnhandledException({
  param($s, $e)
  "$(Get-Date) $($e.Exception)" | Add-Content -LiteralPath $errores
  Apuntar "CLog" "Error: $($e.Exception.Message)" $true
  $e.Handled = $true
})
try { [void]$win.ShowDialog() } catch { "$(Get-Date) $_" | Add-Content -LiteralPath $errores; Parar; throw }
