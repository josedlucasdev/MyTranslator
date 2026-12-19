<div align="center">
  <img src="Resources/AppIcon.png" width="96" alt="Icono de MyTranslation">
  <h1>MyTranslator</h1>
  <p>Traducción de voz en ambos sentidos para llamadas en Mac.</p>
  <p><strong>macOS 26+</strong> · Apple Silicon · Swift 6.2 · SwiftUI · MLX</p>
  <a href="#primeros-pasos">Primeros pasos</a> · <a href="#compilar-desde-el-código">Compilar</a> · <a href="LOCAL.md">Guía de motores locales</a>
</div>

Imagina una reunión en inglés. Escuchas la conversación en español por los audífonos y lees el original junto a la traducción. Cuando respondes en español, los demás escuchan tu respuesta en inglés a través de un micrófono virtual.

![Panel de MyTranslation con una conversación de ejemplo en español e inglés](docs/screenshots/llamada.png)

*Captura de la interfaz con diálogo de demostración. El morado identifica la llamada y el verde tus intervenciones.*

## Cómo funciona

Puedes elegir un motor distinto para cada sentido de la conversación. Esta configuración de ejemplo prioriza escuchar pronto la traducción y deja que termines la frase antes de enviar tu respuesta.

| Etapa | De la llamada a tus audífonos | De tu micrófono a la llamada |
| --- | --- | --- |
| Reconocimiento | Parakeet TDT v3 con MLX | SpeechAnalyzer de Apple |
| Traducción | Apple Translation | Apple Translation |
| Voz | Piper en español | Piper en inglés o tu voz con Qwen3-TTS |
| Reproducción | Fragmentos confirmados mientras habla la otra persona | Frases completas por BlackHole 2ch |

El panel permite ajustar cuánto audio original escuchas, pausar la traducción y silenciar el micrófono. El modo simultáneo espera a que el reconocimiento confirme un fragmento antes de leerlo. La demora depende del ritmo del hablante, del modelo y del audio pendiente.

<details>
<summary><strong>Ver captura de idiomas, motores y velocidad por canal</strong></summary>

![Configuración de entrada simultánea a 1,25× y salida por frase completa](docs/screenshots/motores.png)

</details>

## Primeros pasos

La aplicación se llama **MyTranslation** en macOS. Este repositorio contiene el código fuente y las herramientas de empaquetado. El DMG de desarrollo y los pesos de los modelos se distribuyen por separado. Todavía no hay un instalador público notarizado.

Si tienes la edición completa, arrastra MyTranslation a Aplicaciones y ábrela. El asistente te guía para conceder permisos, preparar idiomas, activar BlackHole y probar los dispositivos. Los paquetes de idioma de Apple pueden requerir conexión la primera vez. BlackHole requiere autorización de administrador.

| Dónde | Micrófono | Salida |
| --- | --- | --- |
| MyTranslation | Tu micrófono físico | Tus audífonos |
| Zoom o Google Meet | BlackHole 2ch | Tus audífonos |

Selecciona la aplicación de la llamada en MyTranslation. Prueba los tonos antes de entrar en una reunión. Si escuchas eco, comprueba que el altavoz de la llamada apunta a los audífonos y que el micrófono físico está seleccionado en MyTranslation.

## Compilar desde el código

Usa un Mac con Apple Silicon, macOS 26 o posterior, Swift 6.2 y el SDK de macOS 26.

```bash
git clone https://github.com/josedlucasdev/MyTranslator.git
cd MyTranslator
swift test
bash scripts/build_app.sh release
```

La compilación ligera genera `build/MyTranslation.app`. Para usar el asistente con esta variante, prepara antes el motor local con [uv](https://docs.astral.sh/uv/) y el script siguiente. Necesitas conexión para la primera descarga y [BlackHole 2ch](https://existential.audio/blackhole/) instalado por separado.

```bash
bash scripts/setup_local_voice.sh
open build/MyTranslation.app
```

Para crear el **DMG con los motores incluidos**, reúne las versiones de Parakeet, Qwen3-TTS, Piper y BlackHole indicadas en la [guía de empaquetado](LOCAL.md#crear-la-imagen-en-el-equipo-de-compilación). Después ejecuta lo siguiente.

```bash
bash scripts/build_offline.sh
```

El resultado queda en `build/Offline/MyTranslation.dmg`. El script comprueba los recursos, firma los binarios, prueba los modelos con una referencia sintética y verifica la imagen.

## Pruebas

`swift test` ejecuta las pruebas que no requieren un servidor de voz activo. Con los motores e idiomas preparados, puedes ejecutar las pruebas de integración en dos tandas para reducir la presión de memoria.

```bash
export TEST_APP="$PWD/build/Offline/Applications/MyTranslation.app"
export SIM_PARAKEET=1 SIM_PIPER=1
bash scripts/test_local.sh --skip liveSidecar
bash scripts/test_local.sh --filter liveSidecar
```

## Privacidad

Los perfiles locales procesan el audio en el Mac. Los perfiles opcionales de Xiaomi MiMo usan servicios externos y requieren una clave de API. Elige una aplicación concreta como fuente para limitar qué audio se traduce. Usa únicamente muestras de voz propias o autorizadas.

## Estructura

- [Interfaz](Sources/MyTranslation) — panel flotante, asistente y ajustes.
- [Motor de traducción](Sources/MyTranslationCore) — captura, segmentación, traducción y reproducción.
- [Servidor local](Resources/LocalVoiceServer/server.py) — reconocimiento y síntesis por HTTP en la interfaz local.
- [Pruebas](Tests/MyTranslationTests) — contexto, repeticiones, orden de reproducción y latencia.
