# API serial del nodo

Protocolo entre el navegador (Web Serial, pantalla `/devices/setup`) y el firmware del nodo, a 115200 baudios. Un objeto JSON por línea en cada sentido.

- **Comandos** (navegador → nodo): `{"command": "...", "data": {...}}`.
- **Respuestas** (nodo → navegador): claves de **uno o dos caracteres** para mantener las líneas cortas, porque viajan por un enlace serial lento y más adelante por LoRa.

La fuente de verdad de las claves está en `iot-node/src/shared/presentation/controllers/SerialProtocol.h`; el navegador las traduce en `assets/js/hooks/web_serial_hook.js`.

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

¹ Solo con la partición `data` (`partitions/tundra.csv`): el nodo guarda las mediciones y se pueden extraer por USB además de enviarlas por CoAP. La web lo detecta por la respuesta a `status`.

Un comando no disponible responde `{"s":"error","m":"Unknown command"}`.

**Logs del firmware.** Hasta el primer comando el puerto también muestra los logs del core y de ESP-IDF (útil con un monitor serie). Desde el primer comando válido el nodo los silencia hasta reiniciar: salen de otras tareas (eventos WiFi, por ejemplo) y podían cortar una respuesta JSON o una trama de `sync` a la mitad. El navegador igual ignora las líneas que no son JSON.

## `ping`

```json
→ {"command":"ping"}
← {"s":"ok","m":"pong"}
```

## `info`

Identifica el nodo.

```json
→ {"command":"info"}
← {"s":"ok","mc":"B4:BF:E9:04:E6:C4","v":"isolated"}
```

| Clave | Significado                                                             |
| ----- | ----------------------------------------------------------------------- |
| `mc`  | MAC de la estación WiFi (la misma que envían los nodos en red)          |
| `v`   | Variante del firmware: `coap`, `isolated`, `lora_field`, `lora_gateway` |

## `sensor`

```json
→ {"command":"sensor","data":{"action":"add","id":1,"pin":34,"type":"temperature","driver":"analog","precision":0.0806,"offset":0,"interval":10000}}
→ {"command":"sensor","data":{"action":"update", ...mismos campos}}
→ {"command":"sensor","data":{"action":"remove","id":1}}
→ {"command":"sensor","data":{"action":"list"}}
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

```json
→ {"command":"wifi","data":{"action":"set","ssid":"MiRed","password":"secreto"}}
← {"s":"ok","m":"WiFi config saved"}
→ {"command":"wifi","data":{"action":"get"}}
← {"s":"ok","ss":"MiRed"}
```

`ss`: SSID configurado. La contraseña nunca se devuelve.

## `coap` (solo `coap`)

```json
→ {"command":"coap","data":{"action":"set","host":"192.168.1.70","port":5683}}
← {"s":"ok","m":"CoAP config saved"}
→ {"command":"coap","data":{"action":"get"}}
← {"s":"ok","h":"192.168.1.70","pt":5683}
```

`h`: host del servidor · `pt`: puerto.

## `time` (nodos con reloj)

```json
→ {"command":"time","data":{"action":"set","ts":1762164450}}
← {"s":"ok","m":"Time set"}
→ {"command":"time","data":{"action":"get"}}
← {"s":"ok","t":1762164450,"v":true}
```

`t`: hora Unix en segundos (UTC) · `v`: si la hora es confiable (falso si el reloj nunca se ajustó o el DS3231 perdió la alimentación). `set` rechaza horas anteriores a 2024.

## `status` (solo `isolated`)

```json
→ {"command":"status"}
← {"s":"ok",
   "c":{"t":1762164450,"v":true},
   "b":{"mv":3912,"p":69},
   "st":{"n":1201,"a":1000,"pd":200,"f":2097152,"tt":2228224,"fw":0,"dr":0},
   "pw":{"bc":96,"aw":153000,"rr":8,"lp":false}}
```

(La respuesta real llega en una sola línea.)

| Objeto              | Clave | Significado                                                                    |
| ------------------- | ----- | ------------------------------------------------------------------------------ |
| `c` reloj           | `t`   | Hora Unix (s)                                                                  |
|                     | `v`   | Hora confiable                                                                 |
| `b` batería         | `mv`  | Voltaje en milivoltios                                                         |
|                     | `p`   | Porcentaje estimado (curva de una celda Li-ion)                                |
| `st` almacenamiento | `n`   | Siguiente `seq` que se asignará                                                |
|                     | `a`   | Último `seq` confirmado por el servidor                                        |
|                     | `pd`  | Mediciones pendientes de sincronizar                                           |
|                     | `f`   | Bytes libres en la partición de datos                                          |
|                     | `tt`  | Bytes totales de la partición de datos                                         |
|                     | `fw`  | Escrituras fallidas desde el arranque                                          |
|                     | `dr`  | Mediciones descartadas antes de guardarse (cola llena, tras el apagado o pendientes cuando venció el apagado), desde el último encendido |
| `pw` energía        | `bc`  | Despertares desde el último encendido                                          |
|                     | `aw`  | Tiempo total despierto (ms) desde el último encendido                          |
|                     | `rr`  | Causa del último reinicio (`esp_reset_reason_t`: 1 encendido, 8 deep sleep, …) |
|                     | `lp`  | `true` si la batería está en nivel crítico y el nodo hiberna (`PowerPolicy.h`)  |

## `sync` (nodos con almacenamiento)

Extracción de las mediciones guardadas con control de flujo por créditos ([PLAN.md, sección 6.1](PLAN.md#61-usb--web-serial-aislado-y-respaldo-de-todos-los-modos)). El nodo nunca envía más mediciones que el crédito vigente, y solo libera lo que el servidor confirmó.

```json
→ {"command":"sync","data":{"action":"status"}}
← {"s":"ok","n":1201,"a":1000,"pd":200}

→ {"command":"sync","data":{"action":"stream","from":1001,"credit":256}}
← {"s":"ok","m":"Stream started"}
← <tramas DATA binarias…>

→ {"command":"sync","data":{"action":"credit","ack":1128,"credit":128}}
← {"s":"ok","a":1128}
← <más tramas DATA…>

← {"s":"ok","m":"Stream end","l":1200}

→ {"command":"sync","data":{"action":"stop"}}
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

Cada trama viaja codificada con **COBS** y entre dos bytes `0x00`: `0x00 · COBS(trama) · 0x00`. Como las líneas JSON nunca contienen `0x00`, el receptor distingue siempre tramas de respuestas.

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

| Campo      | Bytes | Descripción                                 |
| ---------- | ----: | ------------------------------------------- |
| `type`     |     1 | `0x02` (SKIP)                               |
| `frame_no` |     2 | Número de trama (la misma cuenta que DATA)  |
| `from_seq` |     4 | Primer `seq` perdido                        |
| `to_seq`   |     4 | Último `seq` perdido                        |
| `crc`      |     2 | CRC-16/CCITT-FALSE de los 11 bytes previos  |

Ejemplo (1 a 20 perdidas): `02 0000 01000000 14000000 39E2`.
