<p align="center">
  <img src="Resources/Seven.png" width="96" height="96" alt="Seven" />
</p>

<h1 align="center">Seven</h1>

<p align="center">
  <strong>Una app nativa gratuita y de código abierto en la barra de menús de macOS (~3,3 MB en DMG) para capturas, grabación de pantalla, OCR local, bandeja del portapapeles y traducción con IA.</strong>
</p>

<p align="center">
  <a href="https://appseven.top">Sitio web</a> ·
  <a href="https://github.com/crismakes/Seven/releases/latest">Descargar última versión</a> ·
  <a href="https://github.com/crismakes/Seven/issues">Reportar error / Sugerir mejora</a>
</p>

<p align="center">
  <a href="https://github.com/crismakes/Seven/releases/latest"><img src="https://img.shields.io/github/v/release/crismakes/Seven?label=Latest%20Release" alt="Latest Release" /></a>
  <a href="https://github.com/crismakes/Seven/releases"><img src="https://img.shields.io/github/downloads/crismakes/Seven/total?label=Downloads" alt="Downloads" /></a>
  <img src="https://img.shields.io/badge/macOS_14%2B-Apple_Silicon_%26_Intel-000000?logo=apple&amp;logoColor=white" alt="macOS 14+ (Apple Silicon &amp; Intel)" />
  <img src="https://img.shields.io/badge/Apple-Notarized-2ea44f" alt="Apple Notarized" />
  <a href="https://github.com/crismakes/Seven/actions/workflows/ci.yml"><img src="https://github.com/crismakes/Seven/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License" /></a>
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <strong>Español</strong>
</p>

### Una app ligera en Swift en lugar de 4 o 5 utilidades en la barra de menús

| Flujo diario | Apps habituales de Mac | Seven (Gratis · MIT) |
| --- | --- | --- |
| Capturas, captura con desplazamiento y grabación MP4/GIF | CleanShot X / Shottr / Snipaste / Kap / Xnip | Integrado — captura con desplazamiento a 60fps, anotación no destructiva y anotación durante la grabación |
| Historial del portapapeles y bandeja en el borde | Paste / Maccy / PastePal / Yoink / Dropover | Integrado — historial del portapapeles solo en local + bandeja en el borde estilo Tarjetas estándar y Cuerda de tender |
| OCR sin conexión | TextSniper / OwlOCR / TRex / NormCap | Integrado — OCR local con Apple Vision, formato automático en varias columnas y códigos QR |
| Traducción entre apps y sobre la imagen | DeepL / PopClip / Mate Translate / Easydict / Pot | Integrado — sin API key, listo para usar (Apple, Google, Youdao y diccionario sin conexión), además de BYOK para OpenAI, Claude, Gemini y DeepSeek |
| Pantalla → entrega a AI Agent | Difuminar, guardar y cambiar de ventana manualmente | **Ocultación automática sin conexión de credenciales y correos + Pegado rápido en 1 clic hacia Claude, Cursor o Terminal** |

## Filosofía

Seven reúne los flujos de pantalla que ocurren juntos cada día —traducción, capturas, anotaciones, grabación de pantalla, fijado, portapapeles y OCR— en una sola herramienta nativa de macOS **ligera, limpia y contenida**. La meta no es volver las funciones más complejas, sino hacer lo más importante **más simple y natural**.

En una era en la que la IA es cada vez más capaz, muchas funciones pesadas y complejas dejan de hacer falta. Seven se centra en capturar y organizar lo que hay en tu pantalla para que puedas llevar texto, capturas o vídeo sin esfuerzo a **otras aplicaciones o a tu AI Agent**, y apartarse en cuanto terminas.

## Funciones principales

### Traduce y reescribe en cualquier app

- **Traducción de selección, entrada y captura** — Selecciona texto en cualquier app y tradúcelo con un atajo o con la selección con el ratón opcional. También puedes abrir el panel de entrada o seleccionar imágenes y subtítulos, con cambio automático entre tus dos idiomas preferidos.
- **Traducción sobre la imagen** — Coloca la traducción en su sitio dentro de la imagen, compárala con el original y cópiala, guárdala o sigue editando.
- **Traducir y reemplazar** — Redacta en tu idioma en un chat o editor y reemplázalo por la traducción con un solo atajo.
- **Varios servicios, prompts de IA e historial** — Incluye Traducción de Apple, Youdao, Google y un diccionario inglés-chino sin conexión. Conecta OpenAI, Claude, Gemini, DeepSeek y otras API compatibles, con prompts personalizados, lectura en voz alta, historial y favoritos.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-selection-translate.gif" width="400" alt="Demostración de traducción de selección" /><br />
      <sub><b>Traducir selección</b> — resalta texto en cualquier app y tradúcelo al instante</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-translate.gif" width="400" alt="Demostración de traducción de captura" /><br />
      <sub><b>Traducir captura</b> — captura texto en imágenes o subtítulos y tradúcelo en tu Mac</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-image-translation.gif" width="400" alt="Demostración de traducción sobre la imagen" /><br />
      <sub><b>Traducción sobre la imagen</b> — superpone la traducción en su sitio, compara y exporta</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-translate-replace.gif" width="400" alt="Demostración de traducir y reemplazar" /><br />
      <sub><b>Traducir y reemplazar</b> — redacta en tu idioma y reemplázalo directamente en chats o campos de texto</sub>
    </td>
  </tr>
</table>

### Captura, anota y fija en pantalla

- **Regiones, ventanas y selección inteligente** — Congela la pantalla y arrastra un área, haz clic en una ventana o deja que Seven detecte los controles. También puedes tomar un color y copiar su HEX.
- **Anotación no destructiva** — Flechas, formas, números, texto, mosaico y foco, exportados a resolución original en PNG / JPG o con el menú Compartir de macOS.
- **Captura con desplazamiento** — Une y previsualiza mientras te desplazas, hasta 60 000 píxeles, y exporta directamente o sigue anotando en el editor.
- **Grabación de pantalla** — Graba un área como MP4 o GIF, anota o pausa durante la grabación y, al terminar, recorta en la vista previa y copia, guarda o envía a otra app con un clic.
- **Notas e imágenes fijadas** — Mantén capturas, imágenes del portapapeles o texto por encima de todo, con zoom, opacidad y nuevas anotaciones.
- **Enviar a apps recientes** — La barra muestra las apps que añadiste; haz clic en una para enviarle tu captura o grabación e intentar pegarla. [Más información](https://appseven.top/features/#quick-paste)
- **Ocultar datos sensibles** — Detecta en tu Mac credenciales, correos y teléfonos y los oculta automáticamente; ajusta cada bloque o pulsa ⌘Z para deshacer todo el lote.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-annotate.gif" width="400" alt="Demostración de anotación de capturas" /><br />
      <sub><b>Captura y anotación</b> — marca áreas con herramientas no destructivas y exporta con nitidez</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-scrolling-capture.gif" width="400" alt="Demostración de captura con desplazamiento" /><br />
      <sub><b>Captura con desplazamiento</b> — unión fluida a 60fps con vista previa en directo para páginas largas</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-quick-paste.gif" width="400" alt="Demostración de pegado rápido" /><br />
      <sub><b>Pegado rápido</b> — haz clic en un icono de app reciente en la barra para copiar y pegar la captura directamente en ella</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screen-recording.gif" width="400" alt="Demostración de grabación de pantalla" /><br />
      <sub><b>Grabación de pantalla</b> — Graba un área seleccionada, anota mientras grabas y luego recorta y copia o guarda en MP4 / GIF</sub>
    </td>
  </tr>
</table>

### Bandeja temporal y gestión del portapapeles

- **Historial del portapapeles** — Actívalo para reunir el texto, los enlaces, las imágenes y los archivos que copies junto a tus capturas y grabaciones.
- **Listas y búsqueda** — Organiza los elementos en tus propias listas, deja que las listas inteligentes los clasifiquen según condiciones y encuéntralos con la búsqueda.
- **Siempre a mano** — Abre la bandeja desde un borde de la pantalla o con un atajo, haz clic para copiar, arrastra para usar, selecciona varios o previsualiza; las capturas también ofrecen OCR y traducción con el clic derecho.
- **Dos estilos** — Elige Tarjetas estándar o Cuerda de tender, que cuelga los elementos de una cuerda con pinzas.

<p align="center">
  <img src="Docs/assets/demo-screenshot-history.gif" width="800" alt="Demostración de la bandeja temporal y la gestión del portapapeles" /><br />
  <sub><b>Bandeja temporal</b> — abre desde el borde de la pantalla lo que has copiado y tus capturas, arrastra varios elementos a la vez, míralos por listas o cambia al estilo Cuerda de tender</sub>
</p>

### OCR local y personalización

- **OCR local y formato inteligente** — Apple Vision reconoce texto sin conexión. Selecciona texto directamente sobre la imagen original, ordena las columnas automáticamente y envía el resultado a traducir con un clic. El OCR silencioso copia directo al portapapeles, reconoce códigos QR e importa imágenes desde Finder, arrastrándolas o desde el portapapeles.
- **OCR visual con IA (opcional)** — Si el resultado local no basta, conecta un modelo de visión para reconocer de nuevo; la imagen actual solo se envía al servicio elegido cuando cambias a una fuente de IA o vuelves a reconocer.
- **Temas y otras preferencias** — Elige temas integrados distintos para el modo claro y el oscuro, y uno de cuatro iconos de la barra de menús, o ocúltalo. Define tus atajos, el orden de los servicios de traducción y OCR, los botones de la barra de captura y los comandos del menú, en cualquiera de seis idiomas de interfaz.
- **Importar y exportar configuración** — Haz copias de seguridad o migra ajustes, atajos y servicios de traducción y OCR en un archivo JSON, con la opción de incluir las claves de API.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-ocr.gif" width="400" alt="Demostración de OCR local" /><br />
      <sub><b>OCR local</b> — captura cualquier zona para extraer, editar, reorganizar o traducir texto</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-settings.gif" width="400" alt="Demostración de ajustes y personalización" /><br />
      <sub><b>Ajustes y temas</b> — personaliza atajos, servicios, barras de herramientas y apariencia</sub>
    </td>
  </tr>
</table>

## Esquema URL e integraciones

| URL | Acción |
| --- | --- |
| `seven://translate` | Traducción por entrada (con `text`, `from` y `to` opcionales) |
| `seven://translate-selection` | Traducción de selección |
| `seven://translate-screenshot` | Traducción de captura |
| `seven://ocr` | OCR de región |
| `seven://screenshot` | Captura de región |
| `seven://long-screenshot` | Captura con desplazamiento |
| `seven://pin-clipboard` | Fijar desde el portapapeles |
| `seven://settings` | Abrir Ajustes |

Codifica `text` como UTF-8 con porcentajes. `from` y `to` son opcionales y aceptan códigos como `en`, `zh-Hans`, `ja` o `auto`; si los omites, se usan tus ajustes actuales.

- **PopClip** — Selecciona el fragmento siguiente (o descarga [Seven.popcliptxt](Tools/Seven.popcliptxt)) e instala la extensión en PopClip.

  ```yaml
  #popclip
  name: Seven
  icon: circle filled 7
  url: "seven://translate?text=***"
  ```

- **Raycast** — Crea un Quicklink con `seven://ocr` o `seven://translate?text={argument name="Text"}`.
- **Atajos** — Añade la acción **Abrir URL** con cualquiera de las direcciones `seven://` anteriores.

Ejemplo:

```sh
open 'seven://translate?text=Hello%20Seven&from=en&to=ja'
```

## Descarga

Seven funciona en **macOS 14.0 (Sonoma) o posterior** en Apple Silicon e Intel.

**Instalar con Homebrew:**

```sh
brew install --cask crismakes/tap/seven
```

**O descargar directamente:**

1. En **Assets**, descarga y abre el archivo `.dmg`, o descarga y descomprime el `.zip`. [Última versión en GitHub](https://github.com/crismakes/Seven/releases/latest)
2. Arrastra **Seven** a **Aplicaciones** y ábrela desde allí.

Seven busca actualizaciones automáticamente, y también puedes comprobarlo en **Ajustes → Acerca de**. Feeds de actualización: [Apple Silicon](appcast-arm64.xml), [Intel](appcast-x86_64.xml), [universal anterior](appcast.xml).

Sigue la guía del primer inicio para conceder permisos: la traducción de selección, Traducir y reemplazar y la selección inteligente necesitan **Accesibilidad**; las capturas, la grabación y el OCR de captura necesitan **Grabación de pantalla**.

## Privacidad

- **Sin envío automático de fallos** — Seven no incluye informes de fallos. Si algo falla, exporta un paquete de diagnóstico en **Ajustes → Acerca de**; no contiene texto original, traducciones, capturas ni claves API, y tú decides si lo envías.
- **Credenciales en tu Mac** — Las claves API se guardan en archivos locales que solo tú puedes leer y nunca aparecen en exportaciones ni registros.
- **Tú activas la recopilación del portapapeles** — Está desactivada por defecto y lo recopilado se guarda solo en tu Mac. La recopilación automática omite los campos de contraseña y puedes excluir apps.
- **OCR local y envíos opcionales** — El reconocimiento de texto se hace en tu Mac por defecto. El contenido solo se envía a los servicios que elijas para traducción en línea, lectura en voz alta o visión con IA. Si el idioma es difícil de identificar, hasta 500 caracteres pueden ir al servicio de detección en línea; puedes cambiar a detección local en Ajustes.
- **Diagnósticos técnicos** — El registro local solo guarda métricas técnicas como tiempos y tamaños, nunca tu contenido, y solo sale de tu Mac cuando exportas el diagnóstico.

## Compilar desde el código fuente

<details>
<summary>Compilar, probar y empaquetar Seven</summary>

Usa **Xcode 26 o posterior** para compilar y empaquetar Seven. El paquete declara Swift tools 5.9.

```sh
git clone https://github.com/crismakes/Seven.git
cd Seven

swift build
swift test

# Ejecuta una vez si no tienes un certificado Developer ID Application
./setup-local-signing.sh

./build-app.sh release
open Seven.app
```

SwiftPM descarga las dependencias fijadas en la primera compilación. El script de empaquetado usa el nombre o huella SHA-1 del certificado en `SEVEN_SIGN_IDENTITY` si está definido; de lo contrario busca Developer ID Application en el llavero y recurre finalmente a la firma local de desarrollo. Usa `--local-signing` para omitir la detección automática de Developer ID, `--arch arm64|x86_64` para compilar una sola arquitectura o `--universal` para empaquetar para Apple Silicon e Intel. Para una compilación de desarrollo aislada, ejecuta `./build-app.sh release --variant dev`.

Consulta las [guías de ingeniería (chino simplificado)](AGENTS.md) y la [guía de publicación para mantenedores (chino simplificado)](Docs/Release.md).

</details>

## Agradecimientos

Seven utiliza [Sparkle](https://sparkle-project.org/) para las actualizaciones, [swift-cmark](https://github.com/swiftlang/swift-cmark) para el renderizado nativo de Markdown y [ECDICT](https://github.com/skywind3000/ECDICT) para el diccionario offline opcional inglés–chino.

Su flujo de trabajo también se inspira en grandes utilidades de macOS como Bob, Easydict y Snipaste.

Enlace de la comunidad: [LINUX DO](https://linux.do/).

## Licencia y comentarios

Seven es código abierto bajo la [Licencia MIT](LICENSE). Reporta errores o sugiere mejoras en [GitHub Issues](https://github.com/crismakes/Seven/issues), comparte prompts de IA y preguntas en [Discussions](https://github.com/crismakes/Seven/discussions), o consulta [SECURITY.md](SECURITY.md) para reportes privados de seguridad.
