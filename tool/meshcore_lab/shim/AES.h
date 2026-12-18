// The firmware is built with the ESP32 code paths (SPIFFS store), but there is
// no ESP32 AES engine on a PC: use rweather Crypto's portable AES instead.
#pragma once
#pragma push_macro("ESP32")
#undef ESP32
#include_next <AES.h>
#pragma pop_macro("ESP32")
