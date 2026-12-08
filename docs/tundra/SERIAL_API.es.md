# API serial del nodo

_English version: [SERIAL_API.md](SERIAL_API.md)._

Protocolo entre el navegador (Web Serial, pantallas `/devices/setup` y `/devices/sync`) y el firmware del nodo, a 115200 baudios. Una línea por comando y una por respuesta.

- **Comandos** (navegador → nodo): una línea tipo CLI, que también se puede escribir a mano en un monitor serie (`pio device monitor -b 115200`).
- **Respuestas** (nodo → navegador): un objeto JSON con claves de **uno o dos caracteres**, para mantener las líneas cortas, porque viajan por un enlace serial lento y más adelante por LoRa.

La sintaxis de los comandos se analiza en `iot-node/src/shared/presentation/controllers/CliParser.h` y el navegador la genera en `assets/js/serial/cli.js`. La fuente de verdad de las claves de respuesta está en `SerialProtocol.h`; el navegador las traduce en `assets/js/hooks/web_serial_hook.js`.

## Sintaxis de los comandos

```text
<comando> [<acción>] [clave=valor ...]
```

```text
time set ts=1762164450
sensor add id=1 pin=26 type=temperature driver=ds18b20 interval=900000
wifi set ssid="Mi red" password="clave con \"comillas\""
```

- Las palabras se separan con espacios. La palabra que sigue al comando, si no tiene `=`, es la **acción**.
- **Comillas dobles** agrupan un valor con espacios. Dentro de ellas, `\"` es una comilla y `\\` una barra invertida.
- **Tipos:** sin comillas, los enteros, decimales y `true`/`false` se leen como números y booleanos; lo demás, como texto. **Con comillas, siempre es texto.**
- `ssid`, `password`, `host`, `type` y `driver` son **siempre texto**, aunque parezcan un número (una red WiFi llamada `1234`).
- Un error de sintaxis responde `{"s":"error","m":"..."}` con el motivo: `Unclosed quote`, `Missing key before '='`, `Unexpected argument: ... (use key=value)`, `Empty command`.
- Una línea que empieza con `{` se rechaza: el formato JSON de entrada ya no existe.

## Respuesta común

| Clave | Significado | Valores                          |
| ----- | ----------- | -------------------------------- |
| `s`   | Estado      | `"ok"` o `"error"`               |
| `m`   | Mensaje     | Texto de confirmación o de error |

```json
{"s":"ok","m":"Sensor added"}
{"s":"error","m":"Unknown driver"}
```

Al arrancar, el nodo imprime `{"s":"ok","m":"Serial controller ready"}`; no responde a ningún comando.

## Comandos disponibles por configuración

| Comando  | `coap` | `isolated` |
| -------- | :----: | :--------: |
| `ping`   |   ✅   |     ✅     |
| `info`   |   ✅   |     ✅     |
| `sensor` |   ✅   |     ✅     |
| `wifi`   |   ✅   |     —      |
| `coap`   |   ✅   |     —      |
| `time`   |  ✅¹   |     ✅     |
| `status` |  ✅¹   |     ✅     |
| `sync`   |  ✅¹   |     ✅     |
| `rtc`    |   —    |     ✅     |
| `i2c`    |   —    |     ✅     |

¹ Solo con la partición `data` (`partitions/tundra.csv`): el nodo guarda las mediciones y se pueden extraer por USB además de enviarlas por CoAP. La web lo detecta por la respuesta a `status`.

Un comando no disponible responde `{"s":"error","m":"Unknown command"}`.

**Logs del firmware.** Hasta el primer comando el puerto también muestra los logs del core y de ESP-IDF (útil con un monitor serie). Desde el primer comando válido el nodo los silencia hasta reiniciar: salen de otras tareas (eventos WiFi, por ejemplo) y podían cortar una respuesta JSON o una trama de `sync` a la mitad. El navegador igual ignora las líneas que no son JSON.

## `ping`

```text
→ ping
← {"s":"ok","m":"pong"}
```

## `info`

Identifica el nodo.

```text
→ info
← {"s":"ok","mc":"B4:BF:E9:04:E6:C4","v":"isolated"}
```

| Clave | Significado                                                             |
| ----- | ----------------------------------------------------------------------- |
| `mc`  | MAC de la estación WiFi (la misma que envían los nodos en red)          |
| `v`   | Variante del firmware: `coap`, `isolated`, `lora_field`, `lora_gateway` |

## `sensor`

```text
→ sensor add id=1 pin=34 type=temperature driver=analog precision=0.0806 offset=0 interval=10000
→ sensor update id=1 pin=34 type=temperature driver=analog precision=0.0806 offset=-1.5 interval=10000
→ sensor remove id=1
→ sensor list
← {"s":"ok","d":[{"i":1,"p":34,"t":"temperature","dr":"analog","pr":0.0806,"o":0,"iv":10000}]}
```

Respuesta de `list`, cada elemento de `d`:

| Clave | Significado          | Campo del comando |
| ----- | -------------------- | ----------------- |
| `i`   | Id del sensor        | `id`              |
| `p`   | Pin (GPIO)           | `pin`             |
| `t`   | Tipo (`sensor_type`) | `type`            |
| `dr`  | Driver               | `driver`          |
| `pr`  | Precisión (factor)   | `precision`       |
| `o`   | Offset               | `offset`          |
| `iv`  | Intervalo en ms      | `interval`        |

## `wifi` (solo `coap`)

```text
→ wifi set ssid=MiRed password=secreto
← {"s":"ok","m":"WiFi config saved"}
→ wifi get
← {"s":"ok","ss":"MiRed"}
```

`ss`: SSID configurado. La contraseña nunca se devuelve.

## `coap` (solo `coap`)

```text
→ coap set host=192.168.1.70 port=5683
← {"s":"ok","m":"CoAP config saved"}
→ coap get
← {"s":"ok","h":"192.168.1.70","pt":5683}
```

`h`: host del servidor · `pt`: puerto.

## `time` (nodos con reloj)

```text
→ time set ts=1762164450
← {"s":"ok","m":"Time set"}
→ time get
← {"s":"ok","t":1762164450,"v":true}
```

`t`: hora Unix en segundos (UTC) · `v`: si la hora es confiable (falso si el reloj nunca se ajustó o el DS3231 perdió la alimentación). `set` rechaza horas anteriores a 2024.

El navegador envía `set` con su hora **al conectar** (después de `info`) y otra vez al terminar una extracción, así un nodo nuevo no mide sin hora. Un nodo sin reloj responde `Unknown command` y el navegador lo ignora.

Con un DS3231 montado:

- `set` ajusta el reloj interno y el DS3231. Responde `"Failed to set time"` si el DS3231 está en el bus pero no aceptó la escritura.
- `v` solo es verdadero cuando el reloj interno ya tomó la hora del DS3231 y este no tiene la marca OSF (oscilador detenido).
- Si el DS3231 no respondió al arrancar, el firmware lo vuelve a buscar (como máximo una vez por segundo) antes de leer o ajustar la hora, y carga su hora en cuanto responde.

## `rtc` (solo `isolated`)

Diagnóstico del DS3231 leído directamente del chip, no del reloj interno. Sirve para distinguir un mal contacto de una pila agotada.

```text
→ rtc
← {"s":"ok","pb":true,"ld":true,"r":true,"sr":true,"osf":false,"tr":true,"rt":1762164450,"t":1762164450}
```

| Clave | Significado                                                        |
| ----- | ------------------------------------------------------------------ |
| `pb`  | Detectado al arrancar (tras 3 intentos)                            |
| `ld`  | El reloj interno tomó la hora del DS3231                           |
| `r`   | Responde ahora en el bus (se vuelve a sondear)                     |
| `sr`  | Se pudo leer su registro de estado                                 |
| `osf` | Marca OSF activa: el oscilador se detuvo y su hora no es confiable |
| `tr`  | Se pudieron leer sus registros de hora                             |
| `rt`  | Hora Unix guardada en el DS3231 (0 si no se pudo leer)             |
| `t`   | Hora Unix del reloj interno, la que se usa para las mediciones     |

Cómo leerlo:

| Síntoma                                | Causa probable                                              |
| -------------------------------------- | ----------------------------------------------------------- |
| `r` falso                              | Sin VCC en el módulo, SDA/SCL mal conectados o chip ausente |
| `pb` falso y `r` verdadero             | Responde tarde: VCC flojo o mal conectado (ver `i2c`)       |
| `osf` verdadero tras un `set` correcto | Perdió toda la alimentación: revisar la pila CR2032         |
| `rt` cerca del año 2000                | Nunca recibió la hora                                       |

## `i2c` (solo `isolated`)

Escanea el bus I2C (GPIO21 SDA, GPIO22 SCL) y lee el nivel de las líneas.

```text
→ i2c
← {"s":"ok","bus":[87,104],"sda":1,"scl":1}
```

`bus`: direcciones que respondieron, en decimal. Un módulo ZS-042 muestra `87` (0x57, EEPROM AT24C32) y `104` (0x68, DS3231) · `sda` / `scl`: nivel de cada línea en reposo; debe ser `1`.

Una lista vacía o líneas en `0` indican que el módulo no tiene alimentación o que una línea está en corto. Con el bus trabado, cada dirección espera su tiempo de espera y el escaneo puede tardar cerca de un minuto. Un módulo sin VCC puede empezar a responder tras ese tiempo, alimentado débilmente a través de las resistencias de pull-up: si `rtc` da `pb` falso y `i2c` encuentra el `104`, revisar el VCC del módulo.

## `status` (solo `isolated`)

```text
→ status
← {"s":"ok",
   "c":{"t":1762164450,"v":true},
   "b":{"mv":3912,"p":69},
   "st":{"n":1201,"a":1000,"pd":200,"f":2097152,"tt":2228224,"fw":0,"dr":0},
   "pw":{"bc":96,"aw":153000,"rr":8,"lp":false}}
```

(La respuesta real llega en una sola línea.)

| Objeto              | Clave | Significado                                                                                                                              |
| ------------------- | ----- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| `c` reloj           | `t`   | Hora Unix (s)                                                                                                                            |
|                     | `v`   | Hora confiable                                                                                                                           |
| `b` batería         | `mv`  | Voltaje en milivoltios                                                                                                                   |
|                     | `p`   | Porcentaje estimado (curva de una celda Li-ion)                                                                                          |
| `st` almacenamiento | `n`   | Siguiente `seq` que se asignará                                                                                                          |
|                     | `a`   | Último `seq` confirmado por el servidor                                                                                                  |
|                     | `pd`  | Mediciones pendientes de sincronizar                                                                                                     |
|                     | `f`   | Bytes libres en la partición de datos                                                                                                    |
|                     | `tt`  | Bytes totales de la partición de datos                                                                                                   |
|                     | `fw`  | Escrituras fallidas desde el arranque                                                                                                    |
|                     | `dr`  | Mediciones descartadas antes de guardarse (cola llena, tras el apagado o pendientes cuando venció el apagado), desde el último encendido |
| `pw` energía        | `bc`  | Despertares desde el último encendido                                                                                                    |
|                     | `aw`  | Tiempo total despierto (ms) desde el último encendido                                                                                    |
|                     | `rr`  | Causa del último reinicio (`esp_reset_reason_t`: 1 encendido, 8 deep sleep, …)                                                           |
|                     | `lp`  | `true` si la batería está en nivel crítico y el nodo hiberna (`PowerPolicy.h`)                                                           |

## `sync` (nodos con almacenamiento)

Extracción de las mediciones guardadas con control de flujo por créditos ([PLAN.md, sección 6.1](PLAN.md#61-usb--web-serial-aislado-y-respaldo-de-todos-los-modos)). El nodo nunca envía más mediciones que el crédito vigente, y solo libera lo que el servidor confirmó.

```text
→ sync status
← {"s":"ok","n":1201,"a":1000,"pd":200}

→ sync stream from=1001 credit=256
← {"s":"ok","m":"Stream started"}
← <tramas DATA binarias…>

→ sync credit ack=1128 credit=128
← {"s":"ok","a":1128}
← <más tramas DATA…>

← {"s":"ok","m":"Stream end","l":1200}

→ sync stop
← {"s":"ok","m":"Stream stopped"}
```

| Respuesta | Clave | Significado                                             |
| --------- | ----- | ------------------------------------------------------- |
| `status`  | `n`   | Siguiente `seq` que se asignará                         |
|           | `a`   | Último `seq` confirmado                                 |
|           | `pd`  | Mediciones pendientes (total para la barra de progreso) |
| `credit`  | `a`   | Último `seq` confirmado tras aplicar el `ack`           |
| fin       | `l`   | Último `seq` enviado                                    |

- `stream.from`: primer `seq` a enviar (nunca envía lo ya confirmado; para reanudar tras un corte, `from` = marca del servidor + 1).
- `credit.ack`: el servidor tiene todo hasta este `seq`; el nodo borra los segmentos completos confirmados. `0` = sin confirmación nueva.
- `credit.credit`: cuántas mediciones más puede enviar el nodo.

### Trama DATA

Cada trama viaja codificada con **COBS** y entre dos bytes `0x00`: `0x00 · COBS(trama) · 0x00`. Como las líneas de texto (comandos y respuestas JSON) nunca contienen `0x00`, el receptor distingue siempre tramas de respuestas.

Contenido de la trama antes de COBS (enteros en _little endian_):

| Campo       | Bytes | Descripción                                                                            |
| ----------- | ----: | -------------------------------------------------------------------------------------- |
| `type`      |     1 | `0x01` (DATA)                                                                          |
| `frame_no`  |     2 | Número de trama, desde 0 en cada stream                                                |
| `first_seq` |     4 | `seq` de la primera medición                                                           |
| `count`     |     1 | Mediciones en la trama (máx. 16)                                                       |
| `records`   |     n | `count` mediciones CBOR seguidas: `[seq, ts, sensor_id, valor]`                        |
| `crc`       |     2 | CRC-16/CCITT-FALSE de todos los bytes anteriores (polinomio `0x1021`, inicio `0xFFFF`) |

Una trama con CRC inválido se descarta; el navegador pide reanudar desde la última confirmación.

### Trama SKIP

Declara un tramo de mediciones que el nodo ya no tiene: se llenó su almacenamiento y descartó lo más antiguo (D4), o un nodo punta LoRa las perdió (D9). El servidor avanza su marca hasta `to_seq` si el tramo continúa la marca (`from_seq ≤ marca + 1`), registra lo que no tenía en `node_sync_gaps` y Devices muestra la alerta "Data lost". Si ya tenía esas mediciones, no se pierde nada. No consume crédito; el navegador la envía con el evento `sync_skip` después del lote pendiente.

| Campo      | Bytes | Descripción                                |
| ---------- | ----: | ------------------------------------------ |
| `type`     |     1 | `0x02` (SKIP)                              |
| `frame_no` |     2 | Número de trama (la misma cuenta que DATA) |
| `from_seq` |     4 | Primer `seq` perdido                       |
| `to_seq`   |     4 | Último `seq` perdido                       |
| `crc`      |     2 | CRC-16/CCITT-FALSE de los 11 bytes previos |

Ejemplo (1 a 20 perdidas): `02 0000 01000000 14000000 39E2`.
