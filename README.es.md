<p align="center">
  <img src="Resources/Seven.png" width="96" height="96" alt="Seven" />
</p>

<h1 align="center">Seven</h1>

<p align="center">
  <strong>Una app nativa en la barra de menús de macOS para traducción con IA, anotación de capturas y OCR local.</strong>
</p>

<p align="center">
  <a href="https://github.com/crismakes/Seven/releases/latest"><img src="https://img.shields.io/github/v/release/crismakes/Seven?label=Latest%20Release" alt="Latest Release" /></a>
  <a href="https://github.com/crismakes/Seven/releases"><img src="https://img.shields.io/github/downloads/crismakes/Seven/total?label=Downloads" alt="Downloads" /></a>
  <img src="https://img.shields.io/badge/macOS_14%2B-Apple_Silicon_%26_Intel-000000?logo=apple&amp;logoColor=white" alt="macOS 14+ (Apple Silicon &amp; Intel)" />
  <img src="https://img.shields.io/badge/Apple-Notarized-2ea44f" alt="Apple Notarized" />
  <a href="https://github.com/crismakes/Seven/actions/workflows/ci.yml"><img src="https://github.com/crismakes/Seven/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License" /></a>
</p>

<h3 align="center"><a href="https://github.com/crismakes/Seven/releases/latest">Descargar última versión</a></h3>

<p align="center">Firmada y notarizada por Apple · Actualizaciones automáticas integradas · Código abierto (MIT)</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <strong>Español</strong>
</p>

## Filosofía

Seven reúne los flujos de pantalla que ocurren juntos cada día —traducción, capturas, anotaciones, grabación de pantalla, fijado y OCR— en una sola herramienta nativa de macOS **ligera, limpia y contenida**. La meta no es volver las funciones más complejas, sino hacer lo más importante **más simple y natural**.

En una era en la que la IA es cada vez más capaz, muchas funciones pesadas y complejas dejan de hacer falta. Seven se centra en capturar y organizar lo que hay en tu pantalla para que puedas llevar texto, capturas o vídeo sin esfuerzo a **otras aplicaciones o a tu AI Agent**, y apartarse en cuanto terminas.

## Funciones principales

### Traduce y reescribe en cualquier app

- **Traducción de selección, entrada y captura** — Resalta texto en cualquier app mediante un atajo o la selección con el ratón opcional (muestra un icono de traducción al seleccionar, con clic o cursor encima, compatibilidad con más apps y apps excluidas), abre el panel de entrada o captura texto de imágenes y subtítulos, alternando automáticamente entre tus dos idiomas preferidos. La compatibilidad con más apps al seleccionar texto está desactivada por omisión. Si la activas, Seven intenta copiar el texto cuando no puede leerlo directamente. Esto puede modificar el portapapeles y los gestores de historial pueden guardar el texto. En Apps excluidas, pulsa ＋ para añadir una app. Selecciónala y pulsa − para volver a mostrar el icono de traducción en esa app.
- **Traducción sobre la imagen** — Selecciona un área directamente o desde la barra de captura para superponer la traducción sobre la imagen; alterna entre el original y el resultado, copia, guarda o sigue editando.
- **Traducir y reemplazar** — Redacta en tu idioma dentro de un chat o campo editable y reemplázalo en el mismo sitio por la traducción.
- **Varios servicios, prompts de IA e historial** — Incluye Apple Translation, Youdao, Google y un diccionario offline inglés–chino descargable, además de OpenAI, Claude, Gemini, DeepSeek o endpoints compatibles con prompts personalizados, Markdown, lectura en voz alta y exportación a JSON/Markdown. En Configuración de traducción → Historial y favoritos, activa Guardar historial para elegir el límite de registros. Si lo desactivas, podrás seguir consultando el historial y los favoritos existentes. Asigna un atajo a Abrir historial en Configuración de traducción o elige Historial en la barra de menús.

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

- **Regiones, ventanas y selección inteligente** — Congela la pantalla para seleccionar áreas, ventanas o controles de la interfaz, combinar varias ventanas, restaurar la última región o copiar colores HEX. En Acciones y visualización puedes ajustar la acción al hacer doble clic en una zona sin anotaciones de la selección, el sonido, las guías en cruz, la lupa y la sombra. En la barra de captura, la casilla Mostrar a la derecha de cada atajo controla la visibilidad del botón. Los atajos se muestran al seleccionar un área y se ocultan si el puntero se acerca o la selección los cubre.
- **Anotación no destructiva** — Añade flechas, formas, llamadas numeradas, texto, pixelado o foco destacado con deshacer/rehacer, exportación PNG/JPG a resolución original con los colores de la pantalla y menú Compartir de macOS con la opción de copiar una sola imagen PNG a resolución original. En el editor de capturas con desplazamiento puedes recorrer la imagen. Las anotaciones se recortan al área seleccionada en el editor y al exportar.
- **Captura con desplazamiento** — Desplázate arriba o abajo para unir una captura larga con vista previa en vivo y dimensiones en píxeles, hasta 60.000 píxeles de alto. Cuando cabe a la derecha, la vista previa se alinea con el borde superior de la selección y puede crecer hasta alcanzar su altura si la selección es alta. Copiar, Guardar o el icono de una app envían la imagen directamente sin abrir el editor; también puedes abrir el editor para anotar, fijar o extraer texto.
- **Grabación de pantalla** — Inicia la grabación desde la barra de capturas o usa Grabar área desde la barra de menús o con un atajo global. En Ajustes de grabación → Guardar y exportar, elige la ubicación, la calidad y los fotogramas por segundo del MP4 y la calidad del GIF. Las áreas pequeñas se amplían automáticamente hasta un mínimo de 100 × 100 pt. Ajusta el área, elige MP4 (15/24/30/60 fps) o GIF diferencial, y mezcla opcionalmente el audio del sistema con el micrófono elegido, pausa y reanuda, dibuja anotaciones en vivo con desvanecimiento automático, o muestra ondas al hacer clic y atajos en pantalla sin registrar texto ni contraseñas. Si activas las ondas y la captura del puntero, el puntero se encoge al pulsar y rebota suavemente al soltar el botón en la grabación. Pulsa la marca de verificación o repite el atajo para detener la grabación y copiarla. También puedes guardarla directamente. Cuando el sonido de grabación completada está activado, un sonido propio del sistema macOS confirma la copia o el guardado. MP4 no tiene límite de duración. La frecuencia de fotogramas del GIF depende de la calidad. Las grabaciones GIF muestran una cuenta atrás durante los últimos 10 segundos y, al llegar a 60 segundos, se detienen y se abren en el editor. Pulsa las tijeras para previsualizar y recortar. Arriba a la derecha se muestran las dimensiones en píxeles para la calidad elegida. El tamaño del archivo aparece a la derecha de la duración de la selección, sobre la barra de recorte. La reproducción y el recorte comparten una barra. La duración se redondea al segundo más cercano o muestra «< 1 s» para clips más breves, sin afectar a la precisión del recorte. La velocidad de 0,5× a 2× solo se aplica a la vista previa. Elige la calidad en Ajustes antes de grabar. La vista previa muestra el formato y la calidad sin permitir cambios. Si el procesamiento tarda más de 400 ms, aparece un indicador. Puedes reproducir, recortar o cerrar la vista previa mientras esperas. Cuando esté listo, comparte mediante macOS (AirDrop), guarda, copia o envía a apps recientes.
- **Notas e imágenes fijadas** — Mantén capturas, imágenes del portapapeles o texto sobre otras ventanas con zoom, opacidad y reanotación en el sitio. Arrastra cualquier borde o esquina para cambiar el tamaño sin alterar las proporciones. Fijar una captura desde el editor es silencioso. En Acciones y visualización de las imágenes fijadas puedes ajustar la rueda, la selección y copia de texto y las sombras.
- **Bandeja temporal** — Seven guarda en este Mac las capturas normales y con desplazamiento después de copiarlas, guardarlas o fijarlas, y las grabaciones de pantalla (MP4 o GIF) después de copiarlas, pegarlas con el pegado rápido o guardarlas. Abre la bandeja temporal desde la barra de menús o el borde superior, izquierdo o derecho de la pantalla. Las tarjetas muestran cuándo se tomó cada captura y su tamaño en píxeles. Haz clic en una tarjeta para copiarla y cerrar el panel, arrástrala para exportarla como PNG, usa el círculo de la esquina o ⌘-clic para seleccionar varias y arrastrarlas o eliminarlas juntas, o haz clic derecho para aplicar OCR, traducir la imagen o mostrarla en el Finder. Las tarjetas de grabación muestran el formato y la duración; al hacer clic se copia el archivo. En Ajustes → Bandeja temporal puedes desactivar la bandeja temporal, elegir qué borde de la pantalla la abre, elegir cuántas capturas conservar y cuánto espacio pueden ocupar las grabaciones, o vaciarla.
- **Enviar a apps recientes** — Activa Pegado rápido en Ajustes → Captura y grabación. Pulsa ＋ para añadir una app en ejecución u Otras apps… para elegir varias instaladas. Selecciona una app y pulsa − para quitarla. La barra muestra hasta tres apps en ejecución por orden de uso reciente. Al hacer clic en un icono, Seven copia la captura o grabación, cambia a la app e intenta pegarla. Sin permiso de Accesibilidad, pulsa ⌘V. [Más información](https://appseven.top/features/#quick-paste)
- **Ocultar datos sensibles** — Ejecuta la detección local desde las opciones de mosaico al editar una captura normal, una captura con desplazamiento terminada o una imagen fijada. Cubre credenciales comunes, correos electrónicos y teléfonos con el pixelado o desenfoque actual. Ajusta o elimina cada bloque, o deshaz el lote con ⌘Z.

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
      <img src="Docs/assets/demo-screenshot-history.gif" width="400" alt="Demostración de la bandeja temporal" /><br />
      <sub><b>Bandeja temporal</b> — desliza las capturas recientes desde el borde de la pantalla para copiar, arrastrar, seleccionar varias o ejecutar OCR y traducción</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-quick-paste.gif" width="400" alt="Demostración de pegado rápido" /><br />
      <sub><b>Pegado rápido</b> — haz clic en un icono de app reciente en la barra para copiar y pegar la captura directamente en ella</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screen-recording.gif" width="400" alt="Demostración de grabación de pantalla" /><br />
      <sub><b>Grabación de pantalla</b> — Graba un área seleccionada, anota mientras grabas y luego recorta y copia o guarda en MP4 / GIF</sub>
    </td>
  </tr>
</table>

### OCR local y personalización

- **OCR local y formato inteligente** — Apple Vision reconoce texto sin conexión, con selección directa sobre la imagen original, reorganización de párrafos, copia silenciosa al portapapeles e importación desde Finder, arrastrar y soltar o portapapeles. En los ajustes de OCR puedes desactivar la detección automática de códigos QR, la copia automática de resultados o la selección de texto en la imagen original. Las capturas pueden incluir la ventana de OCR. Al iniciar OCR de forma independiente o abrir una imagen local para editarla, la ventana de OCR permanece visible si está fijada. En Reconocimiento y resultados puedes ajustar el sonido del OCR silencioso. Elige el idioma en OCR → Servicio, en el OCR local.
- **OCR visual con IA (opcional)** — El reconocimiento inicial y el OCR silencioso siempre usan Apple Vision en local; también puedes añadir modelos con visión en Ajustes y la imagen actual solo se envía al endpoint elegido cuando seleccionas ese servicio o vuelves a ejecutarlo.
- **Temas y preferencias** — Configura atajos globales, orden de servicios de traducción y OCR, barra de captura y seis idiomas de interfaz; elige temas distintos para modo claro y oscuro mientras Ajustes conserva el aspecto nativo de macOS con el color de acento del tema, también en los botones principales de los diálogos de Ajustes de Seven; puedes centrar la ventana de traducción en la pantalla del puntero. En Básicos puedes elegir uno de cuatro iconos de la barra de menús u ocultarlo. La columna Barra de menús en los ajustes de atajos de traducción, capturas, grabación y OCR permite mostrar u ocultar cada comando sin cambiar su atajo. Las capturas y las grabaciones tienen destinos y sonidos de finalización independientes. Elige el método de detección y los dos idiomas en la sección de idioma de destino automático de los ajustes de traducción.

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

Codifica `text` como UTF-8 con porcentajes. Seven admite hasta 20 000 bytes después de decodificarlo. Los parámetros opcionales `from` y `to` aceptan códigos compatibles como `en`, `zh-Hans`, `zh-Hant` o `ja`, además de `auto`. Al omitir un parámetro, se usa el idioma actual de ese lado. Los parámetros se aplican a la sesión actual de la ventana y conservan las preferencias de idioma guardadas.

- **PopClip** — Selecciona el fragmento siguiente (o descarga [Seven.popcliptxt](Tools/Seven.popcliptxt)) y elige instalar la extensión en PopClip. La extensión envía a Seven el texto seleccionado con codificación URL. [PopClip](https://www.popclip.app/dev/url-actions)

  ```yaml
  #popclip
  name: Seven
  icon: circle filled 7
  url: "seven://translate?text=***"
  ```

- **Raycast** — Abre Create Quicklink en Raycast. Usa `seven://ocr` para iniciar OCR de captura o `seven://translate?text={argument name="Text"}` para escribir en Raycast el texto que quieres traducir. [Raycast Quicklinks](https://manual.raycast.com/quicklinks)
- **Atajos** — Añade la acción **Abrir URL** con cualquiera de las direcciones `seven://` anteriores.

Ejecuta el siguiente ejemplo en Terminal. Una versión de prueba compilada con `--variant <name>` usa `seven-<name>://`.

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

Seven busca actualizaciones automáticamente. En **Ajustes → Acerca de**, puedes comprobar manualmente o activar **Descargar e instalar automáticamente**. Las versiones firmadas y notarizadas aparecen en los feeds de actualizaciones ([Apple Silicon](appcast-arm64.xml), [Intel](appcast-x86_64.xml), [universal anterior](appcast.xml)).

Al abrir Seven por primera vez, puedes configurar los permisos y el inicio de sesión o hacer clic directamente en Continuar. Inicio rápido muestra los atajos de traducción, captura, grabación y OCR. Haz clic en Listo para cerrar la guía y accede a Seven desde la barra de menús.

Concede permiso de **Accesibilidad** para la selección entre apps, Traducir y reemplazar y la selección inteligente. Concede **Grabación de pantalla** para capturas, captura con desplazamiento, grabación, traducción de capturas y OCR de captura. Con permiso de accesibilidad, Seven detecta los controles automáticamente. Sin él puedes seleccionar un área o una ventana completa.

## Privacidad

- **Sin envío automático de fallos** — Seven no incluye ningún servicio de informes de fallos. Si algo va mal, exporta un ZIP de diagnóstico desde **Ajustes → Acerca de** (versión e información del sistema, registro de actividad reciente y resúmenes de fallos) y decide tú si enviarlo. La exportación excluye texto, traducciones, contenido del portapapeles o de OCR, capturas, títulos de ventanas, claves API y rutas con tu nombre de usuario; los hosts de servicios que añadiste tú aparecen como `custom`. Si Seven se cierra inesperadamente y el siguiente arranque encuentra el informe de fallo correspondiente del sistema, ofrece la exportación una vez.
- **Credenciales en tu Mac** — Las claves API se guardan por instancia de servicio en un archivo local (permisos `0700` en directorio y `0600` en archivo) y se excluyen de exportaciones y registros.
- **OCR local y envíos opcionales** — El reconocimiento inicial y el OCR silencioso siempre se ejecutan en local con Apple Vision; la imagen actual solo se envía a un endpoint remoto cuando seleccionas un servicio de OCR visual con IA o vuelves a ejecutarlo. La traducción en línea envía el texto únicamente al proveedor elegido. Si la detección local de idioma no es concluyente, el detector en línea seleccionado (Youdao por defecto) puede recibir hasta 500 caracteres de la entrada; puedes cambiar a detección solo local en Ajustes. La síntesis de voz usa Youdao por defecto y solo solicita audio cuando inicias la reproducción.
- **Diagnósticos técnicos** — El registro de actividad local solo guarda eventos y métricas técnicas como tiempos y dimensiones, excluyendo textos del usuario, portapapeles, OCR, imágenes, títulos de ventanas y credenciales, y solo sale de tu Mac cuando exportas el diagnóstico.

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
