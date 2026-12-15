# Canal TV

El PC (Windows) convierte series a HLS y las envia a una Raspberry Pi, que las emite como canal continuo.
Documentacion completa: `docs/documentacion.html` (fuente: `docs/plantilla.html`).
El usuario habla espanol: responde en espanol, claro y corto.

## Mapa
- `start.bat` -> `scripts/app.ps1` (ventana) -> `scripts/tv.ps1` (ordenar, convertir, enviar, limpiar)
- `pi/` copia de la Pi: `server.js`, `index.html`, `img/`, `canales.json`, `nginx-tv.conf`, `canal-tv.service`
- `TV/` videos originales, `hls/` conversiones temporales
- Pi: `TU_USUARIO@IP_DE_LA_PI`, clave `~/.ssh/clave-pi`, todo bajo `/srv/tv`

## Reglas
- Nunca borres ni sobrescribas videos de `TV/`.
- Pregunta antes de cambiar o borrar algo en la Pi.
- No cambies el id `serie/sXXeYY` ni el formato de `catalogo.json`: los usa `server.js`.
- `tv.ps1` es para Windows PowerShell 5.1 y solo ASCII (sin tildes). `ssh` siempre con `-n`.
- Al ordenar, `Ordenar` deja un enlace duro en la ruta original de cada video (`TV/enlaces.csv`) para que lo que ya apunta a esa ruta siga funcionando. No borres esos enlaces ni los trates como videos nuevos (`PlanOrden` ya los salta).
- `pi/canales.json` es una foto: el bueno es el de la Pi. No lo subas encima sin mirar.

## Despues de cada cambio
1. `powershell -ExecutionPolicy Bypass -File scripts/tv.ps1 -Test` (anade un caso si cambias la logica).
2. `powershell -ExecutionPolicy Bypass -File scripts/tv.ps1 -Max 0` lista sin tocar nada.
3. Actualiza `docs/plantilla.html` si cambia el comportamiento y ejecuta `docs/generar.ps1`.
   No edites `documentacion.html` a mano.

## Pendiente / ideas
- Probar la app de LG (no probada en ninguna tele).

## Publicar en GitHub (repo Naaach/argamsa-tv, PUBLICO)
- Solo con `powershell -ExecutionPolicy Bypass -File scripts/publicar.ps1`: copia una lista cerrada de archivos, cambia IP/usuario/clave por marcadores y escanea. Sin `-Subir` solo prepara y enseña; subir (`-Subir`) solo cuando el usuario lo pida.
- Nunca `git add`/`push` a mano desde `D:\Media`. Nunca subir: `TV/`, `hls/`, `Temp/`, videos, `scripts/claves.json` (todas las claves; tambien el antiguo `tmdb.json`), `scripts/tmdb-cache/`, `faltan.*`, `pi/info.json`, `pi/img/`, `pi/canales.json`, listas y logs (`*.txt`, `*.csv`), `.impeccable/`.
- No escribas en codigo, docs, tests ni commits de donde salen los videos ni nombres de webs de origen; usa nombres neutros (`[web]`). Si el escaner protesta, arregla el origen, no el escaner.
- Un archivo nuevo que deba subirse se anade a la lista de `publicar.ps1`. Las claves reales (TMDB, OMDb...) solo viven en `scripts/claves.json`: los scripts las leen de ahi y nunca se escriben en codigo, docs ni chat. El repo lleva `scripts/claves.example.json`; el escaner de `publicar.ps1` rechaza cualquier valor real.
- `scripts/publicar.palabras.txt` (palabras prohibidas) es solo local: no se sube.
