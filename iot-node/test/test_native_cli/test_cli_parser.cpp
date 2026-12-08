// Native (PC) tests for the serial command line parser: `pio test -e native`.
#include <unity.h>
#include "../../src/shared/presentation/controllers/CliParser.h"

using CliParser::Value;

void setUp(void) {}
void tearDown(void) {}

static const Value& param(const CliParser::Command& c, const char* key) {
    for (const auto& p : c.params) {
        if (p.first == key) return p.second;
    }
    TEST_FAIL_MESSAGE(key);
    static Value none;
    return none;
}

void test_command_alone(void) {
    CliParser::Command c = CliParser::parse("status");
    TEST_ASSERT_TRUE(c.ok());
    TEST_ASSERT_EQUAL_STRING("status", c.name.c_str());
    TEST_ASSERT_TRUE(c.action.empty());
    TEST_ASSERT_EQUAL(0, c.params.size());
}

void test_command_with_action_and_typed_params(void) {
    CliParser::Command c = CliParser::parse("sensor add id=1 pin=26 precision=0.5 offset=-2 driver=ds18b20");
    TEST_ASSERT_TRUE(c.ok());
    TEST_ASSERT_EQUAL_STRING("sensor", c.name.c_str());
    TEST_ASSERT_EQUAL_STRING("add", c.action.c_str());
    TEST_ASSERT_TRUE(param(c, "id").kind == Value::Kind::Integer);
    TEST_ASSERT_EQUAL(26, param(c, "pin").integer);
    TEST_ASSERT_TRUE(param(c, "precision").kind == Value::Kind::Real);
    TEST_ASSERT_TRUE(param(c, "precision").real == 0.5);
    TEST_ASSERT_EQUAL(-2, param(c, "offset").integer);
    TEST_ASSERT_TRUE(param(c, "driver").kind == Value::Kind::String);
    TEST_ASSERT_EQUAL_STRING("ds18b20", param(c, "driver").text.c_str());
}

void test_large_timestamp_is_an_integer(void) {
    CliParser::Command c = CliParser::parse("time set ts=4102444800");
    TEST_ASSERT_TRUE(c.ok());
    TEST_ASSERT_TRUE(param(c, "ts").kind == Value::Kind::Integer);
    TEST_ASSERT_TRUE(param(c, "ts").integer == 4102444800LL);
}

void test_booleans(void) {
    CliParser::Command c = CliParser::parse("x y on=true off=false");
    TEST_ASSERT_TRUE(param(c, "on").kind == Value::Kind::Boolean);
    TEST_ASSERT_TRUE(param(c, "on").boolean);
    TEST_ASSERT_FALSE(param(c, "off").boolean);
}

void test_quoted_values_keep_spaces_and_escapes(void) {
    CliParser::Command c = CliParser::parse("wifi set ssid=\"My network\" password=\"p4ss \\\"w\\\\d\\\"\"");
    TEST_ASSERT_TRUE(c.ok());
    TEST_ASSERT_EQUAL_STRING("My network", param(c, "ssid").text.c_str());
    TEST_ASSERT_EQUAL_STRING("p4ss \"w\\d\"", param(c, "password").text.c_str());
}

void test_quoted_number_stays_a_string(void) {
    CliParser::Command c = CliParser::parse("wifi set ssid=\"1234\"");
    TEST_ASSERT_TRUE(param(c, "ssid").kind == Value::Kind::String);
    TEST_ASSERT_EQUAL_STRING("1234", param(c, "ssid").text.c_str());
}

void test_equals_inside_value(void) {
    CliParser::Command c = CliParser::parse("wifi set password=a=b");
    TEST_ASSERT_EQUAL_STRING("a=b", param(c, "password").text.c_str());
}

void test_extra_spaces_are_ignored(void) {
    CliParser::Command c = CliParser::parse("  sync   stream  from=5   credit=8 ");
    TEST_ASSERT_TRUE(c.ok());
    TEST_ASSERT_EQUAL_STRING("stream", c.action.c_str());
    TEST_ASSERT_EQUAL(2, c.params.size());
}

void test_words_that_are_not_numbers(void) {
    CliParser::Command c = CliParser::parse("x y a=12ab b=nan c=1.2.3");
    TEST_ASSERT_TRUE(param(c, "a").kind == Value::Kind::String);
    TEST_ASSERT_TRUE(param(c, "b").kind == Value::Kind::String);
    TEST_ASSERT_TRUE(param(c, "c").kind == Value::Kind::String);
}

void test_errors(void) {
    TEST_ASSERT_EQUAL_STRING("Empty command", CliParser::parse("   ").error.c_str());
    TEST_ASSERT_EQUAL_STRING("Unclosed quote", CliParser::parse("wifi set ssid=\"abc").error.c_str());
    TEST_ASSERT_EQUAL_STRING("Missing key before '='", CliParser::parse("time set =5").error.c_str());
    TEST_ASSERT_FALSE(CliParser::parse("sensor add remove").ok());
    TEST_ASSERT_FALSE(CliParser::parse("ts=5").ok());
    TEST_ASSERT_FALSE(CliParser::parse("{\"command\":\"ping\"}").ok());
}

int main(int, char**) {
    UNITY_BEGIN();
    RUN_TEST(test_command_alone);
    RUN_TEST(test_command_with_action_and_typed_params);
    RUN_TEST(test_large_timestamp_is_an_integer);
    RUN_TEST(test_booleans);
    RUN_TEST(test_quoted_values_keep_spaces_and_escapes);
    RUN_TEST(test_quoted_number_stays_a_string);
    RUN_TEST(test_equals_inside_value);
    RUN_TEST(test_extra_spaces_are_ignored);
    RUN_TEST(test_words_that_are_not_numbers);
    RUN_TEST(test_errors);
    return UNITY_END();
}
