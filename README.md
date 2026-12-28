# PipoBox

Mesa para preparar voces: muchos canales a la vez, con Silence, Amplify, Dynamics y Equalizer.

```
engine/          motor C++17 con JUCE 8 y API C, único para Mac, Windows y plugin
vocal-dsp/       DSP propio en C que usa el motor
apps/macos/      app de Mac, SwiftUI
apps/windows/    app de Windows 10/11 x64, C#/WPF, con su instalador
plugin/          AU, VST3 y CLAP (vacío todavía)
shared-assets/   iconos e imágenes comunes
docs/  scripts/
```

Windows (se arma desde el Mac): `apps/windows/construir.sh` compila el motor con clang-cl y el SDK de Microsoft (xwin), publica la app con su .NET incluido y deja `apps/windows/build/PipoBox-Instalador.exe`.
Hace falta `brew install llvm lld cmake makensis`, el SDK de .NET 10 y, la primera vez, `cargo install xwin --locked`.

Mac: `apps/macos/empaquetar.sh` arma `apps/macos/build/PipoBox.app`. Pruebas: `swift run PipoBox --prueba` dentro de `apps/macos`.

Motor: dentro de `engine`, `cmake -B build && cmake --build build -j 8` (la primera vez descarga JUCE).
Pruebas: `build/pipobox_tests`. Velocidad: `build/pipobox_tests --medir`. La API está en `engine/include/pipobox.h`.

En la mesa: Control o ⌘ + rueda y pellizco hacen zoom en el puntero, ⌥ + rueda cambia el alto, Shift + rueda o deslizar
mueve el tiempo. Atajos como en Pro Tools (R y T, E, ⌥A, ⌥F, Tab, ⌘[ y ⌘]); `?` muestra todos.
La onda llega hasta muestra por muestra; en «Un canal» se puede ver Onda, Espectro o Ambos. Si el motor no entrega
un tramo (`pb_track_render_view` / `_spectrum` devuelven −1), se dibuja desde el archivo original.
**Vista Clásica** (⌘3; en «Un canal», junto a Onda, Espectro y Ambos; en «Todos», Detallada o Clásica): una sola onda
de un color, con los picos reales de lo que suena, sin capas. Clic pone el cursor, arrastrar selecciona, Shift+clic extiende,
doble clic elige lo visible y clic derecho abre el menú. Mantener «Antes» (o la tecla A) muestra y hace sonar el original.
Clic en la regla vertical cambia entre dB y %. En **Ajustes** (⌘,) se elige el tema (Oscuro, Claro o Sistema), la vista y la
unidad de la regla; todo se recuerda. Latencia del control al dibujo: `swift run -c release PipoBox --medir --latencia --carpeta <wavs>`.
Capturas: `--captura x.png --tema Claro --clasica` (ver `App/Snapshot.swift`).

Silencio trabaja con **ediciones** (manual, silencio o respiración), cada una con sus fundidos y profundidad; el original
nunca cambia. En Silencios y Respiraciones: Analizar, ver la propuesta punteada (clic la descarta; «Oír propuesta» la hace
sonar) y Aplicar. Volver a aplicar reemplaza solo las de ese tipo que nadie tocó. Seleccionar en la onda y pulsar Silenciar
(o Suprimir) crea una manual. Sobre la onda se arrastran bordes, cuerpo, fundidos y profundidad (⌥ + arrastrar selecciona
encima de una); en la lista, Shift y ⌘ eligen varias y ↑ ↓ pasan de una a otra. Lo propuesto y no aplicado nunca se exporta.
«Arrastrar al DAW» prepara los elegidos en WAV de 24 bits en `~/Music/PipoBox/Para el DAW/<sesión o fecha>/`; lo entregado
no se borra ni se reescribe. Lo que llega como promesa de archivo se guarda en `~/Music/PipoBox/Recibidos/`.
Velocidad: `swift run -c release PipoBox --medir` (cada cuadro debe quedar por debajo de 16 ms);
con audios reales, `--medir --carpeta <wavs>` (solo lee).

Instalador: `apps/macos/instalador.sh` crea `apps/macos/build/PipoBox.dmg`. No está notarizado (hace falta una cuenta de Apple):
en otra Mac, la primera vez hay que permitirlo en Ajustes del Sistema, Privacidad y seguridad.

Dynamics tiene cuatro modelos: Curva, Óptico (Compress o Limit), Color y FET (ratios 4, 8, 12, 20 y Todos; umbral fijo,
la Entrada empuja y la Salida compensa; la ganancia del equipo medido no se suma sola).

En Voces, apagados por defecto y combinables, se calculan antes de la cadena y siempre desde el original:
- **Quitar clics**: repara chasquidos sueltos. Un clic tapado por una S fuerte puede quedar.
- **Quitar filtración**: resta otro canal (uno para toda la mesa). Solo quita filtración lineal que llegue entre −10 y +100 ms;
  si no la encuentra, deja el audio como estaba. Conviene escuchar el resultado.
- **Alinear tiempos**: acomoda por **frases** siguiendo a un canal guía (ver abajo).

### Alinear por frases
«Analizar y acomodar» separa cada canal en frases, las empareja con las de la guía (pueden faltar o sobrar) y mueve solo lo
seguro. Cada frase queda **acomodada** (✓), **dudosa** (?) o **no coincide** (✕) —estas dos no se mueven—, **falta** (la guía
canta y el canal no), **de más** o **a mano**. No estira ataques ni consonantes y lo sostenido hasta 1,35 veces (ajustable).
El original no se modifica; donde nada cambia, la copia es exacta.

- **Panel**: guía, Cuánto corrige, Estirar como máximo, Buscar hasta y Exigencia. Volver a analizar respeta lo corregido a
  mano y lo dado por bueno.
- **Guía por grupo**: con canales de varios grupos hay una fila por grupo; quien no tiene guía propia usa la general. Una guía
  no se acomoda. «Sugerir guías» propone en cada grupo la voz más representativa y no cambia nada hasta aceptar. «Alinear las
  guías entre sí» (apagado) acomoda primero las de grupo contra la general; con cuerdas que cantan cosas distintas deja más
  para revisar.
- **Sobre la onda** («Un canal»): arrastrar mueve (imán a los ataques de la guía; ⌘ lo suelta; Shift empuja), el borde estira,
  doble clic agrega un punto de ajuste, ⌥← → corre 5 ms (con ⇧, 1 ms), B divide, clic derecho para el resto. Seleccionando
  un tramo sin frase aparece «Acomodar este tramo» (⌥ + arrastrar selecciona encima de una frase).
- **Revisar** (N y ⇧N): recorre lo dudoso, lo que no coincide y lo que falta, en bucle, primero lo más largo y fuerte. Las
  dudosas seguidas van juntas. No pide las menores (respiraciones, ruidos, o donde la mayoría del grupo calla); el total las
  cuenta igual y se pueden incluir.
- **Escuchar**: Todo, Canal, Con la guía (guía a la izquierda, canal a la derecha) o Al centro. No se exporta.
- **Rellenar**: propone la misma voz en otra parte parecida y después otras voces (entran 18 ms después y 3 dB más bajas).
  Nunca rellena solo.

Límites: está medido con cantantes «flojos» fabricados a partir de voces reales, no con grabaciones de cantantes flojos; una
frase con la melodía correcta y otra letra puede darse por buena. Conviene revisar y escuchar.

Las sesiones se guardan en versión 5 (guía por grupo; las 4 y anteriores abren con su única guía como general); una sesión anterior con Alinear sigue sonando igual hasta que se vuelva a analizar. Las anteriores y los presets viejos se abren completos y suenan igual: los cortes pasan
a ediciones manuales, los tramos suaves a respiraciones y el silencio automático a ediciones calculadas con su regla.

Estado: la app abre, reproduce y aplica las herramientas con el motor, alinea tiempos, busca respiraciones,
exporta a WAV (⌘E) y guarda sesiones `.pipobox` (⌘S; abrir con ⌘⇧O). La sesión solo apunta a los audios: no los copia ni los toca.
Con una carpeta de audios: `swift run -c release PipoBox --sesion <carpeta>` (muda, solo lee; con `--exportar <otra>` prueba exportar y borra lo que creó).

## Licencia

PipoBox se publica bajo la [GNU AGPL v3](LICENSE). El motor usa [JUCE](https://juce.com), también bajo AGPL v3.
