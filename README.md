# dsh-termux-native-o-android-ai-agent-setup
DSH  en android, gracias a termux
¡Felicidades!
# 📱 DeepSeek Harness (DSH) en Android / Termux

**Instalar DeepSeek Harness (DSH) en Android con Termux, sin proot ni PC.** Guía y script de instalación para ejecutar `dsh web` en un móvil Android (arm64), con los parches necesarios para `flock`, `rename`, ripgrep y el login del plugin de ChatGPT, y un modo debug que genera un log para compartir.

> *English summary:* install DeepSeek Harness (dsh) natively on Android with Termux (no proot, no PC). One-command installer, Android fixes (`flock is not supported on android-arm64`, `rename is not defined`, ripgrep), ChatGPT subscription plugin sign-in fix, and a debug mode that writes shareable logs.


Guía definitiva para ejecutar **DeepSeek Harness** (el framework de agentes de IA de DeepSeek) de forma **nativa** en dispositivos Android a través de Termux, sin contenedores `proot` y con acceso completo al sistema de archivos local.

> **⚠️ ADVERTENCIA CRÍTICA:** No instales Termux desde la Google Play Store (está desactualizado y falla). Descárgalo exclusivamente desde [F-Droid](https://f-droid.org/packages/com.termux/).

---

## 🎯 ¿Qué logra esta guía?
- ✅ Ejecuta la interfaz Web UI de DSH nativamente en `android-arm64`.
- ✅ Soluciona el error de compilación de `sharp` (procesamiento de imágenes).
- ✅ Soluciona el error fatal del plugin HMR (`--expose-internals`).
- ✅ Permite conectar **cualquier API Custom** (OpenAI compatible, Ollama, DeepSeek, etc.).
- ✅ El agente puede leer, escribir y ejecutar archivos directamente en tu almacenamiento Android (`/storage/emulated/0/`).

---

## ⚡ Instalación rápida en Termux (un comando)

Requisitos: Termux instalado desde **F-Droid**, Android 11 o superior y unos 2 GB libres. No necesitas una clave de DeepSeek: puedes usar cualquier proveedor compatible (ver [Otros proveedores](#-otros-proveedores-sin-clave-de-deepseek)).

En Termux, pega este único comando:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/zurdonman/dsh-termux-native-o-android-ai-agent-setup/main/bootstrap-termux.sh)
```

Descarga el repo en `~/dsh-termux-native-o-android-ai-agent-setup` (o lo actualiza si ya existe) y lanza la instalación. Puedes volver a ejecutarlo sin riesgo. Usa `<(...)` y no `curl ... | bash`, porque la instalación te pide la clave de DeepSeek por teclado.

Para arrancar después: `dsh web` y abre la URL que muestra en Chrome.

<details>
<summary>Alternativa manual (si prefieres clonar tú el repo)</summary>

```bash
pkg install -y git
git clone https://github.com/zurdonman/dsh-termux-native-o-android-ai-agent-setup.git
cd dsh-termux-native-o-android-ai-agent-setup
bash install-termux.sh
```

</details>

El script instala todo: paquetes, `@deepseek-ai/dsh` (con el instalador de [lilyco-42/dsh-termux](https://github.com/lilyco-42/dsh-termux), fijado a un commit **y a una versión de dsh**), `pnpm` para los plugins, y las correcciones de Android de `termux-verify/`:

- `patch-dsh.mjs`: arregla los tres sitios donde dsh publica ficheros con `link()` (Android lo prohíbe). Sin esto, guardar una sesión, guardar una imagen o crear un fichero nuevo falla.
- `fix-require-builtin.sh`: sin esto, `dsh web` no arranca (`No usable native binding found for node-addon-require-builtin-android-arm64`).
- `fix-ripgrep.sh`: sin esto, las herramientas `glob` y `grep` fallan.
- `fix-flock.sh`, `fix-rename-import.sh`, `fix-chatgpt-codex-dir.sh`: bloqueos de sesión, `rename is not defined` y `~/.codex` (lo usa la barra de cuota del plugin de ChatGPT; el login actual ya no lo necesita).

### Versión de dsh (importante)

Se instala **`@deepseek-ai/dsh@0.2.2-rc.5`**, no `latest`. dsh mueve líneas de su código interno en cada *release candidate*, y los parches que necesita Android se anclan a ese texto. Para probar otra versión:

```bash
DSH_VERSION=0.2.3-alpha.2 bash install-termux.sh
```

Después, comprueba que los parches siguen aplicándose: `node termux-verify/patch-dsh.mjs --check`. Si falla con `anchor not found`, esa versión cambió el código y hay que actualizar `termux-verify/patch-dsh.mjs`.

Tarda bastante, porque compila módulos nativos. Pide una API key de DeepSeek en mitad del proceso; la escribes sin que se vea. **Si no tienes una, pulsa Enter sin escribir nada:** la instalación continúa y configuras tu proveedor después desde la interfaz de DSH. No lo ejecutes con un pipe (`curl ... | bash`), porque el instalador necesita el teclado. Al final, arranca la interfaz con:

```bash
dsh web
```

Es seguro volver a ejecutar `bash install-termux.sh`: cada paso salta lo que ya está hecho. Si algo falla, el script indica qué comprobar y deja el resultado en `~/dsh-install/checks.txt`.

> **Probado:** en un móvil real (Android 15, arm64) `dsh web` arranca, la interfaz carga y se instaló un plugin, con `pnpm` añadido a mano. El script completo aún no se ha ejecutado de principio a fin en un móvil limpio.

---

## 🚀 Hoja de Ruta de Instalación (Paso a Paso, manual)

Esta es la guía manual original. El comando de arriba hace lo mismo y además aplica las correcciones de Android.

Sigue estos pasos en orden dentro de tu terminal de Termux.

### Paso 1: Permisos y Actualización
Concede a Termux acceso a tus carpetas de Android y actualiza los paquetes base.
```bash
termux-setup-storage
pkg update && pkg upgrade -y
pkg install nodejs npm -y
```

### Paso 2: Crear entorno de trabajo local
Evitamos `npx` global para tener control total sobre las dependencias y aplicar parches locales.
```bash
mkdir ~/dsh-agent && cd ~/dsh-agent
npm init -y
```

### Paso 3: Instalación de DSH y parche de `sharp`
Instalamos DSH y forzamos el uso de la versión WebAssembly de `sharp`, ya que no existen binarios nativos precompilados para `android-arm64`.
```bash
npm install @deepseek-ai/dsh @img/sharp-wasm32
```

### Paso 4: Crear el script de lanzamiento (La solución al error HMR)
El wrapper por defecto de npm no pasa la bandera `--expose-internals` requerida por el plugin de Hot Module Replacement (HMR) de Node.js en Android. Creamos un script personalizado para solucionarlo.

Copia y pega este bloque completo en tu terminal:
```bash
cat > start-dsh.sh << 'EOF'
#!/data/data/com.termux/files/usr/bin/sh
echo "🚀 Iniciando DeepSeek Harness (Modo Nativo Android)..."
node --expose-internals ./node_modules/@deepseek-ai/dsh/lib/bin.js web
EOF
```

Dale permisos de ejecución al script:
```bash
chmod +x start-dsh.sh
```

### Paso 5: ¡Ejecutar el Agente!
Inicia el servidor web usando tu nuevo script:
```bash
./start-dsh.sh
```
Deberías ver una salida similar a: `dsh web: http://127.0.0.1:3080/?token=...`

---

## 🌐 Acceso y Configuración

1. Abre tu navegador web en el móvil (Chrome, Firefox, etc.).
2. Ve a la dirección que te mostró la terminal (ej: `http://127.0.0.1:3080`).
3. Introduce el token si te lo solicita.

### ⚙️ Configurar tu API Custom
DSH es agnóstico al modelo. Para usar tu propia API (Ollama local, OpenRouter, DeepSeek, etc.):
1. En la interfaz web, ve a **Settings** (Configuración).
2. Busca la sección de **Model Provider** o **LLM**.
3. Selecciona **OpenAI Compatible** o **Custom**.
4. Rellena los campos:
   - **Base URL:** `https://tu-endpoint-personalizado.com/v1`
   - **API Key:** `tu-clave-secreta` (o `sk-fake` si es local)
   - **Model ID:** `nombre-exacto-de-tu-modelo` (ej: `deepseek-coder`, `llama3`)

---

### 🔀 Otros proveedores (sin clave de DeepSeek)

DSH no obliga a usar DeepSeek. Desde la interfaz web, en la configuración de proveedores, puedes añadir cualquier proveedor compatible con OpenAI indicando **base URL**, **protocolo**, **clave** y al menos un **modelo**.

- **b.ai:** la base URL debe terminar en `/v1`. Con una URL sin `/v1` aparece `403 AUTH`. Con la URL corregida, el modelo `deepseek-v4.1-flash` respondió en un Redmi con Android 15.
- **ChatGPT (suscripción):** instala el plugin ChatGPT Subscription y sigue la sección [Login de ChatGPT](#-login-de-chatgpt-plugin-chatgpt-subscription).

## 💡 Uso Práctico (Ejemplo)

Una vez configurado, puedes darle órdenes como esta en el chat del agente:

> *"Crea un archivo llamado `analisis.py` en la carpeta `/storage/emulated/0/Download/`. El script debe usar la librería `requests` para obtener el HTML de 'https://example.com', buscar la palabra 'security' y guardar el resultado en `reporte.txt`. Instala `requests` si es necesario y ejecuta el script."*

El agente escribirá el código, lo ejecutará en la terminal integrada y te mostrará el resultado, todo en tu dispositivo.

---

## 🛠️ Solución de Problemas (Troubleshooting)

| Problema | Solución |
| :--- | :--- |
| `Could not load the "sharp" module` | Asegúrate de haber ejecutado `npm install @img/sharp-wasm32` en el Paso 3. |
| `--expose-internals is required for HMR` | Estás usando `npx dsh web`. Usa **siempre** `./start-dsh.sh` como se indica en el Paso 4. |
| `EACCES: permission denied` al guardar archivos | Olvidaste ejecutar `termux-setup-storage` en el Paso 1. Reinicia Termux y ejecútalo. |
| La interfaz web no carga | Verifica que la URL sea `127.0.0.1` y no `localhost` (a veces Android resuelve mal localhost). |
| `AssertionError: patch anchor not found (0 matches): dsh may have changed` (paso `[8/9]`, y el instalador se para en `error: lilyco installer failed`) | dsh cambió su código interno y el paso de parcheo del instalador externo ya no encaja. En esta versión del repo ya no ocurre: se fija `DSH_VERSION=0.2.2-rc.5` y, si ese instalador se para, `install-termux.sh` continúa y aplica `termux-verify/patch-dsh.mjs`. Actualiza el repo (`git pull`) y vuelve a ejecutar `bash install-termux.sh`. |
| `rename is not defined` al crear o guardar una sesión, aunque el instalador diga «patched» | El instalador externo sustituía `link()` por `rename()` **sin añadir el `import`**, porque su ancla del `import` ya no coincide. Lo arregla `node termux-verify/patch-dsh.mjs` (incluido en `install-termux.sh`); comprueba con `node termux-verify/patch-dsh.mjs --check`. |
| `cannot write "...": EACCES: permission denied, link` o `FS_IO_ERROR` al crear un fichero | Es el fallo que arregla `patch-dsh.mjs` en `dsh-fs-local`. Si aparece, el parche no está aplicado: `node termux-verify/patch-dsh.mjs` y reinicia `dsh web`. |
| `linker: error: ".../koffi/src/koffi/src/trampolines.cjs" has bad ELF magic` al instalar | `koffi` se compila con `cnoke`, que lanza `process.execPath` para ejecutar un `.cjs`; en Termux `process.execPath` es el *linker*, así que la compilación falla y puede tumbar todo el `npm install`. Por eso `install-termux.sh` no permite el script de `koffi` (sí el de `node-pty`) y la función de bloqueo la cubre `fix-flock.sh`. |
| Fallan la terminal del agente, `node-pty` o `koffi` (`Cannot find module './prebuilds/android-arm64/pty.node'`, `Cannot find the native Koffi module`), o sale `npm warn install-scripts` | npm 12 (el que trae el Node 26 de Termux) **no ejecuta los scripts de instalación de las dependencias** salvo que se lo permitas, así que `node-pty` y `koffi` se quedan sin binario. `install-termux.sh` ya hace `npm config set allow-scripts "..."` y, si los módulos no cargan, reinstala dsh con `--allow-scripts=`. A mano: `npm install -g --allow-scripts=koffi,node-pty,protobufjs,@deepseek-ai/dsh-subprocess-local @deepseek-ai/dsh@0.2.2-rc.5`, y después vuelve a aplicar los parches (`node termux-verify/patch-dsh.mjs`). |
| `end of file on stdin at conffile prompt` (o `E: Internal Error, No file name for openssl:x86_64`) al actualizar | `pkg upgrade` se detiene a preguntar por `openssl.cnf` cuando no hay teclado (scripts, CI, mosh) y deja `openssl` a medio configurar. `install-termux.sh` y `bootstrap-termux.sh` escriben `$PREFIX/etc/apt/apt.conf.d/99-termux-noninteractive` con `--force-confdef`/`--force-confold`, así que ya no pregunta. Si te pasa a mano: `pkg install -y --reinstall openssl` y luego `pkg upgrade -y`. |
| `CANNOT LINK EXECUTABLE ...: cannot locate symbol ...` con `curl`, `node`, `cmake` o `clang` | Mezcla de paquetes viejos y nuevos: pasa cuando se instala algo **antes** de `pkg upgrade` en un Termux recién instalado. Solución: `pkg upgrade -y` y luego `pkg install -y --reinstall libc++ openssl libcurl curl nodejs`. `install-termux.sh` hace el `pkg upgrade` primero y comprueba que `curl` y `node` arrancan. |
| `CANNOT LINK EXECUTABLE "node": cannot locate symbol "_ZNSt6__ndk113__hash_memoryEPKvm"` | Termux tiene `node` y `libc++` de versiones distintas (pasa al instalar `nodejs` antes de `pkg upgrade`). Solución: `pkg upgrade -y && pkg install -y --reinstall libc++ nodejs`. `install-termux.sh` ya lo detecta y lo repara solo. |
| `requires node >=24.9.0` o `EBADENGINE` al instalar dsh | dsh 0.2.2 pide Node ≥ 24.9.0. Termux trae 24/26 con `pkg install -y nodejs` (`nodejs-lts` 24.x también sirve; 22.x no). |
| `Could not find @vscode/ripgrep-android-arm64` o fallan `glob` / `grep` del agente | `@vscode/ripgrep` no tiene binario para Android. Aplica la **corrección de ripgrep** de la sección siguiente. |
| `gyp ERR!`, `make: not found`, `clang: not found` al instalar | Faltan herramientas de compilación para `node-pty`. Ejecuta `pkg install -y clang make python cmake binutils pkg-config` y reinstala. |
| `dsh web` se cierra al arrancar | Comprueba la versión de Node con `node -v`. Los proyectos de la comunidad indican **22.19+** o **24+**. Si es más antigua, ejecuta `pkg install nodejs-lts`. |
| `flock is not supported on android-arm64` al abrir una sesión | Ejecuta `bash termux-verify/fix-flock.sh` (ya incluido en `install-termux.sh`). |
| `rename is not defined` al crear o guardar una sesión | Ejecuta `bash termux-verify/fix-rename-import.sh` (ya incluido en `install-termux.sh`). |
| Login de ChatGPT: vuelve a pedir iniciar sesión, o aparece `oauth.write-failed` / «no se pudo guardar localmente» | Solo afecta a `dsh-chatgpt-sub` **< 0.6.2**, que escribía `~/.codex/auth.json.tmp` sin crear `~/.codex`. Está arreglado en el plugin desde 0.6.2 ([issue #55](https://github.com/songoao25/dsh-chatgpt-sub/issues/55)) y desde 0.11.x el login ya no escribe ahí. Si sigues con una versión vieja: `bash termux-verify/fix-chatgpt-codex-dir.sh` y vuelve a iniciar sesión. Para el resto de fallos de login, ve a [Errores comunes](#-errores-comunes-y-qué-ejecutar). |
| Error `403 AUTH` o «API key is invalid» con un proveedor compatible con OpenAI (p. ej. b.ai) | Revisa la base URL del proveedor: debe terminar en `/v1`. |

---

## 🩺 Errores comunes y qué ejecutar

Tabla de bolsillo: busca el mensaje en la columna **Síntoma**, y ejecuta lo que hay en **Qué ejecutar**. Todo se lanza dentro de Termux, en `~/dsh-termux-native-o-android-ai-agent-setup` salvo donde se indique otra ruta.

### Instalación, Node y Termux

| Síntoma | Por qué pasa | Qué ejecutar |
| :--- | :--- | :--- |
| `Cannot find module '.../dsh-agent/node_modules/...'` con una ruta `~/dsh-agent/...` | Es una instalación manual vieja (de la guía anterior) que nunca se parcheó. No es el dsh de este repo y no conviene reutilizarla. | `mv ~/dsh-agent ~/dsh-agent.viejo` y arranca con `dsh web` (el dsh global, ya parcheado). |
| `No command bash found` o `curl: (23) Failed writing body` | El entorno de Termux está a medias (paquetes rotos tras un `pkg upgrade` interrumpido). | `pkg install -y --reinstall bash curl && pkg upgrade -y`, cierra Termux del todo y vuelve a abrirlo. |
| `CANNOT LINK EXECUTABLE ...: cannot locate symbol ...` en `node`, `curl`, `clang` o `cmake` | Hay paquetes de dos versiones distintas mezclados (típico si instalaste algo antes de `pkg upgrade`). | `pkg upgrade -y && pkg install -y --reinstall libc++ openssl libcurl curl nodejs` |
| `end of file on stdin at conffile prompt` o `E: Internal Error, No file name for openssl:x86_64` | `pkg upgrade` se para a preguntar por `openssl.cnf` cuando no hay teclado y deja `openssl` a medio configurar. | `pkg install -y --reinstall openssl && pkg upgrade -y` |
| `engines: node >=24.9.0`, `EBADENGINE` o `dsh web` que no arranca | Node demasiado viejo para dsh 0.2.2. | `node -v` y, si es < 24, `pkg install -y nodejs` (o `nodejs-lts`). |
| `gyp ERR!`, `make: not found`, `clang: not found` al compilar `node-pty` | Faltan herramientas de compilación. | `pkg install -y clang make python cmake binutils pkg-config` y reinstala dsh. |
| `npm warn install-scripts`, o `Cannot find module '.../prebuilds/android-arm64/pty.node'` | npm 12 no ejecuta los scripts de instalación de dependencias salvo que se lo permitas, así que `node-pty` se queda sin binario. | `npm install -g --allow-scripts=node-pty,protobufjs,@deepseek-ai/dsh-subprocess-local @deepseek-ai/dsh@0.2.2-rc.5 && node termux-verify/patch-dsh.mjs` |
| `linker: error: ".../koffi/src/koffi/src/trampolines.cjs" has bad ELF magic` | `koffi` se compila con `cnoke`, que lanza `process.execPath` para ejecutar un `.cjs`; en Termux eso es el *linker* y la compilación falla, tumbando el `npm install` entero. Por eso aquí nunca se permite el script de `koffi`. | No instales `koffi` en Android (es opcional): `npm config set allow-scripts "node-pty,protobufjs,@deepseek-ai/dsh-subprocess-local"` y repite la instalación de dsh. |
| `flock is not supported on android-arm64` al abrir sesión | Android no tiene `flock`. | `bash termux-verify/fix-flock.sh` y reinicia `dsh web`. |
| `Could not find @vscode/ripgrep-android-arm64`, o fallan `glob`/`grep` del agente | `@vscode/ripgrep` no publica binario para Android. | `bash termux-verify/fix-ripgrep.sh` |
| `--expose-internals is required for HMR` | Arrancaste con `npx dsh web` en vez del binario parcheado. | Usa `dsh web` (o `./start-dsh.sh`). |
| `dsh web` no arranca porque el puerto 3080 está ocupado | Ya hay otro `dsh web` (o el de modo debug) corriendo. | `pkg install -y procps` si falta, luego `pgrep -af "dsh"` y `kill PID` del proceso viejo. |
| `Could not load the "sharp" module` | Falta el binario wasm de sharp. | `npm install -g @img/sharp-wasm32` y reinicia `dsh web`. |

### Parches de Android (los tres fallos que rompen sesiones y ficheros)

| Síntoma | Por qué pasa | Qué ejecutar |
| :--- | :--- | :--- |
| `rename is not defined` al crear o guardar una sesión | Un instalador externo cambió `link()` por `rename()` sin añadir el `import`. | `node termux-verify/patch-dsh.mjs` y reinicia `dsh web`. |
| `cannot write "...": EACCES: permission denied, link` o `FS_IO_ERROR` al crear un fichero | Android bloquea `link()` en `/data`; el parche de `dsh-fs-local` no está aplicado (o dsh se reinstaló y lo perdió). | `node termux-verify/patch-dsh.mjs && dsh web`. Comprueba con `node termux-verify/patch-dsh.mjs --check`. |
| `AssertionError: patch anchor not found (0 matches)` en el paso `[8/9]`, seguido de `error: lilyco installer failed` | El instalador externo no encaja con la versión de dsh. En este repo ya no se usa ese camino: se fija `DSH_VERSION=0.2.2-rc.5` y si falla se sigue con `patch-dsh.mjs`. | `git pull && bash install-termux.sh` |

Los tres se pueden comprobar de golpe con `node termux-verify/patch-dsh.mjs --check` (debe salir todo `PASS`) y con `node termux-verify/checks.mjs`.

### Login de ChatGPT (plugin ChatGPT Subscription)

La versión actual del plugin (`dsh-chatgpt-sub` 0.11.x) usa el login oficial *Sign in with ChatGPT*: abre una pestaña, y OpenAI devuelve la autorización a `http://127.0.0.1:<puerto>/auth/callback`, un puerto efímero que el plugin abre en el propio móvil. Casi todos los fallos vienen de ahí.

| Síntoma | Por qué pasa | Qué ejecutar |
| :--- | :--- | :--- |
| Pulsas «Iniciar sesión con ChatGPT» y no se abre nada | Chrome bloquea el `window.open` del plugin (popup). | Permite las ventanas emergentes para `127.0.0.1` en Chrome (⋮ → Ajustes → Configuración de sitios → Ventanas emergentes) y vuelve a pulsar el botón. |
| La pestaña se abre, autorizas, y el navegador dice que **no puede conectar con `127.0.0.1`** y el plugin se queda esperando | Estás usando la interfaz desde otro dispositivo (PC) o desde otro navegador: la autorización vuelve al `127.0.0.1` de *ese* equipo, no al del móvil. | Abre `http://127.0.0.1:3080` en el navegador **del móvil** y repite el login ahí. |
| «Se agotó el tiempo de espera tras 5 minutos» (`oauth.timeout`) | No llegó el callback (pestaña cerrada, red lenta, autorización a medias). | Repite el login; si tu red es lenta, arranca con más margen: `DSH_CHATGPT_OAUTH_TIMEOUT_MS=600000 dsh web` (10 min). |
| «Falló la comprobación del estado de autorización» (`oauth.invalidState`) | Pestaña vieja reutilizada, doble callback o la autorización quedó a medias. | Cierra las pestañas viejas, reinicia `dsh web` y empieza el login de cero. |
| «Otro programa está usando el puerto … de este equipo» (`oauth.port-busy`) | Otro proceso ocupa el puerto que el plugin necesita, típicamente un `codex login` abierto a la vez. | Cierra ese proceso (`pgrep -af codex`) y reintenta el login. |
| «El canal local de ChatGPT no arrancó» (`proxy.start-failed`) | El proxy local del plugin (127.0.0.1) no llegó a escuchar al arrancar DSH. | Reinicia `dsh web` y reintenta; si sigue, mira que no haya otro `dsh web` en el mismo puerto. |
| «OpenAI rechazó este inicio de sesión desde la región actual» (`region-blocked`) | `auth.openai.com` rechaza la región. Las variables de proxy se leen **al arrancar** DSH. | Escribe `HTTPS_PROXY=...` (y `HTTP_PROXY`/`ALL_PROXY` si tu proxy los usa) en `~/.dsh/.env`, cierra `dsh web` del todo (`Ctrl+C`) y vuelve a arrancarlo. Refrescar la página no sirve. |
| «No se pudo conectar con OpenAI», «error de DNS», «conexión rechazada», «red inalcanzable», `proxy-reset`, `tls` o `HTTP 4xx/5xx` | Fallo de red o del proxy justo en el intercambio del token o al leer la lista de modelos. | Comprueba red y proxy (`curl -sI https://auth.openai.com/.well-known/openid-configuration`), reinicia `dsh web` y repite. Con proxy, míralo en `~/.dsh/.env` como en la fila anterior. |
| Dice «Conectado», pero ChatGPT no aparece en el selector de modelos | El plugin se cargó antes de tener la sesión y hay que reiniciar para registrar la ruta. | `Ctrl+C` y `dsh web` otra vez. |
| «El inicio de sesión antiguo de Codex ya no se usa» (`state.migrated`) | Quedó un `codex-bind.json` de una versión anterior del plugin; hay que volver a conectar con SIWC. | Pulsa «Iniciar sesión con ChatGPT» de nuevo (el plugin borra el fichero viejo solo). |
| «Has iniciado sesión, pero no se pudo guardar localmente» (`oauth.write-failed`) | Solo en versiones **< 0.6.2** del plugin: escribía `~/.codex/auth.json.tmp` sin crear `~/.codex`. Corregido upstream en 0.6.2 ([#55](https://github.com/songoao25/dsh-chatgpt-sub/issues/55)). | Actualiza el plugin (`dsh plugin --profile web add dsh-chatgpt-sub`) o, si no puedes: `bash termux-verify/fix-chatgpt-codex-dir.sh`. |
| No salen los porcentajes de 5 h / semanal en la barra de estado | Esos datos los lee del `~/.codex/auth.json` del **Codex CLI**, no del login SIWC. Con login SIWC solo se muestran cuenta, plan y caducidad. | `bash termux-verify/fix-chatgpt-codex-dir.sh`, ejecuta `codex login` y reinicia `dsh web`. |

**Cómo mirar el estado del login sin la interfaz.** La ruta `/_dsh/dsh-chatgpt-sub/...` está protegida por la sesión de DSH, así que `curl` sin cookie devuelve `authentication required`. Lo fiable son los ficheros de estado del plugin:

```bash
ls -l ~/.dsh/dsh-chatgpt-sub            # siwc-bind.json, siwc-session.json, host-id
grep -o '"bound": *[a-z]*' ~/.dsh/dsh-chatgpt-sub/siwc-bind.json   # "bound": true = conectado
```

Si `bound` es `false` o el directorio no existe, el login no se completó: repite el flujo y, si vuelve a fallar, captura el error con el [modo debug](#-modo-debug-log-para-compartir) antes de abrir un issue.

---

## 🧪 Cómo se comprueba (y cómo comprobarlo tú)

Este repositorio se prueba en tres niveles; los tres están en el repo y se pueden repetir.

**1. Sin móvil (Linux, ~3 min).** Descarga *todas* las versiones publicadas de dsh, aplica los parches y comprueba que el resultado es JavaScript válido, que no queda ningún `link()` en la publicación de ficheros y que cada `rename()` está importado. Con `--functional` además crea un fichero con el servicio real de dsh forzando `link()` a fallar con `EACCES`, que es lo que hace Android:

```bash
node termux-verify/test-patches.mjs --all
node termux-verify/test-patches.mjs --versions 0.2.2-rc.5 --functional
```

**2. Android de verdad, en GitHub Actions.** El workflow [`Termux on Android emulator`](.github/workflows/termux-emulator.yml) arranca un emulador x86_64 con KVM, instala Termux dentro y ejecuta el instalador como `com.termux`:

- modo `patch` (~15 min): instala dsh sin compilar módulos nativos, aplica `patch-dsh.mjs`, comprueba que el kernel de Android rechaza `link()` con `EACCES` y crea un fichero con `dsh-fs-local`. Incluye un **control**: la misma prueba sin parche debe fallar con `FS_IO_ERROR`.
- modo `full` (lento): `install-termux.sh` completo, `dsh --version`, arranque de `dsh web` y `checks.mjs`.

Los resultados quedan en `ci-results/<run>-<modo>/` (`summary.txt`, `ci.log`). El workflow se lanza a mano desde la pestaña *Actions* o al cambiar `termux-verify/` y este workflow.

**3. En tu móvil.** `bash termux-verify/verify.sh` instala con `install-termux.sh`, arranca `dsh web` y deja `~/dsh-verify/report.txt` con un PASS/FAIL por paso.

Qué se comprueba en `termux-verify/checks.mjs`: versión de Node frente al `engines` de dsh, `node-pty`, `koffi`, `sharp`, resolución y ejecución de `ripgrep`, semántica de `link()` en la plataforma, los cuatro parches (`node patch-dsh.mjs --check`) y la creación de un fichero nuevo con el servicio de dsh.

---

## 🐞 Modo debug: log para compartir

Si algo falla, el modo debug registra la sesión (peticiones HTTP, WebSocket, acciones de la interfaz y errores del turno) en una carpeta que puedes compartir sin login:

**Cómo arrancarlo:**

```bash
cd ~/dsh-termux-native-o-android-ai-agent-setup
bash termux-debug/dsh-web-debug.sh --install   # solo la primera vez
dsh-debug
```

1. Cierra antes cualquier `dsh web` que esté abierto: el modo debug usa el puerto 3080.
2. Termux muestra una línea `http://127.0.0.1:3080/?token=...`. Ábrela en Chrome del móvil.
3. Reproduce el problema (chat, login, click, etc.).
4. Pulsa **Ctrl+C** en Termux. El informe se escribe al salir.

Si `dsh-debug` no se encuentra, ejecuta directamente: `bash termux-debug/dsh-web-debug.sh`.

- Los logs se guardan en `/storage/emulated/0/Download/dsh-log/session-<fecha>/`: `events.log`, `terminal.txt` y `report.txt`.
- Si Download no es escribible, el log queda en `~/dsh-log/` y el script avisa.
- Las claves, tokens y correos se redactan. Revisa el log antes de compartirlo.
- Guía completa: [`termux-debug/README.md`](termux-debug/README.md).

## 🔐 Login de ChatGPT (plugin ChatGPT Subscription)

El plugin es [songoao25/dsh-chatgpt-sub](https://github.com/songoao25/dsh-chatgpt-sub). Desde la versión **0.11.x** el login es el oficial *Sign in with ChatGPT* (SIWC): no hace falta `~/.codex`, ni el Codex CLI, ni una API key.

**1. Instálalo o actualízalo.** Desde el móvil, lo más simple es *Plugins → Añadir plugin → `dsh-chatgpt-sub`*; por consola (necesita `pnpm`, que `install-termux.sh` ya deja instalado):

```bash
dsh plugin --profile web add dsh-chatgpt-sub   # repetirlo actualiza a la última versión
dsh web                                        # el plugin solo carga al reiniciar DSH
```

**2. Comprueba lo que sí necesita Termux.** Un `~/.codex` con permisos correctos **solo** hace falta para la barra de 5 h / semanal, que lee el `auth.json` del Codex CLI. El login de ChatGPT no lo usa. Aun así el instalador lo deja listo (`bash termux-verify/fix-chatgpt-codex-dir.sh`):

```bash
ls -ld ~/.codex    # drwx------ ... /data/data/com.termux/files/home/.codex
```

**3. Inicia sesión desde el móvil.** Abre `http://127.0.0.1:3080` **en el navegador del propio móvil** (no desde el PC), entra en *Plugins → ChatGPT Subscription* y pulsa «Iniciar sesión con ChatGPT» (en inglés, «Sign in with ChatGPT»). Debe abrirse una pestaña de `auth.openai.com`; al autorizar, OpenAI devuelve la respuesta a un `http://127.0.0.1:<puerto>/auth/callback` que el plugin abre en el móvil, y esa pestaña muestra la página de éxito («autorización completada»). Hay 5 minutos de margen.

**4. Verifica y, si falla, mira el error exacto.** Si el plugin no queda conectado, el mensaje de la interfaz o el estado guardado dicen qué pasó:

```bash
grep -o '"bound": *[a-z]*' ~/.dsh/dsh-chatgpt-sub/siwc-bind.json
```

`"bound": true` = conectado. Si es `false`, revisa qué error sale en el plugin y búscalo en la tabla de [Errores comunes](#-errores-comunes-y-qué-ejecutar): popup bloqueado, callback que vuelve a otro equipo, timeout, región no soportada o proxy son las causas habituales.

**5. Antecedente upstream (ya resuelto).** El fallo antiguo `oauth.write-failed` («iniciaste sesión pero no se pudo guardar») venía de que el plugin escribía `~/.codex/auth.json.tmp` sin crear `~/.codex`. Lo reportamos en [songoao25/dsh-chatgpt-sub#55](https://github.com/songoao25/dsh-chatgpt-sub/issues/55) y el autor lo arregló en **0.6.2**; en 0.11.x ese código ni existe. Solo si te quedas clavado en una versión vieja necesitas `bash termux-verify/fix-chatgpt-codex-dir.sh` (detalle en [`docs/upstream-issue-codex-dir.md`](docs/upstream-issue-codex-dir.md)).

---

## 🔁 Si no funciona: diagnóstico y alternativas de la comunidad

Esta guía fija `@deepseek-ai/dsh` sin versión. Al comprobarlo, se ven estos puntos:

- **Verificado en Linux (sandbox x64, Node 22.22.3):** `npm install @deepseek-ai/dsh@0.2.0-rc.2` instala bien, `dsh --version` devuelve `0.2.0-rc.2` y `dsh web` imprime `http://127.0.0.1:3080/?token=...`. Por tanto, el fallo es específico de **Android/Termux**, no del comando de arranque.
- **`@vscode/ripgrep` (usado por las herramientas `glob`/`grep`)** busca el paquete `@vscode/ripgrep-<platform>-<arch>`. En Termux la plataforma es `android`, que no existe en npm, así que el módulo lanza error. Esto no está cubierto por la guía original.
- **`node-pty`** no trae binario precompilado para Android y se compila con `node-gyp` en el propio móvil. Necesita clang, make y python.
- **`koffi`** también depende de binarios por plataforma, y no hay build `android-arm64` oficial.

### Corrección de ripgrep (verificada en simulación)

Instala el `rg` nativo de Termux y crea un paquete *shim* que lo expone con el nombre que espera `@vscode/ripgrep`:

```bash
pkg install -y ripgrep
cd ~/dsh-agent
D=node_modules/@vscode/ripgrep-android-arm64/bin
mkdir -p "$D"
echo '{"name":"@vscode/ripgrep-android-arm64","version":"1.18.0","main":"bin/rg"}' > node_modules/@vscode/ripgrep-android-arm64/package.json
printf '#!/data/data/com.termux/files/usr/bin/sh\nexec rg "$@"\n' > "$D/rg"
chmod +x "$D/rg"
```

Hay que repetir este paso tras cada `npm install` o actualización de dsh. La prueba se hizo simulando `process.platform = "android"` con `npm_config_arch=arm64` en Linux: el módulo resuelve el shim y `rg --version` responde. **Todavía no se ha probado en un móvil real.**

### Proyectos de la comunidad (GitHub)

| Proyecto | Qué ofrece | Notas |
| :--- | :--- | :--- |
| [Vengisk/deepseek-harness-termux](https://github.com/Vengisk/deepseek-harness-termux) | Parches automáticos sobre el paquete npm, instalador `install.sh`, compilación de `node-pty`/`koffi` en el dispositivo, shim de ripgrep y paquete precompilado `dsh-termux-full.tgz`. | Es el más completo en la documentación de problemas. Requiere Node ≥ 24. Sus parches están probados contra versiones 0.1.x. |
| [Yuifeng2016/deepseek-harness-termux](https://github.com/Yuifeng2016/deepseek-harness-termux) (fork de mermergi) | 18 parches idempotentes (`android-fix.mjs`), shim de ripgrep, app Android opcional con instalador. | Indica probar con **0.1.7-rc.2**: sin los parches 10, 11 y 18 no arranca. |
| [tkosub/dsh-termux-core](https://github.com/tkosub/dsh-termux-core) | Instalador `provision.sh` que aplica las correcciones y comprueba bloqueo de archivos, creación, imágenes y búsqueda. | Probado con **0.1.5-rc.1** y Android 11+. |
| [ARSADM7/termux-deepseek-harness](https://github.com/ARSADM7/termux-deepseek-harness) | Instalador de un comando con compilación nativa y configuración automática. | Probado en Android 16 / aarch64. Indica Android 11+. |
| [lilyco-42/dsh-termux](https://github.com/lilyco-42/dsh-termux) | `install.sh` que instala `@deepseek-ai/dsh` (sin versión fija) y aplica 7 parches: node-gyp, koffi (`android30`), sharp con libvips, shebang `--expose-internals`, y tres parches de publicación de archivos (`link()` → `rename()`) en sesiones, adjuntos y `fs-local`. | **Sus anclas se rompen con dsh ≥ 0.2.2-rc.1**: el paso 8 aborta con `patch anchor not found (0 matches): dsh may have changed` (verificado en este repo) y el paso 5 deja `rename()` sin `import`, que falla en ejecución. Este repo lo usa fijado a una versión de dsh y completa/corrige sus parches con `termux-verify/patch-dsh.mjs`. **No gestiona ripgrep**, así que `glob`/`grep` pueden seguir fallando. Requiere Android 11+. |

**Importante:** los proyectos anteriores están pensados para versiones 0.1.x. La versión actual en npm es **0.2.0-rc.2**. Si quieres usar uno de ellos, instala la versión que indique su README (por ejemplo, `npm install @deepseek-ai/dsh@0.1.7-rc.2`) en lugar de `latest`.

### Ruta recomendada

1. Haz la instalación limpia con `pkg` y Node 22.19+ o 24+.
2. Si solo falla la búsqueda (`glob`/`grep`), aplica la corrección de ripgrep de esta sección.
3. Si falla la compilación nativa, prueba `install.sh` de **Vengisk/deepseek-harness-termux** y consulta su documentación.
4. Si tienes un error distinto, copia el mensaje completo que aparece en Termux al ejecutar `./start-dsh.sh` y abre un *issue* en este repositorio.

---

## 🙏 Créditos y Agradecimientos

Esta guía es posible gracias a la investigación y parches de la comunidad open-source que identificaron las incompatibilidades nativas de Android:
- [@lilyco-42](https://github.com/lilyco-42) por el script de instalación y parches de `node-pty` y `koffi`.
- [@maxwell-feng](https://github.com/maxwell-feng) y [@Mooling0602](https://github.com/Mooling0602) por identificar la solución de `sharp-wasm32` y el wrapper `--expose-internals`.

---

## 📜 Licencia
Este documento es de libre uso. DeepSeek Harness es desarrollado por DeepSeek AI bajo licencia MIT.

---

## 🏷️ Palabras clave

DeepSeek Harness, DSH, DeepSeek en Android, DeepSeek Termux, Termux Android AI agent, instalar dsh en Android, `dsh web` Termux, agente de IA en el móvil sin PC, Node.js en Android, `android-arm64`, `flock is not supported`, `rename is not defined`, `node-pty` Termux, ripgrep Termux, ChatGPT subscription plugin Termux, `oauth.write-failed`, debug de agentes en Android.
