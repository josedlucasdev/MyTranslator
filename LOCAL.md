# Traducción local en macOS

## Instalación con motores incluidos

En un Mac con Apple Silicon y macOS 26 o posterior, abre `build/Offline/MyTranslation.dmg`, arrastra MyTranslation a Aplicaciones y ábrela desde allí. La imagen contiene Python 3.12, MLX Audio, FFmpeg, Parakeet TDT v3, Qwen3-TTS Base de 0,6 B, Piper con voces Lessac y Davefx y el instalador de BlackHole 2ch 0.7.1. No contiene grabaciones personales, perfiles, claves ni configuraciones del equipo de compilación.

1. El asistente prepara Parakeet y solicita acceso al micrófono y al reconocimiento de voz. macOS pide permiso para capturar audio al iniciar la primera llamada.
2. Elige dos idiomas y prepara los recursos de Apple que falten desde el asistente. Estos recursos los administra macOS y su primera descarga requiere conexión.
3. Si BlackHole 2ch no está activo, abre el instalador incluido, autoriza la instalación como administrador y vuelve a comprobar el dispositivo. Si macOS requiere reiniciar, vuelve a abrir la app después.
4. Selecciona la aplicación de la llamada, el micrófono y los audífonos. Prueba ambos tonos. En Meet o Zoom escoge BlackHole 2ch como micrófono y tus audífonos como altavoz.
5. Usa la voz predeterminada o añade una referencia propia para la clonación local. Puedes volver desde Configuración → Asistente.

La edición de prueba está firmada para desarrollo. Para publicación externa quedan pendientes la firma Developer ID Application, la notarización, la revisión de las condiciones de redistribución y una prueba en otro Mac limpio.

## Crear la imagen en el equipo de compilación

Ejecuta `bash scripts/build_offline.sh` desde la raíz. Requiere Swift 6.2, uv, las dos revisiones de modelos indicadas en `scripts/prepare_offline.sh` en la caché de Hugging Face y los cuatro archivos de Piper. Se pueden indicar `HF_HUB_CACHE`, `PIPER_DIR` y `BLACKHOLE_PKG`. El instalador se valida por huella y firma del proveedor. El entorno de compilación se conserva en `build/Offline/assets`. Para recrearlo usa una ruta nueva en `OFFLINE_ASSETS`. El script comprueba los modelos, firma los binarios, ejecuta síntesis con una carpeta temporal sin perfiles y verifica la imagen. La app ligera para desarrollo se sigue generando con `scripts/build_app.sh`.

La compilación de prueba anterior está en `build/Local/MyTranslation.app`. Cierra la versión anterior antes de abrirla. Si había un servidor antiguo en ejecución, detén esa instancia desde la aplicación que lo inició. La nueva versión evita terminar procesos ajenos que ocupen el puerto.

## Perfiles

En **Ajustes → Motores**, selecciona el perfil antes de iniciar la sesión.

- **Turbo Local** utiliza Apple para las tres etapas. Al seleccionarlo se activa la segmentación simultánea en ambas direcciones.
- **Voz rápida** utiliza Apple para reconocer y traducir y Piper para sintetizar. Las voces predeterminadas son Lessac en inglés y Davefx en español.
- **Precisión local** utiliza Parakeet para reconocer y Apple para traducir y hablar. El nombre del perfil no garantiza que sea más preciso para todos los acentos.
- **Mi voz clonada local** usa Qwen3-TTS en la salida. La preparación sintetiza una prueba silenciosa con la referencia para reducir el retraso inicial.
- **Mi voz · Piper + RVC** es experimental. Requiere una instalación externa de [Applio](https://github.com/IAHispano/Applio) en `~/Library/Application Support/MyTranslation/Applio`, con `.venv/bin/python`, `core.py` y los recursos de inferencia instalados. Se invoca [la interfaz de inferencia](https://github.com/IAHispano/Applio/blob/main/core.py) por frase. La carga del proceso puede resultar demasiado lenta para una llamada. Importa solo modelos .pth de confianza. El índice opcional debe tener el mismo nombre y la extensión .index.

Los modelos personalizados se importan desde Voces. Para Piper coloca el archivo .onnx.json junto al .onnx. Elige el perfil en el canal correspondiente. En la edición ligera la instalación inicial de paquetes y modelos requiere conexión. Para uso sin conexión, prepara previamente los idiomas de Apple y los motores MLX que vayas a utilizar.

## Ajustes y diagnóstico

Los ajustes existentes se conservan. Prueba 320 ms de silencio como punto inicial. Si el audio se corta durante pausas naturales, aumenta a 400–450 ms. El símbolo ≈ identifica la traducción provisional. Solo se sintetizan fragmentos confirmados.

La latencia estima el tiempo desde el comienzo de la voz hasta la entrega del primer fragmento de audio más la duración pendiente en el dispositivo de salida. Para fragmentos consecutivos se toma como límite el último corte. El valor incluye el tiempo que tardas en pronunciar el fragmento. La salida física del dispositivo, Bluetooth y la red de la llamada requieren una prueba de bucle externo.

Con el respaldo automático activo, si el motor principal tarda más de dos segundos en producir audio se intenta la voz de Apple. RVC dispone de diez segundos. Si ya se entregó audio, se evita repetir la frase.

## Pruebas

Desde la raíz del proyecto, con el entorno local instalado y los modelos disponibles, ejecuta lo siguiente.

```bash
bash scripts/test_local.sh --scratch-path "$(mktemp -d)"
"$HOME/Library/Application Support/MyTranslation/mlx-venv/bin/python" -B scripts/benchmark_local.py
```

La primera orden abre un servidor temporal en la interfaz local, ejecuta las pruebas Swift y lo detiene. La segunda mide síntesis y reconocimiento de frases sintéticas, con una ronda inicial y tres repeticiones por idioma. Ninguna requiere capturar el micrófono o entrar en una llamada.

## Validación en Apple M4 con 16 GB

Se usó una referencia sintética de Piper. En las tres repeticiones por idioma, las frases de 2,2 a 2,4 segundos tardaron 40–53 ms en sintetizarse y 60–67 ms en transcribirse con los motores ya cargados. Estas mediciones corresponden a funciones de Python y excluyen el transporte HTTP.

En la prueba de integración desde Swift, Parakeet y el reconocimiento de respaldo de Apple recuperaron la misma frase inglesa. Apple Translation tardó 428 ms en la primera traducción de esa frase y 29 ms en las dos siguientes. En sentido inverso se midieron 168 ms para una frase. Qwen produjo cuatro fragmentos con la primera entrega a los 4,17 s en frío y finalizó a los 5,19 s. La repetición exacta se recuperó de la caché en aproximadamente 1 ms.

El reconocimiento usa en-US y es-US para códigos de idioma sin región. Parakeet conserva el audio de cada intervención para poder reintentar con Apple. Prefiere cerrar las intervenciones largas en una pausa desde los cuatro segundos y conserva el límite de ocho segundos si el discurso es continuo. En la prueba de cierre del servidor temporal, Python avisó de un semáforo pendiente de limpieza. Quedan por validar RVC y la latencia acústica en una llamada.

## Recuperación del retraso en los audífonos

En modo simultáneo, el canal entrante respeta el límite de palabras tras confirmar el texto en dos resultados y recibir dos palabras adicionales. Evita cortar en artículos o conectores pendientes. El sintetizador aumenta su velocidad hasta 0,07 sobre la seleccionada si hay más de 650 ms en cola, con límite de 1,35×. El mezclador conserva hasta 100 ms consecutivos de silencio digital en la voz traducida.

El canal traducido tiene su propio control de tiempo. A partir de 300 ms en cola puede acelerar progresivamente hasta 1,24× adicional. Al vaciarse vuelve a 1×. El canal original y el micrófono virtual no pasan por este control. Diagnóstico muestra la duración de audio pendiente y el multiplicador del mezclador.

## Contexto entre cortes

Apple Translation recibe como referencia hasta dos fragmentos previos del mismo canal, con un máximo de 32 palabras y 20 segundos de antigüedad. Los fragmentos se registran antes de que termine la traducción para que el orden de respuesta de los motores no cambie el contexto. Al pausar o detener la sesión se borra el historial.

Un separador distingue el contexto del texto nuevo. Si el traductor elimina o duplica el separador, la aplicación vuelve a traducir solo el fragmento nuevo. La traducción provisional también utiliza el contexto. Las pausas después de palabras sueltas o finales incompletos pueden esperar hasta 320 ms adicionales. Este mecanismo no puede corregir palabras que ya se hayan reproducido y la concordancia depende del motor local.

## Voz mientras continúa el discurso

En los audífonos, el modo Simultáneo puede empezar con cuatro palabras si se mantienen entre dos transcripciones y hay un límite natural. Cuando no aparece puntuación, busca un corte después de acumular hasta ocho palabras estables y dos de margen. Puede esperar más si detecta una expresión incompleta. La voz solo reutiliza traducciones provisionales que coinciden exactamente con el fragmento confirmado. El modo Frase completa y el canal de salida conservan sus opciones.

La prueba realtimeAppleVoice envía voz sintética inglesa en bloques de 40 ms, reconoce, traduce y sintetiza con los motores de Apple, y mide la primera señal de voz en memoria. En una ejecución de 8,82 segundos de audio se obtuvo voz en español a los 2,26 segundos. La prueba verifica también que se conserva el final al cerrar el flujo. El tiempo depende del discurso y no incluye el transporte de la llamada ni el dispositivo físico.

## Revisiones del reconocimiento

Si el reconocimiento devuelve juntos varios fragmentos que ya se enviaron a voz, la aplicación compara el inicio de la revisión con el texto reciente de ese canal. La comparación admite pequeñas correcciones y conserva la continuación nueva. Cuando Apple facilita los intervalos del audio, se exige que se solapen para descartar una repetición. Así, una persona puede volver a decir la misma frase en otro momento. Los motores sin intervalos usan una ventana de hasta 18 segundos. Los cambios grandes pueden no identificarse como revisiones.

## Medición del perfil rápido en audífonos

Con Parakeet, Apple Translation y Piper el canal entrante puede confirmar tres palabras ante una conjunción clara. Parakeet solicita el primer resultado parcial a los 400 ms y comprueba los cambios cada 120 ms hasta los 1,2 s cuando el motor está libre. Después amplía el intervalo a 200, 300 y 400 ms. Piper recorta los extremos de cada frase sintetizada y conserva hasta 25 ms antes de la voz y 55 ms después. Los motores se precargan al preparar la sesión. La cifra del subtítulo sigue incluyendo la escucha. Al pasar el ratón por el tiempo, se muestran escucha, proceso y cola.

Con la misma grabación sintética de 8,816 s se midieron 2,27 s hasta la primera voz con la configuración inicial Apple y 1,37, 1,27 y 1,27 s con la nueva configuración en tres pruebas aisladas. Durante la batería completa con otras inferencias simultáneas se midieron 2,42 s. Son mediciones de la primera señal en memoria. Para repetir la comparación con el mismo audio, ejecuta en la raíz del proyecto

```bash
work=$(mktemp -d)
export SIM_FIXTURE="$work/fixture.wav"
bash scripts/test_local.sh --scratch-path "$work" --filter realtimeAppleVoice
SIM_PARAKEET=1 SIM_PIPER=1 bash scripts/test_local.sh --scratch-path "$work" --filter realtimeAppleVoice
```
