// Command lines of the node serial API (docs/tundra/SERIAL_API.md; parsed on the firmware by
// iot-node/src/shared/presentation/controllers/CliParser.h). The app builds commands as
// objects and turns them into a line only when writing to the port:
//
//   {command: "time", data: {action: "set", ts: 1762164450}}  ->  time set ts=1762164450
//   {command: "wifi", data: {action: "set", ssid: "My net"}}  ->  wifi set ssid="My net"

const NUMBER = /^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$/;

// Text goes bare only when the firmware would read it back as the same text: no spaces, quotes,
// backslashes or "=", and it does not look like a number or a boolean
export function formatValue(value) {
  if (typeof value === "number" || typeof value === "boolean") return String(value);

  const text = String(value ?? "");
  const bare =
    text !== "" &&
    !/[\s"\\=]/.test(text) &&
    !NUMBER.test(text) &&
    text !== "true" &&
    text !== "false";

  return bare ? text : `"${text.replace(/[\\"]/g, (c) => "\\" + c)}"`;
}

// `mask` lists parameters to hide, for lines shown in the terminal (e.g. the WiFi password)
export function toCli({ command, data = {} }, { mask = [] } = {}) {
  const { action, ...params } = data || {};
  const parts = [command];
  if (action) parts.push(action);

  for (const [key, value] of Object.entries(params)) {
    if (value === undefined || value === null) continue;
    parts.push(`${key}=${mask.includes(key) ? "••••••" : formatValue(value)}`);
  }
  return parts.join(" ");
}
