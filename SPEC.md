# Especificación Técnica y de Producto — **MyTranslation** (macOS)

**Versión del documento:** 1.0.0  
**Plataforma objetivo:** macOS 26.0+ (desarrollado y validado sobre Apple M4 · macOS 27.2.1 · Xcode 26.3 · SDK `MacOSX26.2.sdk`)  
**Arquitectura CPU:** Apple Silicon (`arm64` / M1–M4, optimizado para Apple M4)  
**Stack principal:** Swift 6 (`async/await`, `actor`, `AsyncSequence`), SwiftUI, Core Audio (`CATapDescription`, `AudioHardwareCreateProcessTap`, `AudioHardwareCreateAggregateDevice`), `AVFAudio`, `Speech` (`SpeechAnalyzer`, `SpeechTranscriber`, `SpeechDetector`, `AssetInventory`), `Translation` (`TranslationSession`, `LanguageAvailability`), `Security` (Keychain)  
**Ubicación del proyecto:** `MyTranslation`

---

## 1. Resumen Ejecutivo y Visión del Producto

**MyTranslation** es una aplicación nativa de macOS diseñada para realizar **traducción simultánea bidireccional voz-a-voz en tiempo real** durante videollamadas en **Google Meet**, **Zoom** y cualquier otra aplicación de comunicaciones en macOS.

### 1.1 Problema que resuelve
Durante una llamada con interlocutores que hablan otro idioma (por ejemplo, el usuario habla español y la reunión es en inglés), las herramientas tradicionales añaden latencia alta, mezclan el audio del sistema causando eco, o requieren configuraciones manuales frágiles con múltiples dispositivos virtuales. **MyTranslation** unifica todo el flujo en dos canales paralelos aislados:

- **Canal Saliente (Usuario → Llamada):** Captura la voz del usuario desde el micrófono de su headset, la transcribe en tiempo real, la traduce al idioma objetivo (por defecto `es → en`), la sintetiza con una voz sintética rápida o con la **voz clonada propia del usuario**, y la inyecta a un micrófono virtual seleccionado en Google Meet o Zoom.
- **Canal Entrante (Llamada → Usuario):** Captura exclusivamente el audio de la aplicación de videollamada mediante **Core Audio Process Tap** nativo de macOS, lo transcribe y traduce al idioma del usuario (por defecto `en → es`), y lo reproduce hacia los **audífonos / headset** del usuario atenuando (*ducking*) el audio original según un control deslizante en tiempo real.

### 1.2 Principios de Diseño
1. **Latencia ultra-baja:** Segmentación progresiva por cláusulas cortas, procesamiento concurrente entre etapas y ausencia de asignaciones de memoria en los hilos de audio en tiempo real.
2. **Local-first en Apple Silicon:** Uso nativo de `SpeechAnalyzer`, `TranslationSession` y `AVSpeechSynthesizer` de macOS para operar offline, sin costo por token y con mínima latencia.
3. **Xiaomi MiMo AI opcional y modular:** Integración directa con el plan pagado del usuario en `api.xiaomimimo.com` para traducción conversacional avanzada (`mimo-v2.6-flash` / `mimo-v2.6-pro`), síntesis en streaming (`mimo-v2.5-tts`), **clonación de voz desde archivo propio** (`mimo-v2.5-tts-voiceclone`) y ASR opcional (`mimo-v2.5-asr`), con respaldo automático local ante fallos de red.
4. **Cero bucles de eco:** Aislamiento físico mediante headset obligatorio en el usuario y aislamiento lógico mediante Process Tap selectivo por aplicación.
5. **Privacidad por diseño:** Cuando se usan motores locales de Apple, ningún dato de audio o texto sale del Mac. La API Key se resguarda en macOS Keychain y el historial de conversación vive solo en memoria salvo exportación manual.

### 1.3 Requisitos del Sistema
| Componente | Requisito Mínimo | Entorno de Referencia / Recomendado |
| :--- | :--- | :--- |
| Sistema Operativo | macOS 26.0 (Tahoe) | macOS 27.2.1 (SDK `MacOSX26.2.sdk`) |
| Procesador | Apple Silicon (M1 o superior) | Apple M4 (Neural Engine para Speech & Translation) |
| Memoria RAM | 8 GB | 16 GB+ |
| Xcode / Toolchain | Xcode 26.0+ / Swift 6.0 | Xcode 26.3 (`Build 17C529`) |
| Hardware de Audio | Headset / Audífonos con aislamiento acústico | Headset USB / cableado / dongle 2.4 GHz (48 kHz dúplex), o audífonos Bluetooth + mic integrado del MacBook |
| Micrófono Virtual (v1) | BlackHole 2ch | BlackHole 2ch (`AudioServerPlugIn` propio planificado para Fase 5) |

---

## 2. Decisiones Arquitectónicas Cerradas (Baseline v1 + Extensibilidad)

Todas las decisiones clave del producto quedan fijadas para el MVP (v1) manteniendo puntos de extensión limpios para evolución futura:

### 2.1 Audio Físico: Uso Obligatorio de Headset / Audífonos
El sistema está diseñado explícitamente para trabajar con **audífonos / headset** y **no con los parlantes internos del Mac**:
- **Razón física:** Si el español traducido se reprodujera por los altavoces del Mac, el micrófono físico recapturaría esa señal → `MyTranslation` la detectaría como voz nueva del usuario → la traduciría de vuelta al inglés hacia Meet/Zoom → bucle de retroalimentación y eco continuo.
- **Compatibilidad de headsets:**
  - **USB / Jack 3.5 mm / Dongle 2.4 GHz:** Operan en modo dúplex completo a **48 kHz** tanto en entrada como en salida. Máxima calidad y mínima latencia.
  - **Bluetooth (AirPods, Sony, Bose, etc.):** Cuando macOS abre simultáneamente entrada y salida en el mismo dispositivo Bluetooth, el perfil cambia de A2DP a **HFP/SCO (16 kHz mono en micrófono y calidad reducida en audífonos)**. La app lo soporta, lo detecta automáticamente ajustando el tamaño de buffer a `512` frames, y muestra un aviso informativo recomendando la combinación **“Audífonos Bluetooth para escuchar + Micrófono integrado del MacBook M4 para hablar”** cuando el usuario desee mantener audio estéreo de alta fidelidad.
- **Salvaguarda activa:** Si el usuario selecciona los altavoces integrados del Mac (`kAudioDeviceTransportTypeBuiltIn` en un dispositivo de salida sin jack conectado), la UI muestra una advertencia inmediata con un botón de un clic para silenciar temporalmente el Canal Saliente o cambiar de salida.

### 2.2 Micrófono Virtual para Google Meet y Zoom
- **Fase 1 (MVP):** Integración automática y guiada con **BlackHole 2ch** (driver HAL virtual open-source).
  - La app detecta automáticamente BlackHole 2ch mediante Core Audio (`kAudioHardwarePropertyDevices`, buscando `BlackHole 2ch` por nombre/UID).
  - El asistente de onboarding verifica su presencia, guía su instalación si falta, e indica con exactitud qué seleccionar en Meet y Zoom (*Micrófono: BlackHole 2ch*; *Altavoz: tus audífonos físicos*, nunca BlackHole).
- **Fase 5 (Extensibilidad preparada desde el día 1):** El pipeline de salida del Canal Saliente interactúa únicamente con el protocolo `VirtualMicOutputSink`. Esto permite sustituir BlackHole 2ch por un **`AudioServerPlugIn` propio** (bundle `.driver` firmado y notarizado en `/Library/Audio/Plug-Ins/HAL/MyTranslationVirtualMic.driver`) sin modificar el pipeline de audio, resampling, ring buffer ni UI.

### 2.3 Captura de Audio de la Llamada mediante Core Audio Process Tap
- No se utilizan Multi-Output Devices manuales ni ruteo complejo en Audio MIDI Setup para escuchar la llamada.
- Se emplea la API nativa de Core Audio **`CATapDescription`** + **`AudioHardwareCreateProcessTap`** junto con un dispositivo agregado privado (`AudioHardwareCreateAggregateDevice`).
- **Aislamiento por aplicación (`bundleIDs` / PID):** El tap captura únicamente el proceso elegido por el usuario (por ejemplo Zoom `us.zoom.xos`, Google Chrome `com.google.Chrome`, Safari `com.apple.Safari`, Arc `company.thebrowser.Browser`, Edge `com.microsoft.edgemac`, Brave `com.brave.Browser`, Microsoft Teams `com.microsoft.teams2`), excluyendo notificaciones del sistema, música y el propio proceso de `MyTranslation`.

### 2.4 Mezcla y Atenuación del Audio Original (*Ducking*)
- Al crear el `CATapDescription` con `muteBehavior = .mutedWhenTapped` (`CATapMutedWhenTapped`), macOS silencia la salida directa de la app capturada hacia los parlantes/audífonos mientras el tap está activo, entregando ese flujo limpio a `MyTranslation`.
- `HeadsetMixerEngine` mezcla en tiempo real:
  $$y[n] = \text{softClip}\Big( g_{\text{orig}}[n] \cdot x_{\text{llamada}}[n] + g_{\text{tts}} \cdot x_{\text{traducido}}[n] \Big)$$
- **Slider en tiempo real (`0%` a `100%`, defecto `15%`):**
  - En `0%`, el usuario escucha únicamente la voz traducida al español (silencio total del inglés).
  - En `15%` (valor predeterminado), el usuario escucha el inglés atenuado de fondo como referencia de entonación/emociones (estilo intérprete simultáneo) con el español nítido por encima.
  - Cuando no hay traducción hablándose, el volumen del audio original puede configurarse para permanecer al nivel del slider o recuperar suavemente un nivel base (`originalIdleVolume`, defecto `1.0` o igual al slider según modo "Ducking dinámico" vs "Nivel fijo").

### 2.5 Clonación de Voz desde Archivo Propio
- Contrato modular `VoiceSynthesisProvider` que soporta en v1:
  1. **Xiaomi MiMo `mimo-v2.5-tts-voiceclone`** usando el archivo de voz de referencia importado por el usuario (`.wav`, `.mp3`, `.m4a`, `.opus`, `.webm`).
  2. **Voces sintéticas rápidas** (`AVSpeechSynthesizer` de macOS y `mimo-v2.5-tts` en streaming).
  3. **Apple Personal Voice** (opcional mediante permiso del sistema).
- La arquitectura deja definido el espacio para un futuro proveedor `LocalVoiceCloneProvider` en Apple M4 (MLX / CoreML) reutilizando los mismos perfiles `VoiceProfile` y archivos almacenados localmente.

### 2.6 Par de Idiomas y Configuración Independiente por Canal
- **Idiomas:** Par configurable desde el inicio (`sourceLanguage`, `targetLanguage`), predeterminado en **Español (`es`) ↔ Inglés (`en`)**, con botón rápido de intercambio (*swap*).
- **Independencia Saliente vs Entrante:** El usuario puede elegir motores distintos por dirección. Ejemplo típico recomendado:
  - **Canal Saliente (Tú → Llamada):** `SpeechAnalyzer` (`es`) → `MiMo Flash` (`es → en`) → **`MiMo Voice Clone`** (tu voz clonada hablando inglés en Meet/Zoom).
  - **Canal Entrante (Llamada → Tú):** `SpeechAnalyzer` (`en`) → `Apple Translation` o `MiMo Flash` (`en → es`) → **`AVSpeechSynthesizer`** (voz local en español de respuesta instantánea `< 80 ms`).

### 2.7 Interfaz de Usuario
1. **Ventana compacta flotante (*Always-on-Top HUD*):** `NSPanel` flotante con subtítulos bilingües en vivo, VU meters duales, controles instantáneos (Pausar, Mute, Passthrough, Push-to-Talk, slider de ducking y latencia en ms).
2. **Ícono en barra de menú (`MenuBarExtra`):** Control rápido, estado visual, acceso al HUD y a Ajustes.
3. **Ventana de Configuración y Consola Avanzada:** Pestañas de Audio, Motores e Idiomas, Voces y Clonación, Xiaomi MiMo, Glosario y Contexto, y Diagnóstico/Latencia.

---

## 3. Arquitectura General del Sistema y Diagramas

### 3.1 Topología de Audio y Procesamiento Bidireccional

```mermaid
flowchart LR
    subgraph HardwareUsuario["Hardware del Usuario (Headset)"]
        Mic["Micrófono Headset"]
        Phones["Audífonos Headset"]
    end

    subgraph CanalA["Canal Saliente (ES -> EN)"]
        MicCap["MicrophoneCaptureEngine (AVAudioEngine + VAD)"]
        SttA["STT Canal A (SpeechAnalyzer / MiMo ASR)"]
        TransA["Translation Canal A (Apple / MiMo Flash)"]
        TtsA["TTS Canal A (Apple / MiMo TTS / MiMo Voice Clone)"]
        VMicOut["VirtualMicOutputEngine (SPSC RingBuffer)"]
    end

    subgraph VirtualHAL["Dispositivo Virtual (Core Audio)"]
        BlackHole["BlackHole 2ch / VirtualMicDriver"]
    end

    subgraph CallApp["App de Llamada (Zoom / Chrome Meet)"]
        CallMicIn["Entrada Micrófono de la Llamada"]
        CallAudioOut["Salida Audio Remoto de la Llamada"]
    end

    subgraph CanalB["Canal Entrante (EN -> ES)"]
        TapCap["ProcessTapCaptureEngine (CATapDescription mutedWhenTapped)"]
        SttB["STT Canal B (SpeechAnalyzer / MiMo ASR)"]
        TransB["Translation Canal B (Apple / MiMo Flash)"]
        TtsB["TTS Canal B (Apple / MiMo TTS / Voice Clone)"]
        Mixer["HeadsetMixerEngine (Ducking + Limiter)"]
    end

    Mic --> MicCap
    MicCap --> SttA
    MicCap -. "Modo Passthrough (bypass)" .-> VMicOut
    SttA --> TransA
    TransA --> TtsA
    TtsA --> VMicOut
    VMicOut --> BlackHole
    BlackHole --> CallMicIn

    CallAudioOut --> TapCap
    TapCap --> Mixer
    TapCap --> SttB
    SttB --> TransB
    TransB --> TtsB
    TtsB --> Mixer
    Mixer --> Phones
```

### 3.2 Ciclo de Vida de una Frase y Presupuesto de Tiempo

```mermaid
sequenceDiagram
    autonumber
    participant AudioIn as Audio Input (Mic o Tap)
    participant VAD as SpeechDetector / VAD
    participant STT as SpeechAnalyzer
    participant Seg as ClauseSegmenter
    participant Tr as TranslationProvider
    participant TTS as VoiceSynthesisProvider
    participant Out as PlaybackQueue / RingBuffer

    AudioIn->>STT: Stream buffers PCM (cada ~20-40 ms)
    AudioIn->>VAD: Monitoreo de actividad vocal
    STT-->>Seg: Resultados volatile (subtítulo vivo UI)
    VAD-->>Seg: Pausa detectada (>= 450 ms) o fin de cláusula
    STT->>Seg: Fragmento final (isFinal = true)
    Note over Seg: Dispara cláusula #N con contexto previo (últimas 2 frases)
    Seg->>Tr: translate(text, context, glossary)
    Note over Tr: Apple Translation (~30 ms) o MiMo Flash (~250-450 ms)
    Tr->>TTS: synthesize(translatedText, voiceProfile, seqID=#N)
    Note over TTS: Apple TTS (<80 ms), MiMo TTS stream (~350 ms), VoiceClone (~900-1800 ms)
    TTS->>Out: Encola buffers PCM ordenados por seqID=#N
    Out->>AudioIn: (Solo Canal Entrante) Activa ducking en HeadsetMixerEngine
```

### 3.3 Máquina de Estados de la Sesión de Traducción

```mermaid
stateDiagram-v2
    [*] --> idle
    idle --> checkingPermissions: Usuario pulsa Iniciar
    checkingPermissions --> error: Permiso denegado (Mic / Speech / AudioTap)
    checkingPermissions --> preparingAssets: Permisos OK
    preparingAssets --> error: Faltan paquetes offline o falla critico
    preparingAssets --> active: Motores y dispositivos listos

    active --> paused: Usuario pausa sesión
    paused --> active: Usuario reanuda
    active --> passthrough: Activa hablar directo (sin traducir)
    passthrough --> active: Desactiva passthrough
    active --> recoveringAudio: Desconexión headset / reinicio app llamada
    recoveringAudio --> active: Dispositivo o Process Tap restaurado
    recoveringAudio --> error: Timeout de recuperación (15s)
    error --> checkingPermissions: Reintentar
    active --> idle: Detener sesión
    paused --> idle: Detener sesión
    passthrough --> idle: Detener sesión
```

---

## 4. Especificación Detallada del Subsistema de Audio (`AudioCore`)

### 4.1 Formatos Internos Estándar y Buffers
- **Formato de mezcla y salida (`CanonicalAudioFormat`):** PCM `Float32`, no entrelazado o entrelazado según el bus (`AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)`), operando al sample rate nativo del dispositivo de salida cuando sea 44.1 kHz o 48 kHz para evitar doble conversión.
- **Formato para STT:** Se consulta dinámicamente `await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])` (habitualmente PCM `Int16` o `Float32` mono a 16 kHz) y se convierte desde el flujo de captura usando `AVAudioConverter` reutilizable preasignado.
- **Tamaño de buffer de I/O (`kAudioDevicePropertyBufferFrameSize`):**
  - Dispositivos USB / cableados / BlackHole: **`256` frames** (~5.33 ms a 48 kHz).
  - Dispositivos Bluetooth HFP detectados (`kAudioDeviceTransportTypeBluetooth` / sample rate ≤ 24 kHz): **`512` frames** para prevenir *underruns*.
- **Regla estricta de tiempo real (Real-Time Audio Safety):**
  - Dentro de los callbacks de `AudioDeviceIOProc` y `AVAudioSourceNode` **está terminantemente prohibido**: asignar memoria (`malloc`/Swift ARC allocations), tomar locks bloqueantes (`NSLock`, `DispatchSemaphore`, `Actor`), realizar I/O de disco o red, o imprimir logs síncronos.
  - Toda transferencia entre hilos Swift y el hilo de audio se realiza exclusivamente mediante **`SPSCRingBuffer<Float>`** lock-free basado en `OSAtomic` / `stdatomic` (memoria alineada a caché asignada al iniciar la sesión).

### 4.2 Canal A — Captura de Micrófono Real (`MicrophoneCaptureEngine`)
- **Motor:** `AVAudioEngine` asignando explícitamente el `AudioDeviceID` elegido mediante `AudioUnitSetProperty(inputNode.audioUnit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &deviceID, size)`.
- **Procesamiento de voz:**
  - `inputNode.isVoiceProcessingEnabled` configurable (activado por defecto cuando no hay conflicto con Bluetooth HFP; desactivable desde Ajustes si el headset ya hace DSP hardware).
  - Filtro paso-alto suave a `85 Hz` para eliminar ruido de vibración/escritorio y compuerta RMS configurable (`noiseGateThresholdDb`, defecto `-52 dBFS`).
- **Detección de Actividad Vocal (VAD) Dual:**
  1. **`SpeechDetector` nativo (macOS 26+):** Módulo acoplado al mismo `SpeechAnalyzer` con `SpeechDetector.DetectionOptions(sensitivityLevel: .medium)` (configurable `.low`, `.medium`, `.high`).
  2. **Monitoreo de energía RMS + Temporizador de silencio:** Mide energía por ventana de `20 ms`. Si el habla activa cae bajo umbral durante `endpointSilenceMs` (defecto **`450 ms`**, rango `250–1000 ms`), notifica fin de cláusula al `ClauseSegmenter`.
- **Modos de operación:**
  - **Automático (VAD):** Transmite y segmenta de manera continua mientras el mic no esté silenciado.
  - **Push-to-Talk (PTT):** Atajo global (`CGEvent` / `NSEvent.addGlobalMonitorForEvents` con permiso o Carbon HotKey sin requerir Accessibility para combinaciones estándar `⌥ + Space` / `⌃ + ⌥ + T`). Al soltar la tecla, cierra inmediatamente el segmento actual (`finalizeInput()`) reduciendo la espera del silencio de `450 ms` a `0 ms`.
  - **Passthrough (Hablar directo):** Envía la señal PCM del micrófono físico directamente al `VirtualMicOutputEngine` con un *crossfade* lineal de `15 ms` al entrar/salir, pausando el envío al pipeline de traducción para hablar directamente en inglés o español sin traducción.

### 4.3 Canal A — Salida a Micrófono Virtual (`VirtualMicOutputEngine` / `VirtualMicOutputSink`)
- **Protocolo de abstracción:**
  ```swift
  public protocol VirtualMicOutputSink: Sendable {
      var deviceID: AudioDeviceID { get }
      var outputFormat: AVAudioFormat { get }
      func start() throws
      func stop()
      func enqueuePCM(_ buffer: AVAudioPCMBuffer)
      func flushWithFadeOut(durationMs: Double)
      var queuedDurationSeconds: Double { get }
  }
  ```
- **Implementación v1 (`BlackHoleVirtualMicSink`):**
  - Localiza el dispositivo virtual configurado (por defecto `BlackHole 2ch`, buscando por `kAudioDevicePropertyDeviceUID` o `kAudioObjectPropertyName`).
  - Abre un `AVAudioEngine` independiente cuya salida apunta al `AudioDeviceID` del micrófono virtual mediante `AudioUnitSetProperty(..., kAudioOutputUnitProperty_CurrentDevice, ...)`, alimentado por un `AVAudioSourceNode` que lee del `SPSCRingBuffer` (capacidad preasignada de `30 segundos` a 48 kHz estéreo ≈ 11.5 MB).
  - Si `AVAudioSourceNode` detecta buffer vacío, entrega silencio limpio (`0.0`).
  - Al recibir un comando *barge-in / flush* (ej. usuario activa Passthrough o cancela frase), aplica rampa de atenuación de `10 ms` sobre las muestras pendientes y avanza el puntero de lectura del ring buffer para corte limpio sin *clicks*.

### 4.4 Canal B — Captura de App de Llamada (`ProcessTapCaptureEngine`)
Utiliza las APIs nativas de Core Audio introducidas en macOS 14.4+ y ampliadas en macOS 26 (`CATapDescription.h` y `AudioHardwareTapping.h` verificados en `MacOSX26.2.sdk`):

1. **Descubrimiento de procesos de llamada (`AudioProcessDiscovery`):**
   - Consulta `kAudioHardwarePropertyProcessObjectList` para listar procesos con actividad de audio o aplicaciones en ejecución que coincidan con perfiles conocidos y apps elegibles:
     - Zoom (`us.zoom.xos`)
     - Google Chrome / Meet (`com.google.Chrome`, `com.google.Chrome.canary`)
     - Safari (`com.apple.Safari`)
     - Arc (`company.thebrowser.Browser`)
     - Microsoft Edge (`com.microsoft.edgemac`)
     - Brave (`com.brave.Browser`)
     - Firefox (`org.mozilla.firefox`)
     - Microsoft Teams (`com.microsoft.teams2`)
     - Selector genérico "Otra aplicación en ejecución" por `bundleIdentifier` o `pid`.
2. **Construcción de `CATapDescription`:**
   ```swift
   let tapDescription = CATapDescription()
   tapDescription.name = "MyTranslation Call Tap"
   tapDescription.uuid = UUID()
   tapDescription.bundleIDs = [targetApp.bundleIdentifier] // API macOS 26.0+
   tapDescription.isPrivate = true
   tapDescription.isMixdown = true
   tapDescription.isMono = false // Estéreo para preservar calidad hacia audífonos
   tapDescription.isExclusive = false // Solo incluir las apps listadas
   tapDescription.isProcessRestoreEnabled = true // Reengancha si Zoom/Chrome reinicia
   tapDescription.muteBehavior = settings.enableCallDucking ? .mutedWhenTapped : .unmuted
   ```
   - *Respaldo para procesos auxiliares:* En navegadores basados en Chromium (Chrome/Brave/Edge/Arc), el audio suele emitirse desde un proceso *Helper* (`Google Chrome Helper (Renderer)` o `Audio Service`). Además de `bundleIDs`, se verifica si el tap por `bundleID` captura los subprocesos; si algún navegador aísla el helper con otro bundle ID, se recopilan también los `AudioObjectID` de los procesos hijos cuyo `pid` padre pertenezca a la app seleccionada usando `initStereoMixdownOfProcesses:` como fallback automático.
3. **Creación del Tap y Aggregate Device:**
   - `AudioHardwareCreateProcessTap(tapDescription, &tapID)` → obtiene el `AudioObjectID` del tap y lee su formato real (`kAudioTapPropertyFormat` -> `AudioStreamBasicDescription`).
   - `AudioHardwareCreateAggregateDevice(aggregateDict, &aggregateDeviceID)` con:
     - `kAudioAggregateDeviceUIDKey`: `"com.mytranslation.aggregate.\(uuid)"`
     - `kAudioAggregateDeviceIsPrivateKey`: `true`
     - `kAudioAggregateDeviceTapListKey`: `[[kAudioSubTapUIDKey: tapDescription.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]`
     - `kAudioAggregateDeviceTapAutoStartKey`: `true`
   - Se registra `AudioDeviceCreateIOProcID` sobre `aggregateDeviceID` y se inicia con `AudioDeviceStart`.
4. **Doble bifurcación en memoria (sin bloqueo):**
   - Copia 1 → `SPSCRingBuffer` del **Bus Original** en `HeadsetMixerEngine` (estéreo, 48 kHz).
   - Copia 2 → `SPSCRingBuffer` de entrada hacia **Canal B STT** (downmix a mono `(L + R) * 0.5` + resampleo a formato de `SpeechAnalyzer` fuera del callback RT).

### 4.5 Canal B — Mezclador y Ducking hacia Audífonos (`HeadsetMixerEngine`)
- **Salida directa:** `AVAudioEngine` / `AudioUnit` vinculado al `AudioDeviceID` del headset seleccionado por el usuario.
- **Lógica de mezcla y envolvente de ducking:**
  - Mantiene estado booleano atómico `isTranslatedSpeechPlaying` actualizado cuando `PlaybackQueue` del Canal Entrante tiene audio activo (incluyendo una cola de mantenimiento *hold time* de `200 ms` entre cláusulas consecutivas para evitar que el volumen suba y baje bruscamente entre palabras).
  - **Suavizado exponencial por muestra:**
    - Cuando `isTranslatedSpeechPlaying == true`: la ganancia objetivo del Bus Original es `originalDuckingVolume` (valor del slider, defecto **`0.15`**), alcanzada con constante de tiempo de ataque **`30 ms`**.
    - Cuando `isTranslatedSpeechPlaying == false`:
      - Si el usuario eligió modo **"Ducking dinámico" (defecto)**: la ganancia regresa suavemente en **`350 ms`** a `originalIdleVolume` (defecto **`1.00`**) para escuchar a la otra persona con claridad mientras la app espera la siguiente frase.
      - Si el usuario eligió modo **"Nivel fijo"**: mantiene constante el valor del slider (`0%–100%`) todo el tiempo.
  - **Limitador suave (*soft clipper*):** `tanh(sample)` aplicado solo cuando `|sample| > 0.92` para proteger los oídos ante picos combinados sin distorsionar niveles normales.

---

## 5. Especificación de Motores de IA y Traducción

### 5.1 Contratos Modulares (`Sendable` Protocols)

```swift
public enum PipelineChannel: String, Codable, Sendable {
    case outgoing // Usuario -> Llamada (ej. ES -> EN)
    case incoming // Llamada -> Usuario (ej. EN -> ES)
}

public struct TranscriptionEvent: Sendable {
    public let id: UUID
    public let channel: PipelineChannel
    public let text: String
    public let isFinal: Bool
    public let confidence: Float?
    public let audioRange: ClosedRange<TimeInterval>?
    public let timestamp: Date
}

public protocol SpeechToTextProvider: Sendable {
    var providerID: String { get }
    func prepare(language: Locale.Language) async throws
    func startStream(
        audioStream: AsyncStream<AVAudioPCMBuffer>,
        language: Locale.Language
    ) -> AsyncThrowingStream<TranscriptionEvent, Error>
    func finalizeCurrentUtterance() async
    func stop() async
}

public struct TranslationContext: Sendable {
    public let sourceLanguage: Locale.Language
    public let targetLanguage: Locale.Language
    public let channel: PipelineChannel
    public let recentHistory: [(source: String, target: String)] // Máx 3 pares previos
    public let glossary: [GlossaryEntry]
    public let tone: TranslationTone
}

public struct TranslationResult: Sendable {
    public let sourceText: String
    public let translatedText: String
    public let latencyMs: Double
    public let usedFallback: Bool
    public let engineUsed: String
}

public protocol TranslationProvider: Sendable {
    var providerID: String { get }
    func prepare(from source: Locale.Language, to target: Locale.Language) async throws
    func translate(_ text: String, context: TranslationContext) async throws -> TranslationResult
}

public struct SynthesisRequest: Sendable {
    public let sequenceID: UInt64
    public let text: String
    public let language: Locale.Language
    public let voiceProfile: VoiceProfile
    public let speechRate: Float // 0.85 - 1.35
    public let styleInstruction: String?
}

public enum SynthesisChunk: Sendable {
    case audioBuffer(AVAudioPCMBuffer)
    case completed(ttfaMs: Double, totalMs: Double)
}

public protocol VoiceSynthesisProvider: Sendable {
    var providerID: String { get }
    var supportsStreaming: Bool { get }
    func prepare(profile: VoiceProfile, language: Locale.Language) async throws
    func synthesize(_ request: SynthesisRequest) -> AsyncThrowingStream<SynthesisChunk, Error>
}
```

### 5.2 Etapa 1 — Reconocimiento de Voz (STT)

#### 5.2.1 Motor Principal Local: `AppleSpeechAnalyzerProvider` (macOS 26+)
- **Componentes SDK:** `SpeechAnalyzer`, `SpeechTranscriber`, `SpeechDetector`, `AssetInventory`.
- **Configuración de `SpeechTranscriber`:**
  - Idioma resuelto con `await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: langCode))`.
  - Opciones de reporte para baja latencia:
    - `reportingOptions: [.volatileResults, .fastResults]`
    - `transcriptionOptions: [.etiquetteReplacements]` (configurable)
    - `attributeOptions: [.audioTimeRange, .transcriptionConfidence]`
- **Gestión de activos offline:**
  - Antes de iniciar sesión, comprueba `await AssetInventory.status(forModules: [transcriber, detector])`.
  - Si el estado es `.supported` o `.downloading`, solicita descarga mediante `try await AssetInventory.assetInstallationRequest(supporting: [transcriber])` con progreso en UI.
- **Alimentación de audio:** `AsyncStream<AnalyzerInput>` creado mediante `AsyncStream.makeStream()`, enviando buffers convertidos al formato óptimo de `SpeechAnalyzer`.
- **Estrategia de Segmentación Rápida (`ClauseSegmenter`) — clave para baja latencia:**
  Para no esperar a que alguien termine un párrafo de 20 segundos antes de empezar a traducir, el `ClauseSegmenter` dispara una unidad de traducción (`ClauseWorkItem`) cuando ocurre **cualquiera** de estas condiciones:
  1. `SpeechTranscriber` emite un `Result` con `isFinal == true`.
  2. `SpeechDetector` (o el VAD RMS) reporta silencio continuo $\ge$ `endpointSilenceMs` (defecto `450 ms`) mientras el texto *volatile* acumulado tiene al menos 2 palabras nuevas sin traducir.
  3. **Corte por puntuación / longitud en monólogos largos:** Si el texto *volatile* no ha sido finalizado tras superar `maxClauseWords` (defecto **`18` palabras**) y termina en coma/punto o pausa breve ($\ge 220\text{ ms}$), se consolida la porción estable hasta el último límite de palabra y se envía a traducir, llamando a `analyzer.finalize(through:)` si corresponde o rastreando el prefijo ya despachado (*commit offset*) para no traducir dos veces las mismas palabras.
  4. **En Push-to-Talk:** Al soltar la tecla, fuerza `analyzer.finalize(through: nil)` inmediatamente.

#### 5.2.2 Motor Opcional: `MiMoASRProvider` (`mimo-v2.5-asr`)
- **Uso previsto:** Alternativa seleccionable en entornos con mucho ruido de fondo o acentos difíciles, o para comparar calidad frente a `SpeechAnalyzer`.
- **Funcionamiento:** Usa el `SpeechDetector` / VAD local para recortar cada segmento de habla, lo codifica en WAV 16 kHz mono en memoria y lo envía al endpoint de Xiaomi MiMo (`model: "mimo-v2.5-asr"`).
- **Limitación conocida documentada:** Al requerir esperar al cierre del segmento por VAD y viaje de red antes de obtener texto, no produce subtítulos *volatile* palabra-por-palabra y agrega ~300–600 ms frente al `SpeechAnalyzer` local. Por ello, **`AppleSpeechAnalyzerProvider` es el motor por defecto en todos los presets recomendados**.

### 5.3 Etapa 2 — Traducción

#### 5.3.1 Motor Principal Local: `AppleTranslationProvider` (`TranslationSession`)
- **Disponibilidad:** Verifica con `LanguageAvailability().status(from: source, to: target)`.
- **Ciclo de vida:**
  - En la primera ejecución, el asistente/vista invoca `.translationTask(configuration)` para ejecutar `try await session.prepareTranslation()` y descargar los paquetes offline del sistema si faltan.
  - Con los idiomas ya instalados, `TranslationSession(installedSource: source, target: target)` permite traducir directamente en segundo plano sin depender de una vista activa, verificando `await session.isReady`.
- **Rendimiento:** ~20–60 ms por cláusula en Apple M4, 100% offline.
- **Post-procesado de glosario:** Antes de enviar el texto a `TranslationSession`, los términos marcados como `doNotTranslate` en `GlossaryEntry` se protegen temporalmente con marcadores estables (o se restauran tras la traducción) para evitar que nombres de marca/productos se traduzcan literalmente.

#### 5.3.2 Motor Opcional: `MiMoTranslationProvider` (`mimo-v2.6-flash` / `mimo-v2.6-pro`)
- **Endpoint:** `POST https://api.xiaomimimo.com/v1/chat/completions` con `stream: true`.
- **Modelo por defecto:** `mimo-v2.6-flash` (optimizado para velocidad y costo; `mimo-v2.6-pro` disponible en selector avanzado).
- **Prompt de Intérprete Simultáneo (strict output):**
  ```text
  You are a real-time simultaneous voice interpreter translating spoken {SOURCE_LANG} into natural, idiomatic spoken {TARGET_LANG} during a live video meeting.
  Rules:
  1. Output ONLY the translated spoken text. Never add quotes, explanations, notes, or markdown.
  2. Keep the exact tone ({TONE}), first/second person perspective, and conversational rhythm suitable for text-to-speech.
  3. Preserve technical terms and follow this glossary strictly: {GLOSSARY_JSON}.
  4. Use the recent conversation context only to resolve pronouns, gender, and domain meaning; do NOT re-translate the context.
  ```
- **Contexto deslizante:** Envía en el historial los últimos 2–3 pares `(source, translated)` del mismo canal para mantener coherencia de pronombres ("él/ella/eso") sin inflar tokens.
- **Parámetros:** `temperature: 0.2`, `max_tokens: 256`, `stream: true`.
- **Timeout y Fallback:**
  - Timeout de conexión/primer token: **`2500 ms`** (configurable `1000–5000 ms`).
  - Timeout total de respuesta: **`4500 ms`**.
  - Si falla (red, 429, 5xx, timeout), ejecuta **fallback transparente inmediato a `AppleTranslationProvider`** para esa frase y registra `usedFallback = true`.

### 5.4 Etapa 3 — Síntesis de Voz (TTS) y Clonación de Voz

#### 5.4.1 Motor Local Rápido: `AppleTTSProvider` (`AVSpeechSynthesizer`)
- **Captura sin eco:** Utiliza `synthesizer.write(utterance) { buffer in ... }` para obtener los `AVAudioPCMBuffer` directamente en memoria en lugar de `speak()`, garantizando que el audio vaya **exclusivamente** al bus asignado (`VirtualMicOutputEngine` o `HeadsetMixerEngine`) y nunca al dispositivo por defecto del sistema.
- **Voces soportadas:**
  - Voces del sistema de macOS (priorizando calidades `.premium` y `.enhanced` en el idioma destino, ej. *Paulina/Mónica/Jorge* en `es`, *Zoe/Ava/Evan* en `en`).
  - **Apple Personal Voice** (si el usuario la configuró en macOS y otorga permiso mediante `AVSpeechSynthesizer.requestPersonalVoiceAuthorization()`).
- **Velocidad:** Controlada por `utterance.rate` mapeando `speechRate` (`0.85x–1.35x`). TTFA (Time-To-First-Audio) `< 80 ms`.

#### 5.4.2 Motor Xiaomi MiMo Sintético: `MiMoTTSProvider` (`mimo-v2.5-tts`)
- **Endpoint:** `POST https://api.xiaomimimo.com/v1/chat/completions`
- **Modelo:** `mimo-v2.5-tts`
- **Regla de contrato MiMo TTS:** El texto a pronunciar debe ir en el mensaje con `role: "assistant"`, y las instrucciones opcionales de tono/estilo/velocidad en `role: "user"`.
- **Voces preset soportadas:** `mimo_default`, `Mia`, `Chloe`, `Milo`, `Dean`, `冰糖` (Bingtang), `茉莉` (Moli), `苏打` (Soda), `白桦` (Baihua).
- **Streaming de audio:** Solicita `audio: { format: "pcm16", voice: "<preset>" }` con `stream: true` para decodificar los chunks binarios PCM16 (24 kHz) conforme llegan y alimentarlos de inmediato al resampler → ring buffer, reduciendo el TTFA a ~300–550 ms.

#### 5.4.3 Motor Xiaomi MiMo Voz Clonada: `MiMoVoiceCloneProvider` (`mimo-v2.5-tts-voiceclone`)
Permite que la app hable en el otro idioma usando un **archivo de voz clonada cargado por el usuario**.

- **Importación y Validación del Archivo de Referencia:**
  - Formatos aceptados: `.wav`, `.mp3`, `.m4a`, `.opus`, `.webm`.
  - Tamaño máximo permitido por API: **`< 10 MB`** (alerta si supera `8 MB`, con opción automática en la app de recodificar/recortar a WAV 24 kHz mono o MP3 128 kbps de 5–15 segundos).
  - **Validación automática al importar (`VoiceSampleValidator`):**
    - Duración recomendada: **`5 s – 20 s`** (bloquea `< 2 s`; advierte si `> 30 s` por latencia/peso).
    - Nivel pico y RMS: verifica que no haya silencio ni saturación (*clipping* > 1%).
    - Copia el archivo validado a `~/Library/Application Support/MyTranslation/Voices/<uuid>.<ext>`.
  - **Pre-codificación en RAM:** Al iniciar la sesión de llamada, la app codifica el archivo una sola vez a Data URI (`data:audio/mpeg;base64,...` o `data:audio/wav;base64,...`) y lo mantiene en memoria durante toda la sesión para no repetir I/O ni codificación Base64 en cada frase.
- **Payload exacto hacia Xiaomi MiMo API:**
  ```json
  {
    "model": "mimo-v2.5-tts-voiceclone",
    "messages": [
      {
        "role": "user",
        "content": "Speak naturally in English with a clear, steady conversational pace suitable for a live meeting."
      },
      {
        "role": "assistant",
        "content": "Hello everyone, let's review the architecture updates for this week."
      }
    ],
    "audio": {
      "format": "wav",
      "voice": "data:audio/wav;base64,<BASE64_CACHED_IN_RAM>"
    }
  }
  ```
- **Manejo de respuesta síncrona y ordenamiento estricto:**
  - A diferencia de `mimo-v2.5-tts`, `mimo-v2.5-tts-voiceclone` procesa y devuelve el clip WAV completo de la cláusula de forma síncrona al finalizar la inferencia.
  - **Paralelización segura:** `ChannelOrchestrator` puede tener hasta `2` peticiones de síntesis en vuelo en paralelo (cláusula `#N` y `#N+1`), pero `PlaybackQueue` reproduce estrictamente en orden de `sequenceID` (`#1, #2, #3...`), evitando que una frase corta adelante a una anterior.
  - **Caché LRU de frases frecuentes (en RAM):** Almacena hasta `50` clips sintetizados frecuentes del usuario (ej. *"Hello"*, *"Yes, of course"*, *"One second please"*, *"Thank you"*, *"Sounds good"*) por `(voiceProfileID, speechRate, normalizedText)` para respuesta instantánea (`0 ms` de red).
  - **Resiliencia / Fallback:** Timeout configurable (defecto **`4000 ms`**). Si falla o expira, puede hacer fallback automático (configurable) a `mimo-v2.5-tts` o `AVSpeechSynthesizer` para no dejar un vacío en la reunión.

#### 5.4.4 Extensión Futura v2: `LocalVoiceCloneProvider` (Apple M4 On-Device)
- Implementará exactamente `VoiceSynthesisProvider` leyendo el mismo `VoiceProfile.referenceAudioURL`.
- Se integrará en Fase 5 (MLX Swift / CoreML) sin cambios en `ChannelOrchestrator`, `PlaybackQueue` ni en la gestión de archivos de usuario.

---

## 6. Integración Completa con Xiaomi MiMo API

### 6.1 Configuración de Conexión y Seguridad
- **Base URL:** `https://api.xiaomimimo.com/v1` (editable en Ajustes Avanzados por si se usa un endpoint regional/gateway compatible).
- **Cabeceras HTTP:**
  - `Authorization: Bearer <MIMO_API_KEY>`
  - `Content-Type: application/json`
  - Opción en Ajustes para enviar adicionalmente `api-key: <MIMO_API_KEY>` si el usuario emplea un entorno que lo requiera.
- **Almacenamiento de credenciales:** Exclusivamente en **macOS Keychain** (`Security.framework`, `kSecClassGenericPassword`, servicio `com.mytranslation.xiaomimimo`, cuenta `apiKey`). Prohibido persistir la API Key en `UserDefaults`, archivos JSON, crash reports o logs.
- **Test de conexión ("Probar API Key"):** Ejecuta `GET /v1/models` con timeout de `5 s`, valida HTTP `200`, mide RTT en ms y verifica presencia de modelos (`mimo-v2.6-flash`, `mimo-v2.5-tts`, `mimo-v2.5-tts-voiceclone`, `mimo-v2.5-asr`).
- **Manejo de errores HTTP:**
  - `401 / 403`: Notifica credencial inválida o expirada y cambia al modo local sin cerrar la llamada.
  - `429` (Rate Limit / Cuota agotada): Respeta `Retry-After` si existe, activa cooldown temporal (`15 s`) con fallback local automático y avisa en el HUD.
  - `5xx` / Timeout: Reintento único rápido (`backoff 200 ms`) solo en idempotentes o fallback inmediato a motor local para priorizar la continuidad de la conversación.

### 6.2 Presets de Motores (Selección en 1 Clic)

| Preset | Canal Saliente (Tú → Meet/Zoom) | Canal Entrante (Meet/Zoom → Tú) | Uso Ideal |
| :--- | :--- | :--- | :--- |
| **1. Turbo Local (100% macOS)** | `SpeechAnalyzer` → `Apple Translation` → `AVSpeechSynthesizer` | `SpeechAnalyzer` → `Apple Translation` → `AVSpeechSynthesizer` | Máxima velocidad, sin internet, costo \$0 |
| **2. Híbrido Inteligente (Recomendado)** | `SpeechAnalyzer` → `MiMo Flash` → `AVSpeechSynthesizer` | `SpeechAnalyzer` → `MiMo Flash` → `AVSpeechSynthesizer` | Traducción muy natural + glosario + latencia mínima |
| **3. Mi Voz Clonada (MiMo)** | `SpeechAnalyzer` → `MiMo Flash` → **`MiMo Voice Clone`** | `SpeechAnalyzer` → `MiMo Flash` → `AVSpeechSynthesizer` (o `MiMo TTS`) | Que te escuchen con tu propia voz en inglés sin sacrificar velocidad al escuchar en español |
| **4. Full Xiaomi MiMo** | `SpeechAnalyzer` → `MiMo Flash` → `MiMo TTS` / `Voice Clone` | `SpeechAnalyzer` → `MiMo Flash` → `MiMo TTS` | Voces neuronales en ambos sentidos |
| **5. Personalizado** | Configurable por etapa (STT / Traducción / TTS) | Configurable por etapa (STT / Traducción / TTS) | Control total |

---

## 7. Presupuesto de Latencia y Estrategias de Optimización

### 7.1 Latencia Objetivo (desde fin de pausa/cláusula hasta inicio del primer sonido traducido)

| Etapa / Modo | Turbo Local (macOS) | Híbrido (`MiMo Flash` + `Apple TTS`) | Mi Voz Clonada (`MiMo Flash` + `VoiceClone`) |
| :--- | :--- | :--- | :--- |
| Fin de habla (VAD / Endpoint) | `250–450 ms` (`0 ms` en PTT) | `250–450 ms` (`0 ms` en PTT) | `250–450 ms` (`0 ms` en PTT) |
| Finalización STT (`SpeechAnalyzer`) | `40–100 ms` | `40–100 ms` | `40–100 ms` |
| Traducción | `20–60 ms` | `220–450 ms` (streaming) | `220–450 ms` (streaming) |
| Síntesis TTS (TTFA) | `50–80 ms` | `50–80 ms` | `850–1700 ms` (síncrono por clip) |
| Buffer I/O Audio (`256` frames @ 48 kHz) | `~10–15 ms` | `~10–15 ms` | `~10–15 ms` |
| **Total P50 (sin contar pausa VAD)** | **~150–250 ms** | **~350–600 ms** | **~1.1–2.1 s** |
| **Total P50 (percibido desde última palabra)** | **~0.6–0.7 s** | **~0.8–1.05 s** | **~1.6–2.5 s** |

### 7.2 Optimizaciones Obligatorias de Baja Latencia
1. **Pool HTTP/2 Persistente:** Un único `URLSession` con `HTTPMaximumConnectionsPerHost = 6`, TLS session reuse y *warm-up* (`HEAD`/`GET /v1/models`) al iniciar la sesión de llamada para ahorrar el handshake TCP+TLS (~150–250 ms) en la primera frase.
2. **Pre-calentamiento de Motores:** Al abrir la sesión, se inicializan `SpeechAnalyzer`, `TranslationSession`, `AVSpeechSynthesizer` (con una sílaba muda de 1 carácter en `write` para cargar la voz en memoria) y el Base64 de la voz clonada antes de que el usuario diga la primera palabra.
3. **Compensación de expansión idiomática (EN → ES):** El español hablado suele requerir un ~15–20% más de sílabas que el inglés. El Canal Entrante configura por defecto `speechRate = 1.10x` para evitar acumulación de cola cuando el interlocutor habla rápido en inglés.
4. **Política Anti-Atraso (*Catch-Up Policy*):**
   - `PlaybackQueue` monitorea `queuedDurationSeconds`.
   - Si el atraso supera `2.5 s`: aumenta dinámicamente la tasa de reproducción (`1.22x` en `AVSpeechSynthesizer` o *time-stretch* sin cambio de tono mediante `AVAudioUnitTimePitch` en MiMo) para alcanzar al hablante.
   - Si el atraso supera `6.0 s` (caso extremo de monólogo continuo muy lento en red): según preferencia del usuario, o bien acelera a `1.30x` o consolida los textos aún no sintetizados en la cola en un único bloque pendiente para ponerse al día.

---

## 8. Diseño de Interfaz de Usuario (UI/UX) y Flujos

### 8.1 Asistente de Onboarding (Primera Ejecución)
Flujo paso a paso guiado (5 pasos con verificación en vivo en cada pantalla):
1. **Permisos de macOS:** Solicita y verifica estado de Micrófono, Reconocimiento de Voz y Captura de Audio del Sistema (`NSAudioCaptureUsageDescription`). Incluye botón "Abrir Ajustes del Sistema" si algún permiso fue rechazado previamente.
2. **Modelos Locales de Apple:** Comprueba disponibilidad de idiomas `es` y `en` en `SpeechTranscriber` y `Translation.LanguageAvailability`; descarga los paquetes faltantes mostrando barra de progreso real.
3. **Configuración de Micrófono Virtual (BlackHole 2ch):**
   - Detecta automáticamente si `BlackHole 2ch` está presente en Core Audio.
   - Si no está instalado, muestra instrucciones claras (descarga oficial o `brew install blackhole-2ch`) y botón **"Volver a comprobar"**.
   - Guía visual de 2 pasos para **Google Meet** y **Zoom**:
     - *Micrófono en Meet/Zoom:* **`BlackHole 2ch`**
     - *Altavoz en Meet/Zoom:* **Tus audífonos / Headset** (y advertencia de desactivar cancelación de eco agresiva si afecta, aunque con el headset no habrá eco).
4. **Selección de Headset y Prueba de Eco/Loopback:**
   - Permite elegir micrófono de entrada y salida de audífonos (con alerta si elige Bluetooth HFP o parlantes del Mac).
   - Botón **"Probar flujo completo"**: el usuario dice una frase en español → ve la transcripción y traducción en inglés → escucha la reproducción de prueba y verifica el medidor de nivel enviando señal al micrófono virtual.
5. **Xiaomi MiMo AI y Voz Clonada (Opcional, saltable):**
   - Campo seguro (`SecureField`) para pegar la API Key de Xiaomi MiMo + botón **"Probar conexión"**.
   - Zona *drag-and-drop* para subir un archivo de voz clonada (`.wav`, `.mp3`, `.m4a`) con validación instantánea de duración/calidad y botón **"Escuchar cómo sueno en inglés"**.

### 8.2 Ventana Compacta Flotante (*Always-on-Top Call HUD*)
Implementada con `NSPanel` estilizado (`.floating`, `.nonactivatingPanel` opcional, transparencia translúcida macOS `.ultraThinMaterial`, tamaño mínimo `420 × 300 pt`, redimensionable y colapsable a modo barra mini):

- **Barra Superior (Estado y Contexto):**
  - Píldora de estado: `● En vivo` (verde), `● Pausado` (ámbar), `● Passthrough` (azul), `● Fallback local` (naranja).
  - Selector rápido de **App de Llamada** (ej. `Zoom` / `Google Chrome` / `Safari`).
  - Selector rápido de **Preset** (`Turbo Local` / `Híbrido` / `Mi Voz Clonada`).
  - Indicador en vivo de latencia total del último segmento (ej. `640 ms`).
- **Área Central (Subtítulos Bilingües en Tiempo Real):**
  - Vista dividida o feed unificado con etiquetas claras:
    - **Tú (`ES → EN`):** Texto en español arriba + traducción enviada al inglés abajo. Texto *volatile* en estilo tenue/cursiva; texto confirmado en sólido.
    - **Llamada (`EN → ES`):** Texto detectado en inglés arriba + traducción al español abajo.
  - Botón rápido para limpiar vista o copiar última frase.
- **Barra Inferior (Controles Instantáneos de Llamada):**
  - Botón principal **Iniciar / Pausar**.
  - **Mute Mic** (silencia captura de tu micrófono hacia la traducción).
  - **Passthrough** (botón o toggle rápido: tu voz pasa directa sin traducir al mic virtual).
  - Selector **Auto (VAD)** vs **Push-to-Talk** (con badge de atajo de teclado actual).
  - **VU Meter dual** (nivel de entrada de tu micrófono y nivel de audio entrante de la app capturada).
  - **Slider de Audio Original de la Llamada (`0%–100%`, defecto `15%`)** con etiqueta numérica en vivo y botón de silenciar rápido (`0%`).

### 8.3 Ícono de Barra de Menú (`MenuBarExtra`)
- Muestra estado de sesión en el ícono de menú.
- Acciones rápidas: Mostrar/Ocultar HUD Flotante, Pausar/Reanudar traducción, Alternar Passthrough, Cambiar Preset, Abrir Configuración, Salir.

### 8.4 Ventana de Configuración Avanzada (`SettingsView` con 6 Pestañas)
1. **Audio y Dispositivos:**
   - Micrófono físico (`AudioDeviceID`), Audífonos/Headset (`AudioDeviceID`), Micrófono Virtual (`BlackHole 2ch`), App de Llamada objetivo.
   - Modo de ducking (`Dinámico` vs `Nivel fijo`), sliders de volumen original en ducking (`0–100%`), volumen en reposo, volumen voz traducida, ganancia de entrada.
   - Voice Processing (reducción de ruido), sensibilidad de `SpeechDetector` (`.low`/`.medium`/`.high`), `endpointSilenceMs` (`250–1000 ms`), `maxClauseWords` (`10–30`), atajo global Push-to-Talk.
2. **Motores e Idiomas:**
   - Selector de par de idiomas (`Idioma Propio` ↔ `Idioma Llamada`) + botón *Swap*.
   - Selector de Preset y matriz detallada independiente para **Canal Saliente** y **Canal Entrante** (STT, Traducción, TTS).
   - Parámetros de ritmo de habla (`0.85x–1.35x`) y política *catch-up*.
3. **Voces y Clonación:**
   - Lista de perfiles de voz (`VoiceProfile`) clasificados por tipo (Sistema macOS, Personal Voice, MiMo Preset, MiMo Voz Clonada).
   - Importador de archivo de voz clonada (`.wav`, `.mp3`, `.m4a`, `.opus`, `.webm`) con vista de forma de onda simple / duración / calidad / peso, opción de recorte o conversión óptima a WAV/MP3, y reproductor de prueba con texto personalizado.
4. **Xiaomi MiMo AI:**
   - API Key (guardada en Keychain con estado verificado), Base URL, opción de header alternativo `api-key`.
   - Modelos por capacidad (`mimo-v2.6-flash` / `mimo-v2.6-pro`, `mimo-v2.5-tts`, `mimo-v2.5-tts-voiceclone`, `mimo-v2.5-asr`).
   - Timeouts configurables y toggle de fallback automático a motores locales de Apple.
5. **Glosario y Contexto:**
   - Tabla editable de términos (`Término origen`, `Traducción exacta / No traducir`, `Sensible a mayúsculas`).
   - Selector de tono de interpretación (`Profesional / Reunión`, `Casual / Cercano`, `Técnico / Directo`).
6. **Diagnóstico y Latencia:**
   - Tabla en tiempo real de últimos 20 segmentos con desglose: `VAD/STT (ms)`, `Traducción (ms)`, `TTS TTFA (ms)`, `Total (ms)`, motor usado y si ocurrió fallback.
   - Estado de Process Tap, Ring Buffer (*underruns/overruns*), estado de paquetes de idioma.
   - Botón **"Reiniciar subsistema de audio"** y **"Exportar diagnóstico (.json)"** (redactando claves y sin audio).

---

## 9. Modelos de Datos y Persistencia (`Models` & `Storage`)

### 9.1 Modelos Swift Principales

```swift
public enum EnginePreset: String, Codable, CaseIterable, Sendable {
    case turboLocal
    case hybridSmart
    case clonedVoice
    case fullMiMo
    case custom
}

public enum STTEngineKind: String, Codable, Sendable {
    case appleSpeechAnalyzer
    case mimoASR
}

public enum TranslationEngineKind: String, Codable, Sendable {
    case appleTranslation
    case mimoFlash
    case mimoPro
}

public enum TTSEngineKind: String, Codable, Sendable {
    case appleSystem
    case applePersonalVoice
    case mimoPresetTTS
    case mimoVoiceClone
    case localVoiceClone // Reservado Fase 5 (Apple M4 MLX)
}

public enum VoiceProfileKind: String, Codable, Sendable {
    case appleSystem
    case applePersonalVoice
    case mimoPreset
    case mimoCloned
    case localCloned
}

public struct VoiceProfile: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var kind: VoiceProfileKind
    public var languageCode: String?
    public var systemVoiceIdentifier: String?
    public var mimoPresetVoiceName: String?
    public var referenceAudioFilename: String? // Relativo a Voices/
    public var referenceMimeType: String?      // ej. "audio/wav", "audio/mpeg"
    public var durationSeconds: Double?
    public var fileSizeBytes: Int?
    public var styleInstruction: String?
    public var createdAt: Date
}

public struct ChannelPipelineConfig: Codable, Equatable, Sendable {
    public var sttEngine: STTEngineKind
    public var translationEngine: TranslationEngineKind
    public var ttsEngine: TTSEngineKind
    public var voiceProfileID: UUID?
    public var speechRate: Float // 0.85 ... 1.35
}

public struct GlossaryEntry: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var term: String
    public var preferredTranslation: String // Si es igual a term, no se traduce
    public var caseSensitive: Bool
}

public enum TranslationTone: String, Codable, CaseIterable, Sendable {
    case professional
    case casual
    case technical
}

public struct AudioRoutingSettings: Codable, Equatable, Sendable {
    public var inputMicUID: String?
    public var outputHeadsetUID: String?
    public var virtualMicUID: String? // Defecto: BlackHole 2ch
    public var targetAppBundleID: String? // ej. "us.zoom.xos" o "com.google.Chrome"
    public var enableVoiceProcessing: Bool
    public var enableCallDucking: Bool
    public var dynamicDuckingEnabled: Bool
    public var originalDuckingVolume: Float // 0.0 ... 1.0 (defecto 0.15)
    public var originalIdleVolume: Float    // 0.0 ... 1.0 (defecto 1.00)
    public var translatedPlaybackVolume: Float // 0.0 ... 1.5 (defecto 1.00)
    public var vadSensitivity: String // "low", "medium", "high"
    public var endpointSilenceMs: Int // Defecto 450
    public var maxClauseWords: Int    // Defecto 18
    public var pushToTalkEnabled: Bool
    public var pushToTalkKeyCode: UInt16?
    public var pushToTalkModifiers: UInt?
}

public struct MiMoSettings: Codable, Equatable, Sendable {
    public var baseURL: String // Defecto "https://api.xiaomimimo.com/v1"
    public var sendAlternateApiKeyHeader: Bool
    public var translationTimeoutMs: Int // Defecto 2500
    public var voiceCloneTimeoutMs: Int  // Defecto 4000
    public var autoFallbackToLocal: Bool // Defecto true
    public var enablePhraseCache: Bool   // Defecto true
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var userLanguageCode: String   // Defecto "es"
    public var remoteLanguageCode: String // Defecto "en"
    public var activePreset: EnginePreset
    public var outgoingConfig: ChannelPipelineConfig
    public var incomingConfig: ChannelPipelineConfig
    public var audio: AudioRoutingSettings
    public var mimo: MiMoSettings
    public var tone: TranslationTone
    public var glossary: [GlossaryEntry]
    public var hasCompletedOnboarding: Bool
}

public struct LatencyMetrics: Codable, Sendable {
    public let sttFinalizeMs: Double
    public let translationMs: Double
    public let ttsTtfaMs: Double
    public let totalEndToEndMs: Double
    public let engineSummary: String
    public let usedFallback: Bool
}

public struct TranscriptSegment: Identifiable, Sendable {
    public let id: UUID
    public let sequenceID: UInt64
    public let channel: PipelineChannel
    public let sourceLanguage: String
    public let targetLanguage: String
    public var sourceText: String
    public var translatedText: String
    public var isFinal: Bool
    public var metrics: LatencyMetrics?
    public let timestamp: Date
}
```

### 9.2 Persistencia en Disco
- **Configuración general:** `~/Library/Application Support/MyTranslation/settings.json` (escritura atómica con `Data.write(to:options:.atomic)`).
- **Perfiles de voz:** `~/Library/Application Support/MyTranslation/voices.json` + archivos de audio en `~/Library/Application Support/MyTranslation/Voices/<uuid>.<ext>`.
- **Secretos:** `KeychainStore` en macOS Keychain (`MIMO_API_KEY`).
- **Transcripciones de llamada:** Solo en memoria durante la sesión; botón opcional **"Exportar transcripción"** a `.md` o `.txt` elegido con `NSSavePanel`.

---

## 10. Permisos de macOS, Entitlements, Seguridad y Privacidad

### 10.1 Claves Obligatorias en `Info.plist`
```xml
<key>NSMicrophoneUsageDescription</key>
<string>MyTranslation necesita acceso al micrófono de tu headset para transcribir tu voz y traducirla en tiempo real.</string>

<key>NSSpeechRecognitionUsageDescription</key>
<string>MyTranslation utiliza el reconocimiento de voz local de macOS para transcribir tu voz y la de la llamada con mínima latencia.</string>

<key>NSAudioCaptureUsageDescription</key>
<string>MyTranslation necesita capturar el audio de la aplicación de videollamada (como Google Meet o Zoom) para traducirlo en vivo hacia tus audífonos.</string>
```

### 10.2 Entitlements y Distribución
Se recomienda compilar con **Hardened Runtime habilitado y App Sandbox desactivado** para desarrollo local y distribución directa (DMG notarizado con Developer ID), debido a que Core Audio Process Taps (`AudioHardwareCreateProcessTap`), la enumeración/enrutamiento de dispositivos HAL externos (BlackHole 2ch) y el monitoreo global de atajos Push-to-Talk requieren privilegios que el App Sandbox restringe o bloquea.

**Archivo `MyTranslation.entitlements`:**
```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.device.audio-input</key>
    <true/>
    <key>com.apple.security.network.client</key>
    <true/>
    <key>com.apple.security.personal-information.speech-recognition</key>
    <true/>
</dict>
</plist>
```

### 10.3 Transparencia de Privacidad
- **Modo Local:** Cero conexiones salientes; todo el audio y texto se procesa dentro del Apple Silicon del Mac.
- **Modo Xiaomi MiMo:** Únicamente el texto a traducir/sintetizar (o el segmento de voz si se elige explícitamente `mimo-v2.5-asr` o el clip de referencia de `mimo-v2.5-tts-voiceclone`) se envía por TLS 1.2/1.3 a `api.xiaomimimo.com` usando la API Key del usuario.
- Ningún audio crudo de llamadas se graba en disco automáticamente.

---

## 11. Estructura del Proyecto en Xcode

Se usará **XcodeGen (`project.yml`)** o `MyTranslation.xcodeproj` nativo sobre el workspace `MyTranslation/` con organización limpia por capas:

```text
MyTranslation/
├── SPEC.md
├── project.yml
├── Info.plist
├── MyTranslation.entitlements
├── Sources/
│   ├── MyTranslationApp/
│   │   ├── MyTranslationApp.swift
│   │   ├── AppCoordinator.swift
│   │   └── GlobalHotkeyMonitor.swift
│   ├── AudioCore/
│   │   ├── AudioDeviceManager.swift
│   │   ├── AudioProcessDiscovery.swift
│   │   ├── MicrophoneCaptureEngine.swift
│   │   ├── ProcessTapCaptureEngine.swift
│   │   ├── VirtualMicOutputSink.swift
│   │   ├── BlackHoleVirtualMicSink.swift
│   │   ├── HeadsetMixerEngine.swift
│   │   ├── SPSCRingBuffer.swift
│   │   ├── AudioResampler.swift
│   │   └── VoiceSampleValidator.swift
│   ├── Pipeline/
│   │   ├── ChannelOrchestrator.swift
│   │   ├── ClauseSegmenter.swift
│   │   ├── PlaybackQueue.swift
│   │   ├── CatchUpController.swift
│   │   └── LatencyTracker.swift
│   ├── Providers/
│   │   ├── ProviderProtocols.swift
│   │   ├── Apple/
│   │   │   ├── AppleSpeechAnalyzerProvider.swift
│   │   │   ├── AppleTranslationProvider.swift
│   │   │   └── AppleTTSProvider.swift
│   │   └── MiMo/
│   │       ├── MiMoAPIClient.swift
│   │       ├── MiMoSSEParser.swift
│   │       ├── MiMoTranslationProvider.swift
│   │       ├── MiMoTTSProvider.swift
│   │       ├── MiMoVoiceCloneProvider.swift
│   │       └── MiMoASRProvider.swift
│   ├── Models/
│   │   ├── AppSettings.swift
│   │   ├── VoiceProfile.swift
│   │   ├── GlossaryEntry.swift
│   │   ├── TranscriptSegment.swift
│   │   └── SessionState.swift
│   ├── Storage/
│   │   ├── KeychainStore.swift
│   │   ├── SettingsStore.swift
│   │   ├── VoiceAssetStore.swift
│   │   └── PhraseAudioCache.swift
│   └── UI/
│       ├── FloatingHUD/
│       │   ├── FloatingHUDPanel.swift
│       │   ├── FloatingHUDView.swift
│       │   ├── SubtitleStreamView.swift
│       │   └── DualVUMeterView.swift
│       ├── MenuBar/
│       │   └── MenuBarContentView.swift
│       ├── Onboarding/
│       │   └── OnboardingWizardView.swift
│       └── Settings/
│           ├── SettingsWindowView.swift
│           ├── AudioSettingsTab.swift
│           ├── EnginesSettingsTab.swift
│           ├── VoicesSettingsTab.swift
│           ├── MiMoSettingsTab.swift
│           ├── GlossarySettingsTab.swift
│           └── DiagnosticsSettingsTab.swift
└── Tests/
    ├── AudioCoreTests/
    │   ├── SPSCRingBufferTests.swift
    │   ├── HeadsetMixerDuckingTests.swift
    │   └── VoiceSampleValidatorTests.swift
    ├── PipelineTests/
    │   ├── ClauseSegmenterTests.swift
    │   ├── PlaybackQueueOrderingTests.swift
    │   └── CatchUpPolicyTests.swift
    └── MiMoProviderTests/
        ├── MiMoPayloadEncodingTests.swift
        ├── MiMoSSEParserTests.swift
        └── MiMoFallbackTests.swift
```

---

## 12. Manejo de Errores, Edge Cases y Resiliencia en Llamada

| Escenario / Edge Case | Detección | Comportamiento Esperado y Recuperación |
| :--- | :--- | :--- |
| **1. Desconexión de headset Bluetooth/USB en llamada** | Listener en `kAudioHardwarePropertyDevices` y `kAudioDevicePropertyDeviceIsAlive` | Pausa instantánea del router de audio (evita pasar por parlantes del Mac), muestra aviso en HUD (`recoveringAudio`), re-enlaza automáticamente en `< 2 s` al reconectar el headset o permite elegir otro dispositivo sin cerrar la app. |
| **2. Zoom o navegador se cierra y vuelve a abrir** | `CATapDescription.isProcessRestoreEnabled = true` + monitoreo de `NSRunningApplication` | El Process Tap se reengancha automáticamente al relanzar la app; si cambia de navegador (Chrome → Safari), el usuario cambia el selector en 1 clic desde el HUD sin detener el Canal Saliente. |
| **3. Usuario selecciona parlantes internos del Mac** | Inspección de `kAudioDevicePropertyTransportType == kAudioDeviceTransportTypeBuiltIn` sin salida de audífonos | Banner de advertencia rojo/ámbar inmediato explicando riesgo de eco y botón para silenciar Canal Saliente o cambiar salida al headset. |
| **4. Caída de red / Xiaomi MiMo 429 / 5xx / Timeout** | Respuesta HTTP != 200 o expiración de `translationTimeoutMs` / `voiceCloneTimeoutMs` | Fallback automático transparente a `AppleTranslationProvider` / `AppleTTSProvider` para no cortar la reunión. Badge discreto en HUD `"Fallback local activo"`. Reintento gradual de MiMo en siguientes frases tras cooldown. |
| **5. Paquetes offline de Apple no descargados** | `AssetInventory.status` o `LanguageAvailability.status` != `.installed` | Bloqueo preventivo antes de iniciar sesión con diálogo directo de descarga (`AssetInventory.assetInstallationRequest` / `.translationTask`) y barra de progreso. |
| **6. BlackHole 2ch no instalado o no seleccionado en Meet/Zoom** | Búsqueda de dispositivo virtual devuelve `nil`, o el audio sale pero el usuario reporta que no lo oyen | Asistente de instalación BlackHole 2ch + botón **"Enviar tono/frase de prueba al Mic Virtual"** con VU meter de salida que confirma que `MyTranslation` sí está emitiendo señal hacia BlackHole. |
| **7. Hablante continuo / solapamiento de voz** | `PlaybackQueue` mantiene lista ordenada por `sequenceID` y acumula duración en buffer | Nunca se enciman dos voces traducidas a la vez. `CatchUpController` acelera levemente (`1.15x–1.30x`) cuando la cola supera `2.5 s` y ofrece política segura de compactación si supera `6.0 s`. |
| **8. Anglismos / nombres propios dentro del español** | Coincidencia en `GlossaryEntry` o palabras técnicas | El prompt de MiMo y el preprocesador de `AppleTranslationProvider` preservan términos protegidos (`Kubernetes`, `PR`, `API`, nombres propios) intactos. |
| **9. Archivo de voz clonada inválido o muy pesado** | `VoiceSampleValidator` al importar | Rechaza archivos corruptos o `> 10 MB`; si es WAV sin comprimir muy largo (`> 15 s`), ofrece recorte automático a los mejores 12 segundos o conversión a WAV 24 kHz mono para maximizar velocidad de subida/inferencia. |

---

## 13. Plan de Desarrollo por Fases (Roadmap) y Criterios de Aceptación

### Fase 0 — Estructura del Proyecto y Fundamentos
- Creación del proyecto `MyTranslation` (Xcode 26.3 / Swift 6 / macOS 26.0+), `Info.plist`, `MyTranslation.entitlements`, modelos de datos (`Models`), `KeychainStore`, `SettingsStore` y suite inicial de tests unitarios.
- **Entregable:** Proyecto compila limpio, pasa tests base y persiste configuración + API Key segura en Keychain.

### Fase 1 — Subsistema de Audio Bidireccional (Sin IA)
- `AudioDeviceManager`, `AudioProcessDiscovery`, `MicrophoneCaptureEngine`, `ProcessTapCaptureEngine` (`CATapDescription` + `mutedWhenTapped`), `BlackHoleVirtualMicSink`, `HeadsetMixerEngine` con ducking suavizado y `SPSCRingBuffer`.
- Vista temporal de pruebas de audio (VU meters, selector de app, tono de prueba al mic virtual y prueba de ducking en tiempo real).
- **Entregable:** Se escucha Zoom/Chrome por los audífonos pasando por `MyTranslation`, el slider atenúa el volumen suavemente y BlackHole 2ch recibe audio limpio sin eco ni *clicks*.

### Fase 2 — Pipeline 100% Nativo macOS (MVP Funcional)
- Implementación de `AppleSpeechAnalyzerProvider` (`SpeechAnalyzer` + `SpeechTranscriber` + `SpeechDetector`), `ClauseSegmenter`, `AppleTranslationProvider` (`TranslationSession`), `AppleTTSProvider` (`AVSpeechSynthesizer.write`), `PlaybackQueue` y `ChannelOrchestrator`.
- Ventana flotante **Floating HUD** con subtítulos bilingües en vivo, Mute, Passthrough y barra de menú.
- **Entregable:** Llamada real de prueba en Google Meet o Zoom con traducción bidireccional `ES ↔ EN` operando completamente offline en el Apple M4.

### Fase 3 — Integración Xiaomi MiMo AI + Voz Clonada
- `MiMoAPIClient` (HTTP/2 persistente + SSE parser), `MiMoTranslationProvider` (`mimo-v2.6-flash` / `mimo-v2.6-pro` + glosario + contexto), `MiMoTTSProvider` (`mimo-v2.5-tts` streaming), `MiMoVoiceCloneProvider` (`mimo-v2.5-tts-voiceclone` + `VoiceSampleValidator` + caché LRU), `MiMoASRProvider` y lógica de fallback automático.
- Pestañas de Configuración: Voces y Clonación, Xiaomi MiMo, Glosario y Contexto, Presets.
- **Entregable:** El usuario carga su archivo de voz clonada, prueba su voz en inglés y participa en una reunión donde la llamada escucha su voz clonada en inglés y él escucha en español con latencia baja.

### Fase 4 — Pulido UX, Onboarding, Telemetría y Endurecimiento
- Asistente **Onboarding** de 5 pasos, atajo global **Push-to-Talk**, pestaña de **Diagnóstico y Latencia**, manejo completo de reconexión de headset Bluetooth/USB y reinicio de app de llamada.
- **Entregable:** Versión v1.0 lista para uso diario prolongado.

### Fase 5 — Evolución Post-MVP (Opcional)
- Driver virtual propio (`AudioServerPlugIn`) embebido para eliminar la dependencia externa de BlackHole 2ch.
- Motor de clonación de voz 100% local en Apple M4 (`LocalVoiceCloneProvider` con MLX / CoreML).

---

### 13.1 Criterios de Aceptación Cuantitativos (Checklist de Validación v1.0)
1. **Latencia P50 (Turbo Local):** $\le 750\text{ ms}$ desde fin de pausa VAD hasta primer sonido en audífonos / mic virtual.
2. **Latencia P50 (Híbrido MiMo Flash + Apple TTS):** $\le 1100\text{ ms}$ percibidos en condiciones normales de red.
3. **Latencia P50 (Voz Clonada MiMo):** $\le 2500\text{ ms}$ por cláusula corta, con reproducción estrictamente ordenada y sin pisar frases.
4. **Cero Eco en Llamada Real:** En sesión simultánea de 30 minutos en Google Meet y Zoom usando headset, la otra parte no escucha eco ni su propia voz reinyectada.
5. **Resiliencia de Red:** Desconectando el Wi-Fi en plena llamada usando Xiaomi MiMo, el sistema conmuta a Apple local en `< 3 s` sin crashear ni perder transcripción.
6. **Estabilidad y Memoria:** 60 minutos continuos de uso activo sin fugas de memoria crecientes, sin *buffer underruns* audibles y con uso de CPU razonable en Apple M4 (`< 25%` promedio en modo local).
