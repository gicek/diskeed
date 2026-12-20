#pragma once
#include <stdint.h>
#include <stdbool.h>

typedef struct {
    uint16_t kelvin;
    uint8_t warnings, spare, used;
    uint64_t mediaErrors, writtenUnits, unsafeShutdowns;
    bool errorsValid, writtenValid, shutdownsValid;
} DriveLog;

bool readNVMeLog(uint32_t service, DriveLog *result);
