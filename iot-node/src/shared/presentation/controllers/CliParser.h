#ifndef CLI_PARSER_H
#define CLI_PARSER_H

#include <cstdlib>
#include <string>
#include <utility>
#include <vector>

// Parses one command line of the serial API (docs/tundra/SERIAL_API.md):
//
//   <command> [<action>] [key=value ...]
//
//   time set ts=1762164450
//   sensor add id=1 pin=26 driver=ds18b20 type=temperature interval=900000
//   wifi set ssid="My network" password="p4ss \"word\""
//
// Tokens are separated by spaces. Double quotes group a value with spaces; inside them \" and
// \\ escape a quote and a backslash. Unquoted values are typed: integers, decimals and
// true/false become numbers and booleans, anything else a string. Quoted values are always
// strings. Pure C++ so it is tested on the PC.
namespace CliParser {

struct Value {
    enum class Kind { String, Integer, Real, Boolean };

    Kind kind = Kind::String;
    std::string text;  // the value as written, also for numbers and booleans
    long long integer = 0;
    double real = 0;
    bool boolean = false;
};

struct Command {
    std::string name;
    std::string action;  // empty when the line has no action
    std::vector<std::pair<std::string, Value>> params;
    std::string error;   // empty when the line is valid

    bool ok() const { return error.empty(); }
};

namespace detail {

struct Token {
    std::string text;
    bool quoted = false;     // the value part had quotes
    size_t equals = std::string::npos;  // position of the first unquoted '='
};

inline bool isInteger(const std::string& s) {
    size_t i = (s[0] == '-' || s[0] == '+') ? 1 : 0;
    if (i >= s.size()) return false;
    for (; i < s.size(); i++) {
        if (s[i] < '0' || s[i] > '9') return false;
    }
    return true;
}

inline bool isReal(const std::string& s) {
    char* end = nullptr;
    std::strtod(s.c_str(), &end);
    // strtod also accepts "inf", "nan" and hex: require a digit and plain characters
    bool hasDigit = false;
    for (char c : s) {
        if (c >= '0' && c <= '9') hasDigit = true;
        else if (c != '.' && c != '-' && c != '+' && c != 'e' && c != 'E') return false;
    }
    return hasDigit && end && *end == '\0';
}

inline Value typed(const std::string& text, bool quoted) {
    Value v;
    v.text = text;
    if (quoted || text.empty()) return v;

    if (text == "true" || text == "false") {
        v.kind = Value::Kind::Boolean;
        v.boolean = text == "true";
    } else if (isInteger(text)) {
        v.kind = Value::Kind::Integer;
        v.integer = std::strtoll(text.c_str(), nullptr, 10);
    } else if (isReal(text)) {
        v.kind = Value::Kind::Real;
        v.real = std::strtod(text.c_str(), nullptr);
    }
    return v;
}

// Splits on spaces outside quotes; returns false on an unclosed quote
inline bool tokenize(const std::string& line, std::vector<Token>& tokens) {
    Token current;
    bool inToken = false, inQuotes = false;

    for (size_t i = 0; i < line.size(); i++) {
        char c = line[i];
        if (inQuotes) {
            if (c == '\\' && i + 1 < line.size() && (line[i + 1] == '"' || line[i + 1] == '\\')) {
                current.text += line[++i];
            } else if (c == '"') {
                inQuotes = false;
            } else {
                current.text += c;
            }
        } else if (c == ' ' || c == '\t') {
            if (inToken) tokens.push_back(current);
            current = Token();
            inToken = false;
        } else {
            inToken = true;
            if (c == '"') {
                inQuotes = true;
                current.quoted = true;
            } else {
                if (c == '=' && current.equals == std::string::npos) current.equals = current.text.size();
                current.text += c;
            }
        }
    }
    if (inQuotes) return false;
    if (inToken) tokens.push_back(current);
    return true;
}

}  // namespace detail

inline Command parse(const std::string& line) {
    Command command;
    if (!line.empty() && line[0] == '{') {
        command.error = "JSON commands are not supported; use: command [action] key=value";
        return command;
    }

    std::vector<detail::Token> tokens;
    if (!detail::tokenize(line, tokens)) {
        command.error = "Unclosed quote";
        return command;
    }
    if (tokens.empty()) {
        command.error = "Empty command";
        return command;
    }

    const detail::Token& first = tokens[0];
    if (first.quoted || first.equals != std::string::npos) {
        command.error = "The line must start with a command name";
        return command;
    }
    command.name = first.text;

    for (size_t i = 1; i < tokens.size(); i++) {
        const detail::Token& token = tokens[i];
        if (token.equals == std::string::npos) {
            // A bare word right after the command is its action; any other is a mistake
            if (i == 1 && !token.quoted) {
                command.action = token.text;
                continue;
            }
            command.error = "Unexpected argument: " + token.text + " (use key=value)";
            return command;
        }
        if (token.equals == 0) {
            command.error = "Missing key before '='";
            return command;
        }
        std::string key = token.text.substr(0, token.equals);
        std::string value = token.text.substr(token.equals + 1);
        command.params.push_back({key, detail::typed(value, token.quoted)});
    }
    return command;
}

}  // namespace CliParser

#endif  // CLI_PARSER_H
