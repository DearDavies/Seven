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

<p align="center">Firmada y notarizada por Apple · Actualizaciones automáticas integradas</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <strong>Español</strong>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/assets/ui-overview-dark.png" />
    <img src="Docs/assets/ui-overview.png" width="840" alt="Vista general de Seven: traducción multiservicio, historial y favoritos, OCR junto a la imagen original, anotación de capturas, captura con desplazamiento y ajustes de servicios de traducción." />
  </picture>
</p>

## Por qué Seven

Lee documentos en otro idioma, responde en una lengua distinta o anota una captura de pantalla desde la misma app en la barra de menús. Seven es software libre bajo licencia MIT y está notarizada por Apple.

## Funciones principales

### Traduce y reescribe en cualquier app

- **Traducción de selección y entrada** — Selecciona texto en otra app y pulsa el atajo para traducirlo, o usa el atajo de entrada para abrir el panel. Elige un idioma de destino directamente o deja que Seven alterne entre tus dos idiomas preferidos.
- **Traducción de captura** — Pulsa el atajo y dibuja un recuadro sobre texto que no puedes seleccionar, como texto en imágenes o subtítulos. Seven reconoce el texto en tu Mac y lo envía al panel de traducción.
- **Traducción sobre la imagen** — Selecciona un área con la misma indicación que en la traducción de capturas. También puedes traducir desde la barra de captura. El texto de la imagen se reconoce en tu Mac. Durante la traducción, un barrido recorre la selección de arriba abajo y se repite tras una breve pausa. Al principio, la traducción usa el primer servicio de su propia lista. Si configuras el doble clic para fijar, puedes hacer doble clic en un espacio vacío para fijar la imagen visible.
- **Traducir y reemplazar** — Selecciona texto en un campo editable y pulsa el atajo. Seven comprueba el campo y la selección originales antes de escribir la traducción de vuelta. Por ejemplo, redacta una respuesta en tu idioma dentro de un chat y conviértela al inglés en el mismo campo.
- **Servicios de traducción y lectura en voz alta** — Usa Apple Translation, Youdao, Google o un diccionario offline inglés–chino descargable. Añade tu propia clave API para servicios en streaming como OpenAI, Claude, Gemini y DeepSeek, o usa un endpoint compatible. Copia o escucha tanto el texto original como los resultados.
  Si Google Translate sigue indicando que el acceso está restringido tras el reintento automático, cambia de red o de servidor proxy y vuelve a intentarlo.
- **Prompts de IA personalizados** — Resume, reescribe o extrae puntos clave en el mismo panel, con resultados en Markdown nativo y copia de bloques de código en un clic.
- **Historial y favoritos** — Busca textos originales y traducciones entre servicios, guarda favoritos en una colección aparte y exporta cualquiera de las colecciones en JSON o Markdown.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-selection-translate.gif" width="380" alt="Demostración de traducción de selección" /><br />
      <sub><b>Traducir selección</b> — resalta texto en cualquier app y tradúcelo al instante</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-translate.gif" width="380" alt="Demostración de traducción de captura" /><br />
      <sub><b>Traducir captura</b> — captura texto no seleccionable en imágenes o gráficos</sub>
    </td>
  </tr>
</table>

<p align="center">
  <img src="Docs/assets/demo-translate-replace.gif" width="680" alt="Demostración de traducir y reemplazar" /><br />
  <sub><b>Traducir y reemplazar</b> — redacta en tu idioma y reemplázalo directamente en chats o campos de texto</sub>
</p>

### Captura, anota y fija en pantalla

- **Regiones, ventanas y selección inteligente** — Congela la pantalla para seleccionar un área o una ventana, combina varias ventanas, restaura la última región o copia un color HEX. Activa la selección inteligente para elegir controles concretos dentro de las ventanas.
- **Anotación no destructiva** — Añade flechas, formas, llamadas numeradas, texto, pixelado o foco destacado. Deshaz o rehace ediciones, exporta PNG o JPG a resolución original o usa el menú Compartir de macOS. Por ejemplo, señala con una flecha el botón que un compañero debe cambiar.
- **Captura con desplazamiento** — Desplázate arriba o abajo para unir una captura larga con vista previa en vivo. Anota, copia, guarda, comparte, fija o extrae texto del resultado.
- **Notas e imágenes fijadas** — Mantén una captura, una imagen del portapapeles o texto flotando sobre otras ventanas. Ajusta el zoom y la opacidad o anota directamente sobre el pin. Ideal para fijar una imagen de referencia mientras diseñas.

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
</table>

### Extrae texto en tu Mac

- **OCR local y formato inteligente** — Apple Vision reconoce el texto directamente en tu Mac. Selecciona texto sobre la propia imagen y usa el panel contiguo para editar, reorganizar párrafos, traducir o exportar como TXT. Puedes cotejar una cita contra una página escaneada antes de copiarla en tus notas.
- **OCR silencioso e importación de imágenes** — Copia el resultado directamente al portapapeles o envía una imagen a OCR desde «Abrir con» en Finder, arrastrando y soltando o desde el portapapeles. También puedes abrir imágenes locales para anotarlas.

<p align="center">
  <img src="Docs/assets/demo-ocr.gif" width="680" alt="Demostración de OCR local" /><br />
  <sub><b>OCR local</b> — captura cualquier zona para extraer, editar, reorganizar o traducir texto</sub>
</p>

### Adáptalo a tu estilo

- Configura idiomas frecuentes, orden de servicios de traducción, atajos globales y acciones de la barra de captura. El panel de traducción puede seguir al cursor, recordar su posición o quedarse fijado.
- Elige el modo de color (sistema, claro u oscuro) con miniaturas que muestran el resultado, y un tema integrado distinto para el modo claro y el oscuro. Los temas se aplican por completo al panel de traducción, las imágenes fijadas, los resultados de OCR y las herramientas de captura; Ajustes conserva la apariencia de macOS y solo adopta el color de acento del tema.
- Compatible con Reducir movimiento y seis idiomas de interfaz (inglés, chino simplificado, chino tradicional, japonés, coreano y español).

<p align="center">
  <img src="Docs/assets/demo-settings.gif" width="680" alt="Demostración de ajustes y personalización" /><br />
  <sub><b>Ajustes y temas</b> — personaliza atajos, servicios, barras de herramientas y apariencia</sub>
</p>

## Descarga

Seven funciona en **macOS 14.0 (Sonoma) o posterior** en Apple Silicon e Intel.

**Instalar con Homebrew:**

```sh
brew install --cask crismakes/tap/seven
```

**O descargar directamente:**

1. En **Assets**, descarga y abre el archivo `.dmg`, o descarga y descomprime el `.zip`. [Última versión en GitHub](https://github.com/crismakes/Seven/releases/latest)
2. Arrastra **Seven** a **Aplicaciones** y ábrela desde allí.

Seven busca actualizaciones automáticamente. En **Ajustes → Acerca de**, puedes comprobar manualmente o activar **Descargar e instalar automáticamente**. Las versiones firmadas y notarizadas aparecen en el [feed de actualizaciones](appcast.xml).

Concede permiso de **Accesibilidad** para la selección entre apps, Traducir y reemplazar y la selección inteligente opcional. Concede **Grabación de pantalla** para capturas, captura con desplazamiento, traducción de capturas y OCR de pantalla.

<details>
<summary>Atajos de teclado predeterminados</summary>

| Acción | Atajo predeterminado |
|---|---|
| Traducir selección | `⌥D` |
| Traducir texto escrito | `⌥A` |
| Traducir captura | `⌥S` |
| Traducir y reemplazar | `⌃⌥T` |
| Captura de región | `⌃⌥S` |
| OCR de región | `⌃⌥O` |
| Otras acciones de captura, imagen, OCR y fijado | Sin asignar por defecto |

</details>

## Privacidad

- **Cero telemetría** — Seven no recopila estadísticas de uso.
- **Credenciales en tu Mac** — Las claves API se guardan por instancia de servicio en un archivo local (permisos `0700` en directorio y `0600` en archivo) y se excluyen de exportaciones y registros.
- **OCR local** — Apple Vision reconoce el texto en tu dispositivo. La traducción en línea envía el texto únicamente al proveedor elegido. Si la detección local de idioma no es concluyente, el detector en línea seleccionado (Youdao por defecto) puede recibir hasta 500 caracteres de la entrada; puedes cambiar a detección solo local en Ajustes. La síntesis de voz usa Youdao por defecto y solo solicita audio cuando inicias la reproducción.
- **Diagnósticos técnicos** — El panel de diagnóstico está oculto en las versiones oficiales. Los registros de desarrollo solo guardan eventos y métricas técnicas como tiempos y dimensiones, excluyendo textos del usuario, portapapeles, OCR, imágenes, títulos de ventanas y credenciales.

## Compilar desde el código fuente

<details>
<summary>Compilar, probar y empaquetar Seven</summary>

Usa **Xcode 26 o posterior** para compilar y empaquetar Seven. El paquete declara Swift tools 5.9, y la dependencia fijada de Markdown requiere **Swift 6.2 o posterior**, incluido en Xcode 26.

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

SwiftPM descarga las dependencias fijadas en la primera compilación. El script de empaquetado usa el nombre o huella SHA-1 del certificado en `SEVEN_SIGN_IDENTITY` si está definido; de lo contrario busca Developer ID Application en el llavero y recurre finalmente a la firma local de desarrollo. Usa `--local-signing` para omitir la detección automática de Developer ID o `--universal` para empaquetar para Apple Silicon e Intel. Para una compilación de desarrollo aislada, ejecuta `./build-app.sh release --variant dev`.

Consulta las [guías de ingeniería (chino simplificado)](AGENTS.md) y la [guía de publicación para mantenedores (chino simplificado)](Docs/Release.md).

</details>

## Agradecimientos

Seven utiliza [Sparkle](https://sparkle-project.org/) para las actualizaciones, [swift-markdown](https://github.com/swiftlang/swift-markdown) para el renderizado nativo de Markdown y [ECDICT](https://github.com/skywind3000/ECDICT) para el diccionario offline opcional inglés–chino.

Su flujo de trabajo también se inspira en grandes utilidades de macOS como Bob, Easydict y Snipaste.

Enlace de la comunidad: [LINUX DO](https://linux.do/).

## Licencia y comentarios

Seven es código abierto bajo la [Licencia MIT](LICENSE). Reporta errores o sugiere mejoras en [GitHub Issues](https://github.com/crismakes/Seven/issues), comparte prompts de IA y preguntas en [Discussions](https://github.com/crismakes/Seven/discussions), o consulta [SECURITY.md](SECURITY.md) para reportes privados de seguridad.
