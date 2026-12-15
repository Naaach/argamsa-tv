# Genera documentacion.html desde plantilla.html, metiendo el codigo actual
$raiz = Split-Path $PSScriptRoot
$html = [IO.File]::ReadAllText("$PSScriptRoot\plantilla.html")
foreach ($m in [regex]::Matches($html, '\{\{archivo:(.+?)\}\}')) {
  $f = Join-Path $raiz $m.Groups[1].Value
  if (-not (Test-Path -LiteralPath $f)) { throw "Falta $f" }
  $html = $html.Replace($m.Value, [Net.WebUtility]::HtmlEncode([IO.File]::ReadAllText($f)))
}
$html = $html.Replace("{{fecha}}", (Get-Date -Format "yyyy-MM-dd"))
[IO.File]::WriteAllText("$PSScriptRoot\documentacion.html", $html, (New-Object Text.UTF8Encoding($false)))
Write-Host "Generado $PSScriptRoot\documentacion.html"
