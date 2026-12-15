# Argamasa TV

Un PC con Windows convierte series propias a HLS y las envia a una Raspberry Pi, que las emite como canal continuo (web, IPTV con `playlist.m3u` y guia `guia.xml`).

- `start.bat` abre la ventana (`scripts/app.ps1`), que usa `scripts/tv.ps1` para ordenar, convertir, enviar y limpiar.
- `scripts/faltan.ps1` cruza lo que tienes con TMDB y genera lo que falta, mas los titulos y sinopsis que muestra la web.
- `pi/` es lo que corre en la Raspberry Pi (Node + nginx).
- `docs/` tiene la documentacion completa.

## Antes de usarlo

- Este repo lleva marcadores (`TU_USUARIO`, `IP_DE_LA_PI`, `clave-pi`): cambialos por los tuyos en `scripts/tv.ps1` y en la documentacion.
- Copia `scripts/claves.example.json` a `scripts/claves.json` y pon tus claves (TMDB; OMDb es opcional y da las notas de IMDb). Ese archivo no se sube nunca.
- No incluye videos, claves ni datos generados.

Si trabajas con un agente, lee primero `AGENTS.md`.
