# Por qué fallaba la instalación: `patch anchor not found (0 matches)` en el paso `[8/9]`

Resumen del fallo que se reportó en un móvil real, de su causa y de lo que se
cambió en este repositorio. Reproducible y comprobable con los scripts del repo.

## Síntoma

```
[7/9] Fixing shebang (node --expose-internals)...
    shebang set: /data/data/com.termux/files/usr/bin/node --expose-internals
[8/9] Patching file publication (hard link -> rename fallback)...
Traceback (most recent call last):
  File "<stdin>", line 17, in <module>
AssertionError: patch anchor not found (0 matches); dsh may have changed

error: lilyco installer failed. Send the messages above.
```

El instalador se paraba ahí, `install-termux.sh` lo trataba como fatal y no se
llegaba a aplicar ninguna de las correcciones propias del repo.

## Causa

`install-termux.sh` descargaba el instalador de [lilyco-42/dsh-termux] fijado a
un commit, pero ese instalador hace `npm install -g @deepseek-ai/dsh` **sin
versión**, es decir instala `latest`. Sus pasos 5–8 parchean el código publicado
buscando **texto exacto**.

`@deepseek-ai/dsh 0.2.2-rc.1` cambió ese texto en `dsh-fs-local/lib/index.js`:

```diff
- if (createIfAbsent !== void 0) try {
+ if (options.createIfAbsent) try {
      await linkFile(tempPath, absolutePath);
  } catch (error) {
-     await throwGuardedCreateFailure(error, absolutePath, createIfAbsent.displayPath, inspectPublicationTarget);
+     await throwGuardedCreateFailure(error, absolutePath, displayPath, inspectPublicationTarget);
  }
```

La ancla del paso 8 (`if (createIfAbsent !== void 0) try {` + las dos líneas
siguientes) pasó a coincidir 0 veces → `assert` → `set -e` → instalador abortado.
Comprobado: la ancla coincide 1 vez en 0.2.0-rc.2 y 0.2.1-rc.5, y 0 veces desde
0.2.2-rc.1.

### El segundo fallo, silencioso

El paso 5 del mismo instalador sustituía `link()` por `rename()` en
`dsh-session-persistence-jsonl` **pero la línea del `import` también cambió**, así
que no la reemplazaba, y aun así imprimía `patched`:

```js
// 0.2.1 y anteriores
import { link, mkdir, mkdtemp, open, readFile, readdir, realpath, rm, stat, truncate } from "node:fs/promises";
// 0.2.2-rc.1 y posteriores (aparece lstat)
import { link, lstat, mkdir, mkdtemp, open, readFile, readdir, realpath, rm, stat, truncate } from "node:fs/promises";
```

Resultado: `await rename(tmp, finalPath)` sin `rename` importado → al guardar o
crear una sesión, `ReferenceError: rename is not defined`. Es el error que la
tabla de problemas del README atribuía a "algunas builds de dsh": en realidad lo
introducía el propio parcheo.

Y aunque el paso 8 no hubiera abortado, el parche que faltaba (`fs-local`) hace
que **crear un fichero nuevo** falle en Android con:

```
FS_IO_ERROR: cannot write "nuevo.txt": EACCES: permission denied, link
```

porque Android prohíbe `link(2)` a las apps no privilegiadas y ese parche es el
que añade el *fallback* a `rename()`.

## Reproducción (Linux, sin móvil)

```bash
# 1. El error original, con el instalador real y dsh 0.2.2-rc.5
node termux-verify/test-patches.mjs --versions 0.2.2-rc.5   # con el patcher nuevo: OK
#    con el instalador de lilyco tal cual: AssertionError en el paso 8

# 2. La matriz completa: 17/17 versiones soportadas (>= 0.1.5) parchean bien
node termux-verify/test-patches.mjs --all

# 3. El fallo funcional en Android, simulado con link() -> EACCES
node termux-verify/test-patches.mjs --versions 0.2.2-rc.5 --functional
```

## Arreglos en este repo

| Cambio | Para qué |
| :--- | :--- |
| `termux-verify/patch-dsh.mjs` | Sustituye los pasos 5, 6 y 8 del instalador externo (y el *shebang* del 7). Ancla en la línea mínima estable, admite las dos variantes de upstream (`createIfAbsent !== void 0` y `options.createIfAbsent`), comprueba sintaxis ESM y que todo `rename()`/`link()`/`unlink()` esté importado después de parchear, y es idempotente (`--check` para verificar sin tocar nada). |
| `install-termux.sh` | Fija `DSH_VERSION` (0.2.2-rc.5). Si el instalador externo aborta en sus parches pero dsh ya está instalado, **continúa** y aplica los parches del repo. Pregunta la API key si el paso 9 del instalador externo no llegó a ejecutarse. |
| `termux-verify/fix-node-gyp.mjs` | Aplica el parche de node-gyp **antes** del instalador externo, que entonces ve `delete variables.OS` y salta su propio paso 2 (el otro paso con ancla de texto exacto). |
| `termux-verify/checks.mjs` | Añade: `engines` de Node, semántica de `link()` en la plataforma, presencia de los cuatro parches y creación real de un fichero con `dsh-fs-local`. |
| `termux-verify/test-patches.mjs` | Test de regresión: matriz de versiones publicadas + prueba funcional con `link()` fallando con `EACCES`. Es lo que habría detectado esto antes de llegar al móvil. |
| CI | `.github/workflows/dsh-patches.yml` (Linux, ~3 min) y `.github/workflows/termux-emulator.yml` (emulador Android x86_64 con KVM y Termux dentro, modos `patch` y `full`). |

## Orden de paquetes en Termux (hallazgo del emulador)

En un Termux recién instalado, instalar paquetes **antes** de `pkg upgrade` deja
binarios enlazados contra librerías viejas:

```
CANNOT LINK EXECUTABLE "node": cannot locate symbol "_ZNSt6__ndk113__hash_memoryEPKvm"
CANNOT LINK EXECUTABLE "curl": cannot locate symbol "SSL_set_quic_tls_early_data_enabled"
```

`install-termux.sh` ahora hace `pkg update` + `pkg upgrade` primero,
instala después y verifica que `curl` y `node` arrancan (reinstalando
`libc++`/`openssl`/`libcurl` si no).

## Dos hallazgos más, del emulador Android

**1. npm 12 no ejecuta los scripts de instalación de las dependencias**

El `nodejs` de Termux hoy es Node 26.13.1 con npm 12.2.3. Ese npm pide una
lista blanca:

```
npm warn install-scripts   node-pty@1.2.0-beta.15 (install: node scripts/prebuild.js || node-gyp rebuild)
npm warn install-scripts   koffi@3.1.1 (install: node ./cnoke.cjs -P . -D src/koffi --prebuild --release)
npm warn install-scripts Run `npm install -g --allow-scripts=...` to allow these scripts once
```

Resultado: el instalador "termina bien", pero `node-pty` y `koffi` no tienen
binario y la terminal del agente no funciona. `install-termux.sh` ahora fija
`npm config set allow-scripts` antes de instalar y, si los módulos no cargan,
reinstala con `--allow-scripts=` (y vuelve a parchear después, porque reinstalar
sobrescribe los parches).

**2. En Android, `process.execPath` es el *linker*, no `node`**

`termux-exec` relanza cada proceso a través del linker dinámico, así que Node
informa `/system/bin/linker64` como `process.execPath`. Lanzar eso con flags de
Node falla con mensajes como `error: expected absolute path: "--check"`. Por eso
`termux-verify/node-bin.mjs` resuelve el binario real (`$NODE_BIN`, `argv[0]`,
`$PREFIX/bin/node`, `node` en `PATH`) y se usa tanto para comprobar sintaxis como
para escribir el *shebang* de `dsh`. Sin esto, el shebang podía acabar apuntando
al linker.

## Cómo evitar que vuelva a pasar

- No instalar `latest` a ciegas: fijar `DSH_VERSION` y subirla a mano tras pasar
  `node termux-verify/test-patches.mjs --all --functional`.
- Si aparece `anchor not found`, ese release cambió el código: actualizar
  `patch-dsh.mjs` (y añadir la versión al test), no desactivar la comprobación.

[lilyco-42/dsh-termux]: https://github.com/lilyco-42/dsh-termux
